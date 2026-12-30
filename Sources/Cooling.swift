import Foundation

enum CoolingRule: String, Codable, CaseIterable {
    case standard, never, background, battery, ask
}

struct AppRule: Codable, Equatable {
    var mode: CoolingRule = .standard
    var minimumCPU: Double?
    func permits(front: Bool, battery: Bool?, approved: Bool) -> Bool {
        switch mode {
        case .never: return false
        case .battery: return battery == true && !front
        case .background: return !front
        case .ask: return approved
        case .standard: return true
        }
    }
}

/// Samples advance the policy independently of the process list and UI refreshes.
struct CoolingPolicy {
    enum Stage: Int { case normal, warming, elevated, hot, critical }
    private var previous: (time: Date, temperature: Double?)?
    private var hotSince: Date?
    private var calm: [Int32: Date] = [:]
    private var lastRelease: Date?
    private(set) var stage = Stage.normal
    private(set) var limit = 0
    private(set) var canRecover = false
    private(set) var slope: Double?
    private(set) var onset: Date?

    mutating func sample(
        at time: Date, temperature: Double?, pressure: Int, threshold: Double,
        respondToPressure: Bool, watts: Double?, gpuLoad: Double?
    ) {
        if previous?.time == time { return }
        let elapsed = previous.map { time.timeIntervalSince($0.time) } ?? 0
        if elapsed <= 0 || elapsed > 10 {
            hotSince = nil
            calm.removeAll()
            onset = nil
        }
        slope = nil
        if let old = previous?.temperature, let temperature, elapsed > 0, elapsed <= 10 {
            slope = (temperature - old) / elapsed
        }
        previous = (time, temperature)
        let margin = temperature.map { $0 - threshold } ?? -1000
        let p = respondToPressure ? pressure : 0
        if margin >= 10 || p >= 2 {
            stage = .critical
        } else if margin >= 0 || p >= 1 {
            stage = .hot
        } else if margin >= -10 {
            stage = .elevated
        } else if margin >= -20 {
            stage = .warming
        } else {
            stage = .normal
        }
        if stage.rawValue >= Stage.elevated.rawValue {
            if onset == nil { onset = time }
        } else {
            onset = nil
        }
        canRecover = (temperature == nil || margin <= -10) && p == 0
        if !canRecover { calm.removeAll() }
        guard stage == .hot || stage == .critical else {
            limit = 0
            hotSince = nil
            return
        }
        if hotSince == nil { hotSince = time }
        let duration = time.timeIntervalSince(hotSince ?? time)
        // A brief spike below the urgent threshold does not throttle an application.
        let rising = (slope ?? 0) >= 2 && ((watts ?? 0) >= 10 || (gpuLoad ?? 0) > 0.6)
        if stage == .critical {
            limit = 3
        } else if duration >= 12 {
            limit = 3
        } else if duration >= 6 || (duration >= 2 && rising) {
            limit = 2
        } else {
            limit = duration >= 2 ? 1 : 0
        }
    }

    mutating func mayRelease(_ id: Int32, lowLoad: Bool, now: Date) -> Bool {
        guard canRecover && lowLoad else {
            calm[id] = nil
            return false
        }
        if calm[id] == nil { calm[id] = now }
        return now.timeIntervalSince(calm[id] ?? now) >= 6 && now.timeIntervalSince(lastRelease ?? .distantPast) >= 3
    }
    mutating func released(_ id: Int32, now: Date) {
        calm[id] = nil
        lastRelease = now
    }
    mutating func prune(_ current: Set<Int32>) { calm = calm.filter { current.contains($0.key) } }
}
