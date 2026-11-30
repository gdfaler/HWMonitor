// Проверки ProcessGuard без XCTest (его нет без Xcode). Сигналы идут только своим дочерним /bin/sleep.
import Foundation
import Darwin

var failures = 0
func check(_ condition: Bool, _ what: String) {
    if !condition { failures += 1; print("FAIL: \(what)") }
}

final class Mock: ProcessBackend {
    var table: [pid_t: ProcState] = [:]
    var calls: [String] = []
    var error: Int32 = 0
    var onCall: (() -> Void)?
    func add(_ pid: pid_t, name: String = "app", uid: uid_t = 501, start: UInt64 = 1, stopped: Bool = false, background: Bool = false) -> ProcIdentity {
        let id = ProcIdentity(pid: pid, startSec: start, startUsec: 0)
        table[pid] = ProcState(identity: id, uid: uid, name: name, stopped: stopped, background: background)
        return id
    }
    func state(_ pid: pid_t) -> ProcState? { table[pid] }
    func pids() -> [pid_t] { Array(table.keys) }
    func setBackground(_ pid: pid_t, _ on: Bool) -> Int32 {
        onCall?(); calls.append("bg \(pid) \(on)")
        if error == 0 { table[pid]?.background = on }
        return error
    }
    func signal(_ pid: pid_t, _ sig: Int32) -> Int32 {
        onCall?(); calls.append("sig \(pid) \(sig)")
        if error == 0 { if sig == SIGSTOP { table[pid]?.stopped = true }; if sig == SIGCONT { table[pid]?.stopped = false } }
        return error
    }
}

final class Memory: JournalStore {
    var data: Data?
    var broken = false
    func load() -> Data? { data }
    func save(_ d: Data) -> Bool { if broken { return false }; data = d; return true }
}

func make(_ mock: Mock, _ store: Memory, boot: String = "b", owner: Bool = true) -> ProcessController {
    ProcessController(backend: mock, store: store, boot: boot, selfPid: 999, uid: 501, isOwner: owner)
}

// Защита и проверка личности
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let dock = m.add(10, name: "Dock"), me = m.add(999), other = m.add(11, uid: 0), a = m.add(12)
    check(c.throttle(dock, auto: false) == .protected, "Dock throttle")
    check(c.suspend(dock) == .protected, "Dock suspend")
    check(c.terminate(dock, force: true) == .protected, "Dock kill")
    check(c.throttle(me, auto: false) == .protected, "self")
    check(c.terminate(other, force: true) == .denied, "other user")
    check(c.terminate(ProcIdentity(pid: 0, startSec: 1, startUsec: 0), force: true) == .protected, "pid 0")
    check(c.terminate(ProcIdentity(pid: -1, startSec: 1, startUsec: 0), force: true) == .protected, "pid -1")
    _ = m.add(12, start: 2)    // pid достался другому процессу
    check(c.throttle(a, auto: true) == .mismatch, "reused throttle")
    check(c.suspend(a) == .mismatch, "reused suspend")
    check(c.terminate(a, force: true) == .mismatch, "reused kill")
    check(c.resume(a) == .mismatch, "reused resume")
    check(c.unthrottle(a) == .mismatch, "reused unthrottle")
    check(m.calls.isEmpty, "no syscalls for refused actions: \(m.calls)")
    check(c.terminate(ProcIdentity(pid: 77, startSec: 1, startUsec: 0), force: true) == .gone, "gone")
}
// Чужое состояние не берём под управление
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let bg = m.add(10, background: true), st = m.add(11, stopped: true)
    check(c.throttle(bg, auto: true) == .already, "already bg")
    check(c.suspend(st) == .already, "already stopped")
    c.restoreAll()
    check(m.calls.isEmpty && m.table[10]!.background && m.table[11]!.stopped, "foreign state untouched")
}
// Журнал пишется до вызова; без журнала не меняем; отказ вызова не оставляет записи
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let a = m.add(10)
    var journaled = false
    m.onCall = { journaled = s.data.map { String(data: $0, encoding: .utf8)!.contains("\"pid\":10") } ?? false }
    check(c.throttle(a, auto: true) == .done && journaled, "journal before syscall")
    m.onCall = nil
    c.release(a)
    s.broken = true
    m.calls = []
    check(c.throttle(a, auto: true) == .failed && m.calls.isEmpty && c.leases.isEmpty, "broken journal -> no change")
    s.broken = false
    m.error = EPERM
    check(c.throttle(a, auto: true) == .denied && c.leases.isEmpty, "EPERM leaves no lease")
}
// Неудачное восстановление не забывается
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let a = m.add(10)
    _ = c.throttle(a, auto: false); _ = c.suspend(a)
    m.error = EPERM
    c.restoreAll()
    check(c.leases[a]?.background == true && c.leases[a]?.suspended == true, "failed restore keeps lease")
    m.error = 0
    let next = make(m, s)
    next.recover()
    check(!m.table[10]!.background && !m.table[10]!.stopped && next.leases.isEmpty, "recover after crash")
}
// Восстановление после сбоя не трогает чужие процессы
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let a = m.add(10)
    _ = c.suspend(a)
    m.calls = []
    make(m, s, boot: "other").recover()
    check(m.calls.isEmpty, "other boot ignored")
    make(m, s, owner: false).recover()
    check(m.calls.isEmpty, "second instance ignored")
    check(make(m, s, owner: false).throttle(a, auto: false) == .denied, "second instance denied")
    _ = m.add(10, start: 5, stopped: true)
    make(m, s).recover()
    check(m.calls.isEmpty, "reused pid on recovery")
    s.data = Data("garbage".utf8)
    make(m, s).recover()
    s.data = Data(#"{"boot":"b","leases":[{"identity":{"pid":99999999999,"startSec":1,"startUsec":0},"background":true,"auto":true,"suspended":true}]}"#.utf8)
    make(m, s).recover()
    check(m.calls.isEmpty, "corrupt journal")
}
// Ручное замедление не снимается автоматикой как автоматическое
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let a = m.add(10)
    _ = c.throttle(a, auto: true)
    check(c.leases[a]?.auto == true, "auto flag")
    _ = c.throttle(a, auto: false)
    check(c.leases[a]?.auto == false, "manual takes over")
    m.table[10]!.background = false    // отменил кто-то другой
    c.prune()
    check(c.leases.isEmpty, "prune external undo")
    m.table[10] = nil
}
// Унаследованный фоновый режим
do {
    let m = Mock(), s = Memory(), c = make(m, s)
    let a = m.add(10)
    _ = c.throttle(a, auto: true)
    let child = m.add(11, start: 2, background: true), grandchild = m.add(12, start: 3, background: true)
    let stranger = m.add(13, start: 2, background: true)
    m.table[11]!.parent = 10; m.table[12]!.parent = 11
    c.release(a)
    check(!m.table[11]!.background && !m.table[12]!.background, "descendants released with parent")
    check(m.table[13]!.background && c.leases.isEmpty, "stranger untouched")
    c.adopt(stranger, auto: true, since: Date())
    check(c.leases.isEmpty, "adopt: older than throttle is not ours")
    c.adopt(stranger, auto: true, since: Date(timeIntervalSince1970: 0))
    check(c.leases[stranger]?.background == true, "adopt: born after throttle")
    _ = (child, grandchild)
}
// Настоящий потомок замедленного процесса
do {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 1; sleep 30 & echo $!; wait"]
    let out = Pipe(); p.standardOutput = out
    try! p.run()
    let backend = SystemProcessBackend()
    let c = ProcessController(backend: backend, store: Memory(), boot: "real")
    usleep(200_000)
    let id = backend.state(p.processIdentifier)!.identity
    check(c.throttle(id, auto: false) == .done, "throttle shell")
    let line = String(data: out.fileHandleForReading.availableData, encoding: .utf8)!
    let child = pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines))!
    usleep(200_000)
    check(backend.state(child)?.background == true, "child inherits background")
    c.restoreAll()
    check(backend.state(child)?.background == false, "inherited child restored")
    check(c.leases.isEmpty, "no leases left")
    kill(child, SIGKILL); p.terminate()
}
// Настоящие вызовы на своём дочернем процессе
do {
    func child() -> Process {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]; try! p.run(); return p
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hwmon-test-\(getpid()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let backend = SystemProcessBackend()
    func controller() -> ProcessController {
        ProcessController(backend: backend, store: FileJournalStore(url: url), boot: "real")
    }
    let p = child(); defer { p.terminate() }
    let pid = p.processIdentifier
    usleep(200_000)
    let id = backend.state(pid)!.identity
    let first = controller()
    check(first.throttle(id, auto: true) == .done, "real throttle")
    check(backend.state(pid)!.background, "real bg flag visible")
    first.prune()
    check(first.leases[id]?.background == true, "prune keeps live lease")
    check(first.suspend(id) == .done, "real suspend")
    first.prune()
    check(first.leases[id]?.suspended == true, "prune right after SIGSTOP")
    // «Падение»: новый контроллер читает журнал с диска
    controller().recover()
    usleep(200_000)
    check(!backend.state(pid)!.background && !backend.state(pid)!.stopped, "real recover")
    // Фоновый режим, выставленный не нами, остаётся
    setpriority(PRIO_DARWIN_PROCESS, id_t(pid), PRIO_DARWIN_BG)
    let second = controller()
    check(second.throttle(id, auto: true) == .already, "real external bg")
    second.restoreAll()
    check(backend.state(pid)!.background, "external bg preserved")
    check(second.suspend(id) == .done && second.terminate(id, force: false) == .done, "quit suspended")
    p.waitUntilExit()
    check(backend.state(pid) == nil, "terminated")
}

print(failures == 0 ? "OK" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
