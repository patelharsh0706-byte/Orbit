import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio
import CoreServices

/// Real system actions: volume via Core Audio, brightness via emulated brightness keys,
/// app launching via NSWorkspace. Media and window controls are still simulated.
@MainActor
final class SystemControlService {
    struct AppEntry: Sendable {
        let name: String
        let bundleID: String
        let url: URL
        let score: Double
    }

    /// Volume change per scroll notch (macOS uses 1/16 for its volume keys).
    static let levelStep = 1.0 / 16.0

    /// Installed apps, most-used first. Refreshed in the background.
    private(set) var rankedApps: [AppEntry] = []
    private var isRefreshingApps = false

    init() {
        refreshApps()
    }

    // MARK: - Volume (Core Audio)

    /// Current output volume 0...1, or nil when the default device has no software volume.
    func outputVolume() -> Double? {
        guard let device = defaultOutputDevice() else { return nil }
        var address = Self.volumeAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume)
        return status == noErr ? Double(volume) : nil
    }

    /// Sets the output volume. Returns false when the device does not allow it
    /// (common for HDMI / DisplayPort outputs).
    @discardableResult
    func setOutputVolume(_ value: Double) -> Bool {
        guard let device = defaultOutputDevice() else { return false }
        var address = Self.volumeAddress
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr,
              settable.boolValue else { return false }

        var volume = Float32(min(max(value, 0), 1))
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
        setMuted(volume == 0, device: device)
        return status == noErr
    }

    private static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func setMuted(_ muted: Bool, device: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &address) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    // MARK: - Brightness (emulated brightness keys)

    /// Whether Orbit may post key events. Asks macOS to show the Accessibility prompt when not.
    func ensureAccessibility() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Presses the hardware brightness key once (same as F1 / F2), so macOS changes the
    /// real backlight and shows its own brightness HUD.
    func stepBrightness(up: Bool) {
        let key: Int = up ? 2 : 3 // NX_KEYTYPE_BRIGHTNESS_UP / NX_KEYTYPE_BRIGHTNESS_DOWN
        for isDown in [true, false] {
            let state = isDown ? 0xA : 0xB
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8, // NX_SUBTYPE_AUX_CONTROL_BUTTONS
                data1: (key << 16) | (state << 8),
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Apps (NSWorkspace + Spotlight usage)

    var appOptions: [MenuOption] {
        rankedApps.map { MenuOption(id: $0.bundleID, title: $0.name, symbol: "app.fill", appURL: $0.url) }
    }

    /// Rescans installed apps off the main thread. The menu keeps using the previous list meanwhile.
    func refreshApps() {
        guard !isRefreshingApps else { return }
        isRefreshingApps = true
        Task.detached(priority: .utility) {
            let apps = Self.scanInstalledApps()
            await MainActor.run {
                self.rankedApps = apps
                self.isRefreshingApps = false
            }
        }
    }

    /// Installed apps ranked by how much you use them, using the use count and
    /// last-used date Spotlight keeps for every app. Recent use counts more:
    /// full weight within 7 days, half within 30, a quarter within 90, a tenth after that.
    /// Apps never used sort last, alphabetically.
    nonisolated static func scanInstalledApps() -> [AppEntry] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications",
                     "/System/Applications/Utilities", home + "/Applications"]
        var seen = Set<String>()
        var apps: [AppEntry] = []

        for root in roots {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            for name in names where name.hasSuffix(".app") {
                let path = root + "/" + name
                guard let bundleID = Bundle(path: path)?.bundleIdentifier,
                      bundleID != Bundle.main.bundleIdentifier,
                      seen.insert(bundleID).inserted else { continue }

                var uses = 0
                var lastUsed: Date?
                if let item = MDItemCreate(nil, path as CFString) {
                    uses = (MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? Int) ?? 0
                    lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
                }
                let days = lastUsed.map { Date().timeIntervalSince($0) / 86_400 } ?? .infinity
                let recency = days <= 7 ? 1.0 : days <= 30 ? 0.5 : days <= 90 ? 0.25 : 0.1
                let displayName = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
                apps.append(AppEntry(name: displayName, bundleID: bundleID, url: URL(fileURLWithPath: path), score: Double(uses) * recency))
            }
        }

        return apps.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Launches or activates the app. Returns a status message for the centre label.
    func launchApp(_ option: MenuOption) async -> String {
        guard let url = option.appURL else { return "App not found" }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            refreshApps() // the launch bumps Spotlight's use count
            return "Opened \(option.title)"
        } catch {
            return "Couldn't open \(option.title)"
        }
    }

    // MARK: - Media & windows (simulated)

    func performSimulated(_ option: MenuOption) -> String {
        print("[Orbit] Simulated action: \(option.title)")
        return "\(option.title) (simulated)"
    }
}
