# HWMonitor

Watch temperatures, per-core frequencies and power draw on an Apple silicon Mac. When the chip gets hot, HWMonitor can lower the priority of busy background apps. Monitoring works without administrator access.

**[Download for Mac](https://github.com/gdfaler/HWMonitor/releases/latest)** · [Build from source](#build-and-install) · [How cooling works](#how-cooling-works-on-a-fanless-mac) · [Data sources](#where-the-data-comes-from) · [Limitations](#limitations)

Apple silicon · macOS 14 or later · Swift · English and Russian · [MIT](LICENSE)

> The screenshots below show the previous interface. Version 1.2 adds per-process graphs and Diagnostics.

![Overview](docs/screenshots/overview.png)

> The interface is in English and Russian. It follows the system language. You can also pick one in Settings → Monitor → Language.

## Features

- **Temperatures** — live SMC sensors (115 on the tested M5), grouped into Super and Efficiency cores, GPU, battery, SSD, Wi‑Fi, power controllers and more, with min/max since launch.
- **CPU** — load and current frequency of every core, average cluster frequency, history.
- **GPU, memory, disk, network** — GPU load and power, memory breakdown and pressure, swap, free space, disk throughput and traffic.
- **Power** — system and chip power in watts; battery charge, health and cycle count; charger.
- **Thermal state** — thermal pressure reported by macOS, separately from sensor temperatures.
- **Processes** — CPU, GPU time, memory, estimated power and share of time on performance cores. Expand an app to see its processes and PIDs. Select a row to inspect trends, sample averages and peaks over 1, 5 or 15 minutes. Your own apps can be slowed down, paused or quit.
- **Auto-cooling** — gradually lowers scheduling priority for busy apps. macOS chooses the cores.
- **Low Power Mode** for battery and charger, keep-awake, three presets.
- **Menu bar** — choose up to four readings in display order and an optional CPU trace. Normal readings use the system menu appearance. Heat warnings use a triangle with optional color. Click for presets and a summary.
- **History** — view 5 minutes to 7 days, compare two recordings and export recording summaries as CSV. Battery discharge is integrated over observed intervals only.

| | |
|---|---|
| ![CPU](docs/screenshots/cpu.png) | ![Sensors](docs/screenshots/sensors.png) |

## Reading the new counters

- **GPU** shows GPU time divided by elapsed wall time. The optional IOAccelerator client counters can overlap and may be missing, particularly for new processes. A dash indicates insufficient data. Device utilization and client times measure different things. WindowServer composites many apps, so assigning all its work to the frontmost app would be misleading.
- **Diagnostics** ranks reported app energy and load lasting at least 10 seconds (25% of one CPU core or 10% GPU time). Estimates use sampled intervals up to ten seconds. Energy and durations are grouped by display name. The rankings cover the last 15 minutes. An episode crossing the boundary counts once, with only the overlapping time and energy included. Start a recording for continuous background sampling.
- **Heat events** track thermal pressure, the configured threshold and rises of at least 8 °C between adjacent samples near that threshold. Each event can show the busiest processes sampled within six seconds of the peak. This is a temporal association. The possible-throttling list requires thermal pressure, at least 70% P-cluster utilization and a frequency at least 10% below the highest DVFS entry. The duration spans observed samples. Sleep gaps split episodes.
- **Memory** estimates available space as free RAM plus potentially reclaimable file cache. Look at memory pressure alongside this value. A growth warning requires rising minute medians over five continuous minutes, at least 4 MiB per step and an overall rise of at least 256 MiB and 20%. Caching can also trigger it. The app takes no action on these warnings. Swap history starts when this version first records a reading.
- **Privacy**. Recent process graphs, 24 heat events and 24 possible-throttling events stay in memory. The seven-day archive only adds total swap usage. Saved manual recordings retain their existing app-energy summaries.

## How cooling works on a fanless Mac

A fanless MacBook Air sheds heat through its chassis. To reduce the heat it generates, HWMonitor gives selected processes background priority with `setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG)`. The processes keep running. macOS decides which cores to use, and background jobs may take longer to finish.

In one four-thread test on a MacBook Air M5, the chip reached 92–101 °C. With background priority enabled it settled at 48–51 °C while the load continued at 300–380% CPU. Results depend on the workload and Mac.

Automatic cooling is off by default. When enabled it checks chip temperature and macOS thermal pressure every second, independently of the visible charts. Above the configured threshold (85 °C by default), the app can limit one eligible group after two seconds, two after six seconds and three after twelve seconds. Rapid heating under load can advance the second step. A reading 10 °C over the threshold or severe thermal pressure enables up to three at once. Actions run on the next process update. Thermal pressure is an optional additional input. A missing temperature alone never triggers cooling.

Open **Cooling** to change the CPU threshold or assign per-app rules. Match the exact display name shown in Processes, ignoring case. Apps sharing a name share a rule. Exclusions and foreground protection take precedence. “Ask first” requires an explicit approval in Cooling. Recordings continue at one full sample per second with the window closed.

Priority returns when the app is brought to the foreground with protection enabled, or when load stays low for six seconds after cooling by 10 °C. Restorations are spaced by at least three seconds during normal cooldown. Turning cooling off releases automatic changes. Failures are retained for retry. Manual changes use separate ownership.

The journal records PID, launch time, boot identity and the time priority was changed. On exit or the next launch after a crash, the monitor tries to undo its own changes. Failed lookups retain the record until the process exits or its identity can be checked again. Each action writes its intent before the system call and its result afterward. An interrupted write with an unknown outcome requires manual review in Processes. An unreadable journal disables process controls and is left intact. Already-background children that predate a change are excluded. Inheritance is inferred from parent lineage and birth time. macOS offers no atomic PID-and-start-time control operation, so races and changes by other programs cannot be completely ruled out. Quit older versions before launching this build.

Profiles apply local preferences only after reading back the requested Low Power Mode. If macOS applies only part of a change, HWMonitor attempts rollback and reports the result. System authorization can still be required for rollback.

## Local data

The live ring holds 920 samples. SQLite history is enabled by default in Settings and stores minute aggregates under `~/Library/Application Support/local.hwmonitor/history.sqlite`. Old minutes are pruned hourly during collection. Longer views aggregate data to roughly 120 chart points. The active minute is saved on rollover and normal quit. Sleep gaps over 10 seconds are excluded from energy integration.

Only manual recordings store app names and estimated per-app energy. The last 30 recording summaries are retained independently of the seven-day history. Closing the window continues recording. Stop to save, or quit normally. CSV includes numeric session summaries and UTC timestamps. Use **History → Clear history and recordings** to delete saved data.

CPU power from IOReport, GPU power, the PHPS chip estimate and total system power are distinct readings. Per-process energy figures may be incomplete. The P-core percentage gap compares observed frequency with the highest DVFS entry during thermal pressure at ≥70% P-core load. This is not a measurement of lost throughput.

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

The [build script](build.sh) compiles the Swift sources, assembles the app and signs it locally. It uses a custom `icon.png` from the project root if present. To start at login, move the app to Applications and enable the option in Settings → Monitor. The version and build number come from `VERSION`. Quit older copies before launching the new build.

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

Start with [Sampler.swift](Sources/Sampler.swift) for telemetry, [Model.swift](Sources/Model.swift) for app state and [ProcessGuard.swift](Sources/ProcessGuard.swift) for process recovery.

| File | Contents |
|---|---|
| `SMC.swift`, `Sensors.swift` | SMC access, sensor discovery and grouping |
| `IOReport.swift`, `Bridge.h` | core frequencies and GPU power via IOReport |
| `Probes.swift` | CPU, memory, GPU, disk, network, battery, thermal state |
| `Processes.swift` | process list and per-process load |
| `ProcessGuard.swift` | every change to other processes: identity checks, protected list, recovery journal |
| `Controls.swift` | Low Power Mode, keep-awake, notifications, launch at login |
| `Localization.swift` | interface language: `tr("English", "Русский")` for every UI string |
| `Sampler.swift`, `Samples.swift`, `SamplingDemand.swift` | telemetry and process queues, metric snapshots |
| `Cooling.swift`, `PowerSettings.swift` | cooling policy, rules and verified power transitions |
| `Diagnostics.swift`, `DiagnosticsView.swift`, `ProcessHistory.swift`, `ProcessInspector.swift` | recent load, heat events and process graphs |
| `History.swift` | ring buffer, SQLite archive, sessions and CSV |
| `Model.swift`, `Settings.swift`, `ProcessStore.swift` | UI coordination, preferences, process state |
| `App.swift`, `Views*.swift`, `Charts.swift`, `Theme.swift`, `ProcessTable.swift`, `StatusController.swift` | user interface |

- `./Tests/run.sh` checks process control, power transitions, cooling, persistence and CSV. Signals go only to its own child processes. In restricted environments, `HWMON_ALLOW_RESTRICTED_TESTS=1 ./Tests/run.sh` allows explicit skips only when priority control returns EPERM. CI runs in strict mode.
- `./Tests/probe.sh` and `./Tests/probe.sh --idle` exercise the sampler without a GUI or process controls. The reported CPU and peak RSS apply to the probe alone.
- In the macOS 27 SDK, `@State` became a macro whose plugin ships only with Xcode, so the code uses the `@Local` wrapper from `Theme.swift` instead.
- `./Tests/probe.sh --watchdog` checks background sampling, resuming the process counters with a fresh baseline and parking them again. It does not change process priority.
- With adaptive polling enabled, an idle monitor takes a full sample every five seconds. Automatic cooling keeps checking temperature and pressure once per second. Within 10 °C of the configured limit or on thermal pressure, that same tick also reads power, GPU and battery. Recordings and active cooling retain full sampling.
- The process sampler sleeps unless needed for a visible list, memory, diagnostics, monitoring an action, recording, a short heat-event capture or approaching an automatic cooling threshold. It rechecks counters after 0.9 seconds on resume. The system-wide `ps` fallback runs only for Overview, Processes, Diagnostics and the open menu. It normally refreshes every third process scan. The table marks cached CPU and memory with ≈. Process history and heat rankings use fresh readings, including independent GPU measurements. Missing readings appear as dashes. Run `./Tests/probe.sh --gpu` to check client counters on supported hardware.
- The Sensors page reads every temperature each tick. Other pages refresh secondary sensors every fifth tick. In adaptive idle mode they are included in the five-second full sample.
- `HWMonitor --background` starts the app without its window (the same happens at login).
- Layout snapshots: the app saves a PNG of each section and quits.

```bash
mkdir -p /tmp/shots
HWMON_SNAPSHOT_DIR=/tmp/shots HWMON_SNAPSHOT_PAGES=overview,cpu HWMON_SNAPSHOT_DELAY=30 ./HWMonitor.app/Contents/MacOS/HWMonitor
```

`HWMON_APPEARANCE=dark` takes the snapshots in dark mode.

## Continuous integration

The [macOS workflow](.github/workflows/macos.yml) checks branch pushes, pull requests, version tags and manual runs on Apple Silicon macOS 15 and 26. It has read-only repository access. Run the same checks locally with Xcode selected and Python 3 available.

```bash
./Tests/run.sh
./Tests/check-localization.sh
./Tests/probe.sh --watchdog
./Tests/check-build.sh
```

The localization test uses the Swift parser from Xcode to check both arguments of each `tr` call and compare interpolation expressions. GPU client counters and hardware-specific sensors require separate checks on a physical Mac.

The build test uses a temporary directory. It checks the extracted ZIP, including its name, app identity, version, executable, architecture, local signature and language resources. It also exercises rejection of an unrelated app. To keep a verified ZIP and SHA-256 checksum, pass a new directory to `./Tests/check-build.sh`. To check a candidate file before publishing, run `python3 Tests/verify-package.py HWMonitor-1.2.1-arm64.zip` using the version in `VERSION`.

On a tag push, the tag must match `v<version>`. Manual and tag runs keep the macOS 26 archive and checksum for seven days. The workflow never publishes a release. For manual releases, verify the uploaded asset against the checksum of the exact CI build.

## License

[MIT](LICENSE)
