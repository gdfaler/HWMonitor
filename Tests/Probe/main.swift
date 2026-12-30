import Darwin
// Non-invasive sampler smoke test. Never creates a ProcessController or changes power settings.
import Foundation

if CommandLine.arguments.contains("--gpu") {
    var gpu = GraphicsTime()
    let initial = GraphicsTime.read()
    _ = gpu.update(initial, at: ProcessInfo.processInfo.systemUptime)
    Thread.sleep(forTimeInterval: 1.25)
    let clients = GraphicsTime.read()
    let rates = gpu.update(clients, at: ProcessInfo.processInfo.systemUptime)
    print("GPU clients=\(clients.count), measured processes=\(rates.count), WindowServer=\(clients.first { $0.name == "WindowServer" }.flatMap { rates[$0.pid] } as Any)")
    guard !rates.isEmpty, rates.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else { exit(1) }
    exit(0)
}
let topology = CPUTopology.read()
let sampler = Sampler(topology: topology)
let clock = ProcessInfo.processInfo
var cpuSeen = false
var memorySeen = false
var processesSeen = false
var first = 0.0
var count = 0
var previous = 0.0
let idle = CommandLine.arguments.contains("--idle")
let watchdog = CommandLine.arguments.contains("--watchdog")
let needed = idle ? 7 : 5
var shortChecks = 0
var scans = 0
var hotStarted = 0.0
var resumed = false
var parked = false

func usage() -> (Double, Double) {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    let seconds = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec)
    let fraction = Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    return (seconds + fraction, Double(u.ru_maxrss) / 1_048_576)
}

sampler.onThermalCheck = { _ in shortChecks += 1 }
sampler.onProcesses = { rows in
    scans += 1
    processesSeen = processesSeen || rows.contains { $0.pid == getpid() }
    if watchdog {
        guard hotStarted > 0, !parked else { print("Unexpected process scan"); exit(1) }
        if scans >= 2 {
            resumed = clock.systemUptime - hotStarted < 2.8
            parked = true
            sampler.setDemand(SamplingDemand(automatic: true, idle: true))
        }
    }
}
sampler.onSnapshot = { s in
    count += 1
    let time = clock.systemUptime
    if count == 1 {
        first = time
        previous = usage().0
    }
    cpuSeen = cpuSeen || (s.hasCPULoad && !s.cores.isEmpty && (0...1).contains(s.cpuTotal))
    memorySeen = memorySeen || s.mem.used > 0
    if watchdog {
        if time - first > 4.5 && hotStarted == 0 {
            hotStarted = time
            sampler.setDemand(SamplingDemand(automatic: true, nearThreshold: true, idle: true))
        } else if time - first >= 10 && parked {
            print("watchdog full=\(count) thermal=\(shortChecks) scans=\(scans) fresh=\(resumed)")
            guard count + shortChecks >= 10, resumed, processesSeen, scans == 2 else { exit(1) }
            exit(0)
        }
        return
    }
    if count >= needed {
        let u = usage()
        let duration = time - first
        print(
            "samples=\(count) seconds=\(duration) cores=\(s.cores.count) CPU=\(cpuSeen) memory=\(memorySeen) GPU=\(s.gpu.utilization != nil) battery=\(s.battery != nil) SMC=\(s.smcAvailable) IOReport=\(s.frequencyAvailable) processList=\(processesSeen)"
        )
        print(String(format: "sampler CPU %.3f%% peak RSS %.1f MiB", 100 * (u.0 - previous) / duration, u.1))
        guard cpuSeen, memorySeen, (idle ? scans == 0 : processesSeen), duration >= (idle ? 28 : 3.5) else { exit(1) }
        exit(0)
    }
}
sampler.setDemand(SamplingDemand(showProcesses: !idle && !watchdog, automatic: !idle, idle: idle || watchdog))
sampler.start(interval: idle ? 1 : 5)
DispatchQueue.main.asyncAfter(deadline: .now() + 55) {
    print("Sampler timeout")
    exit(1)
}
dispatchMain()
