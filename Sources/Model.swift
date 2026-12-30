import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Модель приложения

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    /// Замер, который видит интерфейс. Обновляется, только пока открыто окно или меню:
    /// иначе SwiftUI каждую секунду пересчитывал бы графики, которых никто не видит.
    @Published private(set) var snap = Snapshot()
    private(set) var chart: [HistoryPoint] = []
    private(set) var extremes: [String: ClosedRange<Double>] = [:]
    @Published var settings: AppSettings {
        didSet { if settings != oldValue { settingsChanged(from: oldValue) } }
    }
    @Published var page = Page.overview {
        didSet {
            if !windowVisible { refreshAfterInteraction() }
            updateDemand()
            publish()
            if page == .history { reloadHistory() }
        }
    }
    var windowVisible = false {
        didSet { if windowVisible != oldValue { visibilityChanged() } }
    }
    // A navigation event can precede the window's occlusion update. Allow a first
    // scan and its baseline even when macOS still reports the window as hidden.
    private var refreshUntil = 0.0
    private var displaying: Bool {
        windowVisible || ProcessInfo.processInfo.systemUptime < refreshUntil
    }

    func refreshAfterInteraction() {
        guard !windowVisible else { return }
        let end = ProcessInfo.processInfo.systemUptime + 8
        refreshUntil = end
        updateDemand()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.refreshUntil == end else { return }
            self.refreshUntil = 0
            self.updateDemand()
        }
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
    private(set) var memoryRises: [MemoryRise] = []
    private var lastGrowth = Date.distantPast
    private(set) var diagnostics = Diagnostics()
    private(set) var processHistory = ProcessHistory()
    private(set) var menuBar = MenuBarState()
    var onMenuChange: ((MenuBarState) -> Void)?
    var openMonitor: (() -> Void)?

    private let sampler: Sampler
    private var demand = SamplingDemand()
    private let keepAwake = KeepAwake()
    private var latest = Snapshot()
    private var history = LiveHistory()
    private let archive = Archive()
    private var session: Recording?
    @Published private(set) var recording = false
    @Published private(set) var recordings: [Recording] = []
    @Published private(set) var archived: [HistoryPoint] = []
    @Published private(set) var daily: [Date: SampleSummary] = [:]
    @Published var period = 60 { didSet { reloadHistory() } }
    private var lastHistory = Date.distantPast
    private var queryID = 0
    var activeRecording: Recording? { session }
    var archiveWindow: ClosedRange<Date> {
        snap.time.addingTimeInterval(-Double(period) * 60)...snap.time
    }
    private var sequence = 0
    private var procs: [ProcInfo] = []
    private let control = ProcessController.system()
    /// Приложения, замедлённые целиком: ключ — pid владельца группы.
    private var throttledGroups: [pid_t: (leader: ProcIdentity?, auto: Bool, members: Set<ProcIdentity>)] = [:]
    /// Процессы, которым пользователь вернул приоритет поштучно: заново их не замедляем.
    private var exempt = Set<ProcIdentity>()
    private(set) var cooling = CoolingPolicy()
    @Published private(set) var requests: [ProcRow] = []
    private var approvals = Set<ProcIdentity>()
    private var declined = Set<ProcIdentity>()
    private var releaseFailures = Set<pid_t>()
    private var manualOverride = Set<ProcIdentity>()
    private var lastUrgent = Date.distantPast
    private var nextAction = Date.distantPast
    private var lastControlError = Date.distantPast
    private var lastMenuBarUpdate = 0.0

    /// Сколько приложений автоохлаждение держит замедленными одновременно.
    private static let autoLimit = 3

    private init() {
        settings = AppSettings.load()
        sampler = Sampler(topology: topology)
        archive.failure = { [weak self] in
            self?.alert = tr("Local history unavailable. Check disk space and permissions.",
                             "История недоступна. Проверьте свободное место и права на запись.")
        }
        control.onIssue = { [weak self] issue in
            switch issue {
            case .unreadable:
                self?.alert = tr("Cannot read the recovery journal. Process controls are disabled.",
                                 "Журнал восстановления недоступен. Управление процессами отключено.")
            case .unsaved:
                self?.alert = tr("Could not save process state. Check disk space and permissions.",
                                 "Не удалось записать состояние процессов. Проверьте свободное место и права на запись.")
            case .interrupted:
                self?.alert = tr("A process change was interrupted. Review paused and slowed processes before restoring them manually.",
                                 "Изменение процесса прервалось. Проверьте приостановленные и замедленные процессы перед ручным восстановлением.")
            case .retry:
                self?.alert = tr("Some processes could not be restored. Their journal entries were kept.",
                                 "Не все процессы удалось восстановить. Их записи сохранены в журнале.")
            }
        }
        control.recover()
        // Старый журнал хранил голые pid: слать по ним сигналы нельзя.
        UserDefaults.standard.removeObject(forKey: "throttledPids")
        UserDefaults.standard.removeObject(forKey: "suspendedPids")
        sampler.onSnapshot = { [weak self] snapshot in
            MainActor.assumeIsolated { self?.ingest(snapshot) }
        }
        sampler.onThermalCheck = { [weak self] s in
            MainActor.assumeIsolated { self?.trackHeat(s) }
        }
        sampler.onProcesses = { [weak self] list in
            MainActor.assumeIsolated { self?.ingest(processes: list) }
        }
        // Приложению, к которому переключились, приоритет возвращаем сразу, не дожидаясь замера.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseFrontmost() }
        }
        updateDemand()
        sampler.start(interval: settings.interval)
        keepAwake.apply(system: settings.keepAwake, display: settings.keepDisplayAwake)
        loginItem = LoginItem.enabled
        refreshLowPower()
    }

    // MARK: Замеры

    var window: ClosedRange<Date> {
        snap.time.addingTimeInterval(-Double(settings.windowMinutes) * 60)...snap.time
    }

    private var menuBarTitle: String {
        if !settings.indicators.isEmpty {
            return settings.indicators.compactMap { key -> String? in
                switch key {
                case "temp": return fmtTemp(latest.tempSoC)
                case "cpu": return latest.hasCPULoad ? fmtPct(latest.cpuTotal) : "—"
                case "gpu": return (latest.gpu.utilization ?? latest.gpuActive).map { "GPU " + fmtPct($0) } ?? "—"
                case "mem": return latest.mem.total > 0 ? fmtBytes(latest.mem.used) : "—"
                case "power": return fmtWatts(latest.powerSystem)
                case "battery": return latest.battery.map { "\($0.percent)%" } ?? "—"
                default: return nil
                }
            }.joined(separator: "  ")
        }
        switch settings.menuBar {
        case .tempCPU: return "\(fmtTemp(latest.tempSoC)) \(latest.hasCPULoad ? fmtPct(latest.cpuTotal) : "—")"
        case .temp: return fmtTemp(latest.tempSoC)
        case .cpu: return latest.hasCPULoad ? fmtPct(latest.cpuTotal) : "—"
        case .power: return fmtWatts(latest.powerSystem)
        case .icon: return ""
        }
    }

    /// В адаптивном режиме в фоне реже беспокоим системную строку меню.
    private func updateMenuBar(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let heat = MenuHeat.flag(temperature: latest.tempSoC, pressure: latest.thermalLevel,
                                 threshold: settings.coolThreshold, previous: menuBar.heat)
        guard force || heat != menuBar.heat || now - lastMenuBarUpdate >= (demand.slowMenu ? 4.9 : 1.9) else { return }
        let title = menuBarTitle
        let previous = menuBar
        menuBar.heat = heat
        menuBar.colored = settings.colorTemperature
        if settings.showTrend && latest.hasCPULoad {
            var trend = menuBar.trend
            trend.append(latest.cpuTotal)
            menuBar.trend = Array(trend.suffix(16))
        } else if !menuBar.trend.isEmpty { menuBar.trend = [] }
        menuBar.title = title
        if menuBar != previous { onMenuChange?(menuBar) }
        lastMenuBarUpdate = now
    }

    private func updateDemand() {
        let capture = diagnostics.hot && diagnostics.events.first.map { latest.time.timeIntervalSince($0.peakTime) <= 6 } == true
        let active = displaying
        let next = SamplingDemand(
            allSensors: active && page == .sensors,
            showProcesses: popoverVisible || (active && (page == .overview || page == .processes || page == .diagnostics)),
            detailed: capture || (active && (page == .processes || page == .diagnostics)),
            memory: active && page == .memory,
            automatic: settings.autoCool,
            nearThreshold: cooling.stage.rawValue >= CoolingPolicy.Stage.elevated.rawValue,
            managing: !control.leases.isEmpty || !throttledGroups.isEmpty || !requests.isEmpty ||
                (windowVisible && page == .controls),
            recording: recording,
            idle: settings.adaptive && !active && !popoverVisible,
            threshold: settings.coolThreshold)
        guard demand != next else { return }
        let park = demand.processes && !next.processes
        demand = next
        sampler.setDemand(next)
        if park {
            procs.removeAll()
            processes.update([], throttled: 0, notify: false)
            AppIcons.shared.prune(alive: [])
        }
    }

    private func trackHeat(_ s: Snapshot) {
        cooling.sample(at: s.time, temperature: s.tempSoC, pressure: s.thermalLevel,
                       threshold: settings.coolThreshold, respondToPressure: settings.coolOnPressure,
                       watts: s.powerSystem, gpuLoad: s.gpu.utilization ?? s.gpuActive)
        if cooling.canRecover { manualOverride.removeAll(); declined.removeAll() }
        for reading in s.temps {
            if let range = extremes[reading.key] {
                if reading.value < range.lowerBound || reading.value > range.upperBound {
                    extremes[reading.key] = min(range.lowerBound, reading.value)...max(range.upperBound, reading.value)
                }
            } else {
                extremes[reading.key] = reading.value...reading.value
            }
        }
    }

    private func ingest(_ s: Snapshot) {
        if s.lowPower != latest.lowPower { refreshLowPower() }
        latest = s
        trackHeat(s)
        if let visibilityProbe { windowVisible = visibilityProbe() }
        if settings.autoCool && control.isOwner {
            if cooling.stage == .critical && settings.coolNotify && s.time.timeIntervalSince(lastUrgent) >= 300 {
                lastUrgent = s.time
                Notifier.post(title: tr("High thermal load", "Сильный нагрев"),
                              body: tr("Consider Low Power Mode.", "Можно включить энергосбережение."))
            }
            if cooling.limit > 0 && s.time >= nextAction {
                nextAction = s.time.addingTimeInterval(2)
                sampler.refreshIfNeeded()
            }
        }
        updateMenuBar()

        var values = [Double](repeating: .nan, count: Metric.allCases.count)
        func put(_ metric: Metric, _ value: Double?) {
            if let value { values[metric.rawValue] = value }
        }
        if s.hasCPULoad {
            put(.cpu, s.cpuTotal * 100)
            put(.cpuP, s.cpuP * 100)
            put(.cpuE, s.cpuE * 100)
        }
        put(.chip, s.tempSoC)
        put(.pressure, Double(s.thermalLevel))
        put(.pFrequency, s.freqP)
        put(.eFrequency, s.freqE)
        put(.batteryTemp, s.tempBattery)
        if let b = s.battery {
            put(.batteryCharge, Double(b.percent))
            if b.fullMah > 0 { put(.capacity, Double(b.fullMah)) }
            if !b.external, let watts = b.watts, watts < 0 { put(.discharge, -watts) }
        }
        if s.cpuP >= 0.7, s.thermalLevel > 0, let f = s.freqP, let maxF = s.maxFreqP, maxF > 0 {
            put(.freqGap, max(0, 100 * (1 - f / maxF)))
        }
        put(.cpuPower, s.powerCPU)
        put(.gpuPower, s.powerGPU)
        put(.gpu, (s.gpu.utilization ?? s.gpuActive).map { $0 * 100 })
        put(.tempCPU, s.tempCPU)
        put(.tempGPU, s.tempGPU)
        put(.powerSystem, s.powerSystem)
        if s.mem.total > 0 { put(.memUsed, Double(s.mem.used) / 1_073_741_824) }
        if s.mem.swapAvailable { put(.swapUsed, Double(s.mem.swapUsed) / 1_048_576) }
        put(.netIn, s.net.inRate)
        put(.netOut, s.net.outRate)
        put(.diskRead, s.disk.readRate)
        put(.diskWrite, s.disk.writeRate)
        sequence += 1
        let point = HistoryPoint(id: sequence, t: s.time, values: values)
        diagnostics.thermal(point, threshold: settings.coolThreshold)
        diagnostics.expire(at: s.time)
        if !memoryRises.isEmpty && s.time.timeIntervalSince(lastGrowth) > 30 { memoryRises = [] }
        updateDemand()
        history.append(point)
        if control.isOwner && settings.historyEnabled { archive.submit { try $0.append(point) } }
        if recording { session?.collect(point, cooling: coolingActive) }
        if windowVisible && page == .history && s.time.timeIntervalSince(lastHistory) >= (period > 1440 ? 120 : 30) {
            reloadHistory()
        }

        // The table has its own update stream. Publishing each sensor tick also
        // invalidates the entire navigation split view, even on static pages.
        if sequence == 1 || popoverVisible || (displaying && page != .processes && page != .settings) { publish() }
    }

    private func publish() {
        snap = latest
        if displaying && [.overview,.cpu,.gpu,.memory,.disk,.network,.power].contains(page) { rebuildChart() }
    }

    private func visibilityChanged() {
        if windowVisible { refreshUntil = 0 }
        updateDemand()
        if windowVisible || popoverVisible { publish() }
        if windowVisible && page == .history { reloadHistory() }
        if displaying && page == .processes { processes.objectWillChange.send() }
    }

    /// Точки для графиков: окно показа, прореженное до ~120 точек, чтобы монитор сам не грел чип.
    private var chartRevision = -1
    private var chartMinutes = 0

    private func rebuildChart() {
        guard chartRevision != sequence || chartMinutes != settings.windowMinutes else { return }
        chartRevision = sequence
        chartMinutes = settings.windowMinutes
        let seconds = Double(settings.windowMinutes) * 60
        let start = latest.time.addingTimeInterval(-seconds)
        chart = chartBuckets(history.points(since: start, until: latest.time), seconds: seconds)
    }

    func reloadHistory() {
        let end = latest.time, start = end.addingTimeInterval(-Double(period) * 60)
        lastHistory = end
        queryID += 1
        let token = queryID
        archive.submit { db in
            var days: [Date: SampleSummary] = [:]
            let points = try db.points(from: start, to: end) { day, summary in days[day, default: SampleSummary()].merge(summary) }
            let daily = days
            let sessions = try db.sessions()
            DispatchQueue.main.async {
                guard token == self.queryID else { return }
                self.daily = daily
                self.archived = points
                self.recordings = sessions
            }
        }
    }

    func clearHistory() {
        guard !recording && control.isOwner else { return }
        diagnostics = Diagnostics()
        memoryRises = []
        history = LiveHistory()
        chart = []
        processHistory = ProcessHistory()
        archive.submit { try $0.clear() }
        reloadHistory()
    }

    func toggleRecording() {
        guard control.isOwner else {
            alert = tr("Another instance owns the journal.", "Журнал уже открыт другой копией приложения.")
            return
        }
        if let finished = session {
            session = nil
            recording = false
            if finished.measuredSeconds > 0 {
                archive.submit { try $0.record(finished) }
                reloadHistory()
            }
        } else {
            session = Recording(start: Date())
            recording = true
        }
        updateDemand()
    }

    func exportSessions() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "HWMonitor-sessions.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Recording.csv(recordings).write(to: url, atomically: true, encoding: .utf8) }
        catch { alert = error.localizedDescription }
    }

    func resetExtremes() {
        objectWillChange.send()
        extremes.removeAll()
    }

    // MARK: Процессы

    private func ingest(processes list: [ProcInfo]) {
        guard demand.processes else { return }
        procs = list
        if !control.leases.isEmpty || control.needsSave { control.prune() }
        var live = Set<pid_t>(minimumCapacity: list.count)
        for p in list { live.insert(p.pid); live.insert(p.responsible) }
        AppIcons.shared.prune(alive: live)
        if !throttledGroups.isEmpty {
            let leaders = Dictionary(list.compactMap { p in p.identity.map { (p.pid, $0) } }, uniquingKeysWith: { a, _ in a })
            let owners = Set(list.map(\.responsible))
            throttledGroups = throttledGroups.filter { pid, group in
                guard owners.contains(pid) else { return false }
                if let leader = group.leader, let active = leaders[pid] { return leader == active }
                return !group.members.isDisjoint(with: list.compactMap { $0.responsible == pid ? $0.identity : nil })
            }
        }

        // Apply the group policy to new processes only while the same app is present.
        if !exempt.isEmpty || !manualOverride.isEmpty || !approvals.isEmpty || !declined.isEmpty {
            let current = Set(list.compactMap(\.identity))
            exempt.formIntersection(current)
            manualOverride.formIntersection(current)
            approvals.formIntersection(current)
            declined.formIntersection(current)
        }
        if !releaseFailures.isEmpty { releaseFailures.formIntersection(list.map(\.responsible)) }
        for proc in list where !throttledGroups.isEmpty && proc.owned {
            guard let id = proc.identity, let group = throttledGroups[proc.responsible], !exempt.contains(id) else { continue }
            if group.auto {
                guard !releaseFailures.contains(proc.responsible), settings.autoCool,
                      let row = processes.grouped.first(where: { $0.mainPid == proc.responsible }),
                      permitted(row) else { continue }
            }
            if !group.members.contains(id) { throttledGroups[proc.responsible]?.members.insert(id) }
            guard control.leases[id]?.background != true else { continue }
            _ = control.throttle(id, auto: group.auto)
        }
        let orphaned = control.leases.values.filter { lease in
            lease.auto && !throttledGroups.values.contains { $0.auto && $0.members.contains(lease.identity) }
        }
        if !orphaned.isEmpty { control.releaseBatch(orphaned.map(\.identity), automaticOnly: true) }
        rebuildRows()
        let now = Date()
        processHistory.begin(now)
        for r in processes.grouped {
            processHistory.append(r.id, cpu: r.hasCPU ? r.cpu : nil, gpu: r.gpu, bytes: r.hasMemory ? r.mem : nil, watts: r.hasPower ? r.power : nil, cached: r.cached)
        }
        for p in list {
            processHistory.append("p" + p.sampleKey, cpu: p.hasCPU ? p.cpu : nil, gpu: p.gpu,
                                  bytes: p.hasMemory ? p.mem : nil, watts: p.hasPower ? p.power : nil, cached: p.cached)
        }
        processHistory.finish()
        if now.timeIntervalSince(lastGrowth) >= 15 || now < lastGrowth {
            lastGrowth = now
            memoryRises = processes.grouped.compactMap { r in
                guard r.owned else { return nil }
                return processHistory.traces[r.id]?.growth(now: now, id: r.id, name: r.name)
            }.sorted { a, b in
                if a.sustained != b.sustained { return a.sustained }
                return a.megabytes > b.megabytes
            }
        }
        diagnostics.report(processes.grouped.map {
            AppLoad(id: $0.id, name: $0.name, cpu: $0.cpu, hasCPU: $0.hasCPU && !$0.cached, gpu: $0.gpu, watts: $0.power, cached: $0.cached)
        }, at: now)
        if displaying && page == .diagnostics { objectWillChange.send() }
        if recording { session?.energy(processes.grouped.compactMap { $0.hasPower ? ($0.name, $0.power) : nil }, at: now) }
        evaluateCooling()
        updateDemand()
    }

    private func rebuildRows() {
        var groups: [pid_t: [ProcInfo]] = [:]
        for proc in procs { groups[proc.owned ? proc.responsible : proc.pid, default: []].append(proc) }
        let rows = groups.map { row(owner: $0.key, members: $0.value, isGroup: true) }
        processes.update(rows, throttled: control.leases.values.filter(\.background).count,
                         notify: displaying && page == .processes)
    }

    func memberRows(_ group: ProcRow) -> [ProcRow] {
        let ids = Set(group.pids)
        let members = procs.filter { ids.contains($0.pid) }
        let children = Dictionary(grouping: members, by: \.parent)
        var seen = Set<pid_t>()
        var result: [ProcRow] = []
        func add(_ member: ProcInfo, _ depth: Int) {
            guard seen.insert(member.pid).inserted else { return }
            var node = row(owner: member.pid, members: [member], isGroup: false)
            node.depth = min(6, depth)
            result.append(node)
            if depth < 64 {
                for child in children[member.pid] ?? [] { add(child, depth + 1) }
            }
        }
        if let root = members.first(where: { $0.pid == group.mainPid }) { add(root, 1) }
        for p in members where !ids.contains(p.parent) { add(p, 1) }
        for p in members where !seen.contains(p.pid) { add(p, 1) }
        return result
    }

    func flatProcessRows() -> [ProcRow] {
        procs.map { row(owner: $0.pid, members: [$0], isGroup: false) }
    }

    private func row(owner: pid_t, members: [ProcInfo], isGroup: Bool) -> ProcRow {
        let lead = members.first { $0.pid == owner } ?? members[0]
        var name = lead.name
        if isGroup, lead.owned, let appName = AppIcons.shared.name(owner) { name = appName }
        var cpu = 0.0, power = 0.0, knownCPU = 0.0, weighted = 0.0
        var memory: UInt64 = 0
        var gpu: Double?
        var pids: [pid_t] = []
        var targets: [ProcIdentity] = []
        pids.reserveCapacity(members.count)
        targets.reserveCapacity(members.count)
        for p in members {
            pids.append(p.pid)
            if p.owned, let target = p.identity { targets.append(target) }
            cpu += p.cpu
            power += p.power
            memory += p.mem
            if let value = p.gpu { gpu = (gpu ?? 0) + value }
            if p.pShare >= 0 && p.cpu > 0 { weighted += p.pShare * p.cpu; knownCPU += p.cpu }
        }
        let pShare = knownCPU > 0 ? weighted / knownCPU : -1
        let slowed = !targets.isEmpty && targets.allSatisfy { control.leases[$0]?.background == true }
        let key = (isGroup ? "g\(owner)/" : "p") + lead.sampleKey
        return ProcRow(id: key, mainPid: owner, isGroup: isGroup, name: name,
                       pids: pids, cpu: cpu, mem: memory,
                       power: power, pShare: pShare, owned: lead.owned,
                       throttled: isGroup && throttledGroups[owner] != nil || slowed,
                       stopped: members.allSatisfy(\.stopped), targets: targets,
                       gpu: gpu, hasCPU: members.contains(where: \.hasCPU),
                       hasMemory: members.contains(where: \.hasMemory), hasPower: members.contains(where: \.hasPower),
                       cached: members.contains(where: \.cached), parent: lead.parent)
    }

    func setThrottled(_ row: ProcRow, _ on: Bool) {
        if on { manualOverride.subtract(row.targets) } else { manualOverride.formUnion(row.targets) }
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
        if row.isGroup, results.contains(.done) || (!auto && row.targets.contains { control.leases[$0]?.background == true }) {
            throttledGroups[row.mainPid] = (row.targets.first { $0.pid == row.mainPid }, auto, Set(row.targets))
        }
        return results
    }

    private func releaseThrottle(_ row: ProcRow) -> [ActionResult] {
        let results = control.releaseBatch(row.targets)
        if row.isGroup {
            if results.contains(where: \.isFailure) {
                if throttledGroups[row.mainPid]?.auto == true { releaseFailures.insert(row.mainPid) }
            } else {
                throttledGroups[row.mainPid] = nil
            }
        } else {
            exempt.formUnion(row.targets)
        }
        coolingActive = !autoOwners.isEmpty
        return results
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
            let resumed = row.targets.map { control.resumeOwn($0) }
            if resumed.contains(where: \.isFailure) { report(resumed, row); return }
            if let refusal = control.validate(main) { report([refusal], row); return }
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
        if control.needsSave && alert != nil { return }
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
        manualOverride.formUnion(control.leases.keys)
        let result = control.releaseBatch(Array(control.leases.keys))
        if result.contains(where: \.isFailure) {
            alert = tr("Some priorities could not be restored. Failed actions remain in the journal.",
                       "Часть приоритетов вернуть не удалось. Неудачные действия остались в журнале.")
        }
        throttledGroups = throttledGroups.filter { pid, _ in
            processes.grouped.contains { row in row.mainPid == pid && row.targets.contains { control.leases[$0]?.background == true } }
        }
        releaseFailures.formUnion(autoOwners)
        coolingActive = !autoOwners.isEmpty
        rebuildRows()
        updateDemand()
    }

    // MARK: Автоохлаждение

    private var autoOwners: Set<pid_t> {
        Set(throttledGroups.filter { $0.value.auto }.keys)
    }

    private func key(_ row: ProcRow) -> String { row.name.lowercased() }

    func rule(for row: ProcRow) -> AppRule { settings.rules[key(row)] ?? AppRule() }

    func setRule(_ rule: AppRule, for row: ProcRow) {
        settings.rules[key(row)] = rule == AppRule() ? nil : rule
    }

    private func permitted(_ row: ProcRow, checkApproval: Bool = true) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let active = row.mainPid == front || front.map(row.pids.contains) == true
        if settings.coolSpareFrontmost && active { return false }
        if settings.coolExclusions.split(separator: ",").contains(where: {
            $0.trimmingCharacters(in: .whitespaces).lowercased() == key(row)
        }) { return false }
        return rule(for: row).permits(front: active, battery: latest.battery.map { !$0.external },
                                       approved: !checkApproval || !approvals.isDisjoint(with: row.targets))
    }

    func answer(_ row: ProcRow, allow: Bool) {
        if allow { approvals.formUnion(row.targets) } else { declined.formUnion(row.targets) }
        requests.removeAll { $0.mainPid == row.mainPid }
        sampler.refreshProcesses()
    }

    private func evaluateCooling() {
        guard settings.autoCool else {
            if coolingActive || !autoOwners.isEmpty { releaseAuto() }
            return
        }
        guard control.isOwner else {
            if events.isEmpty { log(tr("Process control unavailable. Check for another instance.", "Управление недоступно. Проверьте, не запущена ли другая копия.")) }
            return
        }
        let reading = latest.tempSoC.map { fmtTemp($0) } ?? thermalTitle(latest.thermalLevel)
        let now = latest.time
        guard abs(now.timeIntervalSinceNow) < 5 else { return }
        let owners = autoOwners
        cooling.prune(owners)
        for row in processes.grouped where owners.contains(row.mainPid) {
            let below = row.hasCPU && !row.cached && row.cpu < (rule(for: row).minimumCPU ?? settings.coolMinCPU)
            if releaseFailures.contains(row.mainPid) || !permitted(row) ||
                cooling.mayRelease(row.mainPid, lowLoad: below || latest.tempSoC == nil, now: now) {
                releaseAutoRow(row, reading: reading)
            }
        }
        var pending: [ProcRow] = []
        if cooling.limit > autoOwners.count {
            let candidates = processes.grouped.filter { $0.owned && $0.hasCPU && !$0.cached && !$0.throttled && !$0.stopped &&
                !$0.targets.isEmpty && !$0.pids.contains(getpid()) &&
                $0.cpu >= (rule(for: $0).minimumCPU ?? settings.coolMinCPU) &&
                manualOverride.isDisjoint(with: $0.targets) && exempt.isDisjoint(with: $0.targets) &&
                declined.isDisjoint(with: $0.targets) && permitted($0, checkApproval: false) && !isProtected($0)
            }.sorted { ($0.power, $0.cpu) > ($1.power, $1.cpu) }
            for row in candidates {
                guard autoOwners.count < min(cooling.limit, AppModel.autoLimit) else { break }
                if !permitted(row) { pending.append(row); continue }
                let results = applyThrottle(row, auto: true)
                if results.contains(where: \.isFailure), now.timeIntervalSince(lastControlError) > 15 {
                    lastControlError = now
                    log(tr("Could not lower priority for all processes of \(row.name)", "Не все процессы \(row.name) удалось замедлить"))
                }
                if results.contains(.done) {
                    let msg = tr("\(reading) · lowered priority for \(row.name)", "\(reading) · снижен приоритет \(row.name)")
                    log(msg)
                    if settings.coolNotify { Notifier.post(title: tr("Auto-cooling", "Автоохлаждение"), body: msg) }
                }
            }
        }
        if requests.isEmpty && !pending.isEmpty && settings.coolNotify {
            Notifier.post(title: tr("Cooling request", "Запрос на замедление"),
                          body: tr("Review the request in Cooling.", "Запрос доступен в разделе «Охлаждение»."))
        }
        if requests != pending { requests = pending }
        let current = autoOwners
        if coolingActive != !current.isEmpty { coolingActive = !current.isEmpty }
        if current != owners { rebuildRows() }
    }

    private func releaseAutoRow(_ row: ProcRow, reading: String) {
        let targets = Array((throttledGroups[row.mainPid]?.members ?? []).union(row.targets))
        let result = control.releaseBatch(targets, automaticOnly: true)
        if result.contains(where: \.isFailure) || row.targets.contains(where: { control.leases[$0]?.auto == true }) {
            if releaseFailures.insert(row.mainPid).inserted {
                log(tr("Failed to restore \(row.name), retry pending", "Не удалось вернуть приоритет \(row.name), повторим попытку"))
            }
            return
        }
        throttledGroups[row.mainPid] = nil
        releaseFailures.remove(row.mainPid)
        approvals.subtract(row.targets)
        cooling.released(row.mainPid, now: latest.time)
        if result.contains(.done) {
            let note = tr("\(reading) · priority restored for \(row.name)", "\(reading) · приоритет \(row.name) восстановлен")
            log(note)
            if settings.coolNotify { Notifier.post(title: tr("Auto-cooling", "Автоохлаждение"), body: note) }
        }
    }

    private func releaseFrontmost() {
        let owners = autoOwners
        guard !owners.isEmpty else { return }
        for row in processes.grouped where owners.contains(row.mainPid) && !permitted(row) {
            releaseAutoRow(row, reading: fmtTemp(latest.tempSoC))
        }
        coolingActive = !autoOwners.isEmpty
        rebuildRows()
    }

    private func releaseAuto() {
        let targets = control.leases.values.filter(\.auto).map(\.identity)
        let results = control.releaseBatch(targets, automaticOnly: true)
        if results.contains(where: \.isFailure) {
            if releaseFailures.isEmpty { log(tr("Priority restoration pending", "Не все приоритеты восстановлены")) }
            releaseFailures.formUnion(autoOwners)
        } else {
            throttledGroups = throttledGroups.filter { !$0.value.auto }
            releaseFailures.removeAll()
        }
        coolingActive = !autoOwners.isEmpty
        cooling = CoolingPolicy()
        requests = []
        approvals.removeAll()
        declined.removeAll()
        rebuildRows()
    }

    private func log(_ text: String) {
        NSLog("HWMonitor: %@", text)
        events.insert(CoolingEvent(time: Date(), text: text), at: 0)
        if events.count > 30 { events.removeLast(events.count - 30) }
    }

    // MARK: Питание и настройки

    private var powerRevision = 0

    func refreshLowPower() {
        guard !lowPowerBusy else { return }
        powerRevision += 1
        let request = powerRevision
        Task {
            let value = await PowerMode.current()
            if request == powerRevision { lowPower = value }
        }
    }

    func setLowPower(battery: Bool?, ac: Bool?, onSuccess: (() -> Void)? = nil) {
        guard !lowPowerBusy else { return }
        powerRevision += 1
        lowPowerBusy = true
        Task {
            defer { lowPowerBusy = false }
            let old = await PowerMode.current()
            lowPower = old
            guard old.known else {
                alert = tr("Cannot verify current power mode.", "Не удалось проверить режим питания.")
                return
            }
            let target = old.changing(battery: battery, ac: ac)
            if old == target { onSuccess?(); return }
            let outcome = await PowerMode.change(from: old, to: target)
            let current = await PowerMode.current()
            lowPower = current
            var success = false, cancelled = false
            if case .done = outcome { success = true }
            if case .cancelled = outcome { cancelled = true }
            switch PowerDecision.verify(old: old, target: target, actual: current, success: success, cancelled: cancelled) {
            case .commit: onSuccess?()
            case .cancel: break
            case .fail:
                alert = tr("Could not verify power settings. Local profile unchanged.",
                           "Не удалось подтвердить режим питания. Локальный профиль не изменен.")
            case .rollback:
                let restore = current.changing(battery: old.battery == target.battery ? nil : old.battery,
                                               ac: old.ac == target.ac ? nil : old.ac)
                _ = await PowerMode.change(from: current, to: restore)
                lowPower = await PowerMode.current()
                alert = lowPower == restore
                    ? tr("Power change failed. Previous settings restored.", "Не удалось включить профиль. Прежние настройки восстановлены.")
                    : tr("Check Low Power Mode in System Settings. Rollback failed.",
                         "Не удалось вернуть режим питания. Проверьте системные настройки.")
            }
        }
    }

    var activeProfile: Profile? {
        guard lowPower.known else { return nil }
        let lowBoth = (!lowPower.hasBattery || lowPower.battery) && lowPower.ac
        let lowNone = !lowPower.battery && !lowPower.ac
        if lowBoth, settings.autoCool, settings.coolThreshold == 70, settings.coolMinCPU == 15, !settings.keepAwake { return .cool }
        if lowNone, settings.autoCool, settings.coolThreshold == 85, settings.coolMinCPU == 25, !settings.keepAwake { return .balanced }
        if lowNone, !settings.autoCool, settings.keepAwake { return .full }
        return nil
    }

    func apply(_ profile: Profile) {
        setLowPower(battery: profile.lowPower, ac: profile.lowPower) { [weak self] in
            self?.commitProfile(profile)
        }
    }

    private func commitProfile(_ profile: Profile) {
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
        if settings.menuBar != old.menuBar || settings.indicators != old.indicators || settings.colorTemperature != old.colorTemperature || settings.showTrend != old.showTrend || settings.coolThreshold != old.coolThreshold { updateMenuBar(force: true) }
        if !settings.historyEnabled && old.historyEnabled { archive.submit { try $0.flush() } }
        if settings.coolThreshold != old.coolThreshold || settings.autoCool != old.autoCool || settings.coolOnPressure != old.coolOnPressure { cooling = CoolingPolicy() }
        if settings.rules != old.rules || settings.coolExclusions != old.coolExclusions ||
            settings.coolSpareFrontmost != old.coolSpareFrontmost {
            approvals.removeAll()
            releaseFrontmost()
        }
        if settings.windowMinutes != old.windowMinutes || settings.interval != old.interval { rebuildChart() }
        if settings.keepAwake != old.keepAwake || settings.keepDisplayAwake != old.keepDisplayAwake {
            keepAwake.apply(system: settings.keepAwake, display: settings.keepDisplayAwake)
        }
        if settings.autoCool, settings.coolNotify, !(old.autoCool && old.coolNotify) { Notifier.requestAuthorization() }
        if !settings.autoCool, old.autoCool { releaseAuto() }
        updateDemand()
    }

    // MARK: Завершение работы

    /// Замедленные и приостановленные процессы нельзя бросать в таком виде, когда монитор закрывается.
    func shutdown() {
        control.restoreAll()
        if let session, session.measuredSeconds > 0 { archive.submit { try $0.record(session) } }
        archive.finish()
        keepAwake.apply(system: false, display: false)
    }
}
