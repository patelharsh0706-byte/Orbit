import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global shortcut stored as a Carbon key code + Carbon modifier mask.
struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var keyLabel: String

    static let `default` = KeyCombo(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(optionKey), keyLabel: "Space")

    var displayString: String {
        var result = ""
        if carbonModifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        return result + keyLabel
    }

    /// The combo's modifiers as AppKit flags, for checking whether they're still held.
    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    /// Builds a combo from a key-down event, or nil when no ⌃/⌥/⌘ modifier is held.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        guard mods & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }

        keyCode = UInt32(event.keyCode)
        carbonModifiers = mods
        keyLabel = Self.label(for: event)
    }

    init(keyCode: UInt32, carbonModifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.keyLabel = keyLabel
    }

    private static func label(for event: NSEvent) -> String {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        default: return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }
}

/// Registers the global activation shortcut with the Carbon hot-key API
/// (public, works without Accessibility permission, and consumes the keystroke).
@MainActor
final class ShortcutManager: ObservableObject {
    @Published private(set) var combo: KeyCombo
    @Published private(set) var registrationError: String?

    var onTrigger: (() -> Void)?
    /// The shortcut plus ⇧, pressed while holding the shortcut's modifiers (hold mode only).
    var onStepBack: (() -> Void)?
    /// The shortcut's modifiers + Z, pressed while holding (hold mode only): go back a level.
    var onBack: (() -> Void)?

    private var hotKeyRef: EventHotKeyRef?
    private var stepBackRef: EventHotKeyRef?
    private var backRef: EventHotKeyRef?
    private static let triggerID: UInt32 = 1
    private static let stepBackID: UInt32 = 2
    private static let backID: UInt32 = 3
    private var handlerRef: EventHandlerRef?
    private static let defaultsKey = "activationShortcut"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(KeyCombo.self, from: data) {
            combo = saved
        } else {
            combo = .default
        }
        installHandler()
        register()
    }

    func update(_ newCombo: KeyCombo) {
        combo = newCombo
        if let data = try? JSONEncoder().encode(newCombo) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        register()
    }

    func resetToDefault() { update(.default) }

    /// Temporarily releases the hot key so the recorder can capture the same combo.
    func suspend() { unregister() }
    func resume() { register() }

    /// While Orbit is held open, also listen for the shortcut + ⇧ to step backwards and the
    /// modifiers + Z to go back. Registered only for the hold so they aren't taken from other apps.
    func beginHold() {
        if stepBackRef == nil, combo.carbonModifiers & UInt32(shiftKey) == 0 {
            RegisterEventHotKey(combo.keyCode, combo.carbonModifiers | UInt32(shiftKey), Self.hotKeyID(Self.stepBackID),
                                GetApplicationEventTarget(), 0, &stepBackRef)
        }
        if backRef == nil, combo.keyCode != UInt32(kVK_ANSI_Z) {
            RegisterEventHotKey(UInt32(kVK_ANSI_Z), combo.carbonModifiers, Self.hotKeyID(Self.backID),
                                GetApplicationEventTarget(), 0, &backRef)
        }
    }

    func endHold() {
        if let stepBackRef { UnregisterEventHotKey(stepBackRef) }
        if let backRef { UnregisterEventHotKey(backRef) }
        stepBackRef = nil
        backRef = nil
    }

    private static func hotKeyID(_ id: UInt32) -> EventHotKeyID {
        EventHotKeyID(signature: OSType(0x4F52_4254), id: id) // 'ORBT'
    }

    private func register() {
        unregister()
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, Self.hotKeyID(Self.triggerID),
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        registrationError = status == noErr ? nil : "\(combo.displayString) is unavailable (error \(status)). Try another shortcut."
    }

    private func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        endHold()
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return noErr }
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let manager = Unmanaged<ShortcutManager>.fromOpaque(userData).takeUnretainedValue()
            // Carbon delivers hot-key events on the main thread.
            MainActor.assumeIsolated {
                switch hotKey.id {
                case ShortcutManager.stepBackID: manager.onStepBack?()
                case ShortcutManager.backID: manager.onBack?()
                default: manager.onTrigger?()
                }
            }
            return noErr
        }, 1, &spec, context, &handlerRef)
    }
}

/// Settings window content: shows and records the activation shortcut.
struct SettingsView: View {
    @ObservedObject var shortcuts: ShortcutManager
    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        Form {
            LabeledContent("Open Orbit") {
                HStack {
                    Button(isRecording ? "Press keys…" : shortcuts.combo.displayString) {
                        isRecording ? stopRecording() : startRecording()
                    }
                    .frame(minWidth: 110)
                    Button("Reset") { shortcuts.resetToDefault() }
                        .disabled(shortcuts.combo == .default)
                }
            }
            if let error = shortcuts.registrationError {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            Text("Use at least one of ⌃ ⌥ ⌘. Press Esc to cancel recording.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .onDisappear(perform: stopRecording)
    }

    private func startRecording() {
        isRecording = true
        shortcuts.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
            } else if let combo = KeyCombo(event: event) {
                shortcuts.update(combo)
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        shortcuts.resume()
    }
}
