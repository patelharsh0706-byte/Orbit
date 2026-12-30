import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// The Clips panel: what you copied, newest first, sliding in from the right edge of the screen.
/// Clicking a clip pastes it into the app you're in, which stays in front the whole time.
@MainActor
final class ClipsController {
    let store: ClipStore
    private let model = ClipsPanelModel()
    private var panel: OrbitPanelWindow?
    private var monitors: [Any] = []
    private var workspaceObserver: NSObjectProtocol?
    private var hideGeneration = 0
    private var lastHidden = Date.distantPast
    private let flight = ClipFlight()

    init(store: ClipStore) { self.store = store }

    var isShown: Bool { model.shown }
    /// True right after closing, so the click on Orbit's icon that closed it doesn't also open the menu.
    var justClosed: Bool { Date().timeIntervalSince(lastHidden) < 0.3 }

    // MARK: Showing

    func show(on screen: NSScreen) {
        guard !model.shown else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        hideGeneration += 1

        store.prune()
        model.query = ""
        model.note = nil
        model.now = Date()
        model.gone = Set(store.clips.filter(store.isGone).map(\.id))
        model.canPaste = AXIsProcessTrusted()
        model.selection = store.clips.first?.id // the newest, even when pinned ones sit above it
        model.opened += 1

        // Reaches the very edge of the screen, so the panel slides in from there even when the
        // Dock is on the right; the panel itself stops short of the Dock.
        let visible = screen.visibleFrame
        model.trailing = screen.frame.maxX - visible.maxX + ClipsPanelView.gap
        let width = ClipsPanelView.width + ClipsPanelView.shadowRoom + model.trailing
        panel.setFrame(NSRect(x: screen.frame.maxX - width, y: visible.minY, width: width, height: visible.height), display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        Glass.tap()
        let generation = hideGeneration
        DispatchQueue.main.async { [weak self] in
            // Closed again before it slid in: don't mark it as shown, or it couldn't be opened.
            guard let self, self.hideGeneration == generation else { return }
            withAnimation(ClipsPanelView.slide) { self.model.shown = true }
        }

        let outside: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: outside) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] e in
            MainActor.assumeIsolated { if let self, e.window !== self.panel { self.hide() } }
            return e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            MainActor.assumeIsolated { self?.keyDown(e) == true ? nil : e }
        }) { monitors.append(m) }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    /// Slides the panel out. `then` runs once it's gone and the app underneath has the keyboard back.
    func hide(then: (@MainActor () -> Void)? = nil) {
        guard let panel, !monitors.isEmpty else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        workspaceObserver = nil
        lastHidden = Date()
        store.forgetRemoved()
        withAnimation(.easeIn(duration: 0.16)) { model.shown = false }
        hideGeneration += 1
        let generation = hideGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideGeneration == generation else { return }
                panel.orderOut(nil)
                if let then { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { then() } } }
            }
        }
    }

    private func makePanel() -> OrbitPanelWindow {
        let panel = OrbitPanelWindow()
        let host = NSHostingView(rootView: ClipsPanelView(store: store, model: model, actions: .init(
            use: { [weak self] in self?.use($0) },
            pin: { [weak self] in self?.pin($0) },
            remove: { [weak self] in self?.remove($0) },
            undo: { [weak self] in self?.undo() },
            allowPasting: { [weak self] in self?.allowPasting() },
            turnOn: { [store] in store.setOn(true) })))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.hide() }
        panel.setAccessibilityLabel("Clips")
        return panel
    }

    // MARK: Actions

    /// Pastes a clip into the app in front. Without the permission to press ⌘V, copies it and says so.
    private func use(_ id: Clip.ID) {
        guard let clip = store.clips.first(where: { $0.id == id }) else { return }
        model.selection = id
        let paste = AXIsProcessTrusted()
        guard !store.isGone(clip), store.putBack(id, toTop: !paste) else {
            model.gone.insert(id)
            say("\(clip.name) can't be found. Copy it again from where it is now.")
            return
        }
        Glass.tap(.levelChange)
        if paste {
            hide(then: Self.pressPaste)
        } else {
            say("Copied. Press ⌘V to paste.")
            let generation = hideGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                MainActor.assumeIsolated { if let self, self.hideGeneration == generation { self.hide() } }
            }
        }
    }

    private func pin(_ id: Clip.ID) {
        Glass.tap(.alignment)
        withAnimation(Glass.spring) { store.togglePin(id) }
    }

    private func remove(_ id: Clip.ID) {
        let list = model.visible(store.clips)
        if model.selection == id, let i = list.firstIndex(where: { $0.id == id }) {
            model.selection = list.indices.contains(i + 1) ? list[i + 1].id : i > 0 ? list[i - 1].id : nil
        }
        store.forgetRemoved()
        withAnimation(Glass.spring) { store.remove(id) }
        say("Clip deleted", undo: true)
    }

    private func undo() {
        withAnimation(Glass.spring) {
            if let id = store.undoRemove() { model.selection = id }
            model.note = nil
        }
    }

    /// Shows a line at the bottom of the panel for five seconds.
    private func say(_ text: String, undo: Bool = false) {
        let note = ClipsPanelModel.Note(text: text, undo: undo)
        withAnimation(Glass.spring) { model.note = note }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model.note?.id == note.id else { return }
                withAnimation(Glass.spring) { self.model.note = nil }
                if undo { self.store.forgetRemoved() }
            }
        }
    }

    private func allowPasting() {
        hide()
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Keys

    /// Arrows move, Return uses, ⌘1–9 use a clip straight away, ⌘P pins, ⌘⌫ deletes, Esc closes.
    /// Everything else is typing in the search field.
    private func keyDown(_ e: NSEvent) -> Bool {
        guard e.window === panel else { return false }
        // Still composing a character (Japanese, Chinese…): these keys belong to that.
        if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let list = model.visible(store.clips)
        let command = e.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        let at = list.firstIndex { $0.id == model.selection }
        if command {
            if let n = Int(e.charactersIgnoringModifiers ?? ""), (1...9).contains(n) {
                if list.indices.contains(n - 1) { use(list[n - 1].id) }
                return true
            }
            switch (Int(e.keyCode), e.charactersIgnoringModifiers) {
            case (kVK_Delete, _): if let at { remove(list[at].id) }
            case (_, "p"): if let at { pin(list[at].id) }
            case (_, "w"): hide()
            default: return false
            }
            return true
        }
        switch Int(e.keyCode) {
        case kVK_Escape: hide()
        case kVK_DownArrow, kVK_UpArrow:
            guard !list.isEmpty else { return true }
            let step = Int(e.keyCode) == kVK_DownArrow ? 1 : -1
            model.selection = list[min(max((at ?? -step) + step, 0), list.count - 1)].id
            model.scrollToSelection += 1
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let at { use(list[at].id) }
        default: return false
        }
        return true
    }

    /// Presses ⌘V in the app in front.
    private static func pressPaste() {
        let source = CGEventSource(stateID: .combinedSessionState), key = keyCode(typing: "v")
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    /// The key that types a letter in the current layout ("v" is elsewhere on Dvorak).
    private static func keyCode(typing letter: String) -> CGKeyCode {
        let fallback = CGKeyCode(kVK_ANSI_V)
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return fallback }
            // With ⌘ held: some layouts switch back to QWERTY for shortcuts.
            for code in UInt16(0)..<50 {
                var dead: UInt32 = 0, length = 0, chars = [UniChar](repeating: 0, count: 4)
                UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &chars)
                if length > 0, String(utf16CodeUnits: chars, count: length) == letter { return code }
            }
            return fallback
        }
    }

    // MARK: Copying

    /// A copy made by hand flies from the pointer into Orbit's icon, so you learn where to find it.
    func fly(_ clip: Clip, to icon: NSRect, landed: @escaping @MainActor () -> Void) {
        flight.fly(clip, to: icon, landed: landed)
    }

    #if DEBUG
    /// `-clipsPasteTest`: with a text window of another app in front, open the panel, press Down and
    /// Return, and let the second clip be pasted there. Puts the real clipboard back afterwards.
    func pasteTest() async {
        let board = NSPasteboard.general
        let before = (board.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for type in old.types { if let data = old.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
        store.loadPreview([Clip(kind: .text, text: "newest clip", key: "a"), Clip(kind: .text, text: "pasted by Orbit", key: "b")])
        guard let screen = NSScreen.main else { return }
        show(on: screen)
        try? await Task.sleep(for: .seconds(0.6))
        let stayed = NSWorkspace.shared.frontmostApplication?.localizedName == front
        NSLog("[Orbit] paste test: trusted=%d front=%@ stayed=%d key=%d", AXIsProcessTrusted() ? 1 : 0, front, stayed ? 1 : 0, panel?.isKeyWindow == true ? 1 : 0)
        for key in [kVK_DownArrow, kVK_Return] {
            // Straight to the panel, so this part works without the permission too.
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: panel?.windowNumber ?? 0, context: nil, characters: "",
                                        charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)) {
                NSApp.postEvent(e, atStart: false)
            }
            try? await Task.sleep(for: .seconds(0.15))
        }
        try? await Task.sleep(for: .seconds(1.6))
        NSLog("[Orbit] paste test: panel closed=%d clipboard=%@", model.shown ? 0 : 1,
              board.string(forType: .string) == "pasted by Orbit" ? "right clip" : "WRONG")
        if model.shown { hide() }
        board.clearContents()
        board.writeObjects(before)
    }

    /// `-clipsShot <file>`: a picture of just the panel's window, made with sample clips.
    func shoot(to url: URL, scene: String) async {
        store.loadPreview(ClipStore.samples)
        guard let screen = NSScreen.main else { return }
        show(on: screen)
        switch scene {
        case "dark": panel?.appearance = NSAppearance(named: .darkAqua)
        case "none": model.query = "invoice 9000"
        case "empty": store.loadPreview([])
        case "ask": model.canPaste = false
        case "deleted": remove(store.clips[1].id)
        case "fly":
            let icon = NSRect(x: screen.frame.maxX - 200, y: screen.frame.maxY - 24, width: 30, height: 24)
            let start = Date()
            fly(store.clips[0], to: icon) { NSLog("[Orbit] flight landed after %.2fs", Date().timeIntervalSince(start)) }
        case "gone": model.gone = [store.clips[2].id]
        default: break
        }
        try? await Task.sleep(for: .seconds(1.2))
        if let panel, let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(panel.windowNumber), [.bestResolution]) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
        hide()
        try? await Task.sleep(for: .seconds(0.3))
    }
    #endif
}

// MARK: - The view

@MainActor
final class ClipsPanelModel: ObservableObject {
    struct Note: Equatable {
        let id = UUID()
        let text: String
        let undo: Bool
    }

    @Published var shown = false
    @Published var query = ""
    @Published var selection: Clip.ID?
    @Published var gone: Set<Clip.ID> = []
    @Published var canPaste = true
    @Published var note: Note?
    @Published var now = Date()
    @Published var trailing: CGFloat = 12
    /// Counts up each time the panel opens, and each time the arrows move the selection.
    @Published var opened = 0
    @Published var scrollToSelection = 0

    /// The clips that match the search, pinned ones first.
    func visible(_ clips: [Clip]) -> [Clip] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let found = clips.filter { $0.matches(query) }
        return found.filter(\.pinned) + found.filter { !$0.pinned }
    }
}

struct ClipsPanelView: View {
    struct Actions {
        var use: (Clip.ID) -> Void
        var pin: (Clip.ID) -> Void
        var remove: (Clip.ID) -> Void
        var undo: () -> Void
        var allowPasting: () -> Void
        var turnOn: () -> Void
    }

    @ObservedObject var store: ClipStore
    @ObservedObject var model: ClipsPanelModel
    let actions: Actions
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 320
    static let gap: CGFloat = 12
    static let shadowRoom: CGFloat = 40
    static let slide = Animation.spring(response: 0.36, dampingFraction: 0.84)
    private static let radius: CGFloat = 28

    var body: some View {
        let list = model.visible(store.clips)
        VStack(spacing: 8) {
            search
            if !model.canPaste { permission }
            if list.isEmpty { empty } else { cards(list) }
            if let note = model.note { noteRow(note) }
        }
        .padding(.top, 8)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .background { backdrop }
        .offset(x: model.shown || reduceMotion ? 0 : Self.width + model.trailing + Self.shadowRoom)
        .opacity(model.shown || !reduceMotion ? 1 : 0)
        .padding(.trailing, model.trailing)
        .padding(.vertical, Self.gap)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onAppear { searching = true }
        .onChange(of: model.opened) { searching = true }
        .onChange(of: model.query) { model.selection = model.visible(store.clips).first?.id }
    }

    private var backdrop: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        return ZStack {
            shape.fill(Color.black.opacity(0.22)).blur(radius: 16).offset(y: 8).padding(4)
            FrostedBackdrop().clipShape(shape)
            shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.12)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
            shape.strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5).padding(-0.5)
        }
    }

    private var search: some View {
        TextField("Search", text: $model.query)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .focused($searching)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .modifier(GlassWell(shape: Capsule(style: .continuous)))
            .padding(.horizontal, 8)
            .accessibilityLabel("Search clips")
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Orbit can't paste for you yet").font(.system(size: 12, weight: .semibold))
            Text("Turn it on in System Settings. Until then, click a clip to copy it, then press ⌘V.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            small("Open System Settings", action: actions.allowPasting)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(20)
        .padding(.horizontal, 8)
    }

    private func small(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).frame(height: 26)
                .glassCapsule(lit: true)
                .contentShape(Capsule())
        }
        .buttonStyle(GlassPress(scale: 0.95))
    }

    private var empty: some View {
        VStack(spacing: 12) {
            if !store.isOn {
                Text("Clips is off. Orbit isn't keeping what you copy.")
                small("Turn on", action: actions.turnOn)
            } else if store.clips.isEmpty {
                Text("Copy something and it will wait here.")
            } else {
                Text("No clips match “\(model.query.trimmingCharacters(in: .whitespaces))”.")
            }
        }
        .font(.system(size: 13))
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cards(_ list: [Clip]) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, clip in
                        ClipCard(store: store, clip: clip, number: i < 9 ? i + 1 : nil,
                                 selected: clip.id == model.selection, gone: model.gone.contains(clip.id),
                                 verb: model.canPaste ? "Return to paste" : "Return to copy",
                                 now: model.now, actions: actions)
                            .id(clip.id)
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
            .onChange(of: model.scrollToSelection) {
                withAnimation(reduceMotion ? nil : Glass.snappy) { scroll.scrollTo(model.selection) }
            }
            .onChange(of: model.opened) {
                scroll.scrollTo(list.first?.id, anchor: .top)
                scroll.scrollTo(model.selection)
            }
        }
    }

    private func noteRow(_ note: ClipsPanelModel.Note) -> some View {
        HStack(spacing: 12) {
            Text(note.text).font(.system(size: 12)).lineLimit(3)
            Spacer(minLength: 0)
            if note.undo { small("Undo", action: actions.undo) }
        }
        .padding(12)
        .glass(20)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// One clip: where it's from and when, then what it is, big enough to recognise.
private struct ClipCard: View {
    let store: ClipStore
    let clip: Clip
    let number: Int?
    let selected: Bool
    let gone: Bool
    let verb: String
    let now: Date
    let actions: ClipsPanelView.Actions
    @State private var hovered = false
    @State private var picture: NSImage?

    /// The text is soft, so clips sit in the glass. The one you point at or select turns full strength.
    private var ink: Color { .primary.opacity(hovered || selected ? 1 : 0.8) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            top
            content
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
                .foregroundStyle(ink)
                .opacity(gone ? 0.6 : 1)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .glass(20, lit: hovered || selected)
        .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: 2) } }
        .animation(.easeOut(duration: 0.12), value: selected)
        .contentShape(shape)
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovered = h } }
        .onTapGesture { actions.use(clip.id) }
        .help(clip.kind == .files ? clip.files.map(\.path).joined(separator: "\n") : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { actions.use(clip.id) }
        .accessibilityAction(named: clip.pinned ? "Unpin" : "Pin") { actions.pin(clip.id) }
        .accessibilityAction(named: "Delete") { actions.remove(clip.id) }
    }

    private var top: some View {
        HStack(spacing: 8) {
            Image(systemName: clip.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(clip.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
                    Spacer(minLength: 4)
                    if hovered {
                        icon(clip.pinned ? "pin.slash" : "pin", clip.pinned ? "Unpin  ⌘P" : "Pin  ⌘P") { actions.pin(clip.id) }
                        icon("trash", "Delete  ⌘⌫") { actions.remove(clip.id) }
                    } else {
                        if selected && !gone { Text(verb).fontWeight(.semibold).foregroundStyle(.primary).fixedSize() }
                        if clip.pinned { Image(systemName: "pin.fill") }
                    }
                    if let number { Text("⌘\(number)").frame(minWidth: 20, alignment: .trailing) }
                }
                .frame(height: 17) // the buttons are taller, but don't push the line below down
                HStack(spacing: 4) {
                    Text(clip.originWord)
                    if let app = clip.sourceApp {
                        Image(nsImage: AppIconCache.icon(for: app)).resizable().frame(width: 16, height: 16)
                    }
                    Text("\(clip.source) · \(Self.when(clip.date, now: now))").truncationMode(.middle)
                }
                .frame(height: 16)
            }
            .lineLimit(1)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(height: 34)
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(GlassPress(scale: 0.85))
        .help(help)
    }

    @ViewBuilder private var content: some View {
        switch clip.kind {
        case .text:
            // Only what can show: a card never lays out a whole long document.
            Text(clip.text.prefix(400).trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 13)).lineLimit(5)
        case .link:
            VStack(alignment: .leading, spacing: 2) {
                if let title = clip.title { Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(2) }
                Text(Self.short(clip.text)).font(.system(size: clip.title == nil ? 13 : 12)).lineLimit(2)
                    .foregroundStyle(clip.title == nil ? ink : .secondary)
            }
        case .image:
            if gone {
                named(clip.label, symbol: clip.symbol)
            } else {
                Color.primary.opacity(0.06)
                    .overlay { if let picture { Image(nsImage: picture).resizable().scaledToFill() } }
                    .frame(height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .task { picture = await store.thumbnail(for: clip) }
            }
        case .files:
            named(clip.name, symbol: "questionmark.folder")
        }
    }

    private func named(_ name: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            if !gone, let url = clip.files.first?.current {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 40, height: 40)
            } else {
                Image(systemName: symbol).font(.system(size: 26)).frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                if gone {
                    Text("Can't be found any more").font(.system(size: 12))
                } else if clip.files.count > 1 {
                    Text(clip.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var spoken: String {
        let what = clip.kind == .image ? clip.label : "\(clip.label): \(clip.name.prefix(200))"
        return (clip.pinned ? "Pinned. " : "") + what + (gone ? ". Can't be found any more" : "")
            + ". \(clip.origin), \(Self.when(clip.date, now: now))"
    }

    /// An address without the parts nobody reads.
    private static func short(_ address: String) -> String {
        var s = Substring(address)
        for start in ["https://", "http://", "www."] where s.hasPrefix(start) { s = s.dropFirst(start.count) }
        return String(s.hasSuffix("/") ? s.dropLast() : s)
    }

    static func when(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes) min ago"
        case ..<1440: return "\(minutes / 60) hr ago"
        case ..<2880: return "yesterday"
        default: return "\(minutes / 1440) days ago"
        }
    }
}

// MARK: - The Clips row in Orbit's menu

/// The first row of Orbit's menu: the last thing you copied, and the way into the Clips panel.
struct ClipsRow: View {
    @ObservedObject var store: ClipStore
    let shortcut: String
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button { Glass.tap(); open() } label: {
            HStack(spacing: 11) {
                GlyphTile(symbol: "doc.on.clipboard.fill", tint: Color(red: 0.5, green: 0.38, blue: 0.97), on: store.isOn)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Clips").font(.system(size: 13, weight: .semibold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 6)
                if store.isOn {
                    Text(shortcut).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                }
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .offset(x: hovered ? 3 : 0)
                    .padding(.trailing, 5)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 10)
            .frame(minHeight: 52)
            .glass(20, lit: hovered)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(GlassPress(scale: 0.98))
        .onHover { h in withAnimation(Glass.snappy) { hovered = h } }
    }

    private var subtitle: String {
        guard store.isOn else { return "Off" }
        guard let last = store.clips.first else { return "Nothing copied yet" }
        let name = last.name.prefix(80).split(whereSeparator: \.isNewline).joined(separator: " ")
        return "Last copied: \(name.trimmingCharacters(in: .whitespaces))"
    }
}

// MARK: - A copy flying to the icon

/// A little tile that flies from the pointer into Orbit's menu bar icon when you copy by hand.
@MainActor
private final class ClipFlight {
    private var window: NSWindow?
    private var generation = 0
    private static let size: CGFloat = 34

    func fly(_ clip: Clip, to icon: NSRect, landed: @escaping @MainActor () -> Void) {
        let start = NSEvent.mouseLocation
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              NSScreen.screens.contains(where: { $0.frame.contains(start) && $0.frame.intersects(icon) }) else {
            landed()
            return
        }
        let window = self.window ?? make()
        self.window = window
        generation += 1
        let generation = generation
        window.contentView = NSHostingView(rootView: GlyphTile(symbol: clip.symbol, tint: Color(red: 0.5, green: 0.38, blue: 0.97), size: 26)
            .frame(width: Self.size, height: Self.size))
        window.setFrameOrigin(NSPoint(x: start.x - Self.size / 2, y: start.y - Self.size / 2))
        window.alphaValue = 1
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.42
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
            let end = NSPoint(x: icon.midX - Self.size / 2, y: icon.midY - Self.size / 2)
            window.animator().setFrame(NSRect(origin: end, size: window.frame.size), display: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                landed()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    window.animator().alphaValue = 0
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { if self?.generation == generation { window.orderOut(nil) } }
        }
    }

    private func make() -> NSWindow {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.size, height: Self.size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .popUpMenu
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        return window
    }
}
