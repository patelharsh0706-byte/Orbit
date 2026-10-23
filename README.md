# Orbit

A floating radial command menu for macOS. Press **⌥ Space**, point at a segment, and click.

[![Orbit demo](docs/orbit-demo.gif)](Orbit-promo-15s.mp4)

*Click the preview to watch the full video.*

Needs macOS 14+ and Xcode 16+. No dependencies.

## Build & run

1. Open `Orbit.xcodeproj`.
2. In **Signing & Capabilities**, choose your own team.
3. Press **⌘R**. Orbit lives in the menu bar, not the Dock.

## Keys

- **⌥ Space**: open or close the menu
- **Point, scroll or arrow keys**: move between items
- **Click, Return or Space**: open or run the item
- **Esc or right-click**: go back

You can change the shortcut under **Settings…** in Orbit's menu bar menu.

## Segments

- **Volume**: scroll to change the system volume.
- **Brightness**: scroll to change screen brightness. Needs Accessibility permission.
- **Apps**: your most-used apps. Click one to open it.
- **Media**: play/pause, next and previous track (simulated for now).
- **Windows**: switch to an open window or snap it to a layout. Needs Screen Recording permission.
- **Settings**: Mac System Settings panes, recently used first. Type to filter.

## Files

| File | Role |
|---|---|
| `OrbitApp.swift` | App entry point and menu bar item |
| `AppState.swift` | Segments, options, mode and selection state |
| `RadialMenuView.swift` | Ring drawing, option fan and centre label |
| `RadialMenuController.swift` | Placement and pointer / scroll / click / key handling |
| `ShortcutManager.swift` | Global hot key and the shortcut recorder |
| `SystemControlService.swift` | Volume, brightness and app launching |
| `WindowService.swift` | Window list, thumbnails and layouts |
| `SettingsPaneService.swift` | System Settings panes, recent-first ordering, filtering |
