import SwiftUI

// MARK: - Процессы

struct ProcNameCell: View {
    let row: ProcRow

    var body: some View {
        HStack(spacing: 6) {
            ProcIcon(pid: row.mainPid)
            Text(row.name).lineLimit(1)
            if row.isGroup, row.pids.count > 1 {
                Text("\(row.pids.count)").font(.caption).foregroundStyle(Palette.muted)
            }
            if row.throttled { tag(tr("slowed", "замедлен"), "tortoise.fill") }
            if row.stopped { tag(tr("paused", "пауза"), "pause.fill") }
            if !row.owned { tag(tr("system", "система"), "lock.fill") }
        }
    }

    private func tag(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption2)
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Palette.grid, in: Capsule())
            .fixedSize()
    }
}

struct ProcessesView: View {
    @ObservedObject var store: ProcessStore
    @AppStorage("groupProcesses") private var grouped = true
    @AppStorage("onlyMine") private var onlyMine = false
    @Local private var search = ""
    @Local private var sortOrder = [KeyPathComparator(\ProcRow.cpu, order: .reverse)]
    @Local private var selection = Set<String>()
    @Local private var pendingKill: ProcRow? = nil

    private var model: AppModel { AppModel.shared }

    private var rows: [ProcRow] {
        var list = grouped ? store.grouped : store.flat
        if onlyMine { list = list.filter(\.owned) }
        if !search.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        // При равных значениях порядок фиксируем по имени, чтобы строки не прыгали между замерами.
        return list.sorted(using: sortOrder + [KeyPathComparator(\ProcRow.name), KeyPathComparator(\ProcRow.id)])
    }

    var body: some View {
        table
            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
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

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(tr("Process", "Процесс"), value: \.name) { row in
                ProcNameCell(row: row)
            }
            TableColumn("CPU", value: \.cpu) { row in
                Text(fmtNumber(row.cpu, digits: 1) + "%").monospacedDigit()
            }
            .width(min: 60, ideal: 70, max: 90)
            TableColumn(tr("Memory", "Память"), value: \.mem) { row in
                Text(fmtBytes(row.mem)).monospacedDigit()
            }
            .width(min: 70, ideal: 80, max: 100)
            TableColumn(tr("Power", "Мощность"), value: \.power) { row in
                Text(row.power > 0.005 ? fmtNumber(row.power, digits: 2) + tr(" W", " Вт") : "—").monospacedDigit()
            }
            .width(min: 70, ideal: 80, max: 100)
            TableColumn(tr("Fast cores", "Быстрые ядра"), value: \.pShare) { row in
                Text(row.pShare >= 0 ? fmtPct(row.pShare) : "—").monospacedDigit()
                    .help(tr("Share of CPU time spent on performance cores", "Доля процессорного времени, проведённая на быстрых ядрах"))
            }
            .width(min: 100, ideal: 110, max: 140)
            TableColumn("") { row in
                Menu {
                    actions(for: row)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .disabled(!row.owned)
                .help(row.owned ? tr("Actions", "Действия") : tr("System process — can't be controlled", "Системный процесс — управление недоступно"))
            }
            .width(34)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }), row.owned {
                actions(for: row)
            }
        }
    }

    /// Не больше двух строк: текст с неограниченной высотой при расчёте минимального размера окна
    /// складывается в столбик по слову и раздувает всю панель.
    private var footer: some View {
        HStack(spacing: 12) {
            Text(tr("“Slow down” in the ⋯ menu moves an app to efficiency cores: it keeps working but heats the chip far less. 100% CPU is one full core.", "«Замедлить» в меню ⋯ переводит приложение на экономичные ядра: оно работает дальше, но греет чип в разы меньше. CPU 100% — одно ядро целиком."))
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

    @ViewBuilder
    private func actions(for row: ProcRow) -> some View {
        Button(row.throttled ? tr("Restore Normal Priority", "Вернуть обычный приоритет") : tr("Slow Down (Efficiency Cores Only)", "Замедлить (только экономичные ядра)")) {
            model.setThrottled(row, !row.throttled)
        }
        Button(row.stopped ? tr("Resume", "Продолжить") : tr("Pause", "Приостановить")) {
            model.setSuspended(row, !row.stopped)
        }
        Divider()
        Button(tr("Quit", "Завершить")) { model.quit(row, force: false) }
        Button(tr("Force Quit…", "Завершить принудительно…"), role: .destructive) { pendingKill = row }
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
            Card {
                Label {
                    Text(tr("\(model.topology.model) has no fan, so there is no fan speed to tune: the chip cools through the chassis, and macOS lowers its clock when it overheats. What you can control is how much heat is produced — with Low Power Mode and by choosing which apps may use the fast cores.", "У \(model.topology.model) нет вентилятора, поэтому обороты настраивать нечем: чип остывает через корпус, а при перегреве macOS сама снижает его частоту. Управлять можно тем, сколько тепла выделяется, — режимом энергосбережения и тем, каким приложениям разрешены быстрые ядра."))
                        .font(.callout)
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(Palette.muted)
                }
            }

            Text(tr("Presets", "Профили")).font(.title3.weight(.semibold)).foregroundStyle(Palette.ink)
            HStack(alignment: .top, spacing: 12) {
                ForEach(Profile.allCases) { profile in
                    ProfileButton(profile: profile, active: model.activeProfile == profile) { model.apply(profile) }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                lowPowerCard
                awakeCard
            }
            coolingCard
            generalCard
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
                Toggle(tr("On battery", "При работе от батареи"), isOn: Binding(get: { model.lowPower.battery },
                                                                 set: { model.setLowPower(battery: $0, ac: nil) }))
                Toggle(tr("On power adapter", "При питании от адаптера"), isOn: Binding(get: { model.lowPower.ac },
                                                                  set: { model.setLowPower(battery: nil, ac: $0) }))
                Text(tr("Now: \(model.snap.lowPower ? "on" : "off"). macOS will ask for an administrator password to change it.", "Сейчас: \(model.snap.lowPower ? "включён" : "выключен"). Для изменения macOS запросит пароль администратора."))
                    .font(.caption).foregroundStyle(Palette.muted)
                Button(tr("Open Battery Settings", "Открыть настройки батареи")) { PowerMode.openBatterySettings() }
                    .buttonStyle(.link)
            }
            .disabled(model.lowPowerBusy)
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
                Text(tr("When the chip overheats, the heaviest background apps are moved to efficiency cores. They keep working, just slower. Priority comes back on its own when the app finishes its heavy work or you switch to it.", "Когда чип перегревается, самые прожорливые фоновые приложения переводятся на экономичные ядра. Они продолжают работать, но медленнее. Приоритет возвращается сам, когда приложение закончит тяжёлую работу или вы на него переключитесь."))
                    .font(.callout).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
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
                    Toggle(tr("Also react when macOS starts throttling on its own", "Срабатывать и когда macOS сама начала снижать частоту"), isOn: $model.settings.coolOnPressure)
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
                Text(tr("You can close the window — the monitor stays in the menu bar and keeps watching the temperature.", "Окно можно закрыть — монитор останется в строке меню и продолжит следить за температурой."))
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
