import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit

/// One thing you copied: text, a link, a picture, or files and folders.
struct Clip: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case text, link, image, files }

    var id = UUID()
    var kind: Kind
    /// The text or the address; the names of files; empty for a picture.
    var text = ""
    /// A link's page title, when the app you copied from gave one.
    var title: String?
    /// Formatting that came with the text, so pasting gives what ⌘V would have given.
    var rtf: Data?
    var html: Data?
    /// Files and folders are kept as where they are, not as copies.
    var files: [ClipFile] = []
    /// A picture's file name in the clips folder, and its size in pixels.
    var imageFile: String?
    var imageWidth = 0
    var imageHeight = 0
    /// Whether the picture is a screenshot. Nil only in clips saved before Orbit looked.
    var isScreenshot: Bool?
    /// Two copies with the same key are the same clip.
    var key: String
    /// The app in front when it was copied.
    var source = ""
    /// Its bundle ID, for its icon. Nil in some clips saved by early builds.
    var sourceID: String?
    var date = Date()
    var pinned = false

    /// What the clip is called in one line.
    var name: String {
        switch kind {
        case .image: label
        case .files where files.count > 1: "\(files.count) items"
        case .link: title ?? text
        default: text
        }
    }

    /// What it is, in a word.
    var label: String {
        switch kind {
        case .text: "Text"
        case .link: "Link"
        case .image: isScreenshot == true ? "Screenshot" : "Picture"
        case .files where files.count > 1: "Files"
        case .files: files.first?.isFolder == true ? "Folder" : "File"
        }
    }

    var symbol: String {
        switch kind {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: isScreenshot == true ? "camera.viewfinder" : "photo"
        case .files where files.count > 1: "doc.on.doc"
        case .files: files.first?.isFolder == true ? "folder" : "doc"
        }
    }

    /// Where it was: a screenshot was taken in an app, anything else was copied from one.
    var origin: String { "\(originWord) \(source)" }
    var originWord: String { isScreenshot == true ? "in" : "from" }

    /// Where the app is, for its icon: by its ID, or by name when the clip has none.
    @MainActor var sourceApp: URL? {
        if let sourceID { return NSWorkspace.shared.urlForApplication(withBundleIdentifier: sourceID) }
        return NSWorkspace.shared.runningApplications.first { $0.localizedName == source }?.bundleURL
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || [text, title ?? "", source, label]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// Where a copied file is. If it is renamed or moved on the same disk, it is still found.
struct ClipFile: Codable, Equatable {
    var path: String
    /// macOS's own number for the file, as a `file:///.file/id=…` address.
    var reference: String?
    var isFolder: Bool?

    init(_ url: URL) {
        path = url.path
        // An app is a folder too, but nobody thinks of it as one.
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        isFolder = values?.isDirectory == true && values?.isPackage != true
        // Through CFURL: Swift's URL would turn the reference back into a path.
        reference = CFURLCreateFileReferenceURL(nil, url as CFURL, nil).map { CFURLGetString($0.takeRetainedValue()) as String }
    }

    /// Where it is now, or nil when it was deleted or is in the Trash. Only asks where the file
    /// is, never what's in it, so macOS has no folder permission to ask for.
    var current: URL? {
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        guard let reference, let moved = CFURLCreateWithString(nil, reference as CFString, nil),
              let url = CFURLCreateFilePathURL(nil, moved, nil)?.takeRetainedValue() as URL?,
              FileManager.default.fileExists(atPath: url.path), !url.pathComponents.contains(".Trash") else { return nil }
        return url
    }
}

/// Watches the clipboard and keeps what you copy: the last 50 things for 7 days, and anything
/// pinned until it's unpinned. It all stays in one folder on this Mac. Anything an app marks as a
/// password or as temporary is skipped.
@MainActor
final class ClipStore: ObservableObject {
    static let limit = 50
    static let lifetime: TimeInterval = 7 * 24 * 3600
    /// Bigger copies than these are left on the clipboard but not kept.
    private static let maxText = 1_000_000
    private static let maxFormatting = 200_000
    nonisolated private static let maxImage = 25_000_000

    /// Newest first.
    @Published private(set) var clips: [Clip] = []
    /// Whether Orbit keeps what you copy. Turning it off deletes what it kept.
    @Published private(set) var isOn: Bool

    /// Called after something new is copied (not when Orbit itself puts a clip back). `byHand` is
    /// true for ⌘C or a click on Copy, false when an app filled the clipboard by itself, as
    /// dictation apps do.
    var onCopy: ((_ clip: Clip, _ byHand: Bool) -> Void)?

    private let pasteboard: NSPasteboard
    private let folder: URL
    private let remembersSwitch: Bool
    private var lastChange: Int
    private var timer: Timer?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    /// A copy that shows up before this moment was made by hand.
    private var byHandUntil = Date.distantPast
    private var saveTask: Task<Void, Never>?
    private var removed: Clip?
    /// A picture younger than this may still be waiting for its clip, so a clean-up leaves it alone.
    private let settling: TimeInterval
    private var sweepAgain: Task<Void, Never>?
    private let disk = DispatchQueue(label: "orbit.clips.disk", qos: .utility)
    private let thumbnails = NSCache<NSString, NSImage>()

    private static let switchKey = "clipsOn"

    /// Password managers and apps that share the clipboard for a moment mark it with these
    /// (nspasteboard.org).
    private static let skipped: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping",
    ]

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orbit/Clips", isDirectory: true)
    }

    /// `folder` is given only by tests, which then also leave the real on/off switch alone.
    init(pasteboard: NSPasteboard = .general, folder: URL? = nil, settling: TimeInterval = 10) {
        self.pasteboard = pasteboard
        self.settling = settling
        self.folder = folder ?? Self.defaultFolder
        remembersSwitch = folder == nil
        isOn = folder != nil || UserDefaults.standard.object(forKey: Self.switchKey) as? Bool ?? true
        lastChange = pasteboard.changeCount
    }

    func start() {
        guard isOn else { return }
        load()
        watch()
    }

    /// Writes anything not yet saved (when quitting).
    func finish() {
        if saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            write()
        }
        disk.sync {}
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if remembersSwitch { UserDefaults.standard.set(on, forKey: Self.switchKey) }
        if on {
            watch()
        } else {
            timer?.invalidate()
            timer = nil
            [clickMonitor, keyMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
            clickMonitor = nil
            keyMonitor = nil
            clear()
        }
    }

    // MARK: Watching

    /// macOS has no "clipboard changed" event, so look at its change counter twice a second. The
    /// clipboard itself is only read when the counter moved.
    private func watch() {
        lastChange = pasteboard.changeCount
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Tests say when a copy is by hand themselves; real clicks and keys would confuse them.
        if remembersSwitch { watchHands() }
    }

    /// Notices ⌘C and clicks, the two ways to copy by hand. The clipboard doesn't say who changed it.
    private func watchHands() {
        if clickMonitor == nil {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] e in
                MainActor.assumeIsolated {
                    guard Self.isReal(e) else { return }
                    // Pressing: anything already on the clipboard came before this click.
                    if e.type == .leftMouseDown { self?.check() } else { self?.expectCopy(within: 0.7) }
                }
            }
        }
        // macOS only passes on keys once Orbit has the Accessibility permission.
        if keyMonitor == nil, AXIsProcessTrusted() {
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                MainActor.assumeIsolated {
                    if Self.isCopyKey(e) { self?.expectCopy(within: 1.5) }
                }
            }
        }
    }

    /// ⌘C pressed on a keyboard.
    static func isCopyKey(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, isReal(e) else { return false }
        let typed = e.charactersIgnoringModifiers?.lowercased() ?? ""
        // Layouts without Latin letters (Russian, Greek…) copy with the key where C is.
        return typed == "c" || (!typed.allSatisfy(\.isASCII) && Int(e.keyCode) == kVK_ANSI_C)
    }

    /// Whether a person did it. Events sent by another app carry that app's process number.
    private static func isReal(_ e: NSEvent) -> Bool {
        e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0 == 0
    }

    /// Something was just done that may be a copy. Looks at the clipboard sooner than the next turn
    /// too, so the copy is told apart from one an app makes a moment later.
    func expectCopy(within seconds: TimeInterval) {
        byHandUntil = max(byHandUntil, Date().addingTimeInterval(seconds))
        for delay in [0.08, 0.2, 0.4, 0.65] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated { if let self, self.isOn { self.check() } }
            }
        }
    }

    private func check() {
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        let byHand = Date() < byHandUntil
        if remembersSwitch, keyMonitor == nil { watchHands() } // allowed since launch, perhaps
        let app = NSWorkspace.shared.frontmostApplication
        // The app may still be writing: apps empty the clipboard first, then fill it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOn, self.pasteboard.changeCount == change else { return }
                self.read(from: app, byHand: byHand)
            }
        }
    }

    private func read(from app: NSRunningApplication?, byHand: Bool) {
        let types = pasteboard.types ?? []
        guard !types.isEmpty, !types.contains(where: { Self.skipped.contains($0.rawValue) }) else { return }

        func add(_ clip: Clip) {
            var clip = clip
            clip.source = app?.localizedName ?? "Unknown"
            clip.sourceID = app?.bundleIdentifier
            insert(clip, byHand: byHand)
        }

        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            let names = urls.map { FileManager.default.displayName(atPath: $0.path) }
            add(Clip(kind: .files, text: names.joined(separator: ", "), files: urls.map(ClipFile.init),
                     key: "files:" + urls.map(\.path).joined(separator: "\n")))
            return
        }

        let text = pasteboard.string(forType: .string) ?? ""
        let link = Self.link(in: text)
        // A picture copied from a web page often brings its address along: keep the picture.
        if text.isEmpty || link != nil,
           let type = pasteboard.availableType(from: [.png, .tiff]), let data = pasteboard.data(forType: type) {
            let folder = folder, isPNG = type == .png
            Task {
                guard let clip = await Self.keepImage(data, isPNG: isPNG, in: folder) else { return }
                if self.isOn { add(clip) } else { self.clear() } // turned off meanwhile
            }
            return
        }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= Self.maxText else { return }
        if let link {
            let title = pasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            add(Clip(kind: .link, text: link, title: title?.isEmpty == false && title != link ? title : nil, key: "text:" + link))
        } else {
            func formatting(_ type: NSPasteboard.PasteboardType) -> Data? {
                pasteboard.data(forType: type).flatMap { $0.count <= Self.maxFormatting ? $0 : nil }
            }
            add(Clip(kind: .text, text: text, rtf: formatting(.rtf), html: formatting(.html), key: "text:" + text))
        }
    }

    /// The address, when the whole text is one web address.
    private static func link(in text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count < 4000, !t.contains(where: \.isWhitespace), let url = URL(string: t),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return t
    }

    /// Saves a copied picture as a PNG, off the main thread. Its name is its fingerprint, so the
    /// same picture is only stored once.
    nonisolated private static func keepImage(_ data: Data, isPNG: Bool, in folder: URL) async -> Clip? {
        await Task.detached(priority: .utility) {
            guard let png = isPNG ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]),
                  png.count <= maxImage,
                  let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
            let screenshot = isScreenshot(CGImageSourceCreateWithData(data as CFData, nil))
            let name = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined() + ".png"
            do {
                try makeFolder(folder)
                try save(png, to: folder.appendingPathComponent(name))
            } catch {
                NSLog("[Orbit] couldn't keep a copied picture: %@", error.localizedDescription)
                return nil
            }
            return Clip(kind: .image, imageFile: name, imageWidth: width, imageHeight: height,
                        isScreenshot: screenshot, key: "image:" + name)
        }.value
    }

    /// macOS writes "Screenshot" inside every screenshot it takes.
    nonisolated private static func isScreenshot(_ source: CGImageSource?) -> Bool {
        guard let source, let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return false }
        return exif[kCGImagePropertyExifUserComment] as? String == "Screenshot"
    }

    // MARK: Changing the list

    /// Copying the same thing again brings it back to the top instead of adding it twice.
    private func insert(_ clip: Clip, byHand: Bool) {
        var clip = clip
        if let old = clips.firstIndex(where: { $0.key == clip.key }) {
            clip.id = clips[old].id
            clip.pinned = clips[old].pinned
            clip.title = clip.title ?? clips[old].title
            clips.remove(at: old)
        }
        clips.insert(clip, at: clips.firstIndex { $0.date <= clip.date } ?? clips.count)
        prune()
        save()
        #if DEBUG
        NSLog("[Orbit] clip kept: byHand=%d from=%@ keys=%d", byHand ? 1 : 0, clip.source, keyMonitor == nil ? 0 : 1)
        #endif
        onCopy?(clip, byHand)
    }

    func prune() {
        expireBackup()
        let cutoff = Date().addingTimeInterval(-Self.lifetime)
        var kept = 0
        let left = clips.filter { clip in
            if clip.pinned { return true }
            kept += 1
            return kept <= Self.limit && clip.date > cutoff
        }
        guard left.count != clips.count else { return }
        clips = left
        save()
        sweep()
    }

    func togglePin(_ id: Clip.ID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[i].pinned.toggle()
        save()
    }

    /// Takes a clip out. `undoRemove` can bring it back until `forgetRemoved`.
    func remove(_ id: Clip.ID) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        removed = clips.remove(at: i)
        save()
    }

    @discardableResult
    func undoRemove() -> Clip.ID? {
        guard let clip = removed else { return nil }
        removed = nil
        guard !clips.contains(where: { $0.key == clip.key }) else { return nil }
        clips.insert(clip, at: clips.firstIndex { $0.date <= clip.date } ?? clips.count)
        save()
        return clip.id
    }

    func forgetRemoved() {
        guard removed != nil else { return }
        removed = nil
        sweep()
    }

    /// Deletes every clip, pinned ones too, and their pictures.
    func clear() {
        saveTask?.cancel()
        saveTask = nil
        removed = nil
        clips = []
        thumbnails.removeAllObjects()
        let folder = folder
        disk.async { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Using a clip

    /// Puts a clip back on the clipboard, ready for ⌘V. False when its file is gone.
    @discardableResult
    func putBack(_ id: Clip.ID, toTop: Bool = false) -> Bool {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return false }
        var clip = clips[i]
        let item = NSPasteboardItem()
        var objects: [NSPasteboardWriting] = [item]
        switch clip.kind {
        case .text:
            item.setString(clip.text, forType: .string)
            if let rtf = clip.rtf { item.setData(rtf, forType: .rtf) }
            if let html = clip.html { item.setData(html, forType: .html) }
        case .link:
            item.setString(clip.text, forType: .string)
            item.setString(clip.text, forType: .URL)
            if let title = clip.title { item.setString(title, forType: NSPasteboard.PasteboardType("public.url-name")) }
        case .image:
            guard let url = imageURL(clip), let png = try? Data(contentsOf: url) else { return false }
            item.setData(png, forType: .png)
        case .files:
            let urls = clip.files.compactMap(\.current)
            guard !urls.isEmpty, urls.count == clip.files.count else { return false }
            objects = urls.map { $0 as NSURL }
        }
        pasteboard.clearContents()
        let written = pasteboard.writeObjects(objects)
        lastChange = pasteboard.changeCount // our own copy isn't a new clip
        if written, toTop {
            clips.remove(at: i)
            clip.date = Date()
            clips.insert(clip, at: 0)
            save()
        }
        return written
    }

    /// Whether the clip's files or picture can't be found any more.
    func isGone(_ clip: Clip) -> Bool {
        switch clip.kind {
        case .files: clip.files.contains { $0.current == nil }
        case .image: imageURL(clip).map { !FileManager.default.fileExists(atPath: $0.path) } ?? true
        default: false
        }
    }

    private func imageURL(_ clip: Clip) -> URL? {
        clip.imageFile.map { folder.appendingPathComponent($0) }
    }

    /// A small version of a copied picture, made off the main thread and remembered.
    func thumbnail(for clip: Clip) async -> NSImage? {
        guard let name = clip.imageFile, let url = imageURL(clip) else { return nil }
        if let known = thumbnails.object(forKey: name as NSString) { return known }
        let small = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 900,
            ] as CFDictionary)
        }.value
        guard let small else { return nil }
        let image = NSImage(cgImage: small, size: .zero)
        thumbnails.setObject(image, forKey: name as NSString)
        return image
    }

    // MARK: Disk

    private var index: URL { folder.appendingPathComponent("clips.json") }
    /// The saved file as it was the last time some of it couldn't be read. Kept for 7 days.
    private var backup: URL { folder.appendingPathComponent("clips-backup.json") }

    /// A saved clip, or nil when this version of Orbit can't read it.
    private struct SavedClip: Decodable {
        let clip: Clip?
        init(from decoder: Decoder) throws { clip = try? Clip(from: decoder) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: index) else { return }
        Self.keepOutOfBackups(folder) // kept by an Orbit that didn't do this yet
        // One clip that can't be read (saved by a newer Orbit, say) must not cost you the others.
        let saved = try? JSONDecoder().decode([SavedClip].self, from: data)
        clips = saved?.compactMap(\.clip) ?? []
        if saved == nil || clips.count < saved!.count {
            NSLog("[Orbit] couldn't read all saved clips: kept %d, backing up the file", clips.count)
            // Before anything is saved over it.
            do { try Self.save(data, to: backup) } catch {
                NSLog("[Orbit] couldn't back up clips: %@", error.localizedDescription)
            }
        }
        for i in clips.indices where clips[i].kind == .image && clips[i].isScreenshot == nil {
            clips[i].isScreenshot = Self.isScreenshot(imageURL(clips[i]).flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) })
        }
        prune()
        sweep()
    }

    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.write()
        }
    }

    private func write() {
        let clips = clips, index = index, folder = folder
        disk.async {
            do {
                try Self.makeFolder(folder)
                try Self.save(JSONEncoder().encode(clips), to: index)
            } catch {
                NSLog("[Orbit] couldn't save clips: %@", error.localizedDescription)
            }
        }
    }

    private func expireBackup() {
        let backup = backup
        disk.async {
            guard let made = (try? FileManager.default.attributesOfItem(atPath: backup.path))?[.modificationDate] as? Date,
                  made.timeIntervalSinceNow < -Self.lifetime else { return }
            try? FileManager.default.removeItem(at: backup)
        }
    }

    /// Deletes pictures no clip uses any more, in the list or in the backup. New ones are left
    /// alone, as their clip may be on its way, and looked at again once they've settled.
    private func sweep() {
        let used = Set((clips + [removed].compactMap { $0 }).compactMap(\.imageFile)), folder = folder, backup = backup, settling = settling
        disk.async { [weak self] in
            var tooNew = false
            let fm = FileManager.default
            let backedUp = (try? Data(contentsOf: backup)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where file.pathExtension == "png" && !used.contains(file.lastPathComponent)
                && !backedUp.contains(file.lastPathComponent) {
                let made = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let made, made.timeIntervalSinceNow > -settling { tooNew = true; continue }
                try? fm.removeItem(at: file)
            }
            if tooNew { Task { @MainActor in self?.sweepLater() } }
        }
    }

    private func sweepLater() {
        sweepAgain?.cancel()
        sweepAgain = Task { [weak self, settling] in
            try? await Task.sleep(for: .seconds(settling + 0.5))
            guard !Task.isCancelled else { return }
            self?.sweep()
        }
    }

    /// Only your account can open the folder and what's in it, and Time Machine leaves it out.
    nonisolated private static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        keepOutOfBackups(folder)
    }

    nonisolated private static func keepOutOfBackups(_ folder: URL) {
        // Always marked, through a new URL: a used one remembers the answer for a folder deleted since.
        var folder = URL(fileURLWithPath: folder.path, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do { try folder.setResourceValues(values) } catch {
            NSLog("[Orbit] couldn't keep clips out of backups: %@", error.localizedDescription)
        }
    }

    nonisolated private static func save(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    #if DEBUG
    func loadPreview(_ clips: [Clip]) { self.clips = clips }
    #endif
}
