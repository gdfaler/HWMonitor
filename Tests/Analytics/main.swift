import Foundation

var checks = 0
func check(_ value: Bool, _ why: String) {
    checks += 1
    if !value {
        print("FAIL: \(why)")
        exit(1)
    }
}
func tr(_ en: String, _ ru: String) -> String { en }
let origin = Date(timeIntervalSince1970: 1_800_000_000)
func time(_ seconds: Int) -> Date { origin.addingTimeInterval(Double(seconds)) }
func point(_ second: Int, temp: Double? = nil, power: Double? = nil, pressure: Int = 0) -> HistoryPoint {
    var p = HistoryPoint(id: second, t: time(second), values: Array(repeating: .nan, count: Metric.allCases.count))
    p.values[Metric.chip.rawValue] = temp ?? .nan
    p.values[Metric.powerSystem.rawValue] = power ?? .nan
    p.values[Metric.pressure.rawValue] = Double(pressure)
    return p
}

let cold = SamplingDemand(automatic: true, idle: true)
check(!cold.processes && cold.period(requested: 5) == 1 && cold.slowMenu, "cold watchdog stays at 1 Hz without scans")
let hot = SamplingDemand(automatic: true, nearThreshold: true, idle: true)
check(hot.processes && !hot.showProcesses && !hot.slowMenu, "warm up counters before throttling")
let recovery = SamplingDemand(automatic: true, managing: true, idle: true)
check(recovery.processes && recovery.period(requested: 10) == 1, "recover even after temperature falls")
check(SamplingDemand(managing: true, idle: true).processes, "manual controls stay monitored")
check(!SamplingDemand(nearThreshold: true).processes, "disabled cooling does not scan on heat alone")
check(SamplingDemand(showProcesses: true).processes, "process UI requests counters")
let recording = SamplingDemand(recording: true, idle: true)
check(recording.processes && recording.period(requested: 8) == 1, "recording needs per-app power")
check(SamplingDemand(idle: true).period(requested: 1) == 5, "adaptive idle without cooling")
check(SamplingDemand(idle: true).period(requested: 15) == 15, "respect longer interval")
check(SamplingDemand().period(requested: 2) == 2, "normal sampling")

check(cold.thermalOnly(age: 1, temperature: 74, pressure: 0), "skip cold telemetry only")
check(!cold.thermalOnly(age: 2, temperature: 75, pressure: 0), "full reading as soon as temperature approaches threshold")
check(!cold.thermalOnly(age: 3, temperature: nil, pressure: 1), "pressure forces full reading without temperatures")
check(!cold.thermalOnly(age: 5, temperature: 40, pressure: 0), "periodic full reading")
check(!recovery.thermalOnly(age: 1, temperature: 40, pressure: 0), "never thin recovery checks")
check(!SamplingDemand(automatic: true, recording: true, idle: true).thermalOnly(age: 1, temperature: 40, pressure: 0),
      "never thin session data")
check(!SamplingDemand(automatic: true, idle: true, threshold: 60).thermalOnly(age: 1, temperature: 50, pressure: 0),
      "custom threshold")

var policy = CoolingPolicy()
func step(_ second: Int, _ value: Double?, pressure: Int = 0, respond: Bool = true) -> Int {
    policy.sample(
        at: time(second), temperature: value, pressure: pressure, threshold: 85,
        respondToPressure: respond, watts: 4, gpuLoad: 0.1)
    return policy.limit
}
check(step(0, 86) == 0 && step(1, 89) == 0 && step(2, 81) == 0, "ignore short spikes")
check(step(4, 86) == 0 && step(6, 87) == 1, "sustained heat")
check(step(6, 87) == 1, "duplicate sample preserves sustained heat")
check(step(10, 87) == 2 && step(16, 87) == 3, "staged limit")
check(step(20, 73) == 0 && !policy.mayRelease(5, lowLoad: true, now: time(20)), "cooldown")
check(!policy.mayRelease(6, lowLoad: true, now: time(22)), "second process cooldown")
check(policy.mayRelease(5, lowLoad: true, now: time(26)), "release after low load")
policy.released(5, now: time(26))
check(!policy.mayRelease(6, lowLoad: true, now: time(28)), "release spacing")
check(policy.mayRelease(6, lowLoad: true, now: time(29)), "release after spacing")
check(step(30, 95) == 3 && step(31, nil) == 0, "urgent and missing temperature")
check(step(32, nil, pressure: 2) == 3 && step(33, nil, pressure: 2, respond: false) == 0, "optional pressure")
check(step(34, 90) == 0 && step(120, 90) == 0, "sleep invalidates stale streak")
check(!AppRule(mode: .battery).permits(front: false, battery: nil, approved: true), "unknown power")
check(!AppRule(mode: .background).permits(front: true, battery: true, approved: true), "protect foreground")
check(!AppRule(mode: .ask).permits(front: false, battery: true, approved: false), "requires approval")
check(AppRule(mode: .ask).permits(front: false, battery: true, approved: true), "approved")
let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"coolThreshold":93,"interval":5}"#.utf8))
check(old.interval == 5 && old.coolThreshold == 93 && old.rules.isEmpty && !old.autoCool, "migrate settings")
let battery = LowPowerSetting.parse("Battery Power:\n lowpowermode 1\nAC Power:\n lowpowermode 0")
check(battery.known && battery.battery && !battery.ac && battery.hasBattery, "battery settings")
check(!LowPowerSetting.parse("Battery Power:\nAC Power:\nlowpowermode 1").known, "partial read")
check(!LowPowerSetting.parse("").known, "no power information")
let desktop = LowPowerSetting.parse("AC Power:\n lowpowermode 1")
check(desktop.known && !desktop.hasBattery && desktop.changing(battery: true, ac: nil) == desktop, "desktop")
let target = battery.changing(battery: false, ac: true)
check(PowerDecision.verify(old: battery, target: target, actual: battery, success: false, cancelled: true) == .cancel, "cancel profile")
check(PowerDecision.verify(old: battery, target: target, actual: target, success: true, cancelled: false) == .commit, "commit verified")
check(
    PowerDecision.verify(old: battery, target: target, actual: battery.changing(battery: false, ac: nil), success: false, cancelled: false)
        == .rollback, "partial change")
check(
    PowerDecision.verify(old: battery, target: target, actual: LowPowerSetting(), success: true, cancelled: false) == .fail,
    "unverified change")
var ring = LiveHistory()
for i in 0...2000 { ring.append(point(i, temp: Double(i))) }
let recent = ring.points(since: time(1100), until: time(2000))
check(ring.count == 920 && recent.count == 901 && recent.first?.id == 1100, "bounded ring in order")
let chart = chartBuckets(recent, seconds: 900)
check(chart.count <= 121 && chart.last?[.gpu] == nil, "chart decimation and missing data")
var r = Recording(start: time(0))
r.collect(point(1, temp: 80, power: 10, pressure: 1), cooling: true)
r.collect(point(2, temp: 90, power: 20), cooling: false)
r.collect(point(302), cooling: false)
check(r.measuredSeconds == 2 && r.pressureSeconds == 1 && r.episodes == 1, "sleep exclusion")
check(r.samples.peak == 90 && r.samples.mean(.chip) == 85, "mean and peak")
check(abs(r.wattHours - 30.0 / 3600) < 0.000001, "energy integration")
r.energy([("app", 4)], at: time(2))
r.energy([("app", 8)], at: time(5))
check(abs((r.appEnergy["app"] ?? 0) - 24.0 / 3600) < 0.000001, "application energy")
let csv = Recording.csv([r])
check(csv.contains("85.0000,90.0000") && !csv.contains("nan"), "CSV decimal and gaps")
var marked = r
marked.appEnergy["PrivateMarker,42"] = 1
check(!Recording.csv([marked]).contains("PrivateMarker"), "CSV does not expose app names")
let damaged = try JSONDecoder().decode(AppSettings.self, from: Data(
    #"{"interval":0,"coolThreshold":999,"coolMinCPU":-1,"indicators":["gpu","gpu","unknown","cpu","temp","mem","battery"]}"#.utf8))
check(damaged.interval == 1 && damaged.coolThreshold == 100 && damaged.coolMinCPU == 5, "bound saved settings")
check(damaged.indicators == ["gpu", "cpu", "temp", "mem"], "bounded unique menu readings in user order")
let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: dir) }
let file = dir.appendingPathComponent("history.db")
do {
    let db = try HistoryDatabase(url: file)
    try db.append(point(0, temp: 50))
    var draining = point(1, temp: 70)
    draining.values[Metric.discharge.rawValue] = 12
    draining.values[Metric.swapUsed.rawValue] = 128
    try db.append(draining)
    try db.flush()
    try db.record(r)
}
do {
    let db = try HistoryDatabase(url: file)
    try db.append(point(2, temp: 90))
    try db.append(point(65, temp: 88))
    var day = SampleSummary()
    let points = try db.points(from: time(0), to: time(100)) { _, summary in day.merge(summary) }
    check(day.drainJoules == 12 && day.drainSeconds == 1, "daily drain after reopening")
    check(points.count == 2 && points[0][.chip] == 70 && points[1][.chip] == 88, "merge after restart")
    check(points[0][.swapUsed] == 128 && points[1][.swapUsed] == nil, "swap survives restart and missing stays unknown")
    let saved = try db.sessions()
    check(saved.first?.id == r.id && saved.first?.samples.peak == 90, "session persistence")
    for n in 1...35 { try db.record(Recording(start: time(n))) }
    check(try db.sessions().count == 30, "bounded sessions")
    try db.append(point(8 * 86400, temp: 73))
    check(try db.points(from: time(0), to: time(9 * 86400)).count == 1, "retention")
    try db.clear()
    check(try db.points(from: time(0), to: time(9 * 86400)).isEmpty, "clear history")
    check(try db.sessions().isEmpty, "clear recordings")
}
do {
    let reopened = try HistoryDatabase(url: file)
    check(try reopened.sessions().isEmpty, "deleted recordings stay deleted after reopening")
    check(try reopened.points(from: time(0), to: time(9 * 86400)).isEmpty, "deleted history stays deleted after reopening")
}

do {
    let client = GraphicsTime.Client(id: 1, pid: 10, name: "A", nanos: 0)
    let busy = GraphicsTime.Client(id: 1, pid: 10, name: "A", nanos: 500_000_000)
    let other = GraphicsTime.Client(id: 2, pid: 10, name: "A", nanos: 10)
    var gpu = GraphicsTime()
    check(gpu.update([client, other], at: 1).isEmpty, "GPU baseline")
    check(gpu.update([busy, other], at: 3)[10] == 25, "GPU ns are percent of elapsed seconds")
    check(gpu.update([busy], at: 4)[10] == 0, "measured zero is a number")
    check(gpu.update([client], at: 5)[10] == nil, "counter rewind")
    check(gpu.update([busy], at: 50).isEmpty, "skip GPU sleep")
    check(gpu.update([other], at: 51).isEmpty, "new registry ID cannot inherit rate")
    var history = ProcessHistory()
    for n in 0...320 {
        history.begin(time(n * 3))
        history.append("x", cpu: Double(n), gpu: nil, bytes: 1048576, watts: 0)
        history.finish()
    }
    let trace = history.traces["x"]!
    check(trace.recent(time(960), seconds: 60).count == 21, "minute boundary")
    check(trace.recent(time(960), seconds: 300).count == 101, "five minute boundary")
    check(trace.recent(time(960), seconds: 900).count == 301, "15 minute boundary")
    check(trace.samples.last?.value(.gpu) == nil && trace.samples.last?.value(.memUsed) == 1, "missing telemetry")
    check(trace.samples.last?.value(.powerSystem) == 0, "measured zero power remains visible")
    history.begin(time(961))
    history.append("x", cpu: 99, gpu: nil, bytes: 1048576, watts: nil, cached: true)
    history.finish()
    check(history.traces["x"]?.samples.last?.time == time(960), "cache keeps identity without duplicating readings")
    history.begin(time(963))
    history.append("x", cpu: 99, gpu: 8, bytes: 1048576, watts: nil, cached: true)
    history.finish()
    let fresh = trace.samples.last!
    check(fresh.value(.gpu) == 8 && fresh.value(.cpu) == nil && fresh.value(.memUsed) == nil &&
          fresh.value(.powerSystem) == nil, "only the GPU sample was refreshed")
    history.begin(time(964))
    history.finish()
    check(history.traces.isEmpty, "evict old process identities")
}
do {
    var d = Diagnostics()
    let active = AppLoad(id: "a", name: "App", cpu: 27, gpu: 5, watts: 2)
    for n in 0...4 { d.report([active], at: time(n * 3)) }
    check(d.totals["App"]?.joules == 24 && d.totals["App"]?.bouts == 1, "integrate measured intervals and count one bout")
    d.thermal(point(13, temp: 86), threshold: 85)
    check(d.events.count == 1 && d.events[0].leaders.first?.name == "App", "heat correlation")
    d.thermal(point(17, temp: 90), threshold: 85)
    d.thermal(point(20, temp: 95), threshold: 85)
    check(d.events[0].peak == 95 && d.events[0].leaders.isEmpty, "never reuse stale processes")
    d.report([active], at: time(21))
    check(d.events[0].measured == time(21), "nearby process report after peak")
    func dip(_ n: Int) -> HistoryPoint {
        var p = point(n, temp: 92, pressure: 1)
        p.values[Metric.freqGap.rawValue] = 17
        return p
    }
    d.thermal(dip(22), threshold: 85)
    d.thermal(dip(25), threshold: 85)
    d.thermal(dip(55), threshold: 85)
    check(d.dips.count == 2 && d.dips.last?.end == time(25), "do not charge sleep to a frequency dip")
    d.thermal(point(56, temp: 65), threshold: 85)
    check(!d.hot && !d.dipping, "cooldown closes both intervals")
    d.expire(at: time(1000))
    check(d.totals.isEmpty && d.observed == 0, "expire stale rolling totals")
}

do {
    var d = Diagnostics()
    let row = AppLoad(id: "i", name: "A", cpu: 40, gpu: nil, watts: 1)
    for n in 0...400 { d.report([row], at: time(n * 3)) }
    check(d.observed == 900 && d.totals["A"]?.joules == 900, "15 minutes excludes the oldest full frame")
    check(d.totals["A"]?.busySeconds == 900 && d.totals["A"]?.bouts == 1, "active bout straddles cutoff")
    d.expire(at: time(1201))
    check(d.observed == 899 && d.totals["A"]?.joules == 899 && d.totals["A"]?.busySeconds == 899,
          "prorate energy and time across a partial frame")
    d.report([], at: time(1203))
    d.report([row], at: time(1206))
    d.report([row], at: time(1215))
    check(d.totals["A"]?.bouts == 2 && d.totals["A"]?.busySeconds == 897, "split episodes keep correct duration")
    d.expire(at: time(2100))
    check(d.totals["A"]?.bouts == 1 && d.totals["A"]?.busySeconds == 12, "expired episode is gone")
    d.expire(at: time(2115))
    check(d.totals.isEmpty && d.observed == 0, "cutoff excludes right endpoint")
    var dense = Diagnostics()
    for i in 0...910 { dense.report([row], at: time(i)) }
    check(dense.observed == 900 && dense.totals["A"]?.joules == 900, "high-frequency reports retain 15 minutes")
    dense.report([row], at: time(910))
    dense.report([row], at: time(911))
    check(dense.totals["A"]?.busySeconds == 900, "duplicate report does not reset bout")
    dense.report([row], at: time(10))
    check(dense.totals.isEmpty && dense.observed == 0, "clock rewind starts a new window")
}
do {
    var d = Diagnostics()
    let cached = AppLoad(id: "ws", name: "WindowServer", cpu: 85, hasCPU: false, gpu: nil, watts: 0, cached: true)
    for n in 0...5 { d.report([cached], at: time(n * 3)) }
    d.thermal(point(15, temp: 90), threshold: 85)
    check(d.totals.isEmpty && d.observed == 0 && d.events.first?.leaders.isEmpty == true, "old CPU is not a fresh observation")
    let gpu = AppLoad(id: "ws", name: "WindowServer", cpu: 85, hasCPU: false, gpu: 20, watts: 0)
    for n in 6...9 { d.report([gpu], at: time(n * 3)) }
    check(d.totals["WindowServer"]?.busySeconds == 12, "fresh GPU activity remains available")
    let idleGPU = AppLoad(id: "ws", name: "WindowServer", cpu: 85, hasCPU: false, gpu: 0, watts: 0, cached: true)
    d.report([idleGPU], at: time(30))
    d.report([gpu], at: time(33))
    check(d.totals["WindowServer"]?.busySeconds == 12, "idle GPU ends its episode even when CPU is cached")
    var ps = Diagnostics()
    let cpu = AppLoad(id: "ws", name: "WindowServer", cpu: 85, gpu: nil, watts: 0)
    for n in 0...8 { ps.report([n % 3 == 0 ? cpu : cached], at: time(n * 3)) }
    check(ps.totals["WindowServer"]?.busySeconds == 12, "only a new CPU measurement extends the estimated busy interval")
    var r = Recording(start: time(0))
    r.collect(point(0, power: 2, pressure: 1), cooling: false)
    r.collect(point(0, power: 2, pressure: 1), cooling: false)
    check(r.episodes == 1 && r.samples.counts[Metric.powerSystem.rawValue] == 1, "ignore duplicate recording samples")
    r.energy([("a", 10)], at: time(0))
    r.energy([("a", 10)], at: time(10))
    r.energy([("a", 10)], at: time(9))
    r.energy([("a", 10)], at: time(21))
    check(r.appEnergy["a"] == 100.0 / 3600, "10-second limit included, sleep excluded")
}
do {
    let disk = DiskReader()
    let base = DiskReader.Counters(read: 1000, written: 2000)
    let next = DiskReader.Counters(read: 1300, written: 2600)
    check(disk.update([1: base], at: 0) == nil, "no rate before baseline")
    check(disk.update([1: next], at: 3)?.read == 100, "disk byte delta")
    check(disk.update([1: next], at: 6)?.write == 0, "real idle disk")
    check(disk.update([:], at: 9) == nil && disk.update([1: next], at: 12) == nil, "read failure resets disk baseline")
    check(disk.update([1: base], at: 15) == nil, "counter reset is missing")
    let attached = disk.update([1: next, 2: next], at: 18)
    check(attached?.read == 100 && attached?.write == 200, "new drive cannot inflate rates")
    check(MemSample().pressure == nil && GPUSample().memAllocated == nil && NetSample().inRate == nil, "no false zero or normal status")
    check(BatterySample().watts == nil && BatterySample(volts: 12, amps: 0).watts == 0, "battery unknown and idle")
    let memory = MemSample(total: 1600, app: 650, wired: 220, compressed: 160, cached: 490)
    check(memory.free == 80 && memory.availableEstimate == 570, "reclaimable memory")
    check(MemSample(total: 1, app: 2).availableEstimate == 0, "memory estimate cannot underflow")
    var old = SampleSummary()
    old.sums.removeLast()
    old.counts.removeLast()
    check(old.mean(.swapUsed) == nil, "old minutes have no swap")
    var current = point(8)
    current.values[Metric.swapUsed.rawValue] = 85
    old.add(current)
    check(old.mean(.swapUsed) == 85, "current minute extends old schema")
    func rise(_ level: (Int) -> Float, gap: Bool = false) -> MemoryRise? {
        let trace = LoadTrace()
        for n in stride(from: 0, through: 300, by: 3) {
            if gap && (120...180).contains(n) { continue }
            trace.add(LoadPoint(time: time(n), cpu: 0, gpu: .nan, megabytes: level(n), watts: 0))
        }
        return trace.growth(now: time(300), id: "a", name: "A")
    }
    check(rise({ 400 + Float($0) * 2 })?.sustained == true, "warn on sustained large growth")
    check(rise({ $0 >= 120 ? 1000 : 400 })?.sustained == false, "a step is not sustained growth")
    check(rise({ 400 + Float($0) * 2 }, gap: true) == nil, "ignore growth across pauses")
    check(rise({ _ in 300 }) == nil, "flat memory")
}

check(MenuHeat.flag(temperature: 41, pressure: 0, threshold: 85, previous: nil) == nil, "normal uses system appearance")
check(MenuHeat.flag(temperature: 85, pressure: 0, threshold: 85, previous: nil) == .warm, "alert at threshold")
check(MenuHeat.flag(temperature: 84, pressure: 0, threshold: 85, previous: .warm) == .warm, "stable near threshold")
check(MenuHeat.flag(temperature: 81, pressure: 0, threshold: 85, previous: .warm) == nil, "clear warning on recovery")
check(MenuHeat.flag(temperature: nil, pressure: 2, threshold: 85, previous: nil) == .critical, "pressure has priority")

check(SamplingDemand(memory: true).processes && !SamplingDemand(memory: true).graphics, "memory avoids GPU scans")
check(SamplingDemand(detailed: true).graphics && SamplingDemand(recording: true).graphics, "measure GPU on demand")
check(!SamplingDemand(idle: true).graphics, "no background GPU client scan when idle")
print("OK: \(checks) analytics, cooling, settings and storage checks")
