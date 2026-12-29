import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Orbit's settings window: the shortcut to open it, what each segment does,
/// the keys that work inside it, and the permissions it needs.
struct SettingsView: View {
    @ObservedObject var shortcuts: ShortcutManager
    @ObservedObject var updates: Updates
    var clips: ClipStore?
    private enum Recording { case ring, clips }
    @State private var recording: Recording?
    @State private var monitor: Any?
    @State private var accessibility = AXIsProcessTrusted()
    @State private var screenRecording = CGPreflightScreenCaptureAccess()

    /// Permissions can change in System Settings while this window is open.
    private let permissionCheck = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            header

            Section("How to use") {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    Label {
                        Text(step)
                    } icon: {
                        Text("\(index + 1)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22) // keeps the steps lined up
                    }
                }
            }

            Section("Shortcut") {
                shortcutRow("Open Orbit", .ring, shortcuts.combo, standard: .default, error: shortcuts.registrationError)
                if let clips {
                    ClipsShortcut(clips: clips) {
                        shortcutRow("Open Clips", .clips, shortcuts.clipsCombo, standard: .clips, error: shortcuts.clipsError)
                    }
                }
                Text(recording != nil
                     ? "Press the new shortcut, using at least one of ⌃ ⌥ ⌘. Esc cancels."
                     : "Click the shortcut to change it. The keys below follow your choice.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("What's in the ring") {
                ForEach(Segment.allCases) { segment in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(segment.title).fontWeight(.medium)
                            Text(Self.summary(of: segment)).font(.callout).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: segment.symbol)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22) // keeps the titles lined up
                    }
                }
            }

            Section("Keys") {
                ForEach(keys, id: \.keys) { row in
                    LabeledContent {
                        Text(row.action).foregroundStyle(.secondary)
                    } label: {
                        Text(row.keys).font(.system(.body, design: .rounded)).fontWeight(.semibold)
                    }
                }
            }

            if let clips { ClipsSettings(clips: clips) }

            Section("Permissions") {
                permission("Accessibility", granted: accessibility,
                           detail: "Brightness, media keys, moving and tiling windows, pasting clips",
                           pane: "Privacy_Accessibility") {
                    // Adds Orbit to the Accessibility list so the user only has to flip its switch.
                    let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    AXIsProcessTrustedWithOptions(prompt)
                }
                permission("Screen Recording", granted: screenRecording,
                           detail: "Window previews in Windows and Window Tile",
                           pane: "Privacy_ScreenCapture") {
                    // macOS only lists an app under Screen Recording once it has asked for access.
                    CGRequestScreenCaptureAccess()
                }
                permission("Automation", granted: nil,
                           detail: "Song info for Spotify and Music; macOS asks the first time you open Media",
                           pane: "Privacy_Automation")
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)
                Text("Once a day, Orbit asks buildmacapps.com whether a newer version exists. Like any web request, the site sees your IP address and the Orbit version you have. Nothing else is sent.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 700)
        .onReceive(permissionCheck) { _ in
            accessibility = AXIsProcessTrusted()
            screenRecording = CGPreflightScreenCaptureAccess()
        }
        .onDisappear(perform: stopRecording)
    }

    @ViewBuilder
    private func shortcutRow(_ title: String, _ which: Recording, _ combo: KeyCombo, standard: KeyCombo, error: String?) -> some View {
        LabeledContent(title) {
            HStack {
                Button(recording == which ? "Press keys…" : combo.displayString) {
                    let wasRecording = recording == which
                    stopRecording()
                    if !wasRecording { startRecording(which) }
                }
                .frame(minWidth: 110)
                Button("Reset") { save(standard, for: which) }
                    .disabled(combo == standard)
            }
        }
        if let error { Text(error).foregroundStyle(.red).font(.callout) }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "circle.hexagongrid.circle.fill")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
                Text("Orbit").font(.title2).fontWeight(.bold)
                HStack(spacing: 10) {
                    Text("v\(updates.version)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("Check for Updates…") { updates.checkNow() }
                        .controlSize(.small)
                        .disabled(!updates.canCheck)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var holdKeys: String { shortcuts.combo.modifierSymbols }

    // Harsh's wording; the shortcut follows whatever is set above.
    private var steps: [String] {
        [
            "Press \(shortcuts.combo.displayString) anywhere.",
            "The ring opens.",
            "Set your pointer and point at the segment.",
            "Click.",
        ]
    }

    private var keys: [(keys: String, action: String)] {
        let combo = shortcuts.combo
        return [
            ("\(holdKeys) + tap \(combo.keyLabel)", "Open, then step to the next item"),
            ("\(holdKeys)⇧\(combo.keyLabel)", "Step back"),
            ("Let go of \(holdKeys)", "Choose what's highlighted"),
            ("\(holdKeys)Z", "Go back a level, choosing nothing"),
            ("Pointer back to centre, let go", "Cancel"),
            ("Click  ·  ↩", "Choose"),
            ("Scroll  ·  arrow keys", "Move between items, or change a level"),
            ("Esc  ·  right-click", "Back, or close"),
        ]
    }

    private static func summary(of segment: Segment) -> String {
        switch segment {
        case .volume: "Scroll to turn the volume up or down."
        case .brightness: "Scroll to dim or brighten the screen."
        case .apps: "Your most-used apps first. Pick one to open it."
        case .media: "Play, pause and skip in Spotify, Music or any player."
        case .windows: "Switch to any open window, or snap it to a half."
        case .tile: "Arrange this screen in columns or a grid. Untile puts it back."
        case .transit: "Every window fills the screen in one line. ⌥S or a two-finger swipe brings the next."
        case .focus: "Blur everything but the window you're in. Pick more windows from Orbit's menu."
        case .clips: "What you copied, newest first. Click one to paste it."
        case .settings: "Jump to a System Settings pane. Type to filter."
        }
    }

    /// A permission row: whether it's on (nil when macOS can't tell), what it's for, and a way there.
    /// `register` asks macOS for access first, which is what puts Orbit in that pane's list.
    private func permission(_ name: String, granted: Bool?, detail: String, pane: String,
                            register: (() -> Void)? = nil) -> some View {
        LabeledContent {
            Button("Open") {
                if granted != true { register?() }
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                    NSWorkspace.shared.open(url)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: granted == nil ? "questionmark.circle" : granted! ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(granted == nil ? Color.secondary : granted! ? Color.green : Color.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Recording a new shortcut

    private func save(_ combo: KeyCombo, for which: Recording) {
        switch which {
        case .ring: shortcuts.update(combo)
        case .clips: shortcuts.updateClips(combo)
        }
    }

    private func startRecording(_ which: Recording) {
        recording = which
        shortcuts.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
            } else if let combo = KeyCombo(event: event) {
                save(combo, for: which)
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        guard recording != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        shortcuts.resume()
    }
}

/// The Clips shortcut's row, there only while Clips is on.
private struct ClipsShortcut<Row: View>: View {
    @ObservedObject var clips: ClipStore
    @ViewBuilder let row: Row

    var body: some View { if clips.isOn { row } }
}

/// Clips: on or off, and emptying it.
private struct ClipsSettings: View {
    @ObservedObject var clips: ClipStore
    @State private var asking = false
    @State private var turningOff = false

    var body: some View {
        Section("Clips") {
            Toggle("Keep what I copy", isOn: Binding(get: { clips.isOn }, set: { on in
                if on || clips.clips.isEmpty { clips.setOn(on) } else { turningOff = true; asking = true }
            }))
            LabeledContent("\(clips.clips.count) clip\(clips.clips.count == 1 ? "" : "s") kept") {
                Button("Delete All…") { turningOff = false; asking = true }
                    .disabled(clips.clips.isEmpty)
            }
            Text("The last \(ClipStore.limit) things you copied, for 7 days. Pinned ones stay. They're kept only on this Mac, and copies marked as passwords are skipped.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(turningOff ? "Turn off Clips and delete what it kept?" : "Delete all clips?", isPresented: $asking) {
            Button(turningOff ? "Turn Off and Delete" : "Delete All", role: .destructive) {
                if turningOff { clips.setOn(false) } else { clips.clear() }
            }
        } message: {
            Text("Pinned clips are deleted too. This can't be undone.")
        }
    }
}
