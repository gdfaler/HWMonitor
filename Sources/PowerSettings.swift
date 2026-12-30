import Foundation

struct LowPowerSetting: Equatable {
    var battery = false
    var ac = false
    var hasBattery = true
    var known = false

    static func parse(_ output: String) -> Self {
        var battery: Bool?
        var ac: Bool?
        var section = ""
        var batterySection = false
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Battery Power") {
                section = "battery"
                batterySection = true
            } else if text.hasPrefix("AC Power") {
                section = "ac"
            } else if text.hasSuffix(":") {
                section = ""
            } else {
                let pair = text.split(whereSeparator: \.isWhitespace)
                guard pair.count == 2, pair[0] == "lowpowermode", ["0", "1"].contains(pair[1]) else { continue }
                if section == "battery" { battery = pair[1] == "1" }
                if section == "ac" { ac = pair[1] == "1" }
            }
        }
        guard let ac, !batterySection || battery != nil else { return Self() }
        return Self(battery: battery ?? false, ac: ac, hasBattery: batterySection, known: true)
    }

    func changing(battery b: Bool?, ac a: Bool?) -> Self {
        Self(battery: hasBattery ? (b ?? battery) : false, ac: a ?? ac, hasBattery: hasBattery, known: known)
    }
}

enum PowerDecision: Equatable {
    case commit, cancel, fail, rollback

    static func verify(
        old: LowPowerSetting, target: LowPowerSetting, actual: LowPowerSetting,
        success: Bool, cancelled: Bool
    ) -> Self {
        guard old.known, actual.known else { return .fail }
        if cancelled { return .cancel }
        if success && target == actual { return .commit }
        // Only undo the sources we intended to change. Leave concurrent external edits alone.
        if (old.battery != target.battery && old.battery != actual.battery) || (old.ac != target.ac && old.ac != actual.ac) {
            return .rollback
        }
        return .fail
    }
}
