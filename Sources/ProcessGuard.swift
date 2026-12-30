// Единственное место, где монитор меняет чужие процессы. Каждое действие сверяет, что под этим pid
// всё ещё тот же процесс, а изменения записываются в журнал до системного вызова — чтобы вернуть
// всё как было даже после падения. Зависит только от Foundation: тесты собирают этот файл отдельно.
import Foundation
import Darwin

/// pid выдаётся заново после завершения процесса, поэтому процесс опознаётся вместе со временем старта.
struct ProcIdentity: Hashable, Codable {
    var pid: pid_t
    var startSec: UInt64
    var startUsec: UInt64
}

struct ProcState {
    var identity: ProcIdentity
    var uid: uid_t
    var name: String
    var stopped: Bool
    var background: Bool    // фоновый приоритет, выставленный снаружи (нами или другой программой)
    var parent: pid_t = 0
}

protocol ProcessBackend {
    func state(_ pid: pid_t) -> ProcState?
    func hasExited(_ pid: pid_t) -> Bool
    func pids() -> [pid_t]
    /// Оба вызова возвращают 0 или errno.
    func setBackground(_ pid: pid_t, _ on: Bool) -> Int32
    func signal(_ pid: pid_t, _ sig: Int32) -> Int32
}

struct SystemProcessBackend: ProcessBackend {
    /// PROC_FLAG_EXT_DARWINBG из <sys/proc_info.h>. getpriority() чужой фоновый режим не показывает.
    private static let externalBackground: UInt32 = 0x10000

    static func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func identity(_ pid: pid_t, _ info: proc_bsdinfo) -> ProcIdentity {
        ProcIdentity(pid: pid, startSec: info.pbi_start_tvsec, startUsec: info.pbi_start_tvusec)
    }

    func state(_ pid: pid_t) -> ProcState? {
        // Зомби уже завершён: возвращать ему нечего.
        guard pid > 0, let info = Self.bsdInfo(pid), info.pbi_status != UInt32(SZOMB) else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        var name = ""
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            name = (String(cString: path) as NSString).lastPathComponent
        }
        return ProcState(identity: Self.identity(pid, info), uid: info.pbi_uid, name: name,
                         stopped: info.pbi_status == UInt32(SSTOP),
                         background: info.pbi_flags & Self.externalBackground != 0, parent: pid_t(info.pbi_ppid))
    }

    func hasExited(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return true }
        if let info = Self.bsdInfo(pid) { return info.pbi_status == UInt32(SZOMB) }
        // Signal zero only checks existence. EPERM or a short read is inconclusive.
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    func pids() -> [pid_t] {
        var list = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&list, Int32(list.count * MemoryLayout<pid_t>.size))
        return Array(list.prefix(max(0, Int(count))))
    }

    func setBackground(_ pid: pid_t, _ on: Bool) -> Int32 {
        setpriority(PRIO_DARWIN_PROCESS, id_t(pid), on ? PRIO_DARWIN_BG : 0) == 0 ? 0 : errno
    }

    func signal(_ pid: pid_t, _ sig: Int32) -> Int32 {
        kill(pid, sig) == 0 ? 0 : errno
    }
}

enum ActionResult: Equatable {
    var isFailure: Bool { self == .failed || self == .denied || self == .protected || self == .mismatch }
    case done
    case already        // уже в нужном состоянии, ничего не трогали
    case gone           // процесс завершился
    case mismatch       // под этим pid теперь другой процесс
    case protected      // системный процесс или сам монитор
    case denied         // чужой процесс, либо управлением занят другой экземпляр
    case failed         // системный вызов или запись журнала не удались
}

/// Что именно изменил монитор в одном процессе.
struct Lease: Codable, Equatable {
    var identity: ProcIdentity
    var background = false
    var auto = false
    var suspended = false
    var parent: ProcIdentity? = nil    // от кого унаследован фоновый режим
    var loweredAt: Date? = nil
    // Optional for compatibility with existing journals. Only an explicit user action
    // may resolve an interrupted transition whose syscall outcome is unknown.
    var pendingPause: Bool?
    var pendingPriority: Bool?
    var empty: Bool { !background && !suspended }
}

private struct Journal: Codable {
    var boot: String
    var leases: [Lease]
}

protocol JournalStore {
    func load() throws -> Data?
    func save(_ data: Data) -> Bool
}

struct FileJournalStore: JournalStore {
    let url: URL
    func load() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }
    func save(_ data: Data) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

final class ProcessController {
    /// Остановка или замедление этих процессов «замораживает» интерфейс системы.
    static let protectedNames: Set<String> = [
        "HWMonitor", "loginwindow", "WindowServer", "Dock", "Finder", "SystemUIServer", "ControlCenter", "launchd",
    ]

    private let backend: ProcessBackend
    private let store: JournalStore
    private let boot: String
    private let now: () -> Date
    private let selfPid: pid_t
    private let uid: uid_t
    /// false — журналом владеет другой запущенный экземпляр, и этот ничего не меняет.
    let isOwner: Bool
    private(set) var leases: [ProcIdentity: Lease] = [:]

    enum Issue { case unreadable, unsaved, interrupted, retry }
    var onIssue: ((Issue) -> Void)?
    private var journalBlocked = false
    private(set) var needsSave = false
    private var retryRecovery = Set<ProcIdentity>()

    init(backend: ProcessBackend, store: JournalStore, boot: String, selfPid: pid_t = getpid(),
         uid: uid_t = getuid(), isOwner: Bool = true, now: @escaping () -> Date = Date.init) {
        self.backend = backend
        self.store = store
        self.boot = boot
        self.selfPid = selfPid
        self.now = now
        self.uid = uid
        self.isOwner = isOwner
    }

    /// Возвращает как было всё, что не успел вернуть прошлый запуск.
    func recover() {
        guard isOwner else { return }
        do {
            guard !boot.isEmpty else { throw CocoaError(.fileReadUnknown) }
            guard let data = try store.load() else { return }
            let journal = try JSONDecoder().decode(Journal.self, from: data)
            guard !journal.boot.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            guard journal.boot == boot else { return }
            var loaded: [ProcIdentity: Lease] = [:]
            for lease in journal.leases {
                let id = lease.identity
                guard id.pid > 1, id.startSec > 0, id.startUsec < 1_000_000,
                      loaded[id] == nil, !lease.empty else { throw CocoaError(.fileReadCorruptFile) }
                loaded[id] = lease
            }
            leases = loaded
        } catch {
            journalBlocked = true
            onIssue?(.unreadable)
            return
        }
        prune()
        restoreAll()
        if leases.values.contains(where: { $0.pendingPause == true || $0.pendingPriority == true }) {
            onIssue?(.interrupted)
        } else if !leases.isEmpty { onIssue?(.retry) }
    }

    /// Проверка перед любым действием: тот же процесс, свой, не системный.
    func validate(_ id: ProcIdentity) -> ActionResult? {
        guard isOwner else { return .denied }
        guard id.pid > 1, id.pid != selfPid else { return .protected }
        guard !journalBlocked, !boot.isEmpty else { return .failed }
        guard let state = backend.state(id.pid) else { return backend.hasExited(id.pid) ? .gone : .failed }
        guard state.identity == id else { return .mismatch }
        guard state.uid == uid else { return .denied }
        guard !state.name.isEmpty, !Self.protectedNames.contains(state.name) else { return .protected }
        return nil
    }

    func throttle(_ id: ProcIdentity, auto: Bool) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        guard let state = backend.state(id.pid), state.identity == id else { return .failed }
        let old = leases[id]
        if old?.pendingPriority == true { return .failed }
        if old?.background == true, state.background {
            // Ручное замедление поверх автоматического: теперь это решение пользователя.
            if !auto, old?.auto == true {
                leases[id]?.auto = false
                if !persist() { leases[id] = old; return .failed }
            }
            return .already
        }
        // Фоновым его сделал не монитор — значит, и возвращать не нам.
        if state.background { return .already }
        var lease = old ?? Lease(identity: id)
        lease.background = true
        lease.auto = auto
        lease.loweredAt = now()
        lease.parent = nil
        return transition(to: lease, priority: true)
    }

    func suspend(_ id: ProcIdentity) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        guard let state = backend.state(id.pid), state.identity == id else { return .failed }
        if state.stopped { return .already }
        let old = leases[id]
        if old?.pendingPause == true { return .failed }
        var lease = old ?? Lease(identity: id)
        lease.suspended = true
        return transition(to: lease, priority: false)
    }

    /// Дочерние процессы рождаются уже в фоновом режиме родителя. Без записи в журнале их никто не вернёт.
    func adoptDescendants() {
        guard isOwner, leases.values.contains(where: \.background) else { return }
        // Only accept a verified chain of descent. A common app owner alone is insufficient.
        let states = backend.pids().compactMap { backend.state($0) }
        let live = Dictionary(states.map { ($0.identity.pid, $0) }, uniquingKeysWith: { _, b in b })
        var changed = false
        let descendants = Dictionary(grouping: states.filter {
            $0.background && $0.uid == uid && $0.identity.pid > 1 && $0.identity.pid != selfPid
                && !$0.name.isEmpty && !Self.protectedNames.contains($0.name)
        }, by: \.parent)
        var queue = leases.values.filter { $0.background && $0.pendingPriority != true }
        while let parent = queue.popLast() {
            guard let since = parent.loweredAt, let state = live[parent.identity.pid],
                  state.identity == parent.identity, state.uid == uid, !state.name.isEmpty,
                  !Self.protectedNames.contains(state.name), state.background else { continue }
            for child in descendants[parent.identity.pid] ?? [] {
                let id = child.identity
                let birth = Double(id.startSec) + Double(id.startUsec) / 1e6
                guard leases[id]?.background != true, birth > since.timeIntervalSince1970 else { continue }
                var lease = leases[id] ?? Lease(identity: id)
                lease.background = true
                lease.auto = parent.auto
                lease.parent = parent.identity
                lease.loweredAt = Date(timeIntervalSince1970: birth)
                leases[id] = lease
                queue.append(lease)
                changed = true
            }
        }
        if changed { persist() }
    }

    private func children(of id: ProcIdentity) -> [ProcIdentity] {
        leases.values.filter { $0.parent == id && $0.background }.map(\.identity)
    }

    func unthrottle(_ id: ProcIdentity) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        return release(id)
    }

    func resume(_ id: ProcIdentity) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        guard var lease = leases[id], lease.suspended else { return .already }
        lease.suspended = false
        lease.pendingPause = nil
        return transition(to: lease, priority: false)
    }

    func terminate(_ id: ProcIdentity, force: Bool) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        // Resume before delivering SIGTERM, then revalidate after journal I/O.
        if !force, leases[id]?.suspended == true {
            let result = resumeOwn(id)
            guard result == .done else { return result }
            if let refusal = validate(id) { return refusal }
        }
        let error = backend.signal(id.pid, force ? SIGKILL : SIGTERM)
        guard error == 0 else { return error == ESRCH ? .gone : .failed }
        return .done
    }

    /// One system scan for a whole group. Never undo another owner's action.
    @discardableResult
    func release(_ id: ProcIdentity) -> ActionResult {
        releaseBatch([id])[0]
    }

    @discardableResult
    func releaseBatch(_ ids: [ProcIdentity], automaticOnly: Bool = false, restoring: Bool = false) -> [ActionResult] {
        guard isOwner else { return ids.map { _ in .denied } }
        if ids.isEmpty { return [] }
        adoptDescendants()
        var visited = Set<ProcIdentity>()
        func visit(_ id: ProcIdentity) -> ActionResult {
            guard visited.insert(id).inserted else { return .already }
            guard var lease = leases[id], lease.background, !automaticOnly || lease.auto else { return .already }
            if lease.pendingPriority == true && (automaticOnly || restoring) { return .failed }
            var failed = false
            for child in children(of: id) {
                if visit(child).isFailure { failed = true }
            }
            if let refusal = validate(id) {
                if refusal == .gone || refusal == .mismatch { forget(id) }
                return failed ? .failed : refusal
            }
            lease.background = false
            lease.pendingPriority = nil
            lease.auto = false
            lease.loweredAt = nil
            lease.parent = nil
            let result = transition(to: lease, priority: true)
            return failed ? .failed : result
        }
        return ids.map(visit)
    }

    func restoreAll() {
        guard isOwner, !journalBlocked else { return }
        restore(Array(leases.keys))
        if needsSave { persist() }
    }

    private func restore(_ ids: [ProcIdentity]) {
        let results = releaseBatch(ids, restoring: true)
        for (id, result) in zip(ids, results) {
            var retry = result == .failed && leases[id]?.pendingPriority != true
            if leases[id]?.suspended == true && leases[id]?.pendingPause != true {
                let resumed = resume(id)
                if resumed == .gone || resumed == .mismatch { forget(id) }
                if resumed == .failed { retry = true }
            }
            if retry, leases[id] != nil { retryRecovery.insert(id) }
        }
    }

    /// Забывает завершившиеся процессы и изменения, которые уже отменил кто-то другой.
    func prune() {
        adoptDescendants()    // пока родители ещё не вычеркнуты
        var changed = false
        var readable: [ProcIdentity] = []
        for (id, old) in leases {
            var lease = old
            let state = backend.state(id.pid)
            if state == nil && !backend.hasExited(id.pid) { continue }
            if let state, state.identity == id {
                if !state.background {
                    lease.background = false
                    lease.auto = false
                    lease.pendingPriority = nil
                    lease.parent = nil
                    lease.loweredAt = nil
                }
                if !state.stopped { lease.suspended = false; lease.pendingPause = nil }
            } else {
                lease = Lease(identity: id)
            }
            if lease != old {
                leases[id] = lease.empty ? nil : lease
                changed = true
            }
            if retryRecovery.remove(id) != nil, !lease.empty { readable.append(id) }
        }
        if changed || needsSave { persist() }
        if !readable.isEmpty {
            // One retry once readable. Persistent errors remain visible for manual recovery.
            restore(readable)
            retryRecovery.subtract(readable)
        }
    }

    func resumeOwn(_ id: ProcIdentity) -> ActionResult {
        guard let lease = leases[id], lease.suspended else { return .already }
        guard lease.pendingPause != true else { return .failed }
        return resume(id)
    }

    // MARK: Журнал

    /// Persist intent for both acquisition and release. A crash between the two
    /// writes leaves an ambiguous record, never permission to replay a signal.
    private func transition(to target: Lease, priority: Bool) -> ActionResult {
        let id = target.identity
        let old = leases[id]
        let enabling = priority ? target.background : target.suspended
        var intent = enabling ? target : (old ?? target)
        if priority { intent.pendingPriority = true } else { intent.pendingPause = true }
        leases[id] = intent
        guard persist() else {
            leases[id] = old
            return .failed
        }

        func finish(_ lease: Lease?, _ result: ActionResult) -> ActionResult {
            leases[id] = lease
            return persist() ? result : .failed
        }
        if let refusal = validate(id) {
            return finish(refusal == .gone || refusal == .mismatch ? nil : old, refusal)
        }
        guard let state = backend.state(id.pid), state.identity == id, state.uid == uid,
              !state.name.isEmpty, !Self.protectedNames.contains(state.name) else { return finish(old, .failed) }
        let current = priority ? state.background : state.stopped
        if current == enabling {
            if enabling { return finish(old, .failed) }
        } else {
            let error = priority ? backend.setBackground(id.pid, enabling)
                                 : backend.signal(id.pid, enabling ? SIGSTOP : SIGCONT)
            if error == ESRCH { return finish(nil, .gone) }
            if error != 0 { return finish(old, enabling && error == EPERM ? .denied : .failed) }
        }
        retryRecovery.remove(id)
        return finish(target.empty ? nil : target, .done)
    }

    private func forget(_ id: ProcIdentity) {
        if leases.removeValue(forKey: id) != nil { persist() }
    }

    @discardableResult
    private func persist() -> Bool {
        guard isOwner, !journalBlocked, !boot.isEmpty else { return false }
        let data = try? JSONEncoder().encode(Journal(boot: boot, leases: Array(leases.values)))
        let saved = data.map(store.save) ?? false
        if !saved && !needsSave { onIssue?(.unsaved) }
        needsSave = !saved
        return saved
    }
}
