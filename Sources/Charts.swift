import SwiftUI
import Charts

struct ChartSeries: Identifiable {
    let name: String
    let color: Color
    let metric: Metric
    var id: String { name }
}

/// Ось значений: у всех рядов графика она одна, деления — всегда «круглые» числа.
enum ChartScale {
    case fixed(ClosedRange<Double>, ticks: [Double])
    case decimal(minimumTop: Double)   // от нуля до 1, 2 или 5 × 10ⁿ
    case binary(minimumTop: Double)    // байты: от нуля до степени двойки

    func resolve(top: Double) -> (domain: ClosedRange<Double>, ticks: [Double]) {
        switch self {
        case .fixed(let range, let ticks):
            return (range, ticks)
        case .decimal(let minimum):
            let target = max(top * 1.1, minimum)
            let power = pow(10, floor(log10(target)))
            let mantissa = target / power
            let (lead, parts): (Double, Int) = mantissa <= 1 ? (1, 5) : mantissa <= 2 ? (2, 4) : mantissa <= 5 ? (5, 5) : (10, 5)
            let upper = lead * power
            return (0...upper, (0...parts).map { upper * Double($0) / Double(parts) })
        case .binary(let minimum):
            var upper = minimum
            while upper < top * 1.1 { upper *= 2 }
            return (0...upper, (0...4).map { upper * Double($0) / 4 })
        }
    }
}

/// График истории: линии 2 pt, перекрестие под курсором, значения под курсором — в шапке.
struct HistoryChart: View {
    let title: String
    let points: [HistoryPoint]
    let series: [ChartSeries]
    let window: ClosedRange<Date>
    let scale: ChartScale
    let format: (Double) -> String
    var height: CGFloat = 150

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Local private var hover: Date? = nil

    private var hovered: HistoryPoint? {
        guard let hover else { return nil }
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].t < hover { lo = mid + 1 } else { hi = mid }
        }
        if lo == 0 { return points.first }
        if lo == points.count { return points.last }
        return hover.timeIntervalSince(points[lo - 1].t) <= points[lo].t.timeIntervalSince(hover) ? points[lo - 1] : points[lo]
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                header
                Group {
                    if voiceOver { accessibleChart } else { plot }
                }.frame(height: height)
            }
        }
    }

    private var header: some View {
        let shown = hovered ?? points.last
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            CardTitle(title)
            if let h = hovered {
                Text(h.t, format: .dateTime.hour().minute().second())
                    .font(.caption).foregroundStyle(Palette.muted).monospacedDigit()
            }
            Spacer(minLength: 8)
            if series.count == 1, let only = series.first {
                Text(shown.flatMap { $0[only.metric] }.map(format) ?? "—")
                    .font(.callout).foregroundStyle(Palette.ink).monospacedDigit()
            } else {
                ForEach(series) { s in
                    LegendKey(color: s.color, name: s.name, value: shown.flatMap { $0[s.metric] }.map(format) ?? "—")
                }
            }
        }
    }

    private var axis: (domain: ClosedRange<Double>, ticks: [Double]) {
        if case .fixed = scale { return scale.resolve(top: 0) }
        var peak = 0.0
        for point in points {
            for line in series { peak = max(peak, point[line.metric] ?? 0) }
        }
        return scale.resolve(top: peak)
    }

    /// A single drawing surface per chart instead of a view for every point.
    /// VoiceOver still gets Swift Charts' native adjustable data series below.
    private var plot: some View {
        let axis = axis
        let duration = window.upperBound.timeIntervalSince(window.lowerBound)
        let selected = hovered
        let yLabels = axis.ticks.map(format)
        let timeFormat: Date.FormatStyle = duration > 86400 ? .dateTime.day().month() :
            (duration >= 1800 ? .dateTime.hour().minute() : .dateTime.hour().minute().second())
        return GeometryReader { geometry in
            let width = max(1, geometry.size.width - 64)
            let height = max(1, geometry.size.height - 30)
            Canvas { context, _ in
                let bottom = height + 8
                func x(_ date: Date) -> CGFloat {
                    date.timeIntervalSince(window.lowerBound) / duration * width
                }
                func y(_ v: Double) -> CGFloat {
                    let range = axis.domain
                    return bottom - height * (v - range.lowerBound) / (range.upperBound - range.lowerBound)
                }
                func label(_ text: Text) -> Text {
                    text.font(.caption2).monospacedDigit().foregroundColor(Palette.muted)
                }
                var grid = Path()
                for (index, tick) in axis.ticks.enumerated() {
                    let location = y(tick)
                    grid.move(to: CGPoint(x: 0, y: location))
                    grid.addLine(to: CGPoint(x: width, y: location))
                    context.draw(label(Text(yLabels[index])), at: CGPoint(x: width + 6, y: location), anchor: .leading)
                }
                let ticks = width >= 300 ? 4 : 3
                for i in 0..<ticks {
                    let fraction = Double(i) / Double(ticks - 1)
                    let date = window.lowerBound.addingTimeInterval(duration * fraction)
                    let location = width * fraction
                    grid.move(to: CGPoint(x: location, y: 8))
                    grid.addLine(to: CGPoint(x: location, y: bottom))
                    let anchor: UnitPoint = i == 0 ? .topLeading : (i == ticks - 1 ? .topTrailing : .top)
                    context.draw(label(Text(date, format: timeFormat)), at: CGPoint(x: location, y: bottom + 5), anchor: anchor)
                }
                context.stroke(grid, with: .color(Palette.grid), lineWidth: 1)
                context.clip(to: Path(CGRect(x: -1, y: 7, width: width + 2, height: height + 2)))
                let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                for line in series {
                    var path = Path()
                    var first: CGPoint?
                    func finish() {
                        guard let start = first, let end = path.currentPoint else { return }
                        if series.count == 1 {
                            var area = path
                            area.addLine(to: CGPoint(x: end.x, y: bottom))
                            area.addLine(to: CGPoint(x: start.x, y: bottom))
                            area.closeSubpath()
                            context.fill(area, with: .color(line.color.opacity(0.10)))
                        }
                        if start == end { path.addLine(to: end) }
                        context.stroke(path, with: .color(line.color), style: stroke)
                        first = nil
                        path = Path()
                    }
                    for point in points {
                        guard let value = point[line.metric] else { finish(); continue }
                        let pt = CGPoint(x: x(point.t), y: y(value))
                        if first == nil { first = pt; path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                    finish()
                }
                if let selected {
                    let px = x(selected.t)
                    context.fill(Path(CGRect(x: px, y: 8, width: 1, height: height)), with: .color(Palette.axis))
                    for line in series {
                        guard let value = selected[line.metric] else { continue }
                        let rect = CGRect(x: px - 4, y: y(value) - 4, width: 8, height: 8)
                        context.fill(Path(ellipseIn: rect.insetBy(dx: -2, dy: -2)), with: .color(Palette.card))
                        context.fill(Path(ellipseIn: rect), with: .color(line.color))
                    }
                }
            }
            .onContinuousHover { phase in
                if case .active(let pt) = phase, (0...width).contains(pt.x), (8...(height + 8)).contains(pt.y) {
                    hover = window.lowerBound.addingTimeInterval(duration * pt.x / width)
                } else { hover = nil }
            }
        }
    }

    private var accessibleChart: some View {
        let axis = axis
        return Chart {
            if series.count == 1, let only = series.first {
                ForEach(points) { p in
                    if let v = p[only.metric] {
                        AreaMark(x: .value(tr("Time", "Время"), p.t), y: .value(only.name, v))
                            .foregroundStyle(only.color.opacity(0.10))
                    }
                }
            }
            ForEach(series) { s in
                ForEach(points) { p in
                    if let v = p[s.metric] {
                        LineMark(x: .value(tr("Time", "Время"), p.t), y: .value(s.name, v), series: .value(tr("Series", "Ряд"), s.name))
                            .foregroundStyle(s.color)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            if let h = hovered {
                RuleMark(x: .value(tr("Time", "Время"), h.t))
                    .foregroundStyle(Palette.axis)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                ForEach(series) { s in
                    if let v = h[s.metric] {
                        PointMark(x: .value(tr("Time", "Время"), h.t), y: .value(s.name, v))
                            .foregroundStyle(Palette.card)
                            .symbolSize(140)
                        PointMark(x: .value(tr("Time", "Время"), h.t), y: .value(s.name, v))
                            .foregroundStyle(s.color)
                            .symbolSize(64)
                    }
                }
            }
        }
        .chartXSelection(value: $hover)
        .chartXScale(domain: window)
        .chartYScale(domain: axis.domain)
        .chartLegend(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Palette.grid)
                if window.upperBound.timeIntervalSince(window.lowerBound) > 86400 {
                    AxisValueLabel(format: .dateTime.day().month())
                } else if window.upperBound.timeIntervalSince(window.lowerBound) >= 1800 {
                    AxisValueLabel(format: .dateTime.hour().minute())
                } else {
                    AxisValueLabel(format: .dateTime.hour().minute().second())
                }
            }
        }
        .chartYAxis {
            AxisMarks(values: axis.ticks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Palette.grid)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(format(v)).foregroundStyle(Palette.muted).monospacedDigit()
                    }
                }
            }
        }
    }
}
