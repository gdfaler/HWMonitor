import Foundation

// MARK: - Сбор данных в фоне

final class Sampler {
    private let queue = DispatchQueue(label: "local.hwmonitor.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var prepared = false
    private var smc: SMC?
    private var sensors: SensorReader?
    private var ioreport: IOReportSampler?
    private let cpuReader = CPULoadReader()
    private let memoryReader = MemoryReader()
    private let netReader = NetReader()
    private let diskReader = DiskReader()
    private let thermal = ThermalReader()
    private let processes = ProcessSampler()
    private let processQueue = DispatchQueue(label: "local.hwmonitor.processes", qos: .utility)
    private var processBusy = false
    private var interval = 1.0
    private var requested = 1.0
    private var demand = SamplingDemand()
    private var generation = 0
    private let topology: CPUTopology
    private var tick = 0
    private var lastProcessPass = 0.0
    private var lastFire = -Double.infinity
    private var lastFull = -Double.infinity
    private var battery: BatterySample?

    var onSnapshot: ((Snapshot) -> Void)?
    var onThermalCheck: ((Snapshot) -> Void)?
    var onProcesses: (([ProcInfo]) -> Void)?

    init(topology: CPUTopology) {
        self.topology = topology
    }

    func start(interval: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.prepared {
                self.prepared = true
                self.smc = SMC()
                self.sensors = self.smc.map { SensorReader(smc: $0) }
                self.ioreport = IOReportSampler()
            }
            self.requested = interval
            self.schedule()
        }
    }

    private func schedule() {
        let period = demand.period(requested: requested)
        guard timer == nil || period != interval else { return }
        interval = period
        timer?.cancel()
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now(), repeating: period, leeway: .milliseconds(100))
        next.setEventHandler { [weak self] in self?.fire() }
        next.resume()
        timer = next
    }

    func refreshIfNeeded() {
        queue.async {
            if ProcessInfo.processInfo.systemUptime - self.lastProcessPass > 1.5 { self.passProcesses() }
        }
    }

    func setDemand(_ next: SamplingDemand) {
        queue.async {
            let old = self.demand
            self.demand = next
            if self.prepared { self.schedule() }
            defer {
                if old.idle && !next.idle && self.prepared && ProcessInfo.processInfo.systemUptime - self.lastFull > 1.5 {
                    self.fire()
                }
            }
            guard old.processes != next.processes || old.showProcesses != next.showProcesses || old.graphics != next.graphics else { return }
            self.generation += 1
            if !next.processes {
                self.processQueue.async { self.processes.reset() }
            } else if !old.processes || next.showProcesses || next.graphics {
                self.passProcesses()
            }
        }
    }

    /// Внеочередной проход по процессам — чтобы действие пользователя сразу отразилось в таблице.
    func refreshProcesses() {
        queue.asyncAfter(deadline: .now() + 0.25) { self.passProcesses() }
    }

    private func fire() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFire > 0.18 else { return }
        lastFire = now
        let fullDue = now - lastFull >= 4.9
        var snapshot = temperatures(all: demand.allSensors || (demand.slowMenu ? fullDue : tick % 5 == 0))
        if demand.thermalOnly(age: now - lastFull, temperature: snapshot.tempSoC, pressure: snapshot.thermalLevel) {
            let check = snapshot
            DispatchQueue.main.async { self.onThermalCheck?(check) }
            return
        }
        lastFull = now
        collect(into: &snapshot)
        let full = snapshot
        DispatchQueue.main.async { self.onSnapshot?(full) }
        if demand.processes, ProcessInfo.processInfo.systemUptime - lastProcessPass >= 2.9 { passProcesses() }
    }

    private func passProcesses() {
        guard demand.processes, !processBusy else { return }
        processBusy = true
        let token = generation
        let includeSystem = demand.showProcesses
        let detailed = demand.graphics
        lastProcessPass = ProcessInfo.processInfo.systemUptime
        processQueue.async {
            let (list, hasBaseline) = self.processes.sample(includeSystem: includeSystem, detailed: detailed)
            self.queue.async {
                self.processBusy = false
                guard self.demand.processes else { return }
                guard token == self.generation else {
                    self.passProcesses()
                    return
                }
                DispatchQueue.main.async { self.onProcesses?(list) }
                // После простоя для расчёта CPU нужны два свежих счётчика.
                if !hasBaseline {
                    self.queue.asyncAfter(deadline: .now() + 0.9) {
                        guard self.generation == token,
                              ProcessInfo.processInfo.systemUptime - self.lastProcessPass > 0.8 else { return }
                        self.passProcesses()
                    }
                }
            }
        }
    }

    // Read the chip and pressure first. If either is elevated we collect
    // power, GPU and battery data on this very tick before making a decision.
    private func temperatures(all: Bool) -> Snapshot {
        var s = Snapshot()
        s.thermalLevel = thermal.level()
        guard let sensors else { return s }
        s.temps = sensors.readTemps(all: all)
        s.smcAvailable = !s.temps.isEmpty
        for t in s.temps {
            switch t.group {
            case .cpuP, .cpuE: s.tempCPU = max(s.tempCPU ?? 0, t.value)
            case .gpu: s.tempGPU = max(s.tempGPU ?? 0, t.value)
            case .battery: s.tempBattery = max(s.tempBattery ?? 0, t.value)
            case .ssd: s.tempSSD = max(s.tempSSD ?? 0, t.value)
            default: break
            }
        }
        s.tempSoC = [s.tempCPU, s.tempGPU].compactMap { $0 }.max()
        return s
    }

    private func collect(into s: inout Snapshot) {
        let usage = cpuReader.sample()
        let io = ioreport?.sample()
        s.frequencyAvailable = io != nil
        s.hasCPULoad = !usage.isEmpty && tick > 0
        s.powerCPU = io?.cpuWatts

        var pIndex = 0, eIndex = 0
        var pLoad = 0.0, eLoad = 0.0
        var pFreq = 0.0, pActive = 0.0, eFreq = 0.0, eActive = 0.0
        for (i, isP) in topology.isP.enumerated() {
            var core = CoreSample(id: i, isP: isP, usage: i < usage.count ? usage[i] : 0)
            let stat = isP ? io?.p[pIndex] : io?.e[eIndex]
            core.mhz = stat?.mhz
            if let stat, let mhz = stat.mhz {
                if isP {
                    pFreq += stat.active * mhz
                    pActive += stat.active
                } else {
                    eFreq += stat.active * mhz
                    eActive += stat.active
                }
            }
            if isP {
                pIndex += 1
                pLoad += core.usage
            } else {
                eIndex += 1
                eLoad += core.usage
            }
            s.cores.append(core)
        }
        s.cpuP = pLoad / Double(max(1, topology.pCount))
        s.cpuE = eLoad / Double(max(1, topology.eCount))
        s.cpuTotal = (pLoad + eLoad) / Double(max(1, topology.isP.count))
        s.freqP = pActive > 0 ? pFreq / pActive : nil
        s.freqE = eActive > 0 ? eFreq / eActive : nil
        s.maxFreqP = ioreport?.pTable.last
        s.maxFreqE = ioreport?.eTable.last

        if let sensors {
            let rails = sensors.readRails(all: demand.allSensors)
            func rail(_ key: String) -> Double? { rails.first { $0.key == key }?.watts }
            s.rails = rails
            s.powerSystem = rail("PSTR")
            s.powerBattery = rail("PPBR")
            s.powerAdapter = rail("PDTR")
            s.powerSoC = rail("PHPS")
            s.fanCount = sensors.fanCount
            s.fans = sensors.readFans()
        }
        s.powerGPU = io?.gpuWatts
        s.gpuActive = io?.gpuActive
        s.gpu = readGPU()
        s.mem = memoryReader.sample()
        s.disk = diskReader.sample()
        s.net = netReader.sample()
        if tick % 5 == 0 || demand.fast { battery = readBattery() }
        s.battery = battery
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        tick += 1
    }
}
