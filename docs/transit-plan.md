# Orbit v0.2 plan: Transit (all windows in one straight line)

Status: draft for review. Nothing is built yet.
Legend: **(You)** = your call. **(Me) ⚠** = my default, change it if you disagree.

## 0. Your decisions so far (2026-12-16)

- **Name: Transit** (Transit mode), chosen 2026-12-16 over Switch Tabs. A new ring segment between Window Tile and Settings; clicking it
  turns the feature on, clicking it again turns it off (shown in the demo; ⚠ (Me) until you confirm).
- **Approach B, on demand.**
- **Every window fills the whole screen** (visible frame: below the menu bar, above the
  Dock). No column widths, no width cycling, no moving columns. One app per screen.
- **⌥S goes to the next app** while Transit is on. No three-key combos.
- **Two-finger swipe sideways goes to the next / previous app.**

What this changes in the plan below: the strip math is simpler (column *i* sits at
`i × screenWidth`), the width/move keys in §4 are dropped, and decisions 2, 4 and 5 in §6
are replaced by the ones here.

Still open (You):

| # | Decision | Options | Consequence |
|---|---|---|---|
| a | Two-finger swipe with nothing held | 1. Take every sideways two-finger swipe while Transit is on. 2. Take only a strong flick; slow sideways scrolls still reach the app. 3. Require ⌥ held while swiping | 1 is simplest but breaks sideways scrolling in apps (wide tables, timelines, maps, code) and Safari's back/forward swipe while Transit is on. 2 keeps most of that, but a fast scroll in a wide sheet would jump apps. 3 never conflicts but isn't "just two fingers" |
| b | ⌥S as a global key | Keep ⌥S fixed / ⌥S by default, changeable in Settings | ⌥S types ß on Mac layouts and Orbit would take it from every app while Transit is on (registered only while on); German keyboards lose a letter. Changeable costs little: the shortcut recorder already exists |
| c | How Transit turns on and off | Ring + menu bar only (⚠ (Me) shown in the demo) / its own key | A key is faster; another global key takes another keystroke from apps |
| e | Going back | ⌥⇧S (⚠ (Me) shown in the demo) / none, ⌥S goes round only | Without a back key, the previous app is a full lap away on the keyboard |
| f | After the last app, ⌥S… | goes round to the first (⚠ (Me) shown in the demo) / stops | Going round means one key reaches every app |
| g | Mouse users (no sideways swipe) | ⌥ + scroll wheel / ⌥S only | ⌥S already covers them from the keyboard |
| d | Which windows join | All on this display / only visible ones | Minimised and hidden apps: include (they'd un-minimise) or skip |

### Menu bar panel (asked for 2026-12-16)

While Transit is on, Orbit shows a menu bar item (icon + "2/4" = app 2 of 4). Clicking it
opens a panel:

- Header: Transit, the current line and app count, and an on/off switch.
- **Lines:** separate rows of full-screen apps, like workspaces (shown: up to 4, plus New).
  Swiping and ⌥S move within the current line.
- **Apps in this line**, in swipe order: click to jump, × to take an app out (its window stays
  open), **+ Add app** lists open windows that aren't in any line.

Open (You): how many lines; whether a swipe or a key moves between lines; whether a newly opened
window joins the current line automatically (shown in the demo) or waits under Add app; what
happens to windows of the lines you're not on (hidden, or left where they were); whether lines
are remembered after a restart (UserDefaults, no database).

### UX decisions (2026-12-16)

- **Works with no setup** (very important): the first time Transit turns on, every open window
  joins line 1, most recently used first. Lines and Add app stay out of the way until wanted.
- **Short first-time tour** (very important): three cards (two-finger swipe, ⌥S, the menu bar
  item), shown once, skippable; Settings can show it again. Can reuse `OnboardingDemos.swift`.
- **Tell same-app windows apart:** each window is its own stop in the line; the icon strip and
  the panel show a number badge and the window title ("Safari · Docs", "Safari · GitHub").
- **Later, only if needed:** hold ⌥ and tap S to move a highlight along the strip, let go to jump.

### Build status (2026-12-16, branch `transit-mode`, uncommitted)

Built and compiling: `TransitService.swift`, `TrackpadSwipeTap.swift`, `TransitStrip.swift`, ⌥S/⌥⇧S in
`ShortcutManager`, a Transit ring segment (between Window Tile and Settings) and a menu bar item.
Not yet: the Transit menu bar panel (lines, Add app), the first-time tour, crash recovery,
sliding the real windows, multiple displays.

Implementation choices made for this first build ⚠ (Me), each easy to change:
- Sliding (updated after first try): a switch shows pictures of the current and next window side by
  side in a screen-sized layer and slides them (0.32 s for ⌥S); a swipe moves them with the fingers
  and finishes the slide when they lift. The real window switches underneath, so when the layer goes
  the real window is exactly where its picture was. Needs Screen Recording (Orbit already asks for
  it for Windows thumbnails); without it, switching is instant.
- A swipe goes to the next window if the fingers travel 20% of the screen, or flick faster than
  450 pt/s; otherwise it springs back.
- Transit uses the screen with the active window (`NSScreen.main`); every window moves to it.
- New windows join right after the current one (checked at each switch).
- ⌥S / ⌥⇧S are registered only while Transit is on.
- A swipe's direction is decided in the first 6 pt (sideways only if it's 1.5× more sideways than vertical).
- Quitting Orbit puts every window back.

## 1. What lanesmac.com does

LanesMac is a *scrolling tiling window manager* (same idea as PaperWM on Linux and niri).

- Every window is a full-height **column** on one long horizontal **strip**. The screen is a
  viewport onto part of that strip.
- Moving focus **slides the strip** so the target window is on screen. Nothing overlaps.
- A new window opens as a column right of the current one. Other windows keep their width
  (unlike grid tilers, which shrink everything).
- Keys: ⌃⌥←/→ focus left/right, ⌃⌥⇧←/→ move the window along the strip, ⌃⌥R cycles width
  (25/33/50/66/75%), ⌃⌥1–9 jump, ⌃⌥O overview.
- Trackpad: hold ⌃⌥ and two-finger swipe; the strip follows your fingers and snaps to the
  nearest window. Without ⌃⌥ the swipe scrolls the app as usual.
- Extras: stacks (2–5 windows in one column), tabs, pinned columns, 9 workspaces per display,
  session restore, one strip per display, pauses under Stage Manager.
- Only Accessibility permission. $19.99 one-time, 2-day trial.

## 2. What Orbit already has that we can reuse

| Need | Already in Orbit |
|---|---|
| List windows, front-to-back | `WindowService.openWindows()` (ScreenCaptureKit + window-server order) |
| Move / resize other apps' windows | `WindowService.setFrame` / `axWindow(for:)` (Accessibility), incl. the AXEnhancedUserInterface fix |
| Put windows back where they were | `restore(_:current:)` + `tiledHandles` (Untile) |
| Columns that fit a screen | `TileLayout.columns`, `maxColumns(on:)`, `minColumnWidth = 480`, `tileGap = 8` |
| Live window pictures | `thumbnails(for:)` (Screen Recording) |
| Global shortcuts | `ShortcutManager` (Carbon hot keys, no permission needed) |
| Scroll → step logic | `RadialMenuController.handleScroll` (trackpad accumulator) |

Missing pieces: a persistent strip model, watching windows open/close/focus (`AXObserver`),
catching a modifier + two-finger swipe system-wide (`CGEventTap`), and several hot keys at once
(today `ShortcutManager` registers one).

## 3. Three ways to build it (the main decision) — (You)

| | A. Lane Switcher (overlay) | B. Transit (real strip, on demand) | C. Always-on scrolling WM (Lanes clone) |
|---|---|---|---|
| What the user sees | ⌃⌥ + swipe shows a horizontal strip of live window cards over the screen; release raises the chosen window | Turn Transit on: windows are laid out as real columns; ⌃⌥←/→ or ⌃⌥+swipe slides the strip; turn off = windows go back | Every window is always in the strip, new windows join automatically |
| "Without switching" | Partly: still raises one window | Yes | Yes |
| Changes window frames | No | Yes, while on | Yes, always |
| Conflicts with Rectangle / Magnet / yabai | None | Only while on | Yes, must quit them |
| Effort | ~1–2 weeks | ~4–6 weeks | ~3 months+, long tail of app quirks |
| Risk | Low | Medium (see spikes) | High |
| Fits Orbit's identity (a menu you summon) | Very | Good: a new "Lanes" segment toggles it | Turns Orbit into a different product |

**(Me) ⚠ Recommendation: B, shipped in two steps.** v0.2 = B without stacks/tabs/workspaces.
A falls out almost free (the overview in step 3 below), so we get it too. C is a bigger bet
than "next version" and puts us head-on against a paid app that already does it.

## 4. How Transit (B) works

**Model** (`LaneService.swift`, new): per display, an ordered list of columns
`[(windowID, axElement, pid, width)]` plus a scroll offset `x`. Column *i*'s frame is
`visibleFrame.minX + sum(widths before i) + gaps − x`. Changing focus = changing `x` so the
focused column is fully visible (snap rules: keep it where it is if visible, else align to the
nearer edge).

**Off-screen columns.** macOS won't let a window go fully off-screen in every case. Columns
past the edges are parked the way AeroSpace does it: pushed past the edge, leaving a thin
sliver (which also doubles as a "there's more this way" hint). **Spike 1 confirms this.**

**Motion.**
- Keys: on each press, compute new `x`, then move only the windows whose frame changed.
- Swipe: a `CGEventTap` on scroll-wheel events. While the lane modifier is held, take the
  horizontal delta, consume the event (so the app doesn't also scroll), move `x`, snap on
  gesture end (`momentumPhase == .ended`).
- Smoothness: moving real windows through Accessibility costs roughly 5–20 ms per window
  per frame, so live-dragging 4+ windows at 60 fps may stutter. Fallback: while fingers are
  down, show a full-screen overlay of window snapshots that slides at 60 fps, then place the
  real windows once on release. **Spike 2 measures which we need.**

**Watching windows** (`AXObserver` per app): new window → inserted right of the focused
column at the default width and the strip scrolls to it; closed → column removed, strip closes
the gap; window focused by click/⌘Tab → strip scrolls to it. Dialogs, sheets, panels and
fixed-size windows (`AXSubrole` ≠ `AXStandardWindow`, or not resizable) float and are skipped.

**Turning it off** restores every window to the frame it had when Transit turned on (reuses
the Untile path).

**Entry points**
- New ring segment **Transit** (8th segment) with pills: Turn On/Off, Overview, width presets.
- Global keys, registered only while Transit is on (so we take nothing from other apps when off).
- Menu bar item: Transit on/off.

## 5. Build steps

1. **Spikes (2–3 days), shown running on your Mac before any product code:**
   - Spike 1: park a Safari and a Terminal window past the right edge; record what macOS
     allows on Sonoma / Sequoia / your current macOS, 1 and 2 displays.
   - Spike 2: slide 3, 5 and 8 real windows through AX at 60 fps; log ms per frame. Decides
     real-window drag vs snapshot overlay.
   - Spike 3: `CGEventTap` for ⌃⌥ + two-finger swipe; confirm it needs only Accessibility
     (which Orbit already asks for) and doesn't break normal scrolling.
2. `ShortcutManager`: register a set of hot keys (not just one), each with an action.
3. `LaneService` model + layout math + keys (focus ←/→, move ←/→, width cycle, first/last).
   Unit-testable without windows.
4. `AXObserver` window tracking; float rules; restore on off / on quit / on Orbit crash
   (save original frames in UserDefaults so a relaunch can put them back).
5. Swipe via event tap (+ snapshot overlay if Spike 2 says so).
6. Lane overview (⌃⌥O): all columns as live cards in one row; click or arrow + Return to jump.
   This is option A, reused.
7. Ring segment, Settings section (keys, widths, gaps, swipe on/off), onboarding demo page,
   README.
8. Multi-display (one strip per display), sleep/wake and display-change re-layout.

## 6. Decisions for you

| # | Decision | Options | Consequence |
|---|---|---|---|
| 1 | Which approach | A / B / C (§3) | Scope, timeline, whether Orbit stays a "menu" app |
| 2 | Modifier for keys and swipe | ⌃⌥ (same as Lanes) / ⌥⌘ / reuse Orbit's ⌥ | ⌃⌥ is free on a stock Mac (Mission Control uses ⌃←/→); ⌥ alone clashes with typing ⌥ characters and Orbit's own ⌥Space hold |
| 3 | Which windows join the strip | All on the display / only the ones visible when you turn it on / pick in the ring like Window Tile | "All" is closest to Lanes; "pick" matches Window Tile and is less surprising |
| 4 | Default column width | 50% / 66% / keep each window's current width | 50% shows two windows at once; "keep" disturbs the least |
| 5 | Two-finger swipe needs the modifier held? | Yes (like Lanes) / also a 3-finger option | Without a modifier every app's sideways scroll would move the strip |
| 6 | v0.2 scope cut | Stacks, tabs, pinned columns, workspaces now or later | Each adds ~1 week; I'd leave all four for v0.3 |
| 7 | Free or paid | Free in v0.2 / paid tier later | Affects whether we need licensing code (Orbit has none) |

My smaller defaults (**(Me) ⚠**, change any): gaps 8 px (same as Window Tile); full-screen and
minimised windows are skipped; Transit pauses while Stage Manager is on; Orbit warns but
doesn't block if Rectangle/Magnet is running; snapshot overlay only if Spike 2 needs it.

## 7. Effect on data and users

- **Database:** none. Orbit has no database. New state goes in UserDefaults: lane settings,
  and each window's original frame while Transit is on (cleared when it's turned off).
- **Permissions:** no new ones. Accessibility (already asked) covers moving windows, AX
  observers and the event tap. Screen Recording stays optional (only for overview cards and
  the snapshot overlay).
- **Existing users:** nothing changes until they turn Transit on. The ring gains an 8th
  segment, so every segment's angle shifts (muscle memory for the current 7 changes slightly).
  Ships through the Sparkle update path already in place.
- **Risk to users' windows:** if Orbit crashes with Transit on, windows stay parked off-screen
  until Orbit relaunches and restores them (step 4). That's the main thing to test.

## 8. Open risks

- Apps that ignore resize (some Electron apps, System Settings, Calculator) → float them.
- macOS may clamp off-screen positions differently by version → Spike 1.
- AX speed for smooth swipes → Spike 2.
- Multiple Spaces / full-screen Spaces: the strip follows the current Space only in v0.2.
