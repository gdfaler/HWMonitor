import AppKit

/// Язык интерфейса. Его выбирает macOS: язык системы или отдельная настройка для приложения
/// (System Settings → General → Language & Region → Applications). Переключатель в «Управлении»
/// записывает AppleLanguages в настройки самого приложения; язык меняется после перезапуска.
enum Language: String, CaseIterable, Identifiable {
    case en, ru

    var id: String { rawValue }

    static let current: Language = Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true ? .ru : .en

    /// Язык, выбранный в самом приложении; nil — как в системе.
    static var override: Language? {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let list = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String],
                  let first = list.first else { return nil }
            return first.hasPrefix("ru") ? .ru : .en
        }
        set {
            if let newValue {
                UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
        }
    }

    var nativeName: String { self == .ru ? "Русский" : "English" }
}

/// Строка интерфейса на двух языках: английский — первым, русский — вторым.
func tr(_ en: String, _ ru: String) -> String {
    Language.current == .ru ? ru : en
}

/// Перезапуск приложения, чтобы применить другой язык.
func relaunchApp() {
    let relauncher = Process()
    relauncher.executableURL = URL(fileURLWithPath: "/bin/sh")
    relauncher.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
    try? relauncher.run()
    NSApp.terminate(nil)
}
