# Orbit

A floating radial command menu for macOS. Press **⌥ Space**, point or scroll to a segment, and click.

Needs macOS 14+ and Xcode 16+. It has no dependencies and uses only public APIs: SwiftUI, AppKit, Core Audio, NSWorkspace and the Carbon hot-key API.

## Build & run in Xcode

1. Open `Orbit.xcodeproj`.
2. Select the **Orbit** scheme and **My Mac** as the destination.
3. Press **⌘R**. No signing team is needed because the project signs to run locally.
4. No Dock icon appears. Look for the Orbit icon in the menu bar.

From the command line:

```bash
xcodebuild -project Orbit.xcodeproj -scheme Orbit -derivedDataPath build/DerivedData build
```

```bash
open build/DerivedData/Build/Products/Debug/Orbit.app
```

## Using it

| Input | Browsing segments | Inside Volume / Brightness | Inside Apps / Media / Windows |
|---|---|---|---|
| Move the pointer | Highlights the segment in that direction | — | — |
| Scroll, or use the arrow keys | Cycles segments (scrolling down goes clockwise) | Changes the level by 1/16 | Cycles the options |
| Click on the ring, or press Return / Space | Opens the segment | Done (closes the menu) | Runs the option |
| Click the centre, right-click, or press Esc | Closes the menu | Goes back | Goes back |
| ⌥ Space again, or click outside | Closes the menu | Closes the menu | Closes the menu |

What each segment does:

- **Volume**: real. It reads and sets the default output device through Core Audio, and unmutes when you raise it above 0. Outputs with no software volume, such as most HDMI and DisplayPort outputs, show "Volume not adjustable on this output".
- **Apps**: real. It opens Finder, Safari, Terminal or System Settings with `NSWorkspace`.
- **Brightness, Media, Windows**: simulated. They update the UI and print `[Orbit] Simulated …` to the Xcode console.
- **Settings**: opens a list of macOS System Settings panes. Panes you opened from Orbit come first, marked *Recent*. Orbit saves up to 20 in UserDefaults, because macOS keeps no history of panes that apps can read. Type letters to narrow the list, press Delete to remove a letter, and press Esc to clear what you typed. Orbit's own shortcut settings are under **Settings…** in the menu bar icon's menu.

## Test checklist

1. Run the app, then press ⌥ Space over any app. The ring should spring open around the cursor.
2. Press it near a screen corner. The ring should stay fully on screen.
3. Move the pointer around. The highlight and centre label should follow it.
4. Scroll. The segments should cycle.
5. Open **Volume** and scroll. The system volume and the menu bar volume indicator should change.
6. Open **Apps**, scroll to Safari and click. Safari should launch, and the centre should show "Opened Safari".
7. Open **Media** or **Windows** and click an option. The console should print a simulated action.
8. Open **Settings** on the ring and type `blu`. Only Bluetooth should be left. Press Return and System Settings should open on Bluetooth. Open Settings again and Bluetooth should be at the top, marked Recent.
9. Choose **Settings…** from the menu bar icon's menu, record ⌃⌥O, close the window and press ⌃⌥O. The menu should open.

## Files

| File | Role |
|---|---|
| `OrbitApp.swift` | App entry point, menu bar item and app delegate wiring |
| `AppState.swift` | Segments, options, mode and selection state |
| `RadialMenuView.swift` | Ring drawing, highlight and the centre label |
| `RadialMenuController.swift` | Panel placement, pointer / scroll / click / key handling, actions |
| `ShortcutManager.swift` | Global hot key (Carbon `RegisterEventHotKey`) and the shortcut recorder |
| `SystemControlService.swift` | Core Audio volume, NSWorkspace app launching, simulated controls |
| `SettingsPaneService.swift` | System Settings pane list, recent-first ordering, type-to-filter |

Bluetooth earbud control is intentionally not part of version one.
