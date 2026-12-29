#if DEBUG
import AppKit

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
        var store = ClipStore(pasteboard: board, folder: kept)
        var copies = 0
        store.onCopy = { _ in copies += 1 }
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
        if let clip = store.clips.first { store.remove(clip.id) }
        copies -= 1

        await copy { $0.setString("first", forType: .string) }
        check("copying again moves it to the top", store.clips.count == 4 && store.clips[0].text == "first" && copies == 5)

        for (kind, type) in [(Clip.Kind.link, NSPasteboard.PasteboardType.string), (.image, .png), (.files, .fileURL)] {
            guard let clip = store.clips.first(where: { $0.kind == kind }) else { check("put back \(kind)", false); continue }
            check("put back \(kind.rawValue)", store.putBack(clip.id) && board.data(forType: type) != nil)
        }
        try? await Task.sleep(for: .milliseconds(900))
        check("putting back isn't a new copy", copies == 5 && store.clips.count == 4)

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

        var many = (0..<60).map { Clip(kind: .text, text: "\($0)", key: "\($0)", date: Date().addingTimeInterval(-Double($0))) }
        many[59].pinned = true
        many[5].date = Date().addingTimeInterval(-8 * 24 * 3600)
        store.loadPreview(many)
        store.prune()
        check("keeps 50 for 7 days, and pins", store.clips.count <= 51 && store.clips.contains { $0.text == "59" }
              && !store.clips.contains { $0.text == "5" })

        store.setOn(false)
        store.finish()
        check("turning off deletes everything", store.clips.isEmpty && !fm.fileExists(atPath: kept.path))
        await copy { $0.setString("while off", forType: .string) }
        check("nothing is kept while off", store.clips.isEmpty)
        return passed
    }
}
#endif
