import AppKit

/// System Settings panes Orbit can open, with the ones you opened through Orbit listed first.
/// macOS keeps no readable history of panes, so recency only covers panes opened from Orbit.
@MainActor
final class SettingsPaneService {
    struct Pane {
        let title: String
        let symbol: String
        /// The pane's extension bundle ID, opened as `x-apple.systempreferences:<id>`.
        let id: String
    }

    static let panes: [Pane] = [
        Pane(title: "Wi-Fi", symbol: "wifi", id: "com.apple.wifi-settings-extension"),
        Pane(title: "Bluetooth", symbol: "dot.radiowaves.left.and.right", id: "com.apple.BluetoothSettings"),
        Pane(title: "Network", symbol: "network", id: "com.apple.Network-Settings.extension"),
        Pane(title: "Battery", symbol: "battery.100", id: "com.apple.Battery-Settings.extension"),
        Pane(title: "General", symbol: "gearshape", id: "com.apple.systempreferences.GeneralSettings"),
        Pane(title: "About", symbol: "info.circle", id: "com.apple.SystemProfiler.AboutExtension"),
        Pane(title: "Software Update", symbol: "arrow.triangle.2.circlepath", id: "com.apple.Software-Update-Settings.extension"),
        Pane(title: "Storage", symbol: "internaldrive", id: "com.apple.settings.Storage"),
        Pane(title: "AirDrop & Handoff", symbol: "airplayaudio", id: "com.apple.AirDrop-Handoff-Settings.extension"),
        Pane(title: "Login Items", symbol: "list.bullet.rectangle", id: "com.apple.LoginItems-Settings.extension"),
        Pane(title: "Language & Region", symbol: "globe", id: "com.apple.Localization-Settings.extension"),
        Pane(title: "Date & Time", symbol: "clock", id: "com.apple.Date-Time-Settings.extension"),
        Pane(title: "Sharing", symbol: "square.and.arrow.up", id: "com.apple.Sharing-Settings.extension"),
        Pane(title: "Time Machine", symbol: "clock.arrow.circlepath", id: "com.apple.Time-Machine-Settings.extension"),
        Pane(title: "Startup Disk", symbol: "externaldrive", id: "com.apple.Startup-Disk-Settings.extension"),
        Pane(title: "Accessibility", symbol: "accessibility", id: "com.apple.Accessibility-Settings.extension"),
        Pane(title: "Appearance", symbol: "circle.lefthalf.filled", id: "com.apple.Appearance-Settings.extension"),
        Pane(title: "Control Center", symbol: "switch.2", id: "com.apple.ControlCenter-Settings.extension"),
        Pane(title: "Desktop & Dock", symbol: "dock.rectangle", id: "com.apple.Desktop-Settings.extension"),
        Pane(title: "Displays", symbol: "display", id: "com.apple.Displays-Settings.extension"),
        Pane(title: "Spotlight", symbol: "magnifyingglass", id: "com.apple.Spotlight-Settings.extension"),
        Pane(title: "Wallpaper", symbol: "photo", id: "com.apple.Wallpaper-Settings.extension"),
        Pane(title: "Notifications", symbol: "bell.badge", id: "com.apple.Notifications-Settings.extension"),
        Pane(title: "Sound", symbol: "speaker.wave.2", id: "com.apple.Sound-Settings.extension"),
        Pane(title: "Focus", symbol: "moon", id: "com.apple.Focus-Settings.extension"),
        Pane(title: "Screen Time", symbol: "hourglass", id: "com.apple.Screen-Time-Settings.extension"),
        Pane(title: "Lock Screen", symbol: "lock", id: "com.apple.Lock-Screen-Settings.extension"),
        Pane(title: "Privacy & Security", symbol: "hand.raised", id: "com.apple.settings.PrivacySecurity.extension"),
        Pane(title: "Touch ID & Password", symbol: "touchid", id: "com.apple.Touch-ID-Settings.extension"),
        Pane(title: "Users & Groups", symbol: "person.2", id: "com.apple.Users-Groups-Settings.extension"),
        Pane(title: "Internet Accounts", symbol: "at", id: "com.apple.Internet-Accounts-Settings.extension"),
        Pane(title: "Keyboard", symbol: "keyboard", id: "com.apple.Keyboard-Settings.extension"),
        Pane(title: "Mouse", symbol: "computermouse", id: "com.apple.Mouse-Settings.extension"),
        Pane(title: "Trackpad", symbol: "rectangle.and.hand.point.up.left", id: "com.apple.Trackpad-Settings.extension"),
        Pane(title: "Printers & Scanners", symbol: "printer", id: "com.apple.Print-Scan-Settings.extension"),
        Pane(title: "Siri", symbol: "waveform", id: "com.apple.Siri-Settings.extension"),
    ]

    private static let recentsKey = "recentSettingsPanes"
    private static let recentsLimit = 20

    /// Pane IDs, most recently opened first.
    private var recentIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(Self.recentsLimit)), forKey: Self.recentsKey) }
    }

    /// Panes whose title contains `query` (any case): titles starting with it first, then recently
    /// opened, then the rest. Within each group, recent first, then alphabetical.
    func options(matching query: String) -> [MenuOption] {
        let recents = recentIDs
        let matches = Self.panes.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        let startsWith = { (pane: Pane) in
            !query.isEmpty && pane.title.lowercased().hasPrefix(query.lowercased())
        }
        let sorted = matches.sorted { a, b in
            let pa = startsWith(a), pb = startsWith(b)
            if pa != pb { return pa }
            let ra = recents.firstIndex(of: a.id) ?? .max, rb = recents.firstIndex(of: b.id) ?? .max
            return ra != rb ? ra < rb : a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
        return sorted.map { pane in
            MenuOption(id: pane.id, title: pane.title, symbol: pane.symbol,
                       subtitle: recents.contains(pane.id) ? "Recent" : nil)
        }
    }

    /// Opens the pane in System Settings and moves it to the front of the recents.
    func open(_ option: MenuOption) -> String {
        guard let url = URL(string: "x-apple.systempreferences:\(option.id)"),
              NSWorkspace.shared.open(url) else { return "Couldn't open \(option.title)" }
        recentIDs = [option.id] + recentIDs.filter { $0 != option.id }
        return "Opened \(option.title)"
    }
}
