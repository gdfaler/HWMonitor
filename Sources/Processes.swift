import Foundation
import Darwin
import IOKit

struct ProcInfo: Identifiable {
    let pid: pid_t
    var name: String
    var owned: Bool          // процесс этого пользователя — им можно управлять
    var cpu: Double          // % одного ядра
    var pShare: Double       // доля времени на быстрых ядрах, -1 если неизвестно
    var mem: UInt64
    var power: Double        // Вт, доступность определяет hasPower
    var responsible: pid_t   // приложение, которому принадлежит процесс
    var stopped: Bool
    var identity: ProcIdentity? = nil   // только у своих процессов
    var parent: pid_t = 0
    var gpu: Double?
    var hasCPU = true
    var hasMemory = true
    var hasPower = false
    var cached = false
    var id: pid_t { pid }
    var sampleKey: String {
        if let identity { return "\(pid):\(identity.startSec):\(identity.startUsec)" }
        return "\(pid):\(name)"
    }
}

/// Свои процессы читаются точно через libproc; чужие (системные) — через ps, он setuid.
final class ProcessSampler {
    private struct Counters {
        var cpu: UInt64
        var pcpu: UInt64
        var energy: UInt64
    }

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t

    private var previous: [ProcIdentity: Counters] = [:]
    private var previousTime = 0.0
    private var names: [ProcIdentity: String] = [:]
    private var responsibles: [ProcIdentity: pid_t] = [:]
    private var others: [ProcInfo] = []
    private var pass = 0
    private var graphics = GraphicsTime()
    private var pruneAt = 0.0
    private var timebase = mach_timebase_info_data_t()
    private let responsibleFn: ResponsibleFn?

    init() {
        mach_timebase_info(&timebase)
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
            responsibleFn = unsafeBitCast(symbol, to: ResponsibleFn.self)
        } else {
            responsibleFn = nil
        }
    }

    func reset() {
        previous.removeAll()
        previousTime = 0
        names.removeAll()
        responsibles.removeAll()
        others.removeAll()
        pass = 0
        graphics = GraphicsTime()
    }

    func sample(includeSystem: Bool, detailed: Bool = false) -> (rows: [ProcInfo], hasBaseline: Bool) {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - previousTime
        let hasBaseline = previousTime > 0 && dt > 0.2 && dt <= 10

        var result: [ProcInfo] = []
        var counters: [ProcIdentity: Counters] = [:]
        var owned = Set<pid_t>(minimumCapacity: includeSystem ? capacity : 0)
        result.reserveCapacity(capacity)
        counters.reserveCapacity(previous.count)
        let uid = getuid()
        for pid in pids.prefix(max(0, count)) where pid > 0 {
            var usage = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard ok == 0, let bsd = SystemProcessBackend.bsdInfo(pid) else { continue }
            let identity = SystemProcessBackend.identity(pid, bsd)
            if includeSystem { owned.insert(pid) }
            let fresh = Counters(cpu: usage.ri_user_time + usage.ri_system_time,
                                 pcpu: usage.ri_user_ptime + usage.ri_system_ptime,
                                 energy: usage.ri_energy_nj)
            counters[identity] = fresh

            var hasCPU = false
            var cpu = 0.0
            var pShare = -1.0
            var power = 0.0
            var hasPower = false
            if hasBaseline, let old = previous[identity], fresh.cpu >= old.cpu {
                hasCPU = true
                let ticks = fresh.cpu - old.cpu
                let nanos = Double(ticks) * Double(timebase.numer) / Double(timebase.denom)
                cpu = nanos / (dt * 1e9) * 100
                if ticks > 0, fresh.pcpu >= old.pcpu { pShare = min(1, Double(fresh.pcpu - old.pcpu) / Double(ticks)) }
                // An unsupported counter can stay at zero for the process lifetime.
                if fresh.energy > 0, fresh.energy >= old.energy {
                    hasPower = true
                    power = Double(fresh.energy - old.energy) / 1e9 / dt
                }
            }

            result.append(ProcInfo(pid: pid, name: name(of: identity), owned: bsd.pbi_uid == uid, cpu: cpu, pShare: pShare,
                                   mem: usage.ri_phys_footprint, power: power, responsible: responsible(for: identity),
                                   stopped: bsd.pbi_status == UInt32(SSTOP), identity: identity,
                                   parent: pid_t(bsd.pbi_ppid), hasCPU: hasCPU, hasPower: hasPower))
        }
        previous = counters
        previousTime = now
        // Cache keys include start time. Prune in batches rather than reallocating both maps on each scan.
        if now >= pruneAt || names.count > count * 2 {
            names = names.filter { counters[$0.key] != nil }
            responsibles = responsibles.filter { counters[$0.key] != nil }
            pruneAt = now + 30
        }

        if includeSystem {
            if (pass % 3 == 0 || !hasBaseline) && !owned.isEmpty {
                others = foreignProcesses(excluding: owned)
            } else if !others.isEmpty {
                let live = Set(pids.prefix(max(0, count)))
                others.removeAll { !live.contains($0.pid) || owned.contains($0.pid) }
                for i in others.indices { others[i].cached = true }
            }
            pass += 1
            result.append(contentsOf: others)
        } else {
            pass = 0
            others.removeAll()
        }
        if detailed {
            let clients = GraphicsTime.read()
            var rates = graphics.update(clients, at: ProcessInfo.processInfo.systemUptime)
            for i in result.indices { result[i].gpu = rates.removeValue(forKey: result[i].pid) }
            // In restricted environments ps may be unavailable. A GPU-only row never owns a target.
            if let ws = clients.first(where: { $0.name == "WindowServer" }),
               let rate = rates[ws.pid] {
                result.append(ProcInfo(pid: ws.pid, name: ws.name, owned: false, cpu: 0, pShare: -1, mem: 0,
                    power: 0, responsible: ws.pid, stopped: false, gpu: rate, hasCPU: false, hasMemory: false))
            }
        } else { graphics = GraphicsTime() }
        return (result, hasBaseline)
    }

    private func name(of identity: ProcIdentity) -> String {
        let pid = identity.pid
        if let cached = names[identity] { return cached }
        var path = [CChar](repeating: 0, count: 4096)
        var name = ""
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            name = (String(cString: path) as NSString).lastPathComponent
        }
        if name.isEmpty {
            var short = [CChar](repeating: 0, count: 256)
            proc_name(pid, &short, UInt32(short.count))
            name = String(cString: short)
        }
        if name.isEmpty { name = "pid \(pid)" }
        names[identity] = name
        return name
    }

    private func responsible(for identity: ProcIdentity) -> pid_t {
        let pid = identity.pid
        if let cached = responsibles[identity] { return cached }
        var owner = pid
        if let fn = responsibleFn {
            let r = fn(pid)
            if r > 0 { owner = r }
        }
        responsibles[identity] = owner
        return owner
    }

    /// Процессы других пользователей: только для показа, управлять ими без root нельзя.
    private func foreignProcesses(excluding owned: Set<pid_t>) -> [ProcInfo] {
        guard let output = runTool("/bin/ps", ["-Axco", "pid=,pcpu=,rss=,comm="]) else { return [] }
        var result: [ProcInfo] = []
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = pid_t(parts[0]), !owned.contains(pid),
                  let cpu = Double(parts[1]), let rss = UInt64(parts[2]) else { continue }
            result.append(ProcInfo(pid: pid, name: String(parts[3]), owned: false, cpu: cpu, pShare: -1,
                                   mem: rss * 1024, power: 0, responsible: pid, stopped: false))
        }
        return result
    }
}

/// Запускает системную утилиту и возвращает её вывод. Зависшую утилиту обрывает, чтобы не встала очередь замеров.
func runTool(_ path: String, _ arguments: [String], timeout: Double = 5) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let watchdog = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    watchdog.cancel()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
}


/// Optional Apple Silicon counters, keyed by registry instance as a PID can be reused.
/// A client can expose multiple Metal queues. Their GPU time may overlap.
struct GraphicsTime {
    struct Client {
        let id: UInt64
        let pid: pid_t
        let name: String
        let nanos: UInt64
    }
    private var previous: [UInt64: Client] = [:]
    private var last = -Double.infinity

    mutating func update(_ clients: [Client], at time: Double) -> [pid_t: Double] {
        let dt = time - last
        defer {
            last = time
            previous = Dictionary(clients.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        }
        guard dt > 0.2, dt <= 10 else { return [:] }
        var rates: [pid_t: Double] = [:]
        for item in clients {
            guard let old = previous[item.id], old.pid == item.pid, item.nanos >= old.nanos else { continue }
            rates[item.pid, default: 0] += Double(item.nanos - old.nanos) / dt / 10_000_000
        }
        return rates
    }

    static func read() -> [Client] {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(services) }
        var result: [Client] = []
        while case let gpu = IOIteratorNext(services), gpu != 0 {
            defer { IOObjectRelease(gpu) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(gpu, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let entry = IOIteratorNext(children), entry != 0 {
                defer { IOObjectRelease(entry) }
                var id: UInt64 = 0
                guard let usage = registryProperty(entry, "AppUsage") as? [[String: Any]], !usage.isEmpty,
                      let owner = registryProperty(entry, "IOUserClientCreator") as? String,
                      owner.hasPrefix("pid "), let comma = owner.firstIndex(of: ","),
                      let pid = pid_t(owner[..<comma].dropFirst(4)), pid > 0,
                      IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { continue }
                let times = usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
                guard !times.isEmpty else { continue }
                result.append(Client(id: id, pid: pid, name: owner[owner.index(after: comma)...].trimmingCharacters(in: .whitespaces),
                                     nanos: times.reduce(0, &+)))
            }
        }
        return result
    }
}
