#if DEBUG
import AppKit
import Carbon.HIToolbox

extension ClipStore {
    /// Made-up clips for pictures of the panel.
    static var samples: [Clip] {
        func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60 - 3) }
        return [
            Clip(kind: .text, text: "Running late, start without me. Can you save me a seat near the window?",
                 key: "1", source: "Messages", sourceID: "com.apple.MobileSMS", date: ago(2)),
            Clip(kind: .text, text: "Acme Ltd, 48 Curtain Road, 2nd floor, London EC2A 3PT",
                 key: "2", source: "Mail", sourceID: "com.apple.mail", date: ago(4)),
            Clip(kind: .files, text: "Applications", files: [ClipFile(URL(fileURLWithPath: "/Applications"))],
                 key: "3", source: "Finder", sourceID: "com.apple.finder", date: ago(7)),
            Clip(kind: .link, text: "https://developer.apple.com/design/human-interface-guidelines/panels",
                 title: "Human Interface Guidelines: Panels", key: "4", source: "Safari", sourceID: "com.apple.Safari", date: ago(19)),
            Clip(kind: .text, text: "git switch -c clips", key: "5", source: "Terminal", sourceID: "com.apple.Terminal",
                 date: ago(130), pinned: true),
        ]
    }

    /// `-clipsSelfTest`: checks the store on a private clipboard and a temporary folder, never the
    /// real ones. Logs each check and returns whether all passed.
    static func selfTest() async -> Bool {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("orbit-clips-\(UUID().uuidString)")
        let files = folder.appendingPathComponent("source"), kept = folder.appendingPathComponent("kept")
        try? fm.createDirectory(at: files, withIntermediateDirectories: true)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); try? fm.removeItem(at: folder) }
        var passed = true
        func check(_ name: String, _ ok: Bool) {
            NSLog("[Orbit] clips %@: %@", ok ? "ok" : "FAIL", name)
            if !ok { passed = false }
        }
        func copy(_ write: (NSPasteboard) -> Void) async {
            board.clearContents()
            write(board)
            try? await Task.sleep(for: .milliseconds(900))
        }

        board.setString("before Orbit", forType: .string)
        var store = ClipStore(pasteboard: board, folder: kept, settling: 2)
        var copies = 0
        var byHand: [Bool] = []
        store.onCopy = { copies += 1; byHand.append($1) }
        store.start()
        await copy { $0.setString("first", forType: .string); $0.setData(Data("{\\rtf1 first}".utf8), forType: .rtf) }
        check("text is kept, with its formatting", store.clips.count == 1 && store.clips[0].text == "first" && store.clips[0].rtf != nil)
        await copy { $0.setString(" https://orbit.app/docs \n", forType: .string) }
        check("a web address is a link", store.clips.first?.kind == .link && store.clips.first?.text == "https://orbit.app/docs")
        await copy { $0.setString("hunter2", forType: .string); $0.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
        check("a password is skipped", !store.clips.contains { $0.text == "hunter2" })
        await copy { $0.setString("  \n ", forType: .string) }
        check("blank text is skipped", store.clips.count == 2)

        let file = files.appendingPathComponent("Deck.pdf")
        try? Data("pdf".utf8).write(to: file)
        await copy { $0.writeObjects([file as NSURL]) }
        check("a file is kept", store.clips.first?.kind == .files && store.clips.first?.text == "Deck.pdf")

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.setColor(.red, atX: 3, y: 3)
        await copy { $0.setData(rep.tiffRepresentation!, forType: .tiff) }
        let image = store.clips.first
        check("a picture is kept", image?.kind == .image && image?.imageWidth == 40 && image?.imageHeight == 20)
        let small = image == nil ? nil : await store.thumbnail(for: image!)
        check("a picture has a thumbnail", small != nil)

        check("a copied picture isn't called a screenshot", image?.label == "Picture")
        let shot = NSMutableData()
        let writer = CGImageDestinationCreateWithData(shot, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, rep.cgImage!, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Screenshot"]] as CFDictionary)
        CGImageDestinationFinalize(writer)
        await copy { $0.setData(shot as Data, forType: .png) }
        check("a screenshot is called one", store.clips.first?.label == "Screenshot" && store.clips.first?.origin.hasPrefix("in ") == true)
        if let clip = store.clips.first, let picture = clip.imageFile.map(kept.appendingPathComponent) {
            // Deleted straight after copying: too new to clean up at once, so it has to go a little later.
            store.remove(clip.id)
            store.forgetRemoved()
            store.finish()
            let there = fm.fileExists(atPath: picture.path)
            try? await Task.sleep(for: .seconds(3.2))
            store.finish()
            check("a picture deleted right after copying goes from the disk too", there && !fm.fileExists(atPath: picture.path))
            check("other pictures stay", image?.imageFile.map { fm.fileExists(atPath: kept.appendingPathComponent($0).path) } == true)
        }
        copies -= 1
        byHand.removeLast()

        await copy { $0.setString("first", forType: .string) }
        check("copying again moves it to the top", store.clips.count == 4 && store.clips[0].text == "first" && copies == 5)

        check("an app filling the clipboard isn't a copy by hand", byHand == Array(repeating: false, count: 5))
        store.expectCopy(within: 0.7)
        await copy { $0.setString("first", forType: .string) }
        check("a copy right after ⌘C or a click is by hand", byHand.last == true && copies == 6)
        await copy { $0.setString("first", forType: .string) }
        check("a later one by an app isn't", byHand.last == false && copies == 7)
        func key(_ code: Int, _ flags: CGEventFlags, from pid: Int64 = 0) -> Bool {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else { return false }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
            return NSEvent(cgEvent: e).map(ClipStore.isCopyKey) ?? false
        }
        check("⌘C is a copy key", key(kVK_ANSI_C, .maskCommand))
        check("other keys aren't", !key(kVK_ANSI_C, []) && !key(kVK_ANSI_V, .maskCommand) && !key(kVK_ANSI_C, [.maskCommand, .maskShift])
              && !key(kVK_Function, .maskSecondaryFn))
        check("⌘C sent by another app isn't", !key(kVK_ANSI_C, .maskCommand, from: 123))

        for (kind, type) in [(Clip.Kind.link, NSPasteboard.PasteboardType.string), (.image, .png), (.files, .fileURL)] {
            guard let clip = store.clips.first(where: { $0.kind == kind }) else { check("put back \(kind)", false); continue }
            check("put back \(kind.rawValue)", store.putBack(clip.id) && board.data(forType: type) != nil)
        }
        try? await Task.sleep(for: .milliseconds(900))
        check("putting back isn't a new copy", copies == 7 && store.clips.count == 4)

        guard let fileClip = store.clips.first(where: { $0.kind == .files }) else { return false }
        let renamed = files.appendingPathComponent("Deck final.pdf")
        try? fm.moveItem(at: file, to: renamed)
        check("a renamed file is still found", !store.isGone(fileClip) && fileClip.files[0].current?.lastPathComponent == "Deck final.pdf")
        try? fm.removeItem(at: renamed)
        check("a deleted file is noticed", store.isGone(fileClip) && !store.putBack(fileClip.id))

        let last = store.clips[3].id
        store.togglePin(last)
        store.remove(store.clips[0].id)
        check("delete", store.clips.count == 3)
        store.undoRemove()
        check("undo puts it back in place", store.clips.count == 4 && store.clips[0].text == "first")

        store.finish()
        store = ClipStore(pasteboard: board, folder: kept)
        store.start()
        check("clips survive a restart, with pins", store.clips.count == 4 && store.clips.first { $0.id == last }?.pinned == true)
        let mode = (try? fm.attributesOfItem(atPath: kept.appendingPathComponent("clips.json").path))?[.posixPermissions] as? Int
        check("only you can read the file", mode == 0o600)
        func leftOut(_ url: URL) -> Bool { (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true }
        check("Time Machine leaves the clips out", leftOut(kept))

        // A saved file with a kind of clip this version doesn't know, as a newer Orbit might leave.
        let mixed = folder.appendingPathComponent("mixed"), index = mixed.appendingPathComponent("clips.json")
        let backup = mixed.appendingPathComponent("clips-backup.json"), picture = mixed.appendingPathComponent("unknown.png")
        try? fm.createDirectory(at: mixed, withIntermediateDirectories: true)
        var unknown = Clip(kind: .image, imageFile: "unknown.png", key: "unknown")
        unknown.date = Date().addingTimeInterval(-60)
        let pinned = Clip(kind: .text, text: "pinned address", key: "text:pinned address", date: Date().addingTimeInterval(-120), pinned: true)
        let original = String(decoding: (try? JSONEncoder().encode([unknown, pinned])) ?? Data(), as: UTF8.self)
            .replacingOccurrences(of: "\"kind\":\"image\"", with: "\"kind\":\"hologram\"")
        try? Data(original.utf8).write(to: index)
        try? Data("png".utf8).write(to: picture)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: picture.path)
        func reopen() -> ClipStore {
            let store = ClipStore(pasteboard: board, folder: mixed)
            store.start()
            return store
        }
        let before = leftOut(mixed)
        var damaged = reopen()
        check("a folder from before is left out of Time Machine too", !before && leftOut(mixed))
        check("a clip it can't read doesn't cost the others", original.contains("hologram") && damaged.clips.map(\.text) == ["pinned address"])
        await copy { $0.setString("copied after", forType: .string) }
        damaged.finish()
        damaged = reopen()
        check("they are still there after the next copy and a restart", damaged.clips.map(\.text) == ["copied after", "pinned address"]
              && damaged.clips.last?.pinned == true)
        damaged.finish()
        check("the file it couldn't read is backed up", (try? String(contentsOf: backup, encoding: .utf8)) == original)
        check("only you can read the backup", (try? fm.attributesOfItem(atPath: backup.path))?[.posixPermissions] as? Int == 0o600)
        check("pictures in the backup are kept", fm.fileExists(atPath: picture.path))
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: backup.path)
        damaged.prune()
        damaged.finish()
        check("the backup goes after 7 days", !fm.fileExists(atPath: backup.path))

        let half = (try? Data(contentsOf: index)).map { $0.prefix($0.count / 2) } ?? Data()
        try? half.write(to: index)
        damaged = reopen()
        await copy { $0.setString("after the damage", forType: .string) }
        damaged.finish()
        check("a half-written file is backed up before it's replaced", !half.isEmpty && (try? Data(contentsOf: backup)) == half
              && damaged.clips.map(\.text) == ["after the damage"])
        damaged.setOn(false)
        damaged.finish()
        check("turning off deletes the backup too", !fm.fileExists(atPath: mixed.path))

        var many = (0..<60).map { Clip(kind: .text, text: "\($0)", key: "\($0)", date: Date().addingTimeInterval(-Double($0))) }
        many[59].pinned = true
        many[5].date = Date().addingTimeInterval(-8 * 24 * 3600)
        store.loadPreview(many)
        store.prune()
        check("keeps 50 for 7 days, and pins", store.clips.count <= 51 && store.clips.contains { $0.text == "59" }
              && !store.clips.contains { $0.text == "5" })

        // Deleting everything deletes the folder, and its mark with it.
        store.clear()
        store.finish()
        let emptied = !fm.fileExists(atPath: kept.path)
        await copy { $0.setString("after deleting all", forType: .string) }
        store.finish()
        check("Time Machine still leaves them out after deleting all", emptied && fm.fileExists(atPath: kept.path) && leftOut(kept))

        store.setOn(false)
        store.finish()
        check("turning off deletes everything", store.clips.isEmpty && !fm.fileExists(atPath: kept.path))
        await copy { $0.setString("while off", forType: .string) }
        check("nothing is kept while off", store.clips.isEmpty)

        typealias Welcome = OnboardingWindowController
        check("a new Mac gets the whole welcome", Welcome.atLaunch(finished: false, clipsSeen: false, clipsOn: true) == .all)
        check("someone who updated gets the Clips page", Welcome.atLaunch(finished: true, clipsSeen: false, clipsOn: true) == .clipsOnly)
        check("only once", Welcome.atLaunch(finished: true, clipsSeen: true, clipsOn: true) == nil)
        check("and not with Clips off", Welcome.atLaunch(finished: true, clipsSeen: false, clipsOn: false) == nil)
        return passed
    }
}
#endif
