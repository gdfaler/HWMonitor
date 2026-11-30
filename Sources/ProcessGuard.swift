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
    var empty: Bool { !background && !suspended }
}

private struct Journal: Codable {
    var boot: String
    var leases: [Lease]
}

protocol JournalStore {
    func load() -> Data?
    func save(_ data: Data) -> Bool
}

struct FileJournalStore: JournalStore {
    let url: URL
    func load() -> Data? { try? Data(contentsOf: url) }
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
    private let selfPid: pid_t
    private let uid: uid_t
    /// false — журналом владеет другой запущенный экземпляр, и этот ничего не меняет.
    let isOwner: Bool
    private(set) var leases: [ProcIdentity: Lease] = [:]

    init(backend: ProcessBackend, store: JournalStore, boot: String, selfPid: pid_t = getpid(),
         uid: uid_t = getuid(), isOwner: Bool = true) {
        self.backend = backend
        self.store = store
        self.boot = boot
        self.selfPid = selfPid
        self.uid = uid
        self.isOwner = isOwner
    }

    /// Возвращает как было всё, что не успел вернуть прошлый запуск.
    func recover() {
        guard isOwner, let data = store.load(),
              let journal = try? JSONDecoder().decode(Journal.self, from: data),
              journal.boot == boot else { return }    // после перезагрузки прежних процессов нет
        for lease in journal.leases { leases[lease.identity] = lease }
        restoreAll()
    }

    /// Проверка перед любым действием: тот же процесс, свой, не системный.
    func validate(_ id: ProcIdentity) -> ActionResult? {
        guard isOwner else { return .denied }
        guard id.pid > 1, id.pid != selfPid else { return .protected }
        guard let state = backend.state(id.pid) else { return .gone }
        guard state.identity == id else { return .mismatch }
        guard state.uid == uid else { return .denied }
        guard !Self.protectedNames.contains(state.name) else { return .protected }
        return nil
    }

    func throttle(_ id: ProcIdentity, auto: Bool) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        guard let state = backend.state(id.pid) else { return .gone }
        let old = leases[id]
        if old?.background == true, state.background {
            // Ручное замедление поверх автоматического: теперь это решение пользователя.
            if !auto, old?.auto == true {
                leases[id]?.auto = false
                persist()
            }
            return .already
        }
        // Фоновым его сделал не монитор — значит, и возвращать не нам.
        if state.background { return .already }
        var lease = old ?? Lease(identity: id)
        lease.background = true
        lease.auto = auto
        return change(lease, previous: old) { backend.setBackground(id.pid, true) }
    }

    func suspend(_ id: ProcIdentity) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        guard let state = backend.state(id.pid) else { return .gone }
        if state.stopped { return .already }
        let old = leases[id]
        var lease = old ?? Lease(identity: id)
        lease.suspended = true
        return change(lease, previous: old) { backend.signal(id.pid, SIGSTOP) }
    }

    /// Дочерние процессы рождаются уже в фоновом режиме родителя. Без записи в журнале их никто не вернёт.
    func adoptDescendants() {
        guard isOwner, leases.values.contains(where: \.background) else { return }
        let states = backend.pids().compactMap { backend.state($0) }.filter { $0.background && $0.uid == uid }
        var added = true
        var changed = false
        while added {    // внуки находятся на следующем круге
            added = false
            let slowed = Dictionary(leases.values.filter(\.background).map { ($0.identity.pid, $0) }, uniquingKeysWith: { a, _ in a })
            for state in states where leases[state.identity]?.background != true {
                guard let parent = slowed[state.parent], backend.state(state.parent)?.identity == parent.identity else { continue }
                inherit(state.identity, auto: parent.auto, from: parent.identity)
                added = true
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Процесс замедленного приложения, запущенный после замедления: фоновый режим он получил от нас,
    /// даже если его родитель уже завершился.
    func adopt(_ id: ProcIdentity, auto: Bool, since: Date) {
        guard validate(id) == nil, leases[id]?.background != true, backend.state(id.pid)?.background == true,
              Double(id.startSec) + Double(id.startUsec) / 1e6 >= since.timeIntervalSince1970 else { return }
        inherit(id, auto: auto, from: nil)
        persist()
    }

    private func inherit(_ id: ProcIdentity, auto: Bool, from parent: ProcIdentity?) {
        var lease = leases[id] ?? Lease(identity: id)
        lease.background = true
        lease.auto = auto
        lease.parent = parent
        leases[id] = lease
    }

    private func children(of id: ProcIdentity) -> [ProcIdentity] {
        leases.values.filter { $0.parent == id && $0.background }.map(\.identity)
    }

    /// Явная просьба пользователя вернуть обычный приоритет.
    func unthrottle(_ id: ProcIdentity) -> ActionResult {
        adoptDescendants()
        let inherited = children(of: id)
        let result = undo(id) { lease in
            let error = backend.setBackground(id.pid, false)
            if error == 0 { lease.background = false; lease.auto = false }
            return error
        }
        for child in inherited { release(child) }
        return result
    }

    func resume(_ id: ProcIdentity) -> ActionResult {
        undo(id) { lease in
            let error = backend.signal(id.pid, SIGCONT)
            if error == 0 { lease.suspended = false }
            return error
        }
    }

    func terminate(_ id: ProcIdentity, force: Bool) -> ActionResult {
        if let refusal = validate(id) { return refusal }
        let error = backend.signal(id.pid, force ? SIGKILL : SIGTERM)
        guard error == 0 else { return error == ESRCH ? .gone : .failed }
        // Приостановленный процесс не обработает SIGTERM, пока его не разбудить.
        if !force, leases[id]?.suspended == true { _ = resume(id) }
        return .done
    }

    /// Снимает только то, что замедлил сам монитор, и только если это ещё в силе.
    @discardableResult
    func release(_ id: ProcIdentity) -> ActionResult {
        adoptDescendants()
        for child in children(of: id) { release(child) }
        guard var lease = leases[id], lease.background else { return .already }
        guard let state = backend.state(id.pid), state.identity == id else {
            forget(id)
            return .gone
        }
        if state.background {
            let error = backend.setBackground(id.pid, false)
            if error != 0 { return .failed }    // запись остаётся: попробуем ещё раз
        }
        lease.background = false
        lease.auto = false
        keep(lease)
        return .done
    }

    /// Возвращает всё, что менял монитор. Неудачные записи остаются в журнале.
    func restoreAll() {
        guard isOwner else { return }
        adoptDescendants()
        for id in Array(leases.keys) {
            release(id)
            guard var lease = leases[id], lease.suspended else { continue }
            guard let state = backend.state(id.pid), state.identity == id else {
                forget(id)
                continue
            }
            if state.stopped, backend.signal(id.pid, SIGCONT) != 0 { continue }
            lease.suspended = false
            keep(lease)
        }
        persist()
    }

    /// Забывает завершившиеся процессы и изменения, которые уже отменил кто-то другой.
    func prune() {
        adoptDescendants()    // пока родители ещё не вычеркнуты
        var changed = false
        for (id, old) in leases {
            var lease = old
            if let state = backend.state(id.pid), state.identity == id {
                if !state.background { lease.background = false; lease.auto = false }
                if !state.stopped { lease.suspended = false }
            } else {
                lease.background = false
                lease.suspended = false
            }
            if lease != old {
                leases[id] = lease.empty ? nil : lease
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Будит только то, что приостановил сам монитор.
    func resumeOwn(_ id: ProcIdentity) {
        if leases[id]?.suspended == true { _ = resume(id) }
    }

    // MARK: Журнал

    private func change(_ lease: Lease, previous: Lease?, _ call: () -> Int32) -> ActionResult {
        leases[lease.identity] = lease
        // Без записи в журнале изменение нечем будет откатить — тогда не меняем.
        guard persist() else {
            leases[lease.identity] = previous
            return .failed
        }
        let error = call()
        guard error == 0 else {
            leases[lease.identity] = previous
            persist()
            return error == ESRCH ? .gone : error == EPERM ? .denied : .failed
        }
        return .done
    }

    private func undo(_ id: ProcIdentity, _ call: (inout Lease) -> Int32) -> ActionResult {
        guard isOwner else { return .denied }
        guard id.pid > 1, id.pid != selfPid else { return .protected }
        guard let state = backend.state(id.pid) else { forget(id); return .gone }
        guard state.identity == id else { forget(id); return .mismatch }
        guard state.uid == uid else { return .denied }
        var lease = leases[id] ?? Lease(identity: id)
        let error = call(&lease)
        guard error == 0 else { return error == ESRCH ? .gone : error == EPERM ? .denied : .failed }
        keep(lease)
        return .done
    }

    private func keep(_ lease: Lease) {
        leases[lease.identity] = lease.empty ? nil : lease
        persist()
    }

    private func forget(_ id: ProcIdentity) {
        if leases.removeValue(forKey: id) != nil { persist() }
    }

    @discardableResult
    private func persist() -> Bool {
        guard let data = try? JSONEncoder().encode(Journal(boot: boot, leases: Array(leases.values))) else { return false }
        return store.save(data)
    }
}
