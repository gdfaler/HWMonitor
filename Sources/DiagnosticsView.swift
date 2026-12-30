import SwiftUI

struct DiagnosticsView: View {
    @EnvironmentObject var model: AppModel

    private var data: Diagnostics { model.diagnostics }
    private func duration(_ value: Double) -> String {
        let s = max(0, Int(value.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute().second())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                CardTitle(tr("Last 15 minutes", "Последние 15 минут"))
                Text(tr("Observed", "Есть данные за") + "  " + duration(data.observed))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(model.recording ? tr("Stop recording", "Завершить запись") : tr("Record in background", "Записать в фоне")) {
                    model.toggleRecording()
                }
            }
            HStack(alignment: .top, spacing: 12) {
                ranking(energy: true)
                ranking(energy: false)
            }
            Text(tr("Energy estimates cover reported processes only. A load episode is at least 10 s at ≥25% of one CPU core or ≥10% GPU time. Recording keeps sampling with the window closed.",
                    "Оценка энергии учитывает только доступные счётчики. Эпизод нагрузки — от 10 с при ≥25% одного ядра CPU или ≥10% времени GPU. Запись продолжает сбор при закрытом окне."))
                .font(.caption).foregroundStyle(.secondary)
            if model.memoryRises.contains(where: \.sustained) { MemoryGrowthView(rises: model.memoryRises) }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        CardTitle(tr("Heat events", "Эпизоды нагрева"))
                        Spacer()
                        let severity = thermalSeverity(model.snap.thermalLevel)
                        StatusBadge(severity: severity, label: thermalTitle(model.snap.thermalLevel))
                    }
                    if data.events.isEmpty {
                        Text(tr("No heat events observed yet.", "Эпизодов нагрева пока нет.")).foregroundStyle(.secondary)
                    }
                    ForEach(data.events.prefix(6)) { e in
                        Divider()
                        HStack {
                            Text(stamp(e.id)).monospacedDigit()
                            Text(data.hot && e.id == data.events.first?.id ? tr("Active", "Сейчас") : duration(e.end.timeIntervalSince(e.id)))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(tr("Peak", "Пик") + "  " + fmtTemp(e.peak)).fontWeight(.medium)
                        }
                        if let sample = e.measured {
                            Text(tr("Active near peak", "Активны рядом с пиком") + " · " + sample.formatted(date: .omitted, time: .standard))
                                .font(.caption).foregroundStyle(.secondary)
                            ForEach(e.leaders, id: \.id) { p in
                                HStack {
                                    Text(p.name).lineLimit(1)
                                    Spacer()
                                    Text(p.hasCPU ? "CPU " + fmtNumber(p.cpu, digits: 1) + "%" : "CPU —")
                                    Text("GPU " + (p.gpu.map { fmtNumber($0, digits: 1) + "%" } ?? "—"))
                                        .frame(width: 112, alignment: .trailing)
                                }.font(.callout.monospacedDigit())
                            }
                        } else {
                            Text(tr("No matching process sample.", "Нет близкого по времени замера процессов.")).foregroundStyle(.secondary)
                        }
                    }
                    Text(tr("Thermal pressure, threshold or a rapid rise near it. Activity within 6 s of the peak shows correlation only.",
                            "Фиксируется тепловое давление, достижение порога или резкий рост рядом с ним. Активность в пределах 6 с от пика не доказывает причину нагрева."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(tr("Possible thermal throttling", "Возможный троттлинг"))
                    if data.dips.isEmpty {
                        Text(tr("No matching frequency drops observed.", "Подходящих падений частоты пока нет.")).foregroundStyle(.secondary)
                    }
                    ForEach(data.dips.prefix(6)) { e in
                        HStack {
                            Text(stamp(e.id))
                            Spacer()
                            if data.dipping && e.id == data.dips.first?.id { Text(tr("Active", "Сейчас")).foregroundStyle(.secondary) }
                            Text(duration(e.end.timeIntervalSince(e.id)))
                            Text("−" + fmtNumber(e.gap, digits: 0) + "%").frame(width: 70, alignment: .trailing)
                        }.monospacedDigit()
                    }
                    Text(tr("Requires thermal pressure, ≥70% P-core load and ≥10% below the highest listed frequency. The gap is an estimate. Sleep gaps are excluded.",
                            "При тепловом давлении и загрузке быстрых ядер от 70% показываем частоту на 10% и более ниже максимальной. Это косвенный признак. Время сна исключается."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ranking(energy: Bool) -> some View {
        let list = data.totals.filter { energy ? $0.value.joules > 0 : $0.value.busySeconds > 0 }.sorted { a, b in
            if energy { return a.value.joules > b.value.joules }
            if a.value.bouts != b.value.bouts { return a.value.bouts > b.value.bouts }
            return a.value.busySeconds > b.value.busySeconds
        }
        return Card {
            VStack(alignment: .leading, spacing: 9) {
                CardTitle(energy ? tr("Estimated energy", "Оценка энергии") : tr("Sustained load", "Длительная нагрузка"))
                if list.isEmpty { Text(tr("No readings yet", "Пока нет данных")).foregroundStyle(.secondary) }
                ForEach(list.prefix(5), id: \.key) { entry in
                    HStack {
                        Text(entry.key).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        let v = entry.value
                        Text(energy ? fmtNumber(v.joules / 3.6, digits: 2) + tr(" mWh", " мВт·ч")
                            : "\(v.bouts)×  " + duration(v.busySeconds)).monospacedDigit()
                    }.font(.callout)
                }
            }
        }
    }
}
