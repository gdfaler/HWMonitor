enum MenuHeat: Equatable {
    case warm, critical

    static func flag(temperature: Double?, pressure: Int, threshold: Double, previous: MenuHeat?) -> MenuHeat? {
        let margin = (temperature ?? -100) - threshold
        if pressure >= 2 || margin >= 10 { return .critical }
        if pressure > 0 || margin >= 0 || (previous != nil && margin >= -3) { return .warm }
        return nil
    }
}

/// Only a visible process list needs the system-wide ps fallback. The thermal
/// watchdog runs independently, even when process sampling is parked.
struct SamplingDemand: Equatable {
    var allSensors = false
    var showProcesses = false
    var detailed = false
    var memory = false
    var graphics: Bool { detailed || recording }
    var automatic = false
    var nearThreshold = false
    var managing = false
    var recording = false
    var idle = false
    var threshold = 85.0

    var processes: Bool { showProcesses || detailed || memory || managing || recording || (automatic && nearThreshold) }
    var fast: Bool { automatic || recording }
    func period(requested: Double) -> Double {
        fast ? 1 : (idle && !managing ? max(requested, 5) : requested)
    }
    var slowMenu: Bool { idle && !processes && !nearThreshold }

    func thermalOnly(age: Double, temperature: Double?, pressure: Int) -> Bool {
        guard automatic, slowMenu, age >= 0, age < 4.9, pressure == 0 else { return false }
        return temperature.map { $0 < threshold - 10 } ?? true
    }
}
