# Orbit

A floating radial command menu for macOS. Press **⌥ Space**, point at a segment, and click.

[![Orbit demo](docs/orbit-demo.gif)](Orbit-promo-15s.mp4)

*Click the preview to watch the full video.*

**Version 0.4.** Needs macOS 14 or later, on Apple silicon or Intel. Updates itself with Sparkle.

## Install

Open `Orbit-v0.4.dmg` and drag Orbit onto Applications. The download is signed and notarized
by Apple, so it opens without a warning. Orbit lives in the menu bar, not the Dock. A welcome
window walks you through the shortcut and permissions on first launch.

## Permissions

Orbit asks only for what a feature needs. **Settings…** in its menu shows each one's status,
and its **Open** button lists Orbit in the right System Settings pane, ready to switch on.

- **Accessibility**: brightness, media keys, moving and tiling windows, Transit, Focus and pasting clips.
- **Screen Recording**: window previews in Windows and Window Tile. Quit and reopen Orbit after
  allowing it. Thumbnails are only shown in the ring, never saved or uploaded.
- **Automation**: song info for Spotify and Music. macOS asks the first time you open Media.

## Build from source

Needs Xcode 16 or later.

1. Open `Orbit.xcodeproj` and press **⌘R**. Without a team, Xcode signs to run on your Mac only.
2. To sign with your own Apple team, copy `Config/Signing.local.example.xcconfig` to
   `Config/Signing.local.xcconfig` and put your team ID in it. Git ignores that file, so your
   signing details stay on your Mac.
3. `scripts/make-dmg.sh` builds the release DMG: signed with your Developer ID, notarized and
   stapled. It needs a notarytool profile, made once with
   `xcrun notarytool store-credentials orbit-notary`.

## Keys

- **⌥ Space**: open or close the menu
- **Keep holding ⌥ and tap Space**: step to the next item; let go of ⌥ to choose it
- **Point, scroll or arrow keys**: move between items
- **Click, Return or Space**: open or run the item
- **Esc or right-click**: go back

You can change the shortcut under **Settings…** in Orbit's menu bar menu.

## Clips

Everything you copy is kept: text, links, pictures, files and folders.

1. Copy as usual, with ⌘C or a Copy button. The copy flies into the Orbit icon. Text an app puts on
   the clipboard by itself, such as dictation, is kept without the animation.
2. Press **⌥V**, or click the Orbit icon in the menu bar, then **Clips**. The panel slides in from the
   right edge. ⌥V closes it again, and **Settings…** can change the shortcut.
3. Click a clip. It's pasted into the app you're in.

Type to search. ↑ ↓ and Return, or ⌘1 to ⌘9, work too. Point at a clip to pin it (⌘P) or delete
it (⌘⌫). Pasting needs Accessibility permission; without it, a click copies the clip instead.

Orbit keeps the last 50 copies for 7 days, and pinned ones until you unpin them. They stay in
`~/Library/Application Support/Orbit/Clips` on your Mac, readable only by your account, and are
not encrypted. Time Machine leaves them out, so clips can't be restored from a backup. Copies that a
password manager marks as passwords are skipped. **Settings…** turns
Clips off, which deletes what it kept.

## Segments

- **Volume**: scroll to change the system volume.
- **Brightness**: scroll to change screen brightness. Needs Accessibility permission.
- **Apps**: your most-used apps. Click one to open it.
- **Media**: play, pause and skip in Spotify, Music or any player, with the current song.
- **Windows**: switch to an open window or snap it to a layout. Needs Screen Recording permission.
- **Window Tile**: arrange this screen in columns or a grid, picking which window goes where. Untile puts them back; Clean Space hides the rest.
- **Transit**: every window full screen, in one line. Swipe with two fingers or press ⌥S to move along it.
- **Focus**: pick windows in Orbit's menu bar panel; they come forward, side by side or tiled, and everything else is blurred. Turning it off puts them back.
- **Clips**: the ring closes and the Clips panel slides in, with what you copied.
- **Settings**: Mac System Settings panes, recently used first. Type to filter.

## Files

| File | Role |
|---|---|
| `OrbitApp.swift` | App entry point and menu bar item |
| `AppState.swift` | Segments, options, mode and selection state |
| `RadialMenuView.swift` | Ring drawing, option fan and centre label |
| `RadialMenuController.swift` | Placement and pointer / scroll / click / key handling |
| `ShortcutManager.swift` | Global hot key and hold-to-step |
| `SettingsView.swift` | Settings window: shortcut recorder, keys and permissions |
| `OnboardingView.swift`, `OnboardingDemos.swift`, `OnboardingWindowController.swift` | First-launch welcome window and its animated demos |
| `MediaService.swift` | Now playing and controls for Spotify, Music and other players |
| `SystemControlService.swift` | Volume, brightness and app launching |
| `WindowService.swift` | Window list, thumbnails, layouts and tiling |
| `OrbitMenu.swift`, `GlassKit.swift` | Menu bar icon, its glass panel and the panel's controls |
| `ClipStore.swift`, `ClipsPanel.swift` | Clips: watching the clipboard, keeping copies, and the side panel |
| `TransitService.swift`, `TransitStrip.swift` | Transit: the line of full-screen windows and its icon strip |
| `FocusService.swift`, `FocusTiling.swift`, `FocusOverlay.swift`, `FocusMenu.swift` | Focus: picking and tiling windows, the blur, and its settings |
| `Updates.swift` | Updates through Sparkle |
| `SettingsPaneService.swift` | System Settings panes, recent-first ordering, filtering |
