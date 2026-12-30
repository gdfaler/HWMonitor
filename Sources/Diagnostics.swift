import Foundation

struct AppLoad {
    let id: String
    let name: String
    let cpu: Double
    var hasCPU = true
    let gpu: Double?
    let watts: Double

    var cached = false
    var cpuBusy: Bool { hasCPU && !cached && cpu >= 25 }
    var busy: Bool { cpuBusy || (gpu ?? 0) >= 10 }
}

struct HeatEvent: Identifiable {
    let id: Date
    var end: Date
    var peak: Double?
    var peakTime: Date
    var pressure: Int
    var leaders: [AppLoad] = []
    var measured: Date?
}

struct ClockDip: Identifiable {
    let id: Date
    var end: Date
    var gap: Double
}

struct LoadTotals {
    var joules = 0.0
    var busySeconds = 0.0
    var bouts = 0
}

/// Only recent, local observations. A hot window associates work in time, never assigns blame.
struct Diagnostics {
    private struct Frame {
        let time: Date
        let watts: [String: Double]
        var duration: Double
    }
    private struct Bout {
        let name: String
        let start: Date
        var end: Date
        let cpuBusy: Bool
        var sustained: Bool { end.timeIntervalSince(start) >= 10 }
    }
    private var frames: [Frame] = []
    private var energy: [String: Double] = [:]
    private var streaks: [String: Bout] = [:]
    private var completed: [Bout] = []
    private var cutoff = Date.distantPast
    private var lastReport: Date?
    private var lastLeaders: [AppLoad] = []
    private var previous: Date?
    private var temperature: Double?
    private(set) var events: [HeatEvent] = []
    private(set) var dips: [ClockDip] = []
    private(set) var hot = false
    private(set) var dipping = false
    // A bout can start before the window and still be active throughout it.
    var totals: [String: LoadTotals] {
        var result = energy.mapValues { LoadTotals(joules: $0) }
        func add(_ bout: Bout) {
            guard bout.sustained, bout.end > cutoff else { return }
            result[bout.name, default: LoadTotals()].bouts += 1
            result[bout.name, default: LoadTotals()].busySeconds += bout.end.timeIntervalSince(max(cutoff, bout.start))
        }
        completed.forEach(add)
        streaks.values.forEach(add)
        return result
    }
    private(set) var observed = 0.0

    mutating func thermal(_ p: HistoryPoint, threshold: Double) {
        let t = p.t
        if previous == t { return }
        let elapsed = previous.map { t.timeIntervalSince($0) } ?? 0
        let continuous = elapsed > 0 && elapsed <= 10
        if !continuous { hot = false; dipping = false }
        defer { previous = t; temperature = p[.chip] }
        let pressure = Int(p[.pressure] ?? 0)
        let temp = p[.chip]
        let spike = continuous && (temp ?? 0) >= threshold - 10 && (temp ?? 0) - (temperature ?? 200) >= 8
        let high = pressure > 0 || (temp ?? 0) >= threshold || spike
        if high || (hot && (temp ?? 0) >= threshold - 5) {
            if !hot {
                events.insert(HeatEvent(id: t, end: t, peak: temp, peakTime: t, pressure: pressure), at: 0)
                if events.count > 24 { events.removeLast() }
            }
            hot = true
            events[0].end = t
            events[0].pressure = max(events[0].pressure, pressure)
            if let temp, temp > (events[0].peak ?? 0) {
                events[0].peak = temp
                events[0].peakTime = t
                events[0].measured = nil
                events[0].leaders = []
            }
            if let lastReport { associate(lastLeaders, at: lastReport) }
        } else { hot = false }

        // Model only supplies freqGap when the P cluster is busy and pressure is elevated.
        if pressure > 0, let gap = p[.freqGap], gap >= 10 {
            if !dipping {
                dips.insert(ClockDip(id: t, end: t, gap: gap), at: 0)
                if dips.count > 24 { dips.removeLast() }
            }
            dipping = true
            dips[0].end = t
            dips[0].gap = max(dips[0].gap, gap)
        } else { dipping = false }
    }

    private mutating func associate(_ leaders: [AppLoad], at date: Date) {
        guard let e = events.first, !leaders.isEmpty else { return }
        let distance = abs(date.timeIntervalSince(e.peakTime))
        guard distance <= 6, distance < (e.measured.map { abs($0.timeIntervalSince(e.peakTime)) } ?? .infinity) else { return }
        events[0].leaders = leaders
        events[0].measured = date
    }

    mutating func expire(at date: Date) {
        cutoff = max(cutoff, date.addingTimeInterval(-900))
        completed.removeAll { $0.end <= cutoff }
        while let frame = frames.first {
            let remaining = max(0, frame.time.timeIntervalSince(cutoff))
            guard remaining < frame.duration else { break }
            let removed = frame.duration - remaining
            observed = max(0, observed - removed)
            for (name, watts) in frame.watts {
                let rest = (energy[name] ?? 0) - removed * watts
                energy[name] = rest > 1e-8 ? rest : nil
            }
            if remaining > 0 {
                frames[0].duration = remaining
                break
            }
            frames.removeFirst()
        }
        if frames.isEmpty { observed = 0; energy.removeAll() }
    }

    mutating func report(_ rows: [AppLoad], at t: Date) {
        if lastReport == t { return }
        let start = lastReport ?? t
        let dt = t.timeIntervalSince(start)
        if dt < 0 {
            frames.removeAll()
            completed.removeAll()
            streaks.removeAll()
            cutoff = .distantPast
        }
        lastReport = t
        var top: AppLoad?, second: AppLoad?, gpu: AppLoad?
        var watts: [String: Double] = [:]
        var next: [String: Bout] = [:]
        var measured = false
        let continuous = dt > 0 && dt <= 10
        for r in rows {
            if (r.gpu ?? 0) > (gpu?.gpu ?? 0) { gpu = r }
            if (r.hasCPU && !r.cached) || r.gpu != nil || r.watts > 0 { measured = true }
            if r.hasCPU && !r.cached {
                if r.cpu > (top?.cpu ?? 0) { second = top; top = r }
                else if r.cpu > (second?.cpu ?? 0) { second = r }
            }
            guard continuous else { continue }
            if r.watts.isFinite && r.watts > 0 { watts[r.name, default: 0] += r.watts }
            // A cached CPU row can keep an episode open until the next ps reading.
            // It contributes no duration or CPU leader on its own.
            if let previous = streaks[r.id], previous.name == r.name, t.timeIntervalSince(previous.end) <= 10 {
                if r.busy {
                    let continuousLoad = previous.end == start || (previous.cpuBusy && r.cpuBusy)
                    next[r.id] = Bout(name: r.name, start: continuousLoad ? previous.start : start, end: t, cpuBusy: r.cpuBusy)
                } else if r.cached && previous.cpuBusy { next[r.id] = previous }
            } else if r.busy {
                next[r.id] = Bout(name: r.name, start: start, end: t, cpuBusy: r.cpuBusy)
            }
        }
        lastLeaders = [top, second].compactMap { $0 }
        if let gpu, top?.id != gpu.id && second?.id != gpu.id { lastLeaders.append(gpu) }
        associate(lastLeaders, at: t)
        for (id, bout) in streaks where bout.sustained && next[id]?.start != bout.start {
            completed.append(bout)
        }
        streaks = next
        expire(at: t)
        guard continuous, measured else { return }
        observed = min(900, observed + dt)
        frames.append(Frame(time: t, watts: watts, duration: dt))
        for (name, value) in watts { energy[name, default: 0] += value * dt }
    }
}
