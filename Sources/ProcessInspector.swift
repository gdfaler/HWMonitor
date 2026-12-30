import SwiftUI

struct ProcessInspector: View {
    let row: ProcRow
    let trace: LoadTrace
    let time: Date
    let close: () -> Void
    @Local private var minutes = 5
    @Local private var metric = Metric.cpu

    private func format(_ value: Double) -> String {
        switch metric {
        case .memUsed: return fmtBytes(UInt64(max(0, value) * 1_048_576))
        case .powerSystem: return fmtWatts(value)
        default: return fmtNumber(value, digits: 1) + "%"
        }
    }

    private var metricName: String {
        switch metric {
        case .gpu: return "GPU"
        case .memUsed: return tr("Memory", "Память")
        case .powerSystem: return tr("Power", "Мощность")
        default: return "CPU"
        }
    }

    private func chart(_ points: ArraySlice<LoadPoint>, start: Date) -> some View {
        var data: [HistoryPoint] = []
        var last: Date?
        for p in points {
            var values = [Double](repeating: .nan, count: Metric.allCases.count)
            if let last, p.time.timeIntervalSince(last) > 10 {
                data.append(HistoryPoint(id: data.count, t: last.addingTimeInterval(1), values: values))
            }
            values[metric.rawValue] = p.value(metric) ?? .nan
            data.append(HistoryPoint(id: data.count, t: p.time, values: values))
            last = p.time
        }
        let scale: ChartScale = metric == .memUsed ? .binary(minimumTop: 1) : .decimal(minimumTop: 1)
        return HistoryChart(title: metricName, points: data,
            series: [ChartSeries(name: metricName, color: metric == .gpu ? Palette.aqua : Palette.blue, metric: metric)],
            window: start...time, scale: scale, format: format, height: 78)
    }

    var body: some View {
        let seconds = Double(minutes * 60)
        let points = trace.recent(time, seconds: seconds)
        let values = points.compactMap { $0.value(metric) }
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(row.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("PID \(row.mainPid)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $metric) {
                    Text("CPU").tag(Metric.cpu)
                    Text("GPU").tag(Metric.gpu)
                    Text(tr("Memory", "Память")).tag(Metric.memUsed)
                    Text(tr("Power", "Мощность")).tag(Metric.powerSystem)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Picker("", selection: $minutes) {
                    ForEach([1, 5, 15], id: \.self) { n in Text(tr("\(n) min", "\(n) мин")).tag(n) }
                }.labelsHidden().frame(width: 84)
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help(tr("Close", "Закрыть"))
            }
            if let description = processDescription(row.name) {
                Text(description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            if let peak = values.max() {
                HStack(spacing: 16) {
                    Text(tr("Average", "Среднее") + "  " + format(values.reduce(0, +) / Double(values.count)))
                    Text(tr("Peak", "Пик") + "  " + format(peak))
                    Spacer()
                    Text(tr("Samples", "Замеров") + "  \(values.count)").foregroundStyle(.secondary)
                }.font(.callout.monospacedDigit())
                chart(points, start: time.addingTimeInterval(-seconds))
            } else {
                Text(tr("No readings for this counter yet.", "По этому показателю пока нет данных."))
                    .foregroundStyle(.secondary).padding(.vertical, 8)
            }
        }.padding(12).background(Palette.page).overlay(alignment: .top) { Divider() }
    }
}
