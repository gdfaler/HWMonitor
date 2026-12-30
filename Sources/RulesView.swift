import SwiftUI

extension CoolingRule {
    var title: String {
        switch self {
        case .standard: return tr("Default", "По умолчанию")
        case .never: return tr("Never", "Никогда")
        case .battery: return tr("Background on battery", "В фоне от батареи")
        case .background: return tr("Background only", "Только в фоне")
        case .ask: return tr("Ask first", "Спросить")
        }
    }
}

extension CoolingPolicy.Stage {
    var title: String {
        switch self {
        case .normal: return tr("Normal", "Норма")
        case .warming: return tr("Warming", "Нагрев")
        case .elevated: return tr("Watching", "Наблюдение")
        case .hot: return tr("Hot", "Высокая температура")
        case .critical: return tr("Critical", "Сильный нагрев")
        }
    }
}

struct RuleEditor: View {
    @EnvironmentObject var model: AppModel
    @Local private var name = ""
    private var key: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(tr("Per-app cooling", "Правила для приложений"))
                HStack {
                    TextField(tr("Exact name from Processes", "Название как в списке процессов"), text: $name)
                    Menu(tr("Running apps", "Запущенные")) {
                        ForEach(model.processes.grouped.filter { $0.owned }.sorted { $0.cpu > $1.cpu }.prefix(50)) { row in
                            Button(row.name) { name = row.name }
                        }
                    }.frame(maxWidth: 170)
                    Button(tr("Add", "Добавить")) {
                        model.settings.rules[key] = AppRule(mode: .never)
                        name = ""
                    }.disabled(key.isEmpty || model.settings.rules[key] != nil)
                }
                ForEach(model.settings.rules.keys.sorted(), id: \.self) { app in
                    HStack {
                        Text(app).lineLimit(1)
                        Spacer()
                        Picker(
                            "",
                            selection: Binding(
                                get: { model.settings.rules[app]?.mode ?? .standard },
                                set: { model.settings.rules[app]?.mode = $0 })
                        ) {
                            ForEach(CoolingRule.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                        }.labelsHidden().frame(width: 170)
                        Picker(
                            "CPU",
                            selection: Binding(
                                get: { model.settings.rules[app]?.minimumCPU ?? 0 },
                                set: { model.settings.rules[app]?.minimumCPU = $0 == 0 ? nil : $0 })
                        ) {
                            Text(tr("Global", "Общий")).tag(0.0)
                            ForEach([10, 25, 50, 75, 100, 150, 200], id: \.self) { n in Text("\(n)%").tag(Double(n)) }
                        }.frame(width: 140)
                        Button {
                            model.settings.rules[app] = nil
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).help(tr("Remove rule", "Удалить правило"))
                    }
                }
                Text(
                    tr(
                        "Exclusions and foreground protection take precedence. Approval requests appear here.",
                        "Исключения и защита активного приложения имеют приоритет. Запросы разрешения появятся выше.")
                )
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct IndicatorSettings: View {
    @EnvironmentObject var model: AppModel
    private var names: [String: String] {
        [
            "temp": tr("Temperature", "Температура"), "cpu": "CPU", "gpu": "GPU",
            "mem": tr("RAM", "Память"), "power": tr("Power", "Мощность"), "battery": tr("Battery", "Батарея"),
        ]
    }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 9) {
                CardTitle(tr("Custom menu bar", "Настройка строки меню"))
                Text(
                    tr(
                        "Pick up to four readings in display order. Remove all to use the preset above.",
                        "Выбери до четырех показателей в нужном порядке. Убери все, чтобы вернуть вариант из настроек выше.")
                )
                .font(.caption).foregroundStyle(.secondary)
                HStack {
                    ForEach(model.settings.indicators, id: \.self) { key in
                        Button {
                            model.settings.indicators.removeAll { $0 == key }
                        } label: {
                            Label(names[key] ?? key, systemImage: "xmark.circle")
                        }
                    }
                    Menu(tr("Add", "Добавить")) {
                        ForEach(names.keys.sorted().filter { !model.settings.indicators.contains($0) }, id: \.self) { key in
                            Button(names[key] ?? key) { model.settings.indicators.append(key) }
                        }
                    }.frame(width: 104).disabled(model.settings.indicators.count >= 4)
                }
                Toggle(tr("Color high-temperature warnings", "Цветные предупреждения о нагреве"), isOn: $model.settings.colorTemperature)
                Text(tr("System color normally. Warning at \(Int(model.settings.coolThreshold))° or elevated thermal pressure.",
                        "Обычно цвет системный. Предупреждение при \(Int(model.settings.coolThreshold))° или повышенном тепловом давлении."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(tr("Mini CPU graph", "Мини-график нагрузки CPU"), isOn: $model.settings.showTrend)
            }
        }
    }
}
