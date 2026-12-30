import SwiftUI

// Цвет закреплён за сущностью: быстрые ядра — синий, экономичные — оранжевый, GPU — бирюзовый.
private let pColor = Palette.blue
private let eColor = Palette.orange
private let gpuColor = Palette.aqua

private func pctAxis(_ v: Double) -> String { "\(Int(v))%" }
private func tempAxis(_ v: Double) -> String { "\(Int(v))°" }
private func wattAxis(_ v: Double) -> String { fmtNumber(v, digits: 0) + tr(" W", " Вт") }

private let pctScale = ChartScale.fixed(0...100, ticks: [0, 25, 50, 75, 100])
private let tempScale = ChartScale.fixed(20...110, ticks: [25, 50, 75, 100])

private func memoryScale(_ total: UInt64) -> ChartScale {
    let gb = max(1, Double(total) / 1_073_741_824)
    return .fixed(0...gb, ticks: (0...4).map { gb * Double($0) / 4 })
}

/// Положение температуры на шкале 20–110°.
private func tempFraction(_ t: Double) -> Double { (t - 20) / 90 }

// MARK: - Обзор

struct ThermalBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.snap
        let severity = thermalSeverity(s.thermalLevel)
        Card {
            HStack(spacing: 12) {
                Image(systemName: severity.icon).font(.title).foregroundStyle(severity.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Thermal state: \(thermalTitle(s.thermalLevel))", "Тепловое состояние: \(thermalTitle(s.thermalLevel))"))
                        .font(.headline).foregroundStyle(Palette.ink)
                    Text(thermalDetail(s.thermalLevel)).font(.callout).foregroundStyle(Palette.ink2)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(coolingLine(s)).font(.callout).foregroundStyle(Palette.ink2)
                    Text(modeLine(s)).font(.caption).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func coolingLine(_ s: Snapshot) -> String {
        if s.fanCount == 0 { return tr("Passive cooling", "Пассивное охлаждение") }
        if s.fans.isEmpty { return tr("Fan data unavailable", "Нет данных о вентиляторах") }
        return s.fans.map { tr("Fan \($0.id + 1): \(Int($0.rpm)) rpm", "Вентилятор \($0.id + 1): \(Int($0.rpm)) об/мин") }.joined(separator: " · ")
    }

    private func modeLine(_ s: Snapshot) -> String {
        var parts: [String] = [s.lowPower ? tr("Low Power Mode on", "Энергосбережение включено") : tr("Full performance", "Полная мощность")]
        let slowed = model.processes.throttledCount
        if slowed > 0 { parts.append(tr("slowed processes: \(slowed)", "замедлено процессов: \(slowed)")) }
        if model.settings.autoCool { parts.append(tr("auto-cooling from \(Int(model.settings.coolThreshold))°", "автоохлаждение с \(Int(model.settings.coolThreshold))°")) }
        return parts.joined(separator: " · ")
    }
}

struct WindowPicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Picker(tr("Period", "Период"), selection: $model.settings.windowMinutes) {
            Text(tr("1 min", "1 мин")).tag(1)
            Text(tr("5 min", "5 мин")).tag(5)
            Text(tr("15 min", "15 мин")).tag(15)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    private let tiles = [GridItem(.adaptive(minimum: 210), spacing: 12)]
    private let charts = [GridItem(.adaptive(minimum: 380), spacing: 12)]

    var body: some View {
        let s = model.snap
        VStack(alignment: .leading, spacing: 14) {
            ThermalBanner()
            LazyVGrid(columns: tiles, spacing: 12) {
                tempTile(s)
                StatTile(label: tr("CPU", "Процессор"), value: s.hasCPULoad ? fmtPct(s.cpuTotal) : "—",
                         detail: "\(model.topology.pName) \(fmtPct(s.cpuP)) · \(model.topology.eName) \(fmtPct(s.cpuE))",
                         meter: s.cpuTotal)
                StatTile(label: tr("System power", "Мощность системы"), value: fmtWatts(s.powerSystem),
                         detail: tr("chip \(fmtWatts(s.powerSoC)) · GPU \(fmtWatts(s.powerGPU))", "чип \(fmtWatts(s.powerSoC)) · GPU \(fmtWatts(s.powerGPU))"))
                memoryTile(s)
                StatTile(label: "GPU", value: (s.gpu.utilization ?? s.gpuActive).map(fmtPct) ?? "—",
                         detail: "\(fmtWatts(s.powerGPU)) · \(fmtTemp(s.tempGPU))",
                         meter: s.gpu.utilization ?? s.gpuActive, meterColor: gpuColor)
                batteryTile(s)
            }
            HStack {
                Text(tr("History", "История")).font(.title3.weight(.semibold)).foregroundStyle(Palette.ink)
                Spacer()
                WindowPicker()
            }
            LazyVGrid(columns: charts, spacing: 12) {
                HistoryChart(title: tr("Temperature", "Температура"), points: model.chart,
                             series: [ChartSeries(name: "CPU", color: pColor, metric: .tempCPU),
                                      ChartSeries(name: "GPU", color: gpuColor, metric: .tempGPU)],
                             window: model.window, scale: tempScale, format: tempAxis)
                HistoryChart(title: tr("CPU load", "Нагрузка CPU"), points: model.chart,
                             series: [ChartSeries(name: model.topology.pName, color: pColor, metric: .cpuP),
                                      ChartSeries(name: model.topology.eName, color: eColor, metric: .cpuE)],
                             window: model.window, scale: pctScale, format: pctAxis)
                HistoryChart(title: tr("System power", "Мощность системы"), points: model.chart,
                             series: [ChartSeries(name: tr("System", "Система"), color: pColor, metric: .powerSystem)],
                             window: model.window, scale: .decimal(minimumTop: 10), format: wattAxis)
                HistoryChart(title: tr("GPU load", "Нагрузка GPU"), points: model.chart,
                             series: [ChartSeries(name: "GPU", color: gpuColor, metric: .gpu)],
                             window: model.window, scale: pctScale, format: pctAxis)
            }
            TopProcessesCard()
        }
    }

    private func tempTile(_ s: Snapshot) -> StatTile {
        let t = s.tempSoC
        return StatTile(label: tr("Chip temperature", "Температура чипа"), value: fmtTemp(t),
                        detail: tr("CPU \(fmtTemp(s.tempCPU)) · GPU \(fmtTemp(s.tempGPU)) · battery \(fmtTemp(s.tempBattery))", "CPU \(fmtTemp(s.tempCPU)) · GPU \(fmtTemp(s.tempGPU)) · батарея \(fmtTemp(s.tempBattery))"),
                        badge: t.map { (tempSeverity($0), tempLabel($0)) },
                        meter: t.map(tempFraction), meterColor: t.map { tempSeverity($0).color } ?? Palette.blue)
    }

    private func memoryTile(_ s: Snapshot) -> StatTile {
        let label = tr("Memory", "Память")
        guard s.mem.total > 0 else { return StatTile(label: label, value: "—") }
        let badge: (Severity, String)? = s.mem.pressure.map { pressure in
            pressure >= 4 ? (.critical, tr("Low", "Не хватает"))
                : pressure >= 2 ? (.warning, tr("Pressure", "Давление")) : (.good, tr("Normal", "Норма"))
        }
        let swap = s.mem.swapAvailable ? fmtBytes(s.mem.swapUsed) : "—"
        return StatTile(label: label, value: fmtBytes(s.mem.used),
                        detail: tr("of \(fmtBytes(s.mem.total)) · swap \(swap)", "из \(fmtBytes(s.mem.total)) · своп \(swap)"),
                        badge: badge, meter: s.mem.usedFraction)
    }

    private func batteryTile(_ s: Snapshot) -> StatTile {
        guard let b = s.battery else { return StatTile(label: tr("Battery", "Батарея"), value: "—") }
        var detail: String
        if b.charging {
            detail = tr("Charging", "Заряжается") + (b.minutesLeft.map { tr(" · full in \(fmtMinutes($0))", " · до полного \(fmtMinutes($0))") } ?? "")
        } else if b.external {
            detail = b.full ? tr("On adapter · charged", "От адаптера · заряжена") : tr("On adapter · not charging", "От адаптера · не заряжается")
        } else {
            detail = tr("Draining \(fmtWatts(b.watts))", "Разряд \(fmtWatts(b.watts))") + (b.minutesLeft.map { tr(" · \(fmtMinutes($0)) left", " · ещё \(fmtMinutes($0))") } ?? "")
        }
        if s.lowPower { detail += tr(" · low power", " · экономия") }
        let low = b.percent <= 20 && !b.external
        return StatTile(label: tr("Battery", "Батарея"), value: "\(b.percent)%", detail: detail,
                        badge: low ? (.warning, tr("Low battery", "Мало заряда")) : nil,
                        meter: Double(b.percent) / 100, meterColor: low ? Palette.warning : Palette.blue)
    }
}

struct TopProcessesCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let totalPower = model.processes.totalPower
        let top = model.processes.topPower
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardTitle(tr("Load and heat", "Нагрузка и нагрев"))
                    Spacer()
                    Button(tr("All processes", "Все процессы")) { model.page = .processes }
                        .buttonStyle(.link)
                }
                if let time = model.cooling.onset {
                    HStack {
                        Text(tr("Temperature rising since", "Нагрев с"))
                        Text(time, style: .time)
                        if let rate = model.cooling.slope {
                            Text(fmtNumber(rate, digits: 1) + tr(" °C/s", " °C/с"))
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                if top.isEmpty {
                    Text(tr("Collecting data…", "Собираю данные…")).font(.callout).foregroundStyle(Palette.muted)
                }
                ForEach(top) { row in
                    HStack(spacing: 8) {
                        ProcIcon(pid: row.mainPid)
                        Text(row.name).foregroundStyle(Palette.ink).lineLimit(1)
                        if row.throttled {
                            Text(tr("slowed", "замедлен")).font(.caption).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 8)
                        if totalPower > 0 {
                            Meter(value: row.power / totalPower).frame(width: 75)
                            Text(row.hasPower ? fmtPct(row.power / totalPower) : "—").frame(width: 43, alignment: .trailing)
                            Text(row.hasPower ? fmtWatts(row.power) : "—").frame(width: 70, alignment: .trailing)
                        }
                        Text(fmtNumber(row.cpu, digits: 0) + "%")
                            .foregroundStyle(Palette.ink).monospacedDigit().frame(width: 52, alignment: .trailing)
                        Text(fmtBytes(row.mem))
                            .foregroundStyle(Palette.ink2).monospacedDigit().frame(width: 70, alignment: .trailing)
                    }
                    .font(.callout)
                }
                Text(tr("Estimated share of measured app power, watts, CPU and memory. 100% CPU equals one core.", "Доля измеренной мощности процессов, ватты, CPU и память. 100% CPU — одно ядро. Мощность оценочная."))
                    .font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }
}

struct ProcIcon: View {
    let pid: pid_t

    var body: some View {
        if let icon = AppIcons.shared.icon(pid) {
            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
        } else {
            Image(systemName: "gearshape").foregroundStyle(Palette.muted).frame(width: 18, height: 18)
        }
    }
}

// MARK: - Процессор и GPU

struct ClusterCard: View {
    let title: String
    let cores: [CoreSample]
    let usage: Double
    let freq: Double?
    let maxFreq: Double?
    let temp: Double?
    let color: Color

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 12, height: 3).offset(y: -4)
                    CardTitle(title)
                    Spacer()
                    Text(fmtPct(usage)).font(.title2.weight(.semibold)).foregroundStyle(Palette.ink)
                }
                HStack(spacing: 18) {
                    fact(tr("Frequency now", "Частота сейчас"), freq.map { fmtFreq($0) } ?? tr("idle", "простой"))
                    fact(tr("Maximum", "Максимум"), fmtFreq(maxFreq))
                    fact(tr("Temperature", "Температура"), fmtTemp(temp))
                }
                VStack(spacing: 6) {
                    ForEach(cores) { core in
                        HStack(spacing: 8) {
                            Text(tr("Core \(core.id + 1)", "Ядро \(core.id + 1)")).foregroundStyle(Palette.ink2).frame(width: 58, alignment: .leading)
                            Meter(value: core.usage, color: color, height: 8)
                            Text(fmtPct(core.usage)).foregroundStyle(Palette.ink).frame(width: 40, alignment: .trailing)
                            Text(core.mhz.map { fmtFreq($0) } ?? tr("idle", "простой"))
                                .foregroundStyle(Palette.muted).frame(width: 72, alignment: .trailing)
                        }
                        .font(.caption)
                        .monospacedDigit()
                    }
                }
            }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(Palette.muted)
            Text(value).font(.callout).foregroundStyle(Palette.ink).monospacedDigit()
        }
    }
}

struct CPUView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.snap
        let hottest: (SensorGroup) -> Double? = { group in
            s.temps.lazy.filter { $0.group == group }.map(\.value).max()
        }
        VStack(alignment: .leading, spacing: 12) {
            if model.page == .cpu {
                Text("\(model.topology.chip) · \(model.topology.pCount) \(model.topology.pName) + \(model.topology.eCount) \(model.topology.eName)")
                    .font(.callout).foregroundStyle(Palette.ink2)
                HStack(alignment: .top, spacing: 12) {
                    ClusterCard(title: tr("\(model.topology.pName) cores", "\(model.topology.pName)-ядра"), cores: s.cores.filter(\.isP), usage: s.cpuP,
                                freq: s.freqP, maxFreq: s.maxFreqP, temp: hottest(.cpuP), color: pColor)
                    ClusterCard(title: tr("\(model.topology.eName) cores", "\(model.topology.eName)-ядра"), cores: s.cores.filter { !$0.isP }, usage: s.cpuE,
                                freq: s.freqE, maxFreq: s.maxFreqE, temp: hottest(.cpuE), color: eColor)
                }
                HStack {
                    Spacer()
                    WindowPicker()
                }
                HistoryChart(title: tr("Load by cluster", "Нагрузка по кластерам"), points: model.chart,
                             series: [ChartSeries(name: model.topology.pName, color: pColor, metric: .cpuP),
                                      ChartSeries(name: model.topology.eName, color: eColor, metric: .cpuE)],
                             window: model.window, scale: pctScale, format: pctAxis, height: 170)
                KeyValue(tr("CPU power · IOReport", "Мощность CPU · IOReport"), fmtWatts(s.powerCPU))
            } else {
                WindowPicker()
                VStack(alignment: .leading, spacing: 12) {
                    gpuCard(s)
                    HistoryChart(title: tr("GPU load", "Нагрузка GPU"), points: model.chart,
                                 series: [ChartSeries(name: "GPU", color: gpuColor, metric: .gpu)],
                                 window: model.window, scale: pctScale, format: pctAxis)
                }
            }
        }
    }

    private func gpuCard(_ s: Snapshot) -> some View {
        let load = s.gpu.utilization ?? s.gpuActive
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    RoundedRectangle(cornerRadius: 1.5).fill(gpuColor).frame(width: 12, height: 3).offset(y: -4)
                    CardTitle("GPU · \(s.gpu.name)")
                    Spacer()
                    Text(load.map(fmtPct) ?? "—").font(.title2.weight(.semibold)).foregroundStyle(Palette.ink)
                }
                Meter(value: load ?? 0, color: gpuColor, height: 8)
                KeyValue(tr("Renderer", "Рендеринг"), s.gpu.renderer.map(fmtPct) ?? "—")
                KeyValue(tr("Tiler", "Тайлер"), s.gpu.tiler.map(fmtPct) ?? "—")
                KeyValue(tr("Power", "Мощность"), fmtWatts(s.powerGPU))
                KeyValue(tr("Temperature", "Температура"), fmtTemp(s.tempGPU))
                KeyValue(tr("Memory in use", "Память в работе"), s.gpu.memInUse.map(fmtBytes) ?? "—")
                KeyValue(tr("Memory allocated", "Выделено памяти"), s.gpu.memAllocated.map(fmtBytes) ?? "—")
            }
        }
    }
}

// MARK: - Датчики

private func groupTitle(_ group: SensorGroup, _ topology: CPUTopology) -> String {
    switch group {
    case .cpuP: return tr("CPU · \(topology.pName) cores", "CPU · \(topology.pName)-ядра")
    case .cpuE: return tr("CPU · \(topology.eName) cores", "CPU · \(topology.eName)-ядра")
    case .gpu: return "GPU"
    case .soc: return tr("Chip: other die areas", "Чип: остальные зоны кристалла")
    case .battery: return tr("Battery", "Батарея")
    case .ssd: return "SSD"
    case .wifi: return "Wi‑Fi"
    case .chassis: return tr("Chassis", "Корпус")
    case .pmu: return tr("Power controllers", "Контроллеры питания")
    case .model: return tr("macOS thermal model (estimated)", "Термомодель macOS (расчётные значения)")
    case .other: return tr("Other sensors", "Прочие датчики")
    }
}

struct SensorCell: View {
    let reading: TempReading
    let range: ClosedRange<Double>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(reading.key).font(.caption.monospaced()).foregroundStyle(Palette.ink2)
                Spacer(minLength: 4)
                Text(fmtNumber(reading.value, digits: 1) + "°")
                    .font(.callout.weight(.medium)).foregroundStyle(Palette.ink).monospacedDigit()
            }
            Meter(value: tempFraction(reading.value), color: tempSeverity(reading.value).color, height: 4)
            Text(range.map { "\(fmtTemp($0.lowerBound)) – \(fmtTemp($0.upperBound))" } ?? " ")
                .font(.caption2).foregroundStyle(Palette.muted).monospacedDigit()
        }
    }
}

struct SensorGroupCard: View {
    let title: String
    let readings: [TempReading]
    let extremes: [String: ClosedRange<Double>]
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let hottest = readings.map(\.value).max() ?? 0
        let mean = readings.map(\.value).reduce(0, +) / Double(max(1, readings.count))
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(Palette.muted).frame(width: 12)
                        CardTitle(title)
                        Text("\(readings.count)").font(.caption).foregroundStyle(Palette.muted)
                        Spacer(minLength: 8)
                        Text(tr("avg \(fmtTemp(mean)) · max \(fmtTemp(hottest))", "средняя \(fmtTemp(mean)) · макс. \(fmtTemp(hottest))"))
                            .font(.callout).foregroundStyle(Palette.ink2).monospacedDigit()
                        StatusBadge(severity: tempSeverity(hottest), label: tempLabel(hottest))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 16)], spacing: 10) {
                        ForEach(readings) { SensorCell(reading: $0, range: extremes[$0.key]) }
                    }
                }
            }
        }
    }
}

struct SensorsView: View {
    @EnvironmentObject var model: AppModel
    @Local private var collapsed: Set<SensorGroup> = [.soc, .pmu, .model, .other]

    private static let namedRails: [(String, String)] = [
        ("PSTR", tr("Whole system", "Вся система")), ("PHPS", tr("Chip (estimate)", "Чип (оценка)")), ("PDTR", tr("Adapter input", "Вход от адаптера")), ("PPBR", tr("Battery", "Батарея")),
    ]

    var body: some View {
        let s = model.snap
        let byGroup = Dictionary(grouping: s.temps, by: \.group)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("Temperature sensors: \(s.temps.count). The range under each value is the min and max since the monitor started.", "Датчиков температуры: \(s.temps.count). Диапазон под значением — минимум и максимум с запуска монитора."))
                    .font(.callout).foregroundStyle(Palette.ink2)
                Spacer()
                Button(tr("Reset Min/Max", "Сбросить мин./макс.")) { model.resetExtremes() }
            }
            Card {
                VStack(spacing: 6) {
                    KeyValue("SMC", s.smcAvailable ? tr("Available", "Доступно") : "—")
                    KeyValue("IOReport", s.frequencyAvailable ? tr("Available", "Доступно") : "—")
                    KeyValue(tr("CPU / GPU sensors", "Датчики CPU / GPU"), fmtTemp(s.tempCPU) + " / " + fmtTemp(s.tempGPU))
                    KeyValue(tr("Fans", "Вентиляторы"), s.fanCount.map(String.init) ?? "—")
                }
            }
            if s.temps.isEmpty {
                Card { Text(tr("SMC sensors are unavailable or still being read…", "Датчики SMC недоступны или ещё опрашиваются…")).foregroundStyle(Palette.muted) }
            }
            ForEach(SensorGroup.allCases) { group in
                if let readings = byGroup[group] {
                    SensorGroupCard(title: groupTitle(group, model.topology), readings: readings,
                                    extremes: model.extremes, expanded: !collapsed.contains(group)) {
                        if collapsed.contains(group) { collapsed.remove(group) } else { collapsed.insert(group) }
                    }
                }
            }
            fansCard(s)
            railsCard(s)
        }
    }

    private func fansCard(_ s: Snapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                CardTitle(tr("Fans", "Вентиляторы"))
                if s.fans.isEmpty {
                    Text(tr("This Mac has no fans: the chip is cooled passively through the chassis. There is no fan speed to tune — heat is managed through load, see Controls.", "У этого Mac нет вентиляторов: чип охлаждается пассивно, через корпус. Обороты настраивать нечем — нагрев регулируется нагрузкой, см. раздел «Управление»."))
                        .font(.callout).foregroundStyle(Palette.ink2)
                }
                ForEach(s.fans) { fan in
                    KeyValue(tr("Fan \(fan.id + 1)", "Вентилятор \(fan.id + 1)"), tr("\(Int(fan.rpm)) rpm (\(Int(fan.min))–\(Int(fan.max)))", "\(Int(fan.rpm)) об/мин (\(Int(fan.min))–\(Int(fan.max)))"))
                }
            }
        }
    }

    private func railsCard(_ s: Snapshot) -> some View {
        let named = Set(SensorsView.namedRails.map(\.0))
        let rest = s.rails.filter { !named.contains($0.key) && abs($0.watts) >= 0.01 }.sorted { $0.watts > $1.watts }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(tr("Power by rail", "Мощность по шинам питания"))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 24)], spacing: 6) {
                    ForEach(SensorsView.namedRails, id: \.0) { key, label in
                        KeyValue(label, fmtWatts(s.rails.first { $0.key == key }?.watts))
                    }
                }
                Divider()
                Text(tr("Other rails — Apple doesn't document what these keys mean", "Остальные шины — назначение ключей Apple не документирует")).font(.caption).foregroundStyle(Palette.muted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 16)], spacing: 6) {
                    ForEach(rest) { rail in
                        HStack {
                            Text(rail.key).font(.caption.monospaced()).foregroundStyle(Palette.ink2)
                            Spacer(minLength: 4)
                            Text(fmtNumber(rail.watts, digits: 2) + tr(" W", " Вт"))
                                .font(.caption).foregroundStyle(Palette.ink).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Память, диск, сеть

/// Составная полоса: сегменты разделены зазором цвета поверхности, а не обводкой.
struct SegmentBar: View {
    let segments: [(color: Color, fraction: Double)]

    var body: some View {
        GeometryReader { geo in
            let usable = geo.size.width - CGFloat(max(0, segments.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(segments.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(segments[i].color)
                        .frame(width: max(0, usable * min(1, max(0, segments[i].fraction))))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(Palette.grid, in: RoundedRectangle(cornerRadius: 3))
    }
}

struct MemoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.snap
        VStack(alignment: .leading, spacing: 12) {
            if model.page == .memory {
                memoryCard(s.mem)
                MemoryGrowthView(rises: model.memoryRises)
                HStack {
                    Spacer()
                    WindowPicker()
                }
                HistoryChart(title: tr("Memory used", "Занято памяти"), points: model.chart,
                             series: [ChartSeries(name: tr("Memory", "Память"), color: Palette.blue, metric: .memUsed)],
                             window: model.window, scale: memoryScale(s.mem.total),
                             format: { fmtNumber($0, digits: 0) + tr(" GB", " ГБ") })
                HistoryChart(title: "Swap", points: model.chart,
                             series: [ChartSeries(name: "Swap", color: Palette.orange, metric: .swapUsed)],
                             window: model.window, scale: .binary(minimumTop: 64),
                             format: { fmtBytes(UInt64(max(0, $0) * 1_048_576)) }, height: 96)
            } else if model.page == .disk {
                WindowPicker()
                VStack(alignment: .leading, spacing: 12) {
                    diskCard(s)
                    HistoryChart(title: tr("Disk", "Диск"), points: model.chart,
                                 series: [ChartSeries(name: tr("Read", "Чтение"), color: Palette.blue, metric: .diskRead),
                                          ChartSeries(name: tr("Write", "Запись"), color: Palette.orange, metric: .diskWrite)],
                                 window: model.window, scale: .binary(minimumTop: 1_048_576), format: fmtRate)
                }
            } else {
                WindowPicker()
                VStack(alignment: .leading, spacing: 12) {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            CardTitle(tr("Network", "Сеть"))
                            KeyValue(tr("Download", "Загрузка"), s.net.inRate.map(fmtRate) ?? "—")
                            KeyValue(tr("Upload", "Отдача"), s.net.outRate.map(fmtRate) ?? "—")
                            KeyValue(tr("Received since launch", "Принято с запуска монитора"), fmtBytes(s.net.totalIn))
                            KeyValue(tr("Sent since launch", "Отправлено с запуска монитора"), fmtBytes(s.net.totalOut))
                        }
                    }
                    HistoryChart(title: tr("Network", "Сеть"), points: model.chart,
                                 series: [ChartSeries(name: tr("Download", "Загрузка"), color: Palette.blue, metric: .netIn),
                                          ChartSeries(name: tr("Upload", "Отдача"), color: Palette.orange, metric: .netOut)],
                                 window: model.window, scale: .binary(minimumTop: 131_072), format: fmtRate)
                }
            }
        }
    }

    private func memoryCard(_ m: MemSample) -> some View {
        let total = Double(max(1, m.total))
        let parts: [(String, UInt64, Color)] = [
            (tr("Apps", "Приложения"), m.app, Palette.blue), (tr("Wired", "Системная (wired)"), m.wired, Palette.orange),
            (tr("Compressed", "Сжатая"), m.compressed, Palette.aqua), (tr("File cache", "Кэш файлов"), m.cached, Palette.axis),
        ]
        let pressure: (Severity, String)? = m.pressure.map { level in
            level >= 4 ? (.critical, tr("Low memory", "Памяти не хватает"))
                : level >= 2 ? (.warning, tr("Elevated pressure", "Повышенное давление")) : (.good, tr("Pressure normal", "Давление в норме"))
        }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    CardTitle(tr("Memory", "Память"))
                    Spacer()
                    if let pressure { StatusBadge(severity: pressure.0, label: pressure.1) }
                    else { Text(tr("Pressure unavailable", "Давление недоступно")).foregroundStyle(.secondary) }
                }
                if m.total > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(fmtBytes(m.used)).font(.system(size: 30, weight: .semibold)).foregroundStyle(Palette.ink)
                        Text(tr("used of \(fmtBytes(m.total))", "занято из \(fmtBytes(m.total))")).font(.callout).foregroundStyle(Palette.ink2)
                    }
                    SegmentBar(segments: parts.map { ($0.2, Double($0.1) / total) })
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 20)], alignment: .leading, spacing: 6) {
                        ForEach(parts, id: \.0) { name, bytes, color in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
                                Text(name).foregroundStyle(Palette.ink2)
                                Spacer(minLength: 4)
                                Text(fmtBytes(bytes)).foregroundStyle(Palette.ink).monospacedDigit()
                            }
                            .font(.callout)
                        }
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(Palette.grid).frame(width: 10, height: 10)
                            Text(tr("Free", "Свободно")).foregroundStyle(Palette.ink2)
                            Spacer(minLength: 4)
                            Text(fmtBytes(m.free)).foregroundStyle(Palette.ink).monospacedDigit()
                        }
                        .font(.callout)
                    }
                } else {
                    Text(tr("Memory data unavailable", "Данные о памяти недоступны")).foregroundStyle(.secondary)
                }
                Divider()
                KeyValue(tr("Available incl. file cache · estimate", "Доступно с учётом кеша · оценка"), m.total > 0 ? "≈ " + fmtBytes(m.availableEstimate) : "—")
                    .help(tr("Free RAM plus potentially reclaimable file cache. Check pressure to judge memory shortage.",
                             "Свободная память и файловый кеш, который система может освободить. При нехватке памяти следите за давлением."))
                KeyValue(tr("Swap", "Файл подкачки (своп)"), !m.swapAvailable ? "—" : m.swapTotal > 0 ? tr("\(fmtBytes(m.swapUsed)) of \(fmtBytes(m.swapTotal))", "\(fmtBytes(m.swapUsed)) из \(fmtBytes(m.swapTotal))") : tr("not in use", "не используется"))
            }
        }
    }

    private func diskCard(_ s: Snapshot) -> some View {
        let fraction = s.disk.total > 0 ? Double(s.disk.used) / Double(s.disk.total) : 0
        let tight = fraction > 0.9
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    CardTitle(tr("Storage", "Накопитель"))
                    Spacer()
                    if tight { StatusBadge(severity: .warning, label: tr("Low space", "Мало места")) }
                }
                if s.disk.total > 0 { Meter(value: fraction, color: tight ? Palette.warning : Palette.blue, height: 8) }
                KeyValue(tr("Free", "Свободно"), s.disk.total == 0 ? "—" : tr("\(fmtBytes(s.disk.available)) of \(fmtBytes(s.disk.total))", "\(fmtBytes(s.disk.available)) из \(fmtBytes(s.disk.total))"))
                KeyValue(tr("Read", "Чтение"), s.disk.readRate.map(fmtRate) ?? "—")
                KeyValue(tr("Write", "Запись"), s.disk.writeRate.map(fmtRate) ?? "—")
                KeyValue(tr("SSD temperature", "Температура SSD"), fmtTemp(s.tempSSD))
            }
        }
    }
}

// MARK: - Питание

struct PowerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let s = model.snap
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                batteryCard(s)
                flowCard(s)
            }
            HStack {
                Spacer()
                WindowPicker()
            }
            HistoryChart(title: tr("Whole-system power", "Мощность всей системы"), points: model.chart,
                         series: [ChartSeries(name: tr("System", "Система"), color: Palette.blue, metric: .powerSystem)],
                         window: model.window, scale: .decimal(minimumTop: 10), format: wattAxis, height: 180)
        }
    }

    private func batteryCard(_ s: Snapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(tr("Battery", "Батарея"))
                if let b = s.battery {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(b.percent)%").font(.system(size: 30, weight: .semibold)).foregroundStyle(Palette.ink)
                        Text(stateText(b)).font(.callout).foregroundStyle(Palette.ink2)
                    }
                    Meter(value: Double(b.percent) / 100, height: 8)
                    if let minutes = b.minutesLeft {
                        KeyValue(b.charging ? tr("Until full", "До полного заряда") : tr("Remaining", "Осталось"), fmtMinutes(minutes))
                    }
                    KeyValue((b.amps ?? 0) < 0 ? tr("Discharge", "Разряд") : tr("Charge", "Заряд"), fmtWatts(b.watts))
                    KeyValue(tr("Voltage", "Напряжение"), b.volts.map { fmtNumber($0, digits: 2) + tr(" V", " В") } ?? "—")
                    KeyValue(tr("Current", "Ток"), b.amps.map { fmtNumber($0, digits: 2) + tr(" A", " А") } ?? "—")
                    KeyValue(tr("Temperature", "Температура"), fmtTemp(s.tempBattery))
                    Divider()
                    KeyValue(tr("Health", "Здоровье"), b.health.map(fmtPct) ?? "—")
                    KeyValue(tr("Capacity", "Ёмкость"), b.health == nil ? "—" : tr("\(b.fullMah) of \(b.designMah) mAh", "\(b.fullMah) из \(b.designMah) мА·ч"))
                    KeyValue(tr("Cycles", "Циклы"), b.cycles.map { cycles in
                        b.designCycles > 0 ? tr("\(cycles) of \(b.designCycles)", "\(cycles) из \(b.designCycles)") : "\(cycles)"
                    } ?? "—")
                } else {
                    Text(tr("No battery found.", "Батарея не найдена.")).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func stateText(_ b: BatterySample) -> String {
        if b.charging { return tr("charging", "заряжается") }
        if b.external { return b.full ? tr("charged, on adapter", "заряжена, питание от адаптера") : tr("on adapter", "питание от адаптера") }
        return tr("on battery", "работа от батареи")
    }

    private func flowCard(_ s: Snapshot) -> some View {
        let system = max(0.1, s.powerSystem ?? 0.1)
        let rows: [(String, Double?)] = [
            (tr("Whole system", "Вся система"), s.powerSystem), (tr("Chip (estimate)", "Чип (оценка)"), s.powerSoC), ("GPU", s.powerGPU),
        ]
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(tr("Where the power goes", "Куда уходит энергия"))
                ForEach(rows, id: \.0) { name, watts in
                    VStack(alignment: .leading, spacing: 3) {
                        KeyValue(name, fmtWatts(watts))
                        Meter(value: (watts ?? 0) / system)
                    }
                }
                Divider()
                KeyValue(tr("Adapter input", "Вход от адаптера"), fmtWatts(s.powerAdapter))
                KeyValue(tr("Adapter", "Адаптер"), adapterText(s.battery))
                KeyValue(tr("Low Power Mode", "Режим энергосбережения"), s.lowPower ? tr("on", "включён") : tr("off", "выключен"))
                Button(tr("Configure Modes", "Настроить режимы")) { model.page = .controls }
                    .buttonStyle(.link)
            }
        }
    }

    private func adapterText(_ b: BatterySample?) -> String {
        guard let b, b.external else { return tr("not connected", "не подключён") }
        if let watts = b.adapterWatts { return tr("\(watts) W", "\(watts) Вт") + (b.adapterName.map { " · \($0)" } ?? "") }
        return tr("connected", "подключён")
    }
}


struct MemoryGrowthView: View {
    let rises: [MemoryRise]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardTitle(tr("Memory growth · 5 min", "Рост памяти · 5 мин"))
                    Spacer()
                    if rises.contains(where: \.sustained) {
                        StatusBadge(severity: .warning, label: tr("Possible leak", "Возможная утечка"))
                    }
                }
                if rises.isEmpty {
                    Text(tr("No increases ≥32 MB observed across five consecutive minutes. Keep this page open or record a session.",
                            "Пока нет роста от 32 МБ за пять минут непрерывных наблюдений. Оставьте вкладку открытой или включите запись."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(rises.prefix(5)) { item in
                    HStack {
                        Text(item.name).lineLimit(1)
                        Spacer()
                        if item.sustained {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                        }
                        Text("+" + fmtBytes(UInt64(item.megabytes * 1_048_576))).monospacedDigit()
                    }.font(.callout)
                }
                if !rises.isEmpty {
                    Text(tr("Minute medians. A steady increase of at least 256 MB and 20% may also be normal caching.",
                            "Сравнение медиан за каждую минуту. Даже устойчивый рост от 256 МБ и 20% иногда объясняется кешированием."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
