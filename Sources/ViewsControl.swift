import SwiftUI

// MARK: - Процессы

struct ProcessesView: View {
    @ObservedObject var store: ProcessStore
    @AppStorage("groupProcesses") private var grouped = true
    @AppStorage("onlyMine") private var onlyMine = false
    @Local private var search = ""
    @Local private var selected: ProcRow? = nil
    @Local private var pendingKill: ProcRow? = nil

    private var model: AppModel { AppModel.shared }

    private var rows: [ProcRow] {
        var list = grouped ? store.grouped : model.flatProcessRows()
        if onlyMine { list = list.filter(\.owned) }
        if !search.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            ProcessTable(rows: rows, selection: selected?.id, inspect: { selected = $0; model.refreshAfterInteraction() }) { pendingKill = $0 }
                .onChange(of: grouped) { selected = nil }
                .onChange(of: onlyMine) { selected = nil }
                .onChange(of: search) { selected = nil }
            if let selected, let trace = model.processHistory.traces[selected.id] {
                ProcessInspector(row: selected, trace: trace, time: model.processHistory.time) { self.selected = nil }
            } else if store.grouped.isEmpty {
                Text(tr("Collecting process counters…", "Собираем показатели процессов…")).padding(8)
            }
            footer
        }
        .searchable(text: $search, placement: .toolbar, prompt: tr("Search by name", "Поиск по названию"))
        .toolbar {
            ToolbarItemGroup {
                Toggle(tr("Group by app", "По приложениям"), isOn: $grouped)
                    .help(tr("Combine an app's processes into one row", "Объединять процессы одного приложения в одну строку"))
                Toggle(tr("Mine only", "Только мои"), isOn: $onlyMine)
                    .help(tr("Hide system processes that can't be controlled", "Скрыть системные процессы, которыми нельзя управлять"))
            }
        }
        .confirmationDialog(tr("Force quit?", "Завершить принудительно?"), isPresented: killBinding, presenting: pendingKill) { row in
            Button(tr("Force Quit “\(row.name)”", "Завершить «\(row.name)»"), role: .destructive) { model.quit(row, force: true) }
        } message: { _ in
            Text(tr("Unsaved data in the app will be lost.", "Несохранённые данные приложения будут потеряны."))
        }
    }

    private var killBinding: Binding<Bool> {
        Binding(get: { pendingKill != nil }, set: { if !$0 { pendingKill = nil } })
    }

    /// Не больше двух строк: текст с неограниченной высотой при расчёте минимального размера окна
    /// складывается в столбик по слову и раздувает всю панель.
    private var footer: some View {
        HStack(spacing: 12) {
            Text(tr("Select a row for history. 100% CPU = one core. GPU time may overlap.",
                    "Выберите строку для графика. 100% CPU — одно ядро. Время GPU может пересекаться."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if store.throttledCount > 0 {
                Text(tr("Slowed down: \(store.throttledCount)", "Замедлено: \(store.throttledCount)")).font(.callout).fixedSize()
                Button(tr("Restore All Priorities", "Вернуть всем приоритет")) { model.releaseAllThrottled() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Управление

struct ProfileButton: View {
    let profile: Profile
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: profile.icon).font(.title3).frame(width: 22, height: 22)
                    Text(profile.title).font(.headline)
                    Spacer()
                    if active { Label(tr("Selected", "Выбран"), systemImage: "checkmark.circle.fill").font(.caption) }
                }
                .foregroundStyle(Palette.ink)
                Text(profile.summary)
                    .font(.callout)
                    .foregroundStyle(Palette.ink2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(active ? Palette.blue : Palette.border, lineWidth: active ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ControlsView: View {
    @EnvironmentObject var model: AppModel
    @Local private var language = Language.override
    @Local private var languageChanged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.page == .settings {
                generalCard
                IndicatorSettings()
            } else {
                Card {
                    Label(tr("macOS controls core assignment. HWMonitor lowers app priority and checks temperature every second during automatic cooling.",
                             "Ядра выбирает macOS. При автоохлаждении HWMonitor снижает приоритет приложений и проверяет температуру каждую секунду."),
                          systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                Text(tr("Presets", "Профили")).font(.title3.weight(.semibold)).foregroundStyle(Palette.ink)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Profile.allCases) { profile in
                        ProfileButton(profile: profile, active: model.activeProfile == profile) { model.apply(profile) }.disabled(model.lowPowerBusy)
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    lowPowerCard
                    awakeCard
                }
                coolingCard
                RuleEditor()
            }
        }
    }

    private var lowPowerCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardTitle(tr("Low Power Mode", "Режим энергосбережения"))
                    Spacer()
                    if model.lowPowerBusy { ProgressView().controlSize(.small) }
                }
                Text(tr("macOS limits the chip clock and screen brightness. It is the strongest way to reduce heat: lower performance, but a noticeably cooler chassis and longer battery life.", "macOS ограничивает частоту чипа и яркость. Самый сильный способ снизить нагрев: производительность ниже, зато корпус заметно холоднее и батареи хватает дольше."))
                    .font(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                if model.lowPower.hasBattery {
                    Toggle(tr("On battery", "При работе от батареи"), isOn: Binding(get: { model.lowPower.battery },
                                                                     set: { model.setLowPower(battery: $0, ac: nil) }))
                }
                Toggle(tr("On power adapter", "При питании от адаптера"), isOn: Binding(get: { model.lowPower.ac },
                                                                  set: { model.setLowPower(battery: nil, ac: $0) }))
                Text(tr("Now: \(model.snap.lowPower ? "on" : "off"). macOS will ask for an administrator password to change it.", "Сейчас: \(model.snap.lowPower ? "включён" : "выключен"). Для изменения macOS запросит пароль администратора."))
                    .font(.caption).foregroundStyle(Palette.muted)
                Button(tr("Open Battery Settings", "Открыть настройки батареи")) { PowerMode.openBatterySettings() }
                    .buttonStyle(.link)
            }
            .disabled(model.lowPowerBusy || !model.lowPower.known)
        }
    }

    private var awakeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(tr("Sleep", "Сон"))
                Text(tr("Useful for long tasks such as rendering, builds or downloads. Works while the monitor is running.", "Пригодится для долгих задач: рендер, сборка, загрузка. Действует, пока монитор запущен."))
                    .font(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                Toggle(tr("Keep Mac awake", "Не давать Mac засыпать"), isOn: $model.settings.keepAwake)
                Toggle(tr("Keep the display on too", "И не гасить экран"), isOn: $model.settings.keepDisplayAwake)
                    .disabled(!model.settings.keepAwake)
            }
        }
    }

    private var coolingCard: some View {
        let s = model.settings
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    CardTitle(tr("Auto-cooling", "Автоохлаждение"))
                    Spacer()
                    if model.coolingActive {
                        StatusBadge(severity: .warning, label: tr("Active now", "Сейчас работает"))
                    }
                    Toggle("", isOn: $model.settings.autoCool).labelsHidden().toggleStyle(.switch)
                }
                Text(tr("Above threshold for 2, 6 or 12 seconds, lower priority for up to 1, 2 or 3 apps. At +10° or severe pressure, allow three immediately.",
                        "Через 2, 6 и 12 секунд перегрева снижается приоритет одного, двух и трех приложений. При превышении порога на 10° или сильном тепловом давлении — до трех сразу."))
                    .font(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
                KeyValue(tr("Current stage", "Текущий этап"), model.snap.tempSoC == nil && model.snap.thermalLevel == 0 ? tr("No temperature data", "Нет данных о температуре") : model.cooling.stage.title)
                ForEach(model.requests) { row in
                    HStack {
                        Text(tr("Lower priority for \(row.name)?", "Снизить приоритет \(row.name)?"))
                        Spacer()
                        Button(tr("Allow", "Разрешить")) { model.answer(row, allow: true) }
                        Button(tr("Skip", "Пропустить")) { model.answer(row, allow: false) }
                    }
                }
                Group {
                    HStack {
                        Text(tr("Chip temperature threshold", "Порог температуры чипа")).frame(width: 240, alignment: .leading)
                        Slider(value: $model.settings.coolThreshold, in: 60...100, step: 1)
                        Text("\(Int(s.coolThreshold))°").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    HStack {
                        Text(tr("Slow down apps using CPU from", "Замедлять при нагрузке CPU от")).frame(width: 240, alignment: .leading)
                        Slider(value: $model.settings.coolMinCPU, in: 5...200, step: 5)
                        Text("\(Int(s.coolMinCPU))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    Text(tr("Chip now: \(fmtTemp(model.snap.tempSoC)). An app counts as done when its load drops below the threshold and the chip has cooled to \(Int(s.coolThreshold - 10))°.", "Сейчас чип: \(fmtTemp(model.snap.tempSoC)). Приложение считается закончившим работу, когда его нагрузка упала ниже порога, а чип остыл до \(Int(s.coolThreshold - 10))°."))
                        .font(.caption).foregroundStyle(Palette.muted)
                    Toggle(tr("Also respond to thermal pressure", "Реагировать на тепловое давление macOS"), isOn: $model.settings.coolOnPressure)
                    Toggle(tr("Leave the app I'm using alone", "Не трогать приложение, с которым я сейчас работаю"), isOn: $model.settings.coolSpareFrontmost)
                    Toggle(tr("Send notifications", "Присылать уведомления"), isOn: $model.settings.coolNotify)
                    HStack {
                        Text(tr("Never slow down", "Никогда не замедлять")).frame(width: 240, alignment: .leading)
                        TextField(tr("comma-separated names, e.g. Safari, Music", "названия через запятую, например: Safari, Музыка"), text: $model.settings.coolExclusions)
                            .textFieldStyle(.roundedBorder)
                    }
                }
                .disabled(!s.autoCool)
                if model.processes.throttledCount > 0 {
                    HStack {
                        Text(tr("Processes slowed down now: \(model.processes.throttledCount)", "Сейчас замедлено процессов: \(model.processes.throttledCount)")).foregroundStyle(Palette.ink2)
                        Button(tr("Restore All Priorities", "Вернуть всем приоритет")) { model.releaseAllThrottled() }
                    }
                    .font(.callout)
                }
                if !model.events.isEmpty {
                    Divider()
                    Text(tr("Log", "Журнал")).font(.caption).foregroundStyle(Palette.muted)
                    ForEach(model.events.prefix(6)) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(event.time, format: .dateTime.hour().minute().second())
                                .foregroundStyle(Palette.muted).monospacedDigit()
                            Text(event.text).foregroundStyle(Palette.ink2)
                        }
                        .font(.caption)
                    }
                }
            }
        }
    }

    private var generalCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(tr("Monitor", "Монитор"))
                HStack {
                    Text(tr("Sensor polling interval", "Частота опроса датчиков")).frame(width: 240, alignment: .leading)
                    Picker(tr("Polling interval", "Частота опроса"), selection: $model.settings.interval) {
                        Text(tr("1 s", "1 с")).tag(1.0)
                        Text(tr("2 s", "2 с")).tag(2.0)
                        Text(tr("5 s", "5 с")).tag(5.0)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                HStack {
                    Text(tr("Show in menu bar", "В строке меню показывать")).frame(width: 240, alignment: .leading)
                    Picker(tr("Menu bar", "Строка меню"), selection: $model.settings.menuBar) {
                        ForEach(MenuBarMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Toggle(tr("Full readings every 5 s while idle", "Полный опрос раз в 5 с в фоновом режиме"), isOn: $model.settings.adaptive)
                Toggle(tr("Keep 7 days of local history", "Хранить историю 7 дней на этом Mac"), isOn: $model.settings.historyEnabled)
                Toggle(tr("Launch at login", "Запускать при входе в систему"), isOn: Binding(get: { model.loginItem },
                                                                       set: { model.setLoginItem($0) }))
                HStack {
                    Text(tr("Language", "Язык")).frame(width: 240, alignment: .leading)
                    Picker(tr("Language", "Язык"), selection: languageBinding) {
                        Text(tr("System", "Как в системе")).tag(Language?.none)
                        ForEach(Language.allCases) { Text($0.nativeName).tag(Language?.some($0)) }
                    }
                    .labelsHidden().fixedSize()
                    if languageChanged {
                        Button(tr("Restart to Apply", "Перезапустить")) { relaunchApp() }
                    }
                }
                Text(tr("Closing the window keeps the monitor in the menu bar. Auto-cooling checks temperature every second even with slower idle polling.", "При закрытом окне монитор остается в строке меню. Автоохлаждение проверяет температуру каждую секунду даже при редком фоновом опросе."))
                    .font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }

    private var languageBinding: Binding<Language?> {
        Binding(get: { language }, set: { choice in
            Language.override = choice
            language = choice
            languageChanged = true
        })
    }
}
