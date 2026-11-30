import Foundation
import SwiftUI
import AppKit

// MARK: - Данные одного замера

struct CoreSample: Identifiable {
    let id: Int          // логический номер ядра
    let isP: Bool
    var usage: Double    // 0...1
    var mhz: Double?     // средняя частота, пока ядро работало
}

struct Snapshot {
    var time = Date()
    var cores: [CoreSample] = []
    var cpuTotal = 0.0
    var cpuP = 0.0
    var cpuE = 0.0
    var freqP: Double?
    var freqE: Double?
    var maxFreqP: Double?
    var maxFreqE: Double?
    var temps: [TempReading] = []
    var tempCPU: Double?
    var tempGPU: Double?
    var tempSoC: Double?       // самая горячая точка чипа
    var tempBattery: Double?
    var tempSSD: Double?
    var powerSystem: Double?
    var powerBattery: Double?
    var powerAdapter: Double?
    var powerSoC: Double?
    var powerGPU: Double?
    var rails: [RailReading] = []
    var fans: [FanReading] = []
    var gpu = GPUSample()
    var gpuActive: Double?
    var mem = MemSample()
    var disk = DiskSample()
    var net = NetSample()
    var battery: BatterySample?
    var thermalLevel = 0
    var lowPower = false
}

enum Metric: Int, CaseIterable {
    case cpu, cpuP, cpuE, gpu, tempCPU, tempGPU, powerSystem, memUsed, netIn, netOut, diskRead, diskWrite
}

struct HistoryPoint: Identifiable {
    let id: Int
    let t: Date
    var values: [Double]   // по Metric.rawValue, NaN — нет данных

    subscript(metric: Metric) -> Double? {
        let v = values[metric.rawValue]
        return v.isNaN ? nil : v
    }
}

// MARK: - Настройки

enum Page: String, CaseIterable, Identifiable {
    case overview, cpu, sensors, memory, power, processes, controls
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return tr("Overview", "Обзор")
        case .cpu: return tr("CPU & GPU", "Процессор и GPU")
        case .sensors: return tr("Sensors", "Датчики")
        case .memory: return tr("Memory, Disk, Network", "Память, диск, сеть")
        case .power: return tr("Power", "Питание")
        case .processes: return tr("Processes", "Процессы")
        case .controls: return tr("Controls", "Управление")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .cpu: return "cpu"
        case .sensors: return "thermometer.medium"
        case .memory: return "memorychip"
        case .power: return "battery.75percent"
        case .processes: return "list.bullet.rectangle"
        case .controls: return "slider.horizontal.3"
        }
    }
}

enum MenuBarMode: String, Codable, CaseIterable, Identifiable {
    case tempCPU, temp, cpu, power, icon
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tempCPU: return tr("Temperature and load", "Температура и нагрузка")
        case .temp: return tr("Temperature", "Температура")
        case .cpu: return tr("CPU load", "Нагрузка CPU")
        case .power: return tr("Power", "Мощность")
        case .icon: return tr("Icon only", "Только значок")
        }
    }
}

struct AppSettings: Codable, Equatable {
    var interval = 1.0
    var windowMinutes = 5
    var menuBar = MenuBarMode.tempCPU
    var autoCool = false
    var coolThreshold = 85.0
    var coolOnPressure = true
    var coolMinCPU = 25.0
    var coolSpareFrontmost = true
    var coolNotify = true
    var coolExclusions = ""
    var keepAwake = false
    var keepDisplayAwake = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        interval = try c.decodeIfPresent(Double.self, forKey: .interval) ?? d.interval
        windowMinutes = try c.decodeIfPresent(Int.self, forKey: .windowMinutes) ?? d.windowMinutes
        menuBar = try c.decodeIfPresent(MenuBarMode.self, forKey: .menuBar) ?? d.menuBar
        autoCool = try c.decodeIfPresent(Bool.self, forKey: .autoCool) ?? d.autoCool
        coolThreshold = try c.decodeIfPresent(Double.self, forKey: .coolThreshold) ?? d.coolThreshold
        coolOnPressure = try c.decodeIfPresent(Bool.self, forKey: .coolOnPressure) ?? d.coolOnPressure
        coolMinCPU = try c.decodeIfPresent(Double.self, forKey: .coolMinCPU) ?? d.coolMinCPU
        coolSpareFrontmost = try c.decodeIfPresent(Bool.self, forKey: .coolSpareFrontmost) ?? d.coolSpareFrontmost
        coolNotify = try c.decodeIfPresent(Bool.self, forKey: .coolNotify) ?? d.coolNotify
        coolExclusions = try c.decodeIfPresent(String.self, forKey: .coolExclusions) ?? d.coolExclusions
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
        keepDisplayAwake = try c.decodeIfPresent(Bool.self, forKey: .keepDisplayAwake) ?? d.keepDisplayAwake
        sanitize()
    }

    private mutating func sanitize() {
        func clamp(_ v: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, range.lowerBound), range.upperBound) : fallback
        }
        interval = clamp(interval, 1...60, 1)
        windowMinutes = min(max(windowMinutes, 1), 15)
        coolThreshold = clamp(coolThreshold, 60...100, 85)
        coolMinCPU = clamp(coolMinCPU, 5...200, 25)
    }

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: "settings"),
              let saved = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return saved
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "settings") }
    }
}

/// Готовые наборы настроек. На Mac без вентилятора охлаждение — это управление тем, сколько тепла выделяется.
enum Profile: String, CaseIterable, Identifiable {
    case cool, balanced, full
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cool: return tr("Cool", "Прохладный")
        case .balanced: return tr("Balanced", "Сбалансированный")
        case .full: return tr("Maximum", "Максимум")
        }
    }

    var icon: String {
        switch self {
        case .cool: return "snowflake"
        case .balanced: return "circle.lefthalf.filled"
        case .full: return "bolt.fill"
        }
    }

    var summary: String {
        switch self {
        case .cool: return tr("Low Power Mode on; background apps are slowed down from 70°.", "Энергосбережение включено, фоновые приложения замедляются уже с 70°.")
        case .balanced: return tr("Full performance; auto-cooling kicks in at 85°.", "Полная мощность, автоохлаждение срабатывает с 85°.")
        case .full: return tr("No limits, Mac stays awake. Expect a hot chassis.", "Без ограничений, Mac не засыпает. Корпус будет горячим.")
        }
    }

    var lowPower: Bool { self == .cool }
}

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
    private let topology: CPUTopology
    private var tick = 0
    private var lastProcessPass = 0.0
    private var battery: BatterySample?
    private var allSensors = false
    private var wantProcesses = true

    var onSnapshot: ((Snapshot) -> Void)?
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
            self.timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.fire() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Что сейчас нужно интерфейсу: все датчики читаются только для раздела «Датчики»,
    /// процессы — только когда их кто-то видит или работает автоохлаждение.
    func setDemand(allSensors: Bool, processes: Bool) {
        queue.async {
            let resumed = processes && !self.wantProcesses
            self.allSensors = allSensors
            self.wantProcesses = processes
            if resumed { self.passProcesses() }
        }
    }

    /// Внеочередной проход по процессам — чтобы действие пользователя сразу отразилось в таблице.
    func refreshProcesses() {
        queue.asyncAfter(deadline: .now() + 0.25) { self.passProcesses() }
    }

    private func fire() {
        let snapshot = collect()
        DispatchQueue.main.async { self.onSnapshot?(snapshot) }
        if wantProcesses, ProcessInfo.processInfo.systemUptime - lastProcessPass >= 2.9 { passProcesses() }
    }

    private func passProcesses() {
        lastProcessPass = ProcessInfo.processInfo.systemUptime
        let list = processes.sample()
        DispatchQueue.main.async { self.onProcesses?(list) }
    }

    private func collect() -> Snapshot {
        var s = Snapshot()
        let usage = cpuReader.sample()
        let io = ioreport?.sample()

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
            // Раз в пять замеров читаем всё, чтобы минимумы и максимумы копились и в фоне.
            let temps = sensors.readTemps(all: allSensors || tick % 5 == 0)
            func hottest(_ group: SensorGroup) -> Double? {
                temps.lazy.filter { $0.group == group }.map(\.value).max()
            }
            s.temps = temps
            s.tempCPU = [hottest(.cpuP), hottest(.cpuE)].compactMap { $0 }.max()
            s.tempGPU = hottest(.gpu)
            s.tempSoC = [s.tempCPU, s.tempGPU].compactMap { $0 }.max()
            s.tempBattery = hottest(.battery)
            s.tempSSD = hottest(.ssd)

            let rails = sensors.readRails(all: allSensors)
            func rail(_ key: String) -> Double? { rails.first { $0.key == key }?.watts }
            s.rails = rails
            s.powerSystem = rail("PSTR")
            s.powerBattery = rail("PPBR")
            s.powerAdapter = rail("PDTR")
            s.powerSoC = io?.cpuWatts ?? rail("PHPS")
            s.fans = sensors.readFans()
        }
        s.powerGPU = io?.gpuWatts
        s.gpuActive = io?.gpuActive
        s.gpu = readGPU()
        s.mem = memoryReader.sample()
        s.disk = diskReader.sample()
        s.net = netReader.sample()
        if tick % 5 == 0 { battery = readBattery() }
        s.battery = battery
        s.thermalLevel = thermal.level()
        s.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        tick += 1
        return s
    }
}

// MARK: - Процессы для интерфейса

struct ProcRow: Identifiable, Equatable {
    let id: String
    let mainPid: pid_t
    let isGroup: Bool
    var name: String
    var pids: [pid_t]
    var cpu: Double
    var mem: UInt64
    var power: Double
    var pShare: Double
    var owned: Bool
    var throttled: Bool
    var stopped: Bool
    /// Процессы строки в том виде, в каком их видел пользователь: действие не уйдёт другому процессу с тем же pid.
    var targets: [ProcIdentity]
}

@MainActor
final class ProcessStore: ObservableObject {
    @Published fileprivate(set) var grouped: [ProcRow] = []
    @Published fileprivate(set) var flat: [ProcRow] = []
    @Published fileprivate(set) var throttledCount = 0
    @Published fileprivate(set) var stoppedCount = 0
}

/// Текст в строке меню живёт отдельно от замеров: значок перерисовывает системный процесс,
/// и дёргать его каждую секунду без изменения текста незачем.
@MainActor
final class MenuBarState: ObservableObject {
    @Published fileprivate(set) var title = ""
}

struct CoolingEvent: Identifiable {
    let id = UUID()
    let time: Date
    let text: String
}

/// Значки и названия приложений по pid.
@MainActor
final class AppIcons {
    static let shared = AppIcons()
    private var cache: [pid_t: (name: String?, icon: NSImage?)] = [:]

    /// Значки завершившихся приложений не копим: их pid может достаться другому.
    func prune(alive: Set<pid_t>) {
        cache = cache.filter { alive.contains($0.key) }
    }

    func info(_ pid: pid_t) -> (name: String?, icon: NSImage?) {
        if let cached = cache[pid] { return cached }
        if cache.count > 3000 { cache.removeAll() }
        let app = NSRunningApplication(processIdentifier: pid)
        let value = (app?.localizedName, app?.icon)
        cache[pid] = value
        return value
    }
}

// MARK: - Модель приложения

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    /// Замер, который видит интерфейс. Обновляется, только пока открыто окно или меню:
    /// иначе SwiftUI каждую секунду пересчитывал бы графики, которых никто не видит.
    @Published private(set) var snap = Snapshot()
    @Published private(set) var chart: [HistoryPoint] = []
    private(set) var extremes: [String: ClosedRange<Double>] = [:]
    @Published var settings: AppSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    @Published var page = Page.overview {
        didSet { updateDemand() }
    }
    var windowVisible = false {
        didSet { if windowVisible != oldValue { visibilityChanged() } }
    }
    /// Спрашивает у приложения, видно ли сейчас главное окно.
    var visibilityProbe: (() -> Bool)?
    var popoverVisible = false {
        didSet { if popoverVisible != oldValue { visibilityChanged() } }
    }
    @Published private(set) var lowPower = LowPowerSetting()
    @Published private(set) var lowPowerBusy = false
    @Published private(set) var coolingActive = false
    @Published private(set) var events: [CoolingEvent] = []
    @Published private(set) var loginItem = false
    @Published var alert: String?

    let topology = CPUTopology.read()
    let processes = ProcessStore()
    let menuBar = MenuBarState()

    private let sampler: Sampler
    private let keepAwake = KeepAwake()
    private var latest = Snapshot()
    private var history: [HistoryPoint] = []
    private var sequence = 0
    private var procs: [ProcInfo] = []
    private let control = ProcessController.system()
    /// Приложения, замедлённые целиком: ключ — pid владельца группы.
    private var throttledGroups: [pid_t: (leader: ProcIdentity?, auto: Bool, since: Date)] = [:]
    /// Процессы, которым пользователь вернул приоритет поштучно: заново их не замедляем.
    private var exempt = Set<ProcIdentity>()
    private var lastCoolingSample = Date.distantPast
    private var hotStreak = 0
    private var calmStreak: [pid_t: Int] = [:]
    private var lastMenuBarUpdate = 0.0

    /// Сколько приложений автоохлаждение держит замедленными одновременно.
    private static let autoLimit = 3

    private init() {
        settings = AppSettings.load()
        sampler = Sampler(topology: topology)
        control.recover()
        // Старый журнал хранил голые pid: слать по ним сигналы нельзя.
        UserDefaults.standard.removeObject(forKey: "throttledPids")
        UserDefaults.standard.removeObject(forKey: "suspendedPids")
        sampler.onSnapshot = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.ingest(snapshot) }
        }
        sampler.onProcesses = { [weak self] list in
            MainActor.assumeIsolated { self?.ingest(processes: list) }
        }
        // Приложению, к которому переключились, приоритет возвращаем сразу, не дожидаясь замера.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseFrontmost() }
        }
        sampler.start(interval: settings.interval)
        updateDemand()
        keepAwake.apply(system: settings.keepAwake, display: settings.keepDisplayAwake)
        loginItem = LoginItem.enabled
        refreshLowPower()
    }

    // MARK: Замеры

    var window: ClosedRange<Date> {
        snap.time.addingTimeInterval(-Double(settings.windowMinutes) * 60)...snap.time
    }

    private var menuBarTitle: String {
        switch settings.menuBar {
        case .tempCPU: return "\(fmtTemp(latest.tempSoC)) \(fmtPct(latest.cpuTotal))"
        case .temp: return fmtTemp(latest.tempSoC)
        case .cpu: return fmtPct(latest.cpuTotal)
        case .power: return fmtWatts(latest.powerSystem)
        case .icon: return ""
        }
    }

    /// Значок в строке меню перерисовывает системный процесс — обновляем текст не чаще раза в 2 с.
    private func updateMenuBar(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastMenuBarUpdate >= 1.9 else { return }
        let title = menuBarTitle
        if menuBar.title != title {
            menuBar.title = title
            lastMenuBarUpdate = now
        }
    }

    private func updateDemand() {
        let touched = !control.leases.isEmpty
        sampler.setDemand(allSensors: windowVisible && page == .sensors,
                          processes: windowVisible || popoverVisible || settings.autoCool || touched)
    }

    private func ingest(_ s: Snapshot) {
        if s.lowPower != latest.lowPower { refreshLowPower() }
        latest = s
        if let visibilityProbe { windowVisible = visibilityProbe() }
        updateMenuBar()

        var values = [Double](repeating: .nan, count: Metric.allCases.count)
        func put(_ metric: Metric, _ value: Double?) {
            if let value { values[metric.rawValue] = value }
        }
        put(.cpu, s.cpuTotal * 100)
        put(.cpuP, s.cpuP * 100)
        put(.cpuE, s.cpuE * 100)
        put(.gpu, (s.gpu.utilization ?? s.gpuActive).map { $0 * 100 })
        put(.tempCPU, s.tempCPU)
        put(.tempGPU, s.tempGPU)
        put(.powerSystem, s.powerSystem)
        put(.memUsed, Double(s.mem.used) / 1_073_741_824)
        put(.netIn, s.net.inRate)
        put(.netOut, s.net.outRate)
        put(.diskRead, s.disk.readRate)
        put(.diskWrite, s.disk.writeRate)
        sequence += 1
        history.append(HistoryPoint(id: sequence, t: s.time, values: values))
        let cutoff = s.time.addingTimeInterval(-15 * 60)
        if let first = history.first, first.t < cutoff { history.removeAll { $0.t < cutoff } }

        for reading in s.temps {
            if let range = extremes[reading.key] {
                if reading.value < range.lowerBound || reading.value > range.upperBound {
                    extremes[reading.key] = min(range.lowerBound, reading.value)...max(range.upperBound, reading.value)
                }
            } else {
                extremes[reading.key] = reading.value...reading.value
            }
        }
        if windowVisible || popoverVisible { publish() }
    }

    private func publish() {
        snap = latest
        if windowVisible { rebuildChart() }
    }

    private func visibilityChanged() {
        updateDemand()
        if windowVisible || popoverVisible { publish() }
    }

    /// Точки для графиков: окно показа, прореженное до ~120 точек, чтобы монитор сам не грел чип.
    private func rebuildChart() {
        let seconds = Double(settings.windowMinutes) * 60
        let start = latest.time.addingTimeInterval(-seconds)
        let slice = history.drop { $0.t < start }
        let bucket = max(1, Int((seconds / settings.interval / 120).rounded(.up)))
        guard bucket > 1 else {
            chart = Array(slice)
            return
        }
        var result: [HistoryPoint] = []
        var group: [HistoryPoint] = []
        func flush() {
            guard let last = group.last else { return }
            var values = [Double](repeating: .nan, count: last.values.count)
            for i in values.indices {
                let known = group.map { $0.values[i] }.filter { !$0.isNaN }
                if !known.isEmpty { values[i] = known.reduce(0, +) / Double(known.count) }
            }
            result.append(HistoryPoint(id: last.id / bucket, t: last.t, values: values))
            group.removeAll(keepingCapacity: true)
        }
        for point in slice {
            if let last = group.last, last.id / bucket != point.id / bucket { flush() }
            group.append(point)
        }
        flush()
        chart = result
    }

    func resetExtremes() {
        objectWillChange.send()
        extremes.removeAll()
    }

    // MARK: Процессы

    private func ingest(processes list: [ProcInfo]) {
        procs = list
        control.prune()
        AppIcons.shared.prune(alive: Set(list.flatMap { [$0.pid, $0.responsible] }))
        let leaders = Dictionary(list.compactMap { p in p.identity.map { (p.pid, $0) } }, uniquingKeysWith: { a, _ in a })
        let owners = Set(list.map(\.responsible))
        throttledGroups = throttledGroups.filter { pid, group in
            owners.contains(pid) && (group.leader == nil || leaders[pid] == nil || leaders[pid] == group.leader)
        }

        // Приложение могло запустить новые процессы — они тоже должны остаться на экономичных ядрах.
        exempt.formIntersection(list.compactMap(\.identity))
        for proc in list where proc.owned {
            guard let id = proc.identity, let group = throttledGroups[proc.responsible], !exempt.contains(id) else { continue }
            control.adopt(id, auto: group.auto, since: group.since)
            guard control.leases[id]?.background != true else { continue }
            _ = control.throttle(id, auto: group.auto)
        }
        rebuildRows()
        evaluateCooling()
        updateDemand()
    }

    private func rebuildRows() {
        var groups: [pid_t: [ProcInfo]] = [:]
        for proc in procs { groups[proc.owned ? proc.responsible : proc.pid, default: []].append(proc) }
        processes.grouped = groups.map { row(owner: $0.key, members: $0.value, isGroup: true) }
        processes.flat = procs.map { row(owner: $0.pid, members: [$0], isGroup: false) }
        processes.throttledCount = control.leases.values.filter(\.background).count
        processes.stoppedCount = procs.filter(\.stopped).count
    }

    private func row(owner: pid_t, members: [ProcInfo], isGroup: Bool) -> ProcRow {
        let lead = members.first { $0.pid == owner } ?? members[0]
        var name = lead.name
        if isGroup, let appName = AppIcons.shared.info(owner).name { name = appName }
        let cpu = members.reduce(0) { $0 + $1.cpu }
        let known = members.filter { $0.pShare >= 0 && $0.cpu > 0 }
        let knownCPU = known.reduce(0) { $0 + $1.cpu }
        let pShare = knownCPU > 0 ? known.reduce(0) { $0 + $1.pShare * $1.cpu } / knownCPU : -1
        let pids = members.map(\.pid)
        let targets = members.compactMap(\.identity)
        let slowed = !targets.isEmpty && targets.allSatisfy { control.leases[$0]?.background == true }
        return ProcRow(id: (isGroup ? "g" : "p") + String(owner), mainPid: owner, isGroup: isGroup, name: name,
                       pids: pids, cpu: cpu, mem: members.reduce(0) { $0 + $1.mem },
                       power: members.reduce(0) { $0 + $1.power }, pShare: pShare, owned: lead.owned,
                       throttled: isGroup && throttledGroups[owner] != nil || slowed,
                       stopped: members.allSatisfy(\.stopped), targets: targets)
    }

    func setThrottled(_ row: ProcRow, _ on: Bool) {
        report(on ? applyThrottle(row, auto: false) : releaseThrottle(row), row)
        rebuildRows()
        updateDemand()
    }

    /// Строку с системным процессом не трогаем целиком, а не только этот процесс.
    private func isProtected(_ row: ProcRow) -> Bool {
        row.targets.contains { control.validate($0) == .protected }
    }

    private func applyThrottle(_ row: ProcRow, auto: Bool) -> [ActionResult] {
        guard !isProtected(row) else { return [.protected] }
        exempt.subtract(row.targets)
        let results = row.targets.map { control.throttle($0, auto: auto) }
        if row.isGroup, results.contains(.done) || (!auto && results.contains(.already)) {
            throttledGroups[row.mainPid] = (row.targets.first { $0.pid == row.mainPid }, auto, throttledGroups[row.mainPid]?.since ?? Date().addingTimeInterval(-1))
        }
        return results
    }

    private func releaseThrottle(_ row: ProcRow) -> [ActionResult] {
        if row.isGroup {
            throttledGroups[row.mainPid] = nil
        } else {
            exempt.formUnion(row.targets)
        }
        return row.targets.map { control.unthrottle($0) }
    }

    func setSuspended(_ row: ProcRow, _ on: Bool) {
        if on, isProtected(row) {
            report([.protected], row)
            return
        }
        report(row.targets.map { on ? control.suspend($0) : control.resume($0) }, row)
        updateDemand()
        sampler.refreshProcesses()
    }

    func quit(_ row: ProcRow, force: Bool) {
        if isProtected(row) {
            report([.protected], row)
        } else if force {
            report(row.targets.map { control.terminate($0, force: true) }, row)
        } else if let main = row.targets.first(where: { $0.pid == row.mainPid }) ?? row.targets.first {
            // Обычное «Завершить» отдаём самому приложению: оно спросит про несохранённое.
            if let refusal = control.validate(main) {
                report([refusal], row)
                return
            }
            // Приостановленное приложение не услышит просьбу закрыться.
            row.targets.forEach { control.resumeOwn($0) }
            if NSRunningApplication(processIdentifier: main.pid)?.terminate() != true {
                report([control.terminate(main, force: false)], row)
            }
        }
        sampler.refreshProcesses()
    }

    /// Говорим пользователю о том, что сделать не удалось. Завершившиеся процессы ошибкой не считаем.
    private func report(_ results: [ActionResult], _ row: ProcRow) {
        let bad = results.filter { $0 == .protected || $0 == .denied || $0 == .failed || $0 == .mismatch }
        guard !bad.isEmpty else { return }
        if !control.isOwner {
            alert = tr("Another copy of HWMonitor is running and controls processes. Quit it first.",
                       "Запущена ещё одна копия HWMonitor, и процессами управляет она. Сначала закройте её.")
        } else if bad.contains(.protected) {
            alert = tr("“\(row.name)” is needed by the system and is left alone.",
                       "«\(row.name)» нужен системе — монитор его не трогает.")
        } else {
            alert = tr("“\(row.name)”: failed for \(bad.count) of \(results.count) processes.",
                       "«\(row.name)»: не удалось для \(bad.count) из \(results.count) процессов.")
        }
    }

    /// Возвращает обычный приоритет всем замедленным процессам.
    func releaseAllThrottled() {
        for id in Array(control.leases.keys) { control.release(id) }
        throttledGroups.removeAll()
        calmStreak.removeAll()
        coolingActive = false
        rebuildRows()
        updateDemand()
    }

    // MARK: Автоохлаждение

    private var autoOwners: Set<pid_t> {
        Set(throttledGroups.filter { $0.value.auto }.keys)
    }

    private func evaluateCooling() {
        guard settings.autoCool else {
            if coolingActive || !autoOwners.isEmpty { releaseAuto() }
            return
        }
        // Проходы по процессам бывают и внеочередными: один замер температуры дважды не считаем.
        guard latest.time != lastCoolingSample else { return }
        lastCoolingSample = latest.time

        let temp = latest.tempSoC
        let pressured = settings.coolOnPressure && latest.thermalLevel >= 1
        let hot = (temp.map { $0 >= settings.coolThreshold } ?? false) || pressured
        hotStreak = hot ? hotStreak + 1 : 0
        let reading = temp.map { fmtTemp($0) } ?? tr("thermal pressure", "тепловое давление")

        // Два замера подряд, чтобы не реагировать на короткий всплеск; при сильном перегреве — сразу:
        // без вентилятора чип набирает десятки градусов за секунды.
        let overheated = temp.map { $0 >= settings.coolThreshold + 10 } ?? false
        if hotStreak >= 2 || (hot && overheated) {
            var slowed: [String] = []
            for row in coolingCandidates() where autoOwners.count < AppModel.autoLimit {
                if applyThrottle(row, auto: true).contains(.done) { slowed.append(row.name) }
            }
            if !slowed.isEmpty {
                let names = slowed.joined(separator: ", ")
                log(tr("\(reading): slowed down \(names)", "\(reading): замедлены \(names)"))
                if settings.coolNotify {
                    Notifier.post(title: tr("Auto-cooling: \(reading)", "Автоохлаждение: \(reading)"),
                                  body: tr("Moved to efficiency cores: \(names).", "Переведены на экономичные ядра: \(names)."))
                }
            }
        }

        // Приоритет возвращаем, когда приложение закончило тяжёлую работу.
        // Просто по остыванию возвращать нельзя: нагрузка тут же раскалит чип снова.
        // Без показаний датчика и без давления держать приложения замедленными тоже не за что.
        let cooled = (temp.map { $0 <= settings.coolThreshold - 10 } ?? true) && latest.thermalLevel == 0
        var released: [String] = []
        for row in processes.grouped where autoOwners.contains(row.mainPid) {
            let calm = cooled && (temp == nil || row.cpu < settings.coolMinCPU)
            calmStreak[row.mainPid] = calm ? (calmStreak[row.mainPid] ?? 0) + 1 : 0
            if (calmStreak[row.mainPid] ?? 0) >= 3 {
                releaseAutoRow(row)
                released.append(row.name)
            }
        }
        calmStreak = calmStreak.filter { autoOwners.contains($0.key) }
        noteReleased(released, reading)
        releaseFrontmost()
        coolingActive = !autoOwners.isEmpty
        rebuildRows()
    }

    private func releaseAutoRow(_ row: ProcRow) {
        for id in row.targets where control.leases[id]?.auto == true { control.release(id) }
        throttledGroups[row.mainPid] = nil
        calmStreak[row.mainPid] = nil
    }

    private func releaseFrontmost() {
        guard settings.coolSpareFrontmost, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        var released: [String] = []
        for row in processes.grouped where autoOwners.contains(row.mainPid) && (row.mainPid == front || row.pids.contains(front)) {
            releaseAutoRow(row)
            released.append(row.name)
        }
        guard !released.isEmpty else { return }
        noteReleased(released, fmtTemp(latest.tempSoC))
        coolingActive = !autoOwners.isEmpty
        rebuildRows()
    }

    private func noteReleased(_ names: [String], _ reading: String) {
        guard !names.isEmpty else { return }
        let list = names.joined(separator: ", ")
        let note = tr("\(reading): priority restored — \(list)", "\(reading): приоритет возвращён — \(list)")
        log(note)
        if settings.coolNotify { Notifier.post(title: tr("Auto-cooling", "Автоохлаждение"), body: note) }
    }

    private func coolingCandidates() -> [ProcRow] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let excluded = Set(settings.coolExclusions.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        return processes.grouped
            .filter { row in
                row.owned && !row.throttled && !row.stopped && row.cpu >= settings.coolMinCPU
                    && !row.targets.isEmpty
                    && !row.pids.contains(getpid())
                    && !(settings.coolSpareFrontmost && (row.mainPid == front || front.map(row.pids.contains) == true))
                    && !isProtected(row)
                    && !excluded.contains(row.name.lowercased())
            }
            .sorted { $0.cpu > $1.cpu }
    }

    /// Снимает всё, что замедлило автоохлаждение; ручные замедления не трогает.
    private func releaseAuto() {
        for (id, lease) in control.leases where lease.auto { control.release(id) }
        throttledGroups = throttledGroups.filter { !$0.value.auto }
        coolingActive = false
        hotStreak = 0
        calmStreak.removeAll()
        rebuildRows()
    }

    private func log(_ text: String) {
        NSLog("HWMonitor: %@", text)
        events.insert(CoolingEvent(time: Date(), text: text), at: 0)
        if events.count > 30 { events.removeLast(events.count - 30) }
    }

    // MARK: Питание и настройки

    func refreshLowPower() {
        DispatchQueue.global(qos: .utility).async {
            let value = PowerMode.read()
            DispatchQueue.main.async { self.lowPower = value }
        }
    }

    /// Меняет режим энергосбережения; nil — источник питания не трогаем.
    func setLowPower(battery: Bool?, ac: Bool?) {
        let b = battery == lowPower.battery ? nil : battery
        let a = ac == lowPower.ac ? nil : ac
        guard b != nil || a != nil, !lowPowerBusy else { return }
        lowPowerBusy = true
        PowerMode.set(battery: b, ac: a) { [weak self] outcome in
            guard let self else { return }
            self.lowPowerBusy = false
            if case .failed(let message) = outcome {
                self.alert = tr("Couldn't change Low Power Mode.\n\(message)", "Не удалось изменить режим энергосбережения.\n\(message)")
            }
            self.refreshLowPower()
        }
    }

    var activeProfile: Profile? {
        let lowBoth = lowPower.battery && lowPower.ac
        let lowNone = !lowPower.battery && !lowPower.ac
        if lowBoth, settings.autoCool, settings.coolThreshold == 70 { return .cool }
        if lowNone, settings.autoCool, settings.coolThreshold == 85, !settings.keepAwake { return .balanced }
        if lowNone, !settings.autoCool, settings.keepAwake { return .full }
        return nil
    }

    func apply(_ profile: Profile) {
        var s = settings
        switch profile {
        case .cool:
            s.autoCool = true
            s.coolThreshold = 70
            s.coolMinCPU = 15
            s.keepAwake = false
        case .balanced:
            s.autoCool = true
            s.coolThreshold = 85
            s.coolMinCPU = 25
            s.keepAwake = false
        case .full:
            s.autoCool = false
            s.keepAwake = true
        }
        settings = s
        setLowPower(battery: profile.lowPower, ac: profile.lowPower)
    }

    func setLoginItem(_ on: Bool) {
        do {
            try LoginItem.set(on)
        } catch {
            alert = tr("Couldn't change launch at login: \(error.localizedDescription)", "Не удалось изменить автозапуск: \(error.localizedDescription)")
        }
        loginItem = LoginItem.enabled
    }

    private func settingsChanged(from old: AppSettings) {
        settings.save()
        if settings.interval != old.interval { sampler.start(interval: settings.interval) }
        if settings.menuBar != old.menuBar { updateMenuBar(force: true) }
        if settings.autoCool != old.autoCool { updateDemand() }
        if settings.windowMinutes != old.windowMinutes || settings.interval != old.interval { rebuildChart() }
        if settings.keepAwake != old.keepAwake || settings.keepDisplayAwake != old.keepDisplayAwake {
            keepAwake.apply(system: settings.keepAwake, display: settings.keepDisplayAwake)
        }
        if settings.autoCool, settings.coolNotify, !(old.autoCool && old.coolNotify) { Notifier.requestAuthorization() }
        if !settings.autoCool, old.autoCool { releaseAuto() }
    }

    // MARK: Завершение работы

    /// Замедленные и приостановленные процессы нельзя бросать в таком виде, когда монитор закрывается.
    func shutdown() {
        control.restoreAll()
        keepAwake.apply(system: false, display: false)
    }
}
