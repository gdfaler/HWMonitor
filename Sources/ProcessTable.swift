import AppKit
import SwiftUI

/// Keep a single AppKit table and recycle only the cells visible in the viewport.
/// The SwiftUI parent still owns the filters, toolbar and destructive confirmation.
struct ProcessTable: NSViewRepresentable {
    let rows: [ProcRow]
    let selection: String?
    let inspect: (ProcRow?) -> Void
    let confirmQuit: (ProcRow) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = ProcessList(frame: scroll.bounds)
        table.configure()
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? ProcessList else { return }
        table.inspect = inspect
        table.confirmQuit = confirmQuit
        if selection == nil { table.clearSelection() }
        if table.needsUpdate(rows) { table.replace(rows) }
    }
}

private final class ProcessList: NSTableView, NSTableViewDelegate, NSTableViewDataSource {
    private var records: [ProcRow] = []
    private var roots: [ProcRow] = []
    private var openGroups = Set<String>()
    private var updating = false
    var inspect: ((ProcRow?) -> Void)?
    var confirmQuit: ((ProcRow) -> Void)?

    func configure() {
        style = .inset
        usesAlternatingRowBackgroundColors = true
        allowsMultipleSelection = true
        rowHeight = 24
        columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        allowsColumnReordering = true
        autoresizingMask = [.width]
        func column(_ id: String, _ label: String, _ width: CGFloat, _ minimum: CGFloat) {
            let column = NSTableColumn(identifier: .init(id))
            column.title = label
            column.minWidth = minimum
            column.width = width
            if id != "actions" {
                column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id == "name")
                column.resizingMask = id == "name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            } else { column.resizingMask = [] }
            if id == "pShare" {
                column.headerToolTip = tr("Share of CPU time spent on performance cores", "Доля процессорного времени на быстрых ядрах")
            }
            addTableColumn(column)
        }
        column("name", tr("Process", "Процесс"), 330, 180)
        column("cpu", "CPU", 74, 60)
        column("gpu", "GPU", 70, 54)
        tableColumns.last?.headerToolTip = tr("GPU time per second. Concurrent work can overlap. A dash means no counter.", "Время GPU за секунду. Задачи могут пересекаться. Прочерк означает отсутствие данных.")
        column("mem", tr("Memory", "Память"), 88, 70)
        column("power", tr("Power", "Мощность"), 90, 70)
        column("pShare", tr("Fast cores", "Быстрые ядра"), 118, 100)
        column("actions", "", 34, 34)
        sortDescriptors = [NSSortDescriptor(key: "cpu", ascending: false)]
        dataSource = self
        delegate = self
    }

    func clearSelection() {
        guard selectedRow >= 0 else { return }
        updating = true
        deselectAll(nil)
        updating = false
    }

    func needsUpdate(_ rows: [ProcRow]) -> Bool {
        !openGroups.isEmpty || roots != rows
    }

    func replace(_ values: [ProcRow]) {
        updating = true
        defer { updating = false }
        roots = values
        if !openGroups.isEmpty { openGroups.formIntersection(values.map(\.id)) }
        let selected = Set(selectedRowIndexes.compactMap { records.indices.contains($0) ? records[$0].id : nil })
        let order = sortDescriptors.compactMap { d in d.key.map { ($0, d.ascending) } }
        let previous = records
        let ordered = values.sorted { a, b in
            for (key, ascending) in order {
                switch key {
                case "gpu":
                    if let x = a.gpu, let y = b.gpu {
                        if x != y { return (x < y) == ascending }
                    } else if a.gpu != b.gpu { return a.gpu != nil }
                case "cpu" where a.cpu != b.cpu: return (a.cpu < b.cpu) == ascending
                case "mem" where a.mem != b.mem: return (a.mem < b.mem) == ascending
                case "power" where a.power != b.power: return (a.power < b.power) == ascending
                case "pShare" where a.pShare != b.pShare: return (a.pShare < b.pShare) == ascending
                case "name":
                    let comparison = a.name.localizedStandardCompare(b.name)
                    if comparison != .orderedSame { return (comparison == .orderedAscending) == ascending }
                default: break
                }
            }
            return a.name == b.name ? a.mainPid < b.mainPid : a.name < b.name
        }
        records = ordered
        if !openGroups.isEmpty {
            records = ordered.flatMap { row -> [ProcRow] in
                guard openGroups.contains(row.id), row.isGroup, row.pids.count > 1 else { return [row] }
                var parent = row
                parent.expanded = true
                return [parent] + AppModel.shared.memberRows(row)
            }
        }
        // Cells never capture a row. Keep their AppKit layout and change only
        // the visible values, even when the order changed.
        if previous.count != records.count { noteNumberOfRowsChanged() }
        enumerateAvailableRowViews { view, index in
            guard self.records.indices.contains(index) else { return }
            let row = self.records[index]
            if previous.indices.contains(index) && previous[index] == row { return }
            for col in self.tableColumns.indices {
                if let cell = view.view(atColumn: col) as? ProcessCell {
                    cell.show(row, column: self.tableColumns[col].identifier.rawValue)
                } else if let button = view.view(atColumn: col) as? NSButton {
                    self.configureAction(button, for: row)
                }
            }
        }
        if !selected.isEmpty {
            selectRowIndexes(IndexSet(records.indices.filter { selected.contains(records[$0].id) }), byExtendingSelection: false)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        inspect?(records.indices.contains(selectedRow) ? records[selectedRow] : nil)
    }

    @objc private func toggleGroup(_ sender: NSButton) {
        let index = row(for: sender)
        guard records.indices.contains(index), records[index].isGroup else { return }
        let key = records[index].id
        if !openGroups.insert(key).inserted {
            openGroups.remove(key)
            if records.indices.contains(selectedRow), records[selectedRow].depth > 0,
               records[index].pids.contains(records[selectedRow].mainPid) {
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        }
        replace(roots)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        replace(roots)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let id = tableColumn?.identifier, records.indices.contains(index) else { return nil }
        let row = records[index]
        let reused = makeView(withIdentifier: id, owner: self)
        if id.rawValue == "actions" {
            let button = (reused as? NSButton) ?? NSButton(image: NSImage(systemSymbolName: "ellipsis.circle",
                accessibilityDescription: tr("Actions", "Действия")) ?? NSImage(), target: self, action: #selector(openMenu(_:)))
            button.identifier = id
            button.isBordered = false
            configureAction(button, for: row)
            return button
        }
        let cell = (reused as? ProcessCell) ?? ProcessCell(column: id)
        cell.disclosure?.target = self
        cell.disclosure?.action = #selector(toggleGroup(_:))
        cell.show(row, column: id.rawValue)
        return cell
    }

    private func configureAction(_ button: NSButton, for row: ProcRow) {
        button.isEnabled = row.owned
        button.toolTip = row.owned ? tr("Actions", "Действия") : tr("System process", "Системный процесс")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        return actions(for: index)
    }

    @objc private func openMenu(_ sender: NSButton) {
        actions(for: row(for: sender))?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY), in: sender)
    }

    /// Freeze the exact identities the user saw when the menu opened. A later
    /// sort or a reused PID must never redirect an action to another process.
    private func actions(for index: Int) -> NSMenu? {
        guard records.indices.contains(index), records[index].owned else { return nil }
        let row = records[index]
        let menu = NSMenu()
        let model = AppModel.shared
        if row.isGroup {
            let item = menu.addItem(withTitle: tr("Cooling rule", "Правило охлаждения"), action: nil, keyEquivalent: "")
            let rules = NSMenu()
            for mode in CoolingRule.allCases {
                let choice = MenuAction(mode.title) {
                    var rule = model.rule(for: row)
                    rule.mode = mode
                    model.setRule(rule, for: row)
                }
                choice.state = model.rule(for: row).mode == mode ? .on : .off
                rules.addItem(choice)
            }
            item.submenu = rules
        }
        menu.addItem(MenuAction(row.throttled ? tr("Restore Normal Priority", "Вернуть обычный приоритет") :
                                tr("Lower Priority", "Снизить приоритет")) { model.setThrottled(row, !row.throttled) })
        menu.addItem(MenuAction(row.stopped ? tr("Resume", "Продолжить") : tr("Pause", "Приостановить")) {
            model.setSuspended(row, !row.stopped)
        })
        menu.addItem(.separator())
        menu.addItem(MenuAction(tr("Quit", "Завершить")) { model.quit(row, force: false) })
        menu.addItem(MenuAction(tr("Force Quit…", "Завершить принудительно…")) { [weak self] in self?.confirmQuit?(row) })
        return menu
    }
}

private final class MenuAction: NSMenuItem {
    private let performAction: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        performAction = action
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("Programmatic menu item") }

    @objc private func invoke() { performAction() }
}

private final class ProcessCell: NSTableCellView {
    private(set) var disclosure: NSButton?
    init(column: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = column
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = .byTruncatingTail
        if column.rawValue == "name" {
            let toggle = NSButton()
            toggle.bezelStyle = .disclosure
            toggle.setButtonType(.onOff)
            toggle.title = ""
            toggle.controlSize = .small
            toggle.setAccessibilityLabel(tr("Show processes", "Раскрыть процессы"))
            disclosure = toggle
            addSubview(toggle)
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            addSubview(icon)
            imageView = icon
        } else {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("Programmatic table cell") }

    override func layout() {
        super.layout()
        let indent = CGFloat(previous?.depth ?? 0) * 14 + 17
        disclosure?.frame = NSRect(x: 0, y: bounds.midY - 8, width: 16, height: 16)
        let left: CGFloat = imageView == nil ? 0 : indent + 24
        imageView?.frame = NSRect(x: indent, y: bounds.midY - 9, width: 18, height: 18)
        textField?.frame = NSRect(x: left, y: bounds.midY - 9, width: max(0, bounds.width - left), height: 18)
    }

    private var previous: ProcRow?

    func show(_ row: ProcRow, column: String) {
        let old = previous
        previous = row
        guard let label = textField else { return }
        switch column {
        case "name":
            if let old, row.id == old.id, row.depth == old.depth, row.expanded == old.expanded,
               row.mainPid == old.mainPid, row.name == old.name, row.owned == old.owned,
               row.pids.count == old.pids.count, row.stopped == old.stopped, row.throttled == old.throttled { return }
            disclosure?.isHidden = !row.isGroup || row.pids.count < 2
            disclosure?.state = row.expanded ? .on : .off
            if old?.depth != row.depth { needsLayout = true }
            let icon = row.owned ? AppIcons.shared.icon(row.mainPid) : nil
            imageView?.image = icon ?? NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
            var badges: [String] = []
            if row.isGroup && row.pids.count > 1 { badges.append("\(row.pids.count)") }
            if !row.isGroup { badges.append("PID \(row.mainPid)") }
            if row.throttled { badges.append(tr("slowed", "замедлен")) }
            if row.stopped { badges.append(tr("paused", "пауза")) }
            if !row.owned { badges.append(tr("system", "система")) }
            let text = NSMutableAttributedString(string: row.name, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
            if !badges.isEmpty {
                text.append(NSAttributedString(string: "   " + badges.joined(separator: " · "),
                    attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]))
            }
            label.attributedStringValue = text
            toolTip = processDescription(row.name) ?? text.string
        case "cpu" where old?.cached != row.cached || old?.hasCPU != row.hasCPU || old.map({ ($0.cpu * 10).rounded() }) != (row.cpu * 10).rounded():
            label.stringValue = row.hasCPU ? (row.cached ? "≈ " : "") + fmtNumber(row.cpu, digits: 1) + "%" : "—"
        case "gpu" where old == nil || old?.gpu.map({ ($0 * 10).rounded() }) != row.gpu.map({ ($0 * 10).rounded() }):
            label.stringValue = row.gpu.map { fmtNumber($0, digits: 1) + "%" } ?? "—"
        case "mem" where old?.cached != row.cached || old?.mem != row.mem || old?.hasMemory != row.hasMemory:
            label.stringValue = row.hasMemory ? (row.cached ? "≈ " : "") + fmtBytes(row.mem) : "—"
        case "power" where old?.power != row.power || old?.hasPower != row.hasPower: label.stringValue = row.hasPower ? fmtNumber(row.power, digits: 2) + tr(" W", " Вт") : "—"
        case "pShare" where old?.pShare != row.pShare: label.stringValue = row.pShare >= 0 ? fmtPct(row.pShare) : "—"
        default: break
        }
    }
}
