# HWMonitor

Watch temperatures, per-core frequencies and power draw on an Apple silicon Mac. When the chip gets hot, HWMonitor can lower the priority of busy background apps. Monitoring works without administrator access.

**[Download for Mac](https://github.com/gdfaler/HWMonitor/releases/latest)** · [Build from source](#build-and-install) · [How cooling works](#how-cooling-works-on-a-fanless-mac) · [Data sources](#where-the-data-comes-from) · [Limitations](#limitations)

Apple silicon · macOS 14 or later · Swift · English and Russian · [MIT](LICENSE)

![Overview](docs/screenshots/overview.png)

> The interface is in English and Russian. It follows the system language; you can also pick one in Controls → Monitor → Language.

## Features

- **Temperatures** — live SMC sensors (115 on the tested M5), grouped into Super and Efficiency cores, GPU, battery, SSD, Wi‑Fi, power controllers and more, with min/max since launch.
- **CPU** — load and current frequency of every core, average cluster frequency, history.
- **GPU, memory, disk, network** — GPU load and power, memory breakdown and pressure, swap, free space, disk throughput and traffic.
- **Power** — system and chip power in watts; battery charge, health and cycle count; charger.
- **Thermal state** — the macOS thermal pressure level, so you can see when the system starts throttling.
- **Processes** — CPU, memory, power draw and share of time on performance cores, grouped by app. Your own apps can be slowed down, paused or quit.
- **Auto-cooling** — when the chip overheats, HWMonitor lowers the priority of busy background apps.
- **Low Power Mode** for battery and charger, keep-awake, three presets.
- **Menu bar** — temperature and load, with a summary on click. Close the window and the monitor keeps running.

| | |
|---|---|
| ![CPU](docs/screenshots/cpu.png) | ![Sensors](docs/screenshots/sensors.png) |

## How cooling works on a fanless Mac

A fanless MacBook Air sheds heat through its chassis. To reduce the heat it generates, HWMonitor gives selected processes background priority with `setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG)`. The processes keep running. macOS decides which cores to use, and background jobs may take longer to finish.

In one four-thread test on a MacBook Air M5, the chip reached 92–101 °C. With background priority enabled it settled at 48–51 °C while the load continued at 300–380% CPU. Results depend on the workload and Mac.

Auto-cooling keeps at most three of the heaviest background apps slowed down at a time. It acts when the chip stays above the threshold for two samples in a row, or immediately if it is 10 °C or more above it. Priority is restored when the app has finished its heavy work and the chip has cooled down, or when you switch to that app. By default the frontmost app is left alone (this can be turned off); system processes and the interface components (Dock, Finder, WindowServer and the like) are never touched.

On exit (including `SIGTERM`) the monitor restores normal priority to every process it slowed down and resumes the ones it paused; what was already slowed or paused by something else is left as is. Each change is journalled before it is made, so after a crash or `SIGKILL` it is undone on the next launch — until then it stays in effect. Processes are identified by PID and start time, so a reused PID is never touched.

![Controls](docs/screenshots/controls.png)

## Build and install

**Use a release.** Download the arm64 ZIP from [Releases](https://github.com/gdfaler/HWMonitor/releases/latest), extract `HWMonitor.app` and drag it to Applications. The app is locally signed and has no Apple notarization. If macOS blocks a trusted copy, use **System Settings → Privacy & Security → Open Anyway** after the first launch attempt.

**Build the current source.** Install Apple's Command Line Tools with `xcode-select --install` if needed. The release and the current source may differ.

```sh
git clone https://github.com/gdfaler/HWMonitor.git
cd HWMonitor
./build.sh
open HWMonitor.app
```

The [build script](build.sh) compiles the Swift sources, assembles the app and signs it locally. It uses a custom `icon.png` from the project root if present. To start at login, move the app to Applications and enable the option in Controls.

**First check.** Open Overview, then Sensors to see which readings your Mac exposes. Close the main window and click the temperature in the menu bar to bring up the summary.

## Where the data comes from

Everything is read without administrator privileges.

| Data | Source |
|---|---|
| Temperatures, power rails, fans | SMC (`AppleSMC` user client) |
| Core frequencies, GPU power | IOReport (private `libIOReport`) and DVFS tables from `pmgr` |
| Core load | `host_processor_info` |
| Memory | `host_statistics64`, `vm.swapusage` |
| GPU | `PerformanceStatistics` of `IOAccelerator` |
| Disk and network | `IOBlockStorageDriver`, `getifaddrs` |
| Battery | `AppleSmartBattery` in the IORegistry |
| Thermal pressure | the `com.apple.system.thermalpressurelevel` notification |
| Processes | `libproc` for your own, `ps` for system ones |

Low Power Mode is switched via `pmset`; macOS shows its standard administrator password prompt for that.

## Limitations

- Tested on a MacBook Air M5 with macOS 27. Sensor availability varies by model.
- Uses undocumented interfaces (SMC, IOReport, `responsibility_get_pid_responsible_for_pid`). Not suitable for the App Store and may break in future macOS versions.
- Apple does not document what SMC keys mean. Sensor groups were mapped on an M5 with a load test; on M1–M4 the keys are named differently, and some sensors may end up under "Other sensors". The chip power estimate is inferred from the same test.
- On Macs that have fans, fan speeds are only displayed — there is no fan control. The fan display has not been tested on real fans.
- System processes can't be controlled without root; they are only shown.

## Development

The implementation lives in [Sources](Sources/). Start with [Model.swift](Sources/Model.swift) for sampling and [ProcessGuard.swift](Sources/ProcessGuard.swift) for how process state is restored.

| File | Contents |
|---|---|
| `SMC.swift`, `Sensors.swift` | SMC access, sensor discovery and grouping |
| `IOReport.swift`, `Bridge.h` | core frequencies and GPU power via IOReport |
| `Probes.swift` | CPU, memory, GPU, disk, network, battery, thermal state |
| `Processes.swift` | process list and per-process load |
| `ProcessGuard.swift` | every change to other processes: identity checks, protected list, recovery journal |
| `Controls.swift` | Low Power Mode, keep-awake, notifications, launch at login |
| `Localization.swift` | interface language: `tr("English", "Русский")` for every UI string |
| `Model.swift` | background sampling, history, auto-cooling, settings |
| `App.swift`, `Views*.swift`, `Charts.swift`, `Theme.swift` | user interface |

- `./Tests/run.sh` tests process control; signals go only to its own child processes.
- In the macOS 27 SDK, `@State` became a macro whose plugin ships only with Xcode, so the code uses the `@Local` wrapper from `Theme.swift` instead.
- The monitor is frugal: the full sensor set is read only on the Sensors page, processes only while someone looks at them or auto-cooling is on, and charts are not recomputed while the window is hidden.
- `./HWMonitor.app/Contents/MacOS/HWMonitor --background` starts the app without its window (the same happens at login).
- Layout snapshots: the app saves a PNG of each section and quits.

```bash
HWMON_SNAPSHOT_DIR=/tmp/shots HWMON_SNAPSHOT_PAGES=overview,cpu HWMON_SNAPSHOT_DELAY=30 ./HWMonitor.app/Contents/MacOS/HWMonitor
```

`HWMON_APPEARANCE=dark` takes the snapshots in dark mode.

## License

[MIT](LICENSE)
