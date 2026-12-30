import AppKit
import SwiftUI

/// Change the status button in place. The SwiftUI popover exists only during a click.
@MainActor
final class StatusController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model: AppModel
    private var shown: MenuBarState?

    init(model: AppModel) {
        self.model = model
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.toolTip = "HWMonitor"
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        model.onMenuChange = { [weak self] in self?.update($0) }
        update(model.menuBar)
    }

    private func update(_ state: MenuBarState) {
        guard let button = item.button else { return }
        if state.title != shown?.title { button.title = state.title }
        if shown == nil || shown?.heat != state.heat || shown?.colored != state.colored || shown?.trend != state.trend {
            // AppKit must keep control of the label and the normal template symbol.
            button.image = image(state)
            button.toolTip = state.heat == nil ? "HWMonitor" : tr("HWMonitor · High thermal load", "HWMonitor · Сильный нагрев")
            button.setAccessibilityLabel(button.toolTip)
        }
        shown = state
    }

    private func image(_ state: MenuBarState) -> NSImage? {
        let name = state.heat == nil ? "thermometer.medium" : "exclamationmark.triangle.fill"
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "HWMonitor") else { return nil }
        symbol.isTemplate = true
        let trend = state.trend
        let color: NSColor? = state.colored && state.heat != nil ? (state.heat == .critical ? .systemRed : .systemOrange) : nil
        if trend.count < 2 && color == nil { return symbol }
        let size = NSSize(width: trend.count > 1 ? 56 : 17, height: 18)
        let image = NSImage(size: size, flipped: false) { bounds in
            let width = min(16, symbol.size.width * 16 / max(1, symbol.size.height))
            symbol.draw(in: NSRect(x: (16 - width) / 2, y: 1, width: width, height: 16))
            if let color {
                color.setFill()
                bounds.fill(using: .sourceIn)
            }
            guard trend.count > 1 else { return true }
            let path = NSBezierPath()
            for (i, value) in trend.enumerated() {
                let point = NSPoint(x: 17 + 37 * Double(i) / Double(trend.count - 1), y: 2 + 13 * value)
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            (color ?? NSColor.black).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        model.popoverVisible = true
        let host = NSHostingController(rootView: MenuBarView().environmentObject(model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        model.popoverVisible = false
        popover.contentViewController = nil
    }
}
