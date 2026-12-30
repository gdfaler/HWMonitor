import Foundation
import SQLite3

struct LiveHistory {
    private var slots = [HistoryPoint?](repeating: nil, count: 920)
    private var cursor = 0
    private(set) var count = 0
    mutating func append(_ value: HistoryPoint) {
        slots[cursor] = value
        cursor = (cursor + 1) % slots.count
        count = min(count + 1, slots.count)
    }

    func points(since start: Date, until end: Date) -> [HistoryPoint] {
        var result: [HistoryPoint] = []
        for n in 0..<count {
            guard let p = slots[(cursor + slots.count - 1 - n) % slots.count], p.t >= start else { break }
            if p.t <= end { result.append(p) }
        }
        return result.reversed()
    }
}

struct SampleSummary: Codable {
    var sums = [Double](repeating: 0, count: Metric.allCases.count)
    var counts = [Int](repeating: 0, count: Metric.allCases.count)
    var drainJoules = 0.0
    var drainSeconds = 0.0
    var peak: Double?
    var time: Date = .distantPast

    mutating func add(_ point: HistoryPoint, seconds: Double = 0) {
        if let drain = point[.discharge], seconds > 0, seconds <= 10 {
            drainJoules += drain * seconds
            drainSeconds += seconds
        }
        // Existing minute payloads may predate appended metrics.
        let size = Metric.allCases.count
        if sums.count < size { sums += Array(repeating: 0, count: size - sums.count) }
        if counts.count < size { counts += Array(repeating: 0, count: size - counts.count) }
        time = max(time, point.t)
        for i in sums.indices where point.values.indices.contains(i) && point.values[i].isFinite {
            sums[i] += point.values[i]
            counts[i] += 1
        }
        if let value = point[.chip] { peak = max(peak ?? value, value) }
    }

    mutating func merge(_ other: SampleSummary) {
        time = max(time, other.time)
        drainJoules += other.drainJoules
        drainSeconds += other.drainSeconds
        for i in sums.indices where other.sums.indices.contains(i) && other.counts.indices.contains(i) {
            sums[i] += other.sums[i]
            counts[i] += other.counts[i]
        }
        if let value = other.peak { peak = max(peak ?? value, value) }
    }

    func mean(_ metric: Metric) -> Double? {
        let i = metric.rawValue
        guard counts.indices.contains(i), sums.indices.contains(i), counts[i] > 0 else { return nil }
        return sums[i] / Double(counts[i])
    }
    func point(id: Int) -> HistoryPoint {
        HistoryPoint(id: id, t: time, values: Metric.allCases.map { mean($0) ?? .nan })
    }
}

func chartBuckets(_ points: [HistoryPoint], seconds: Double) -> [HistoryPoint] {
    guard points.count > 120 else { return points }
    let width = max(1, ceil(seconds / 120))
    var result: [HistoryPoint] = []
    var current: Int?
    var summary = SampleSummary()
    for point in points {
        let key = Int(floor(point.t.timeIntervalSince1970 / width))
        if let current, key != current {
            result.append(summary.point(id: current))
            summary = SampleSummary()
        }
        current = key
        summary.add(point)
    }
    if let current { result.append(summary.point(id: current)) }
    return result
}

struct Recording: Codable, Identifiable {
    var id = UUID().uuidString
    let start: Date
    var end: Date
    var samples = SampleSummary()
    var pressureSeconds = 0.0
    var episodes = 0
    var pressured = false
    var measuredSeconds = 0.0
    var wattHours = 0.0
    var powerSeconds = 0.0
    var appEnergy: [String: Double] = [:]
    var lastProcessSample: Date?
    var secondsCooling = 0.0
    var cooledFrom: Double?
    var afterCooling: Double?
    var cooledAt: Date?
    init(start: Date) {
        self.start = start
        self.end = start
    }
    mutating func collect(_ p: HistoryPoint, cooling: Bool) {
        let dt = p.t.timeIntervalSince(end)
        guard dt >= 0, p.t > samples.time else { return }
        end = p.t
        let elapsed = dt <= 10 ? dt : 0
        measuredSeconds += elapsed
        if let watts = p[.powerSystem] {
            powerSeconds += elapsed
            wattHours += watts * elapsed / 3600
        }
        if cooling {
            secondsCooling += elapsed
            if cooledAt == nil, let t = p[.chip] {
                cooledAt = p.t
                cooledFrom = t
            }
        }
        if let start = cooledAt, afterCooling == nil, (60...65).contains(p.t.timeIntervalSince(start)) {
            afterCooling = p[.chip]
        }
        let current = (p[.pressure] ?? 0) > 0
        if current {
            pressureSeconds += elapsed
            if !pressured || elapsed == 0 { episodes += 1 }
        }
        pressured = current
        samples.add(p)
    }
    mutating func energy(_ powers: [(String, Double)], at date: Date) {
        guard date >= start else { return }
        guard let last = lastProcessSample else { lastProcessSample = date; return }
        let dt = date.timeIntervalSince(last)
        guard dt > 0 else { return }
        lastProcessSample = date
        guard dt <= 10 else { return }
        for (name, watts) in powers where watts.isFinite && watts > 0 {
            appEnergy[name, default: 0] += watts * dt / 3600
        }
        if appEnergy.count > 256 {
            appEnergy = Dictionary(uniqueKeysWithValues: appEnergy.sorted { $0.value > $1.value }.prefix(128).map { ($0.key, $0.value) })
        }
    }

    static func csv(_ records: [Recording]) -> String {
        let date = ISO8601DateFormatter()
        func number(_ value: Double?) -> String {
            value.map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
        }
        var rows = [
            "start_utc,end_utc,measured_s,average_C,peak_C,system_W,energy_Wh,pressure_s,episodes,cooling_s,cpu_percent,gpu_percent,battery_C"
        ]
        for r in records {
            let values = [
                date.string(from: r.start), date.string(from: r.end), number(r.measuredSeconds),
                number(r.samples.mean(.chip)), number(r.samples.peak), number(r.samples.mean(.powerSystem)),
                number(r.powerSeconds > 0 ? r.wattHours : nil), number(r.pressureSeconds), String(r.episodes),
                number(r.secondsCooling), number(r.samples.mean(.cpu)), number(r.samples.mean(.gpu)),
                number(r.samples.mean(.batteryTemp)),
            ]
            rows.append(values.joined(separator: ","))
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }
}

/// SQLite is used only from the archive queue. Store a minute at a time, never per-process history outside recordings.
final class HistoryDatabase {
    private var db: OpaquePointer?
    struct Failure: Error {}
    private var bucket: Int?
    private var summary = SampleSummary()
    private var lastPrune = Int.min
    private var previous: Date?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw Failure()
        }
        sqlite3_busy_timeout(db, 1000)
        try execute("CREATE TABLE IF NOT EXISTS minutes(t INTEGER PRIMARY KEY, payload BLOB NOT NULL)")
        try execute("CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY, t INTEGER NOT NULL, payload BLOB NOT NULL)")
    }
    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure() }
    }

    private func save<T: Encodable>(_ value: T, sql: String) throws {
        let bytes = try encoder.encode(value)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure() }
        defer { sqlite3_finalize(stmt) }
        try bytes.withUnsafeBytes { raw in
            guard sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(raw.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                sqlite3_step(stmt) == SQLITE_DONE
            else { throw Failure() }
            sqlite3_clear_bindings(stmt)
        }
    }

    private func read<T: Decodable>(_ type: T.Type, sql: String, consume: (T) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure() }
        defer { sqlite3_finalize(stmt) }
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return }
            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw Failure() }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            consume(try decoder.decode(T.self, from: data))
        }
    }

    func append(_ p: HistoryPoint) throws {
        let minute = Int(p.t.timeIntervalSince1970 / 60)
        if minute != bucket {
            try flush()
            var existing = SampleSummary()
            try read(SampleSummary.self, sql: "SELECT payload FROM minutes WHERE t=\(minute)") { existing = $0 }
            bucket = minute
            summary = existing
            if lastPrune != minute / 60 {
                try execute("DELETE FROM minutes WHERE t < \(minute - 10080)")
                lastPrune = minute / 60
            }
        }
        let seconds = previous.map { p.t.timeIntervalSince($0) } ?? 0
        summary.add(p, seconds: seconds)
        previous = p.t
    }

    func flush() throws {
        guard let bucket else { return }
        try save(summary, sql: "INSERT OR REPLACE INTO minutes VALUES(\(bucket),?)")
    }

    func points(from start: Date, to end: Date, onDay: ((Date, SampleSummary) -> Void)? = nil) throws -> [HistoryPoint] {
        let first = Int(start.timeIntervalSince1970 / 60)
        let last = Int(end.timeIntervalSince1970 / 60)
        let width = max(1, (last - first + 119) / 120)
        var bins: [Int: SampleSummary] = [:]
        func include(_ s: SampleSummary) {
            guard s.time >= start && s.time <= end else { return }
            if s.drainSeconds > 0 { onDay?(Calendar.current.startOfDay(for: s.time), s) }
            let key = Int(s.time.timeIntervalSince1970 / 60) / width
            bins[key, default: SampleSummary()].merge(s)
        }
        try read(SampleSummary.self, sql: "SELECT payload FROM minutes WHERE t BETWEEN \(first) AND \(last) AND t != \(bucket ?? -1)") {
            include($0)
        }
        if bucket != nil { include(summary) }
        return bins.keys.sorted().compactMap { bins[$0]?.point(id: $0) }
    }

    func record(_ r: Recording) throws {
        guard let uuid = UUID(uuidString: r.id) else { throw Failure() }
        try save(r, sql: "INSERT OR REPLACE INTO sessions VALUES('\(uuid.uuidString)',\(Int(r.start.timeIntervalSince1970 * 1000)),?)")
        try execute("DELETE FROM sessions WHERE id NOT IN (SELECT id FROM sessions ORDER BY t DESC LIMIT 30)")
    }
    func sessions() throws -> [Recording] {
        var result: [Recording] = []
        try read(Recording.self, sql: "SELECT payload FROM sessions ORDER BY t DESC LIMIT 30") { result.append($0) }
        return result
    }
    func clear() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM minutes")
            try execute("DELETE FROM sessions")
            try execute("COMMIT")
            bucket = nil
            previous = nil
            summary = SampleSummary()
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

final class Archive {
    private let queue = DispatchQueue(label: "local.hwmonitor.history", qos: .utility)
    private var database: HistoryDatabase?
    private var failed = false
    var failure: (() -> Void)?

    func submit(_ work: @escaping (HistoryDatabase) throws -> Void) {
        queue.async {
            do {
                if self.database == nil {
                    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.hwmonitor")
                    self.database = try HistoryDatabase(url: dir.appendingPathComponent("history.sqlite"))
                }
                if let db = self.database { try work(db) }
            } catch {
                if !self.failed {
                    self.failed = true
                    DispatchQueue.main.async { self.failure?() }
                }
            }
        }
    }
    func finish() { queue.sync { try? database?.flush() } }
}
