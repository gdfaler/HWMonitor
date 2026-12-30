import Foundation
import SwiftUI
import AppKit

// MARK: - Процессы для интерфейса

struct ProcRow: Identifiable, Equatable {
    let id: String
    let mainPid: pid_t
    let isGroup: Bool
    var name: String
    var pids: [pid_t]
    var cpu: Double
    var mem: UInt64
    var power: Double
    var pShare: Double
    var owned: Bool
    var throttled: Bool
    var stopped: Bool
    /// Процессы строки в том виде, в каком их видел пользователь: действие не уйдёт другому процессу с тем же pid.
    var targets: [ProcIdentity]
    var gpu: Double?
    var hasCPU = true
    var hasMemory = true
    var hasPower = false
    var cached = false
    var parent: pid_t = 0
    var depth = 0
    var expanded = false
}

@MainActor
final class ProcessStore: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    private(set) var grouped: [ProcRow] = []
    private(set) var topPower: [ProcRow] = []
    private(set) var topCPU: [ProcRow] = []
    private(set) var totalPower = 0.0
    private(set) var throttledCount = 0

    func update(_ rows: [ProcRow], throttled: Int, notify: Bool) {
        grouped = rows
        topPower.removeAll(keepingCapacity: true)
        topCPU.removeAll(keepingCapacity: true)
        totalPower = 0
        for r in rows where r.hasCPU && !r.cached {
            totalPower += r.power
            if topPower.count < 5 || (r.power, r.cpu) > (topPower[4].power, topPower[4].cpu) {
                topPower.append(r)
                topPower.sort { ($0.power, $0.cpu) > ($1.power, $1.cpu) }
                if topPower.count > 5 { topPower.removeLast() }
            }
            if topCPU.count < 2 || r.cpu > topCPU[1].cpu {
                topCPU.append(r)
                topCPU.sort { $0.cpu > $1.cpu }
                if topCPU.count > 2 { topCPU.removeLast() }
            }
        }
        throttledCount = throttled
        if notify { revision &+= 1 }
    }
}

/// Текст в строке меню живёт отдельно от замеров: значок перерисовывает системный процесс,
/// и дёргать его каждую секунду без изменения текста незачем.
struct MenuBarState: Equatable {
    var title = ""
    var heat: MenuHeat?
    var colored = false
    var trend: [Double] = []
}

struct CoolingEvent: Identifiable {
    let id = UUID()
    let time: Date
    let text: String
}

/// Значки и названия приложений по pid.
@MainActor
final class AppIcons {
    static let shared = AppIcons()
    private var names: [pid_t: String] = [:]
    private var icons: [pid_t: NSImage] = [:]
    private var noIcon = Set<pid_t>()

    /// Значки завершившихся приложений не копим: их pid может достаться другому.
    func prune(alive: Set<pid_t>) {
        names = names.filter { alive.contains($0.key) }
        icons = icons.filter { alive.contains($0.key) }
        noIcon.formIntersection(alive)
    }

    func name(_ pid: pid_t) -> String? {
        if let name = names[pid] { return name.isEmpty ? nil : name }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName
        names[pid] = name ?? ""
        return name
    }

    func icon(_ pid: pid_t) -> NSImage? {
        if let icon = icons[pid] { return icon }
        guard !noIcon.contains(pid) else { return nil }
        // Store an 18 pt thumbnail, not all bitmap representations of each icon.
        guard let app = NSRunningApplication(processIdentifier: pid), let image = app.icon else {
            noIcon.insert(pid)
            return nil
        }
        let size = NSSize(width: 18, height: 18)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: rep) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: 36, height: 36))
        NSGraphicsContext.restoreGraphicsState()
        rep.size = size
        let thumbnail = NSImage(size: size)
        thumbnail.addRepresentation(rep)
        if icons.count >= 128, let old = icons.keys.first { icons.removeValue(forKey: old) }
        icons[pid] = thumbnail
        return thumbnail
    }
}
