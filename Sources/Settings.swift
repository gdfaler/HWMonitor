import Foundation

// MARK: - Настройки

enum Page: String, CaseIterable, Identifiable {
    case overview, cpu, gpu, memory, disk, network, power, sensors, processes, diagnostics, controls, history, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return tr("Overview", "Обзор")
        case .cpu: return tr("CPU", "Процессор")
        case .gpu: return tr("Graphics", "Графика")
        case .disk: return tr("Storage", "Накопители")
        case .network: return tr("Network", "Сеть")
        case .history: return tr("History", "История")
        case .settings: return tr("Settings", "Настройки")
        case .sensors: return tr("Sensors", "Датчики")
        case .memory: return tr("Memory", "Память")
        case .power: return tr("Power", "Питание")
        case .diagnostics: return tr("Diagnostics", "Диагностика")
        case .processes: return tr("Processes", "Процессы")
        case .controls: return tr("Cooling", "Охлаждение")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.50percent"
        case .cpu: return "cpu"
        case .gpu: return "display"
        case .disk: return "internaldrive"
        case .network: return "network"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape"
        case .sensors: return "thermometer.medium"
        case .memory: return "memorychip"
        case .power: return "battery.75percent"
        case .diagnostics: return "stethoscope"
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
    var rules: [String: AppRule] = [:]
    var indicators: [String] = []
    var colorTemperature = true
    var showTrend = false
    var adaptive = true
    var historyEnabled = true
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
        rules = try c.decodeIfPresent([String: AppRule].self, forKey: .rules) ?? [:]
        indicators = try c.decodeIfPresent([String].self, forKey: .indicators) ?? []
        colorTemperature = try c.decodeIfPresent(Bool.self, forKey: .colorTemperature) ?? true
        showTrend = try c.decodeIfPresent(Bool.self, forKey: .showTrend) ?? false
        adaptive = try c.decodeIfPresent(Bool.self, forKey: .adaptive) ?? true
        historyEnabled = try c.decodeIfPresent(Bool.self, forKey: .historyEnabled) ?? true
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
        var seen = Set<String>()
        indicators = Array(indicators.filter {
            ["temp", "cpu", "gpu", "mem", "power", "battery"].contains($0) && seen.insert($0).inserted
        }.prefix(4))
        for (name, rule) in rules {
            if let cpu = rule.minimumCPU { rules[name]?.minimumCPU = clamp(cpu, 5...200, coolMinCPU) }
        }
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
