import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @Local private var left = ""
    @Local private var right = ""
    @Local private var clearing = false
    @Local private var selected = Metric.chip
    private var sessions: [Recording] { model.recordings }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker(tr("Period", "Период"), selection: $model.period) {
                    Text(tr("5 min", "5 мин")).tag(5)
                    Text(tr("30 min", "30 мин")).tag(30)
                    Text(tr("1 h", "1 ч")).tag(60)
                    Text(tr("6 h", "6 ч")).tag(360)
                    Text(tr("24 h", "24 ч")).tag(1440)
                    Text(tr("7 days", "7 дней")).tag(10080)
                }.labelsHidden().pickerStyle(.segmented)
                Button {
                    model.reloadHistory()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(tr("Refresh", "Обновить"))
            }
            if !model.settings.historyEnabled {
                Text(tr("History is paused. Manual recordings still work.", "Запись истории отключена. Ручные записи доступны."))
            }
            if model.archived.isEmpty {
                Card { Text(tr("No samples for this period yet.", "За этот период пока нет измерений.")).foregroundStyle(.secondary) }
            } else {
                Picker(tr("Metric", "Показатель"), selection: $selected) {
                    Text(tr("Temperature", "Температура")).tag(Metric.chip)
                    Text(tr("Frequencies", "Частоты")).tag(Metric.pFrequency)
                    Text(tr("CPU and GPU", "Загрузка CPU и GPU")).tag(Metric.cpu)
                    Text("Swap").tag(Metric.swapUsed)
                    Text(tr("Power", "Мощность")).tag(Metric.powerSystem)
                    Text(tr("Thermal pressure", "Тепловое давление")).tag(Metric.pressure)
                    Text(tr("Battery charge", "Заряд батареи")).tag(Metric.batteryCharge)
                    Text(tr("Battery temperature", "Температура батареи")).tag(Metric.batteryTemp)
                    Text(tr("Battery capacity", "Емкость батареи")).tag(Metric.capacity)
                    Text(tr("Battery drain", "Мощность разряда")).tag(Metric.discharge)
                }.frame(maxWidth: 380)
                chart
                Text(
                    tr(
                        "Minute averages, grouped for longer periods. Empty values mean no data.",
                        "Средние за минуту. На длинных интервалах точки объединены. Пропуски означают отсутствие данных.")
                )
                .font(.caption).foregroundStyle(.secondary)
                if selected == .discharge { batteryEstimate }
            }
            Divider()
            HStack {
                Text(tr("Recordings", "Сессии")).font(.title3.bold())
                Spacer()
                Button(tr("Export CSV", "Экспорт CSV")) { model.exportSessions() }.disabled(sessions.isEmpty)
                Button {
                    model.toggleRecording()
                } label: {
                    Label(
                        model.recording ? tr("Stop", "Остановить") : tr("Record", "Начать запись"),
                        systemImage: model.recording ? "stop.fill" : "record.circle")
                }.buttonStyle(.borderedProminent).tint(model.recording ? .red : .accentColor)
            }
            if let r = model.activeRecording {
                HStack {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(r.start, style: .timer).monospacedDigit()
                    Spacer()
                    Text(tr("Peak \(fmtTemp(r.samples.peak))", "Максимум \(fmtTemp(r.samples.peak))"))
                    Text(fmtWatts(r.samples.mean(.powerSystem)))
                }
            }
            if let first = sessions.first {
                let a = sessions.first { $0.id == left } ?? first
                let b = sessions.first { $0.id == right } ?? sessions.first { $0.id != a.id }
                HStack(alignment: .top, spacing: 12) {
                    report(a, selection: $left)
                    if let b { report(b, selection: $right) }
                }
            }
            Text(
                tr(
                    "Up to 30 sessions stay on this Mac. Only manual recordings store app names and estimated energy. Sleep gaps over 10 s are excluded.",
                    "На Mac сохраняются последние 30 сессий. Названия приложений и оценки их расхода энергии записываются только во время ручной записи. Паузы свыше 10 с исключены."
                )
            )
            .font(.caption).foregroundStyle(.secondary)
            Button(tr("Clear history and recordings…", "Очистить историю и сессии…"), role: .destructive) { clearing = true }
                .disabled(model.recording)
                .confirmationDialog(
                    tr("Delete all local history and sessions?", "Удалить локальную историю и все сессии?"), isPresented: $clearing
                ) {
                    Button(tr("Delete", "Удалить"), role: .destructive) { model.clearHistory() }
                }
        }
    }

    private var batteryEstimate: some View {
        let seconds = model.daily.values.reduce(0) { $0 + $1.drainSeconds }
        let joules = model.daily.values.reduce(0) { $0 + $1.drainJoules }
        let watts = seconds > 0 ? joules / seconds : nil
        return Card {
            VStack {
                KeyValue(tr("Mean drain", "Средняя мощность разряда"), fmtWatts(watts))
                ForEach(model.daily.keys.sorted(by: >), id: \.self) { date in
                    if let day = model.daily[date] {
                        KeyValue(
                            date.formatted(date: .abbreviated, time: .omitted),
                            fmtNumber(day.drainJoules / 3600, digits: 2) + tr(" Wh · ", " Вт·ч · ") + duration(day.drainSeconds))
                    }
                }
                if let w = watts, w > 0, let b = model.snap.battery, !b.external, b.remainingMah > 0, let volts = b.volts, volts > 0 {
                    let minutes = Double(b.remainingMah) / 1000 * volts / w * 60
                    if minutes.isFinite && minutes < 100000 {
                        KeyValue(tr("At this load · estimate", "При такой нагрузке · оценка"), fmtMinutes(Int(minutes)))
                    }
                }
            }
        }
    }

    @ViewBuilder private var chart: some View {
        let config = chartConfig
        if model.archived.contains(where: { point in config.0.contains { point[$0.metric] != nil } }) {
            HistoryChart(
                title: config.1, points: model.archived, series: config.0, window: model.archiveWindow,
                scale: config.2, format: { fmtNumber($0, digits: 1) + config.3 }, height: 220)
        } else {
            Card { Text(tr("No measurements for this metric.", "Нет показаний этого датчика.")).foregroundStyle(.secondary) }
        }
    }

    private var chartConfig: ([ChartSeries], String, ChartScale, String) {
        func line(_ name: String, _ key: Metric, _ color: Color = Palette.blue) -> ChartSeries {
            ChartSeries(name: name, color: color, metric: key)
        }
        let percent = ChartScale.fixed(0...100, ticks: [0, 25, 50, 75, 100])
        switch selected {
        case .pFrequency:
            return (
                [line("P", .pFrequency), line("E", .eFrequency, Palette.aqua)], tr("Frequency", "Частота"), .decimal(minimumTop: 1000),
                tr(" MHz", " МГц")
            )
        case .cpu: return ([line("CPU", .cpu), line("GPU", .gpu, Palette.aqua)], tr("Load", "Нагрузка"), percent, "%")
        case .swapUsed: return ([line("Swap", .swapUsed, Palette.orange)], "Swap", .binary(minimumTop: 64), tr(" MB", " МБ"))
        case .powerSystem:
            return (
                [
                    line(tr("System", "Система"), .powerSystem), line("CPU", .cpuPower, Palette.orange),
                    line("GPU", .gpuPower, Palette.aqua),
                ],
                tr("Power", "Мощность"), .decimal(minimumTop: 10), tr(" W", " Вт")
            )
        case .pressure:
            return (
                [line("", .pressure)], tr("Thermal pressure · 0 to 4", "Тепловое давление · от 0 до 4"),
                .fixed(0...4, ticks: [0, 1, 2, 3, 4]), ""
            )
        case .batteryCharge: return ([line("", selected)], tr("Charge", "Заряд"), percent, "%")
        case .batteryTemp: return ([line("", selected)], tr("Battery", "Батарея"), .decimal(minimumTop: 40), "°")
        case .capacity:
            return ([line("", selected)], tr("Full capacity", "Полная емкость"), .decimal(minimumTop: 1000), tr(" mAh", " мА·ч"))
        case .discharge: return ([line("", selected)], tr("Drain", "Разряд"), .decimal(minimumTop: 10), tr(" W", " Вт"))
        default:
            return (
                [line("CPU", .tempCPU), line("GPU", .tempGPU, Palette.orange)], tr("Temperature", "Температура"),
                .fixed(0...120, ticks: [0, 30, 60, 90, 120]), "°"
            )
        }
    }

    private func report(_ r: Recording, selection: Binding<String>) -> some View {
        let energyUnit = tr(" Wh", " Вт·ч")
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: Binding(get: { r.id }, set: { selection.wrappedValue = $0 })) {
                    ForEach(sessions) { item in
                        Text(item.start.formatted(date: .abbreviated, time: .standard)).tag(item.id)
                    }
                }.labelsHidden()
                KeyValue(tr("Measured", "Измерено"), duration(r.measuredSeconds))
                KeyValue(tr("Mean / peak", "Средняя / пик"), fmtTemp(r.samples.mean(.chip)) + " / " + fmtTemp(r.samples.peak))
                KeyValue(tr("Mean power", "Мощность"), fmtWatts(r.samples.mean(.powerSystem)))
                KeyValue(tr("Energy", "Энергия"), r.powerSeconds > 0 ? fmtNumber(r.wattHours, digits: 3) + energyUnit : "—")
                KeyValue(tr("Thermal pressure", "Тепловое давление"), duration(r.pressureSeconds))
                KeyValue(tr("Episodes", "Эпизоды"), String(r.episodes))
                KeyValue(tr("Cooling active", "Охлаждение"), duration(r.secondsCooling))
                if let before = r.cooledFrom, let after = r.afterCooling {
                    KeyValue(tr("First minute", "Первая минута"), fmtTemp(before) + " → " + fmtTemp(after))
                }
                if let gap = r.samples.mean(.freqGap) {
                    KeyValue(tr("P frequency gap", "Снижение частоты P"), fmtNumber(gap, digits: 1) + "%")
                    Text(
                        tr(
                            "Below table maximum during thermal pressure at ≥70% P load. Not a benchmark.",
                            "Относительно максимума таблицы при тепловом давлении и загрузке P-ядер от 70%.")
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                if !r.appEnergy.isEmpty {
                    Divider()
                    Text(tr("Top apps · estimate", "Расход приложений · оценка")).font(.headline)
                    ForEach(r.appEnergy.keys.sorted { r.appEnergy[$0, default: 0] > r.appEnergy[$1, default: 0] }.prefix(5), id: \.self) {
                        name in
                        KeyValue(name, fmtNumber(r.appEnergy[name, default: 0], digits: 3) + energyUnit)
                    }
                }
            }
        }
    }

    private func duration(_ s: Double) -> String {
        String(format: "%02d:%02d:%02d", Int(s) / 3600, Int(s) / 60 % 60, Int(s) % 60)
    }
}
