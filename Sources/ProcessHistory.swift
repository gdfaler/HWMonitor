import Foundation

/// A fixed horizon held in RAM only. Missing rates are distinct from observed zero.
struct LoadPoint {
    let time: Date
    var cpu: Float
    var gpu: Float
    var megabytes: Float
    var watts: Float

    func value(_ metric: Metric) -> Double? {
        let v: Float
        switch metric {
        case .cpu: v = cpu
        case .gpu: v = gpu
        case .memUsed: v = megabytes
        case .powerSystem: v = watts
        default: return nil
        }
        return v.isFinite ? Double(v) : nil
    }
}

final class LoadTrace {
    private(set) var samples: [LoadPoint] = []
    private(set) var lastSeen = Date.distantPast

    func add(_ p: LoadPoint) {
        lastSeen = p.time
        guard p.cpu.isFinite || p.gpu.isFinite || p.megabytes.isFinite || p.watts.isFinite else { return }
        if let last = samples.last {
            let gap = p.time.timeIntervalSince(last.time)
            if gap < 0 || gap > 900 { samples.removeAll(keepingCapacity: true) }
            else if gap < 1 { return }
        }
        if samples.count >= 340 { samples.removeFirst(20) }
        samples.append(p)
    }

    func recent(_ now: Date, seconds: Double) -> ArraySlice<LoadPoint> {
        let start = now.addingTimeInterval(-seconds)
        return samples.drop(while: { $0.time < start })
    }
}

struct ProcessHistory {
    private(set) var traces: [String: LoadTrace] = [:]
    private(set) var time = Date.distantPast
    mutating func begin(_ date: Date) {
        time = date
    }
    mutating func append(_ id: String, cpu: Double?, gpu: Double?, bytes: UInt64?, watts: Double?, cached: Bool = false) {
        let sample = LoadPoint(time: time, cpu: cached ? .nan : Float(cpu ?? .nan), gpu: Float(gpu ?? .nan),
            megabytes: cached ? .nan : bytes.map { Float($0) / 1_048_576 } ?? .nan,
            watts: Float(watts ?? .nan))
        if let existing = traces[id] { existing.add(sample) }
        else if traces.count < 4096 {
            let trace = LoadTrace()
            trace.add(sample)
            traces[id] = trace
        }
    }
    mutating func finish() {
        let outdated = traces.compactMap { $0.value.lastSeen == time ? nil : $0.key }
        for key in outdated { traces[key] = nil }
    }
}

func processDescription(_ name: String) -> String? {
    switch name {
    case "WindowServer": return tr("Composites all windows, displays and animations. Its GPU time is shared across apps.", "Собирает изображение всех окон, дисплеев и анимаций. Его нагрузка относится ко всей системе.")
    case "kernel_task": return tr("macOS kernel tasks, including thermal management.", "Задачи ядра macOS, в том числе регулирование нагрева.")
    case "replayd": return tr("Handles screen capture and sharing.", "Обслуживает захват и трансляцию экрана.")
    case "mds", "mds_stores", "mdworker", "mdworker_shared": return tr("Indexes files for Spotlight search.", "Индексирует файлы для поиска Spotlight.")
    case "launchd": return tr("Starts and supervises system and user services.", "Запускает системные и пользовательские службы.")
    case "powerd": return tr("Manages sleep, wake and power policies.", "Управляет питанием, сном и пробуждением.")
    case "coreaudiod": return tr("Routes audio to and from applications.", "Обрабатывает звук приложений и аудиоустройств.")
    case "backupd": return tr("Performs Time Machine backups.", "Создаёт резервные копии Time Machine.")
    case "photoanalysisd", "mediaanalysisd": return tr("Analyzes the media library in the background.", "Анализирует медиатеку в фоне.")
    case "Dock": return tr("Displays the Dock, Spaces and Mission Control.", "Отвечает за Dock, рабочие столы и Mission Control.")
    case "Finder": return tr("Manages files and the desktop.", "Управляет файлами и рабочим столом.")
    case "SystemUIServer", "ControlCenter": return tr("Displays menu bar controls and indicators.", "Показывает системные элементы строки меню.")
    case "sysmond": return tr("Collects performance counters for monitoring tools.", "Собирает показатели производительности для утилит мониторинга.")
    case "VTEncoderXPCService": return tr("Encodes video for apps and screen capture.", "Кодирует видео для приложений и захвата экрана.")
    default: return nil
    }
}

struct MemoryRise: Identifiable {
    let id: String
    let name: String
    let megabytes: Double
    let sustained: Bool
}

extension LoadTrace {
    /// Compare the median footprint of each of five consecutive minutes.
    /// One large allocation or gaps in sampling do not count as steady growth.
    func growth(now: Date, id: String, name: String) -> MemoryRise? {
        let window = recent(now, seconds: 300)
        guard let first = window.first, now.timeIntervalSince(first.time) >= 290,
              let last = window.last, last.megabytes > 32 else { return nil }
        var bins = [[Float]](repeating: [], count: 5)
        var previous = first.time
        for point in window {
            guard point.megabytes.isFinite, point.time.timeIntervalSince(previous) <= 10 else { return nil }
            previous = point.time
            let index = min(4, max(0, Int((300 - now.timeIntervalSince(point.time)) / 60)))
            bins[index].append(point.megabytes)
        }
        guard bins.allSatisfy({ $0.count >= 5 }) else { return nil }
        let levels = bins.map { Double($0.sorted()[$0.count / 2]) }
        let delta = levels[4] - levels[0]
        guard delta >= 32 else { return nil }
        let rising = zip(levels, levels.dropFirst()).allSatisfy { $1 - $0 >= 4 }
        return MemoryRise(id: id, name: name, megabytes: delta,
                          sustained: rising && delta >= max(256, levels[0] * 0.2))
    }
}
