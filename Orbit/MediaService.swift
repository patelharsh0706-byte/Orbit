import AppKit

enum MediaPlayer: Equatable {
    case spotify, music
    /// Any other app: controlled through the media keys, with nothing to read back.
    case other

    var bundleID: String? {
        switch self {
        case .spotify: "com.spotify.client"
        case .music: "com.apple.Music"
        case .other: nil
        }
    }

    var name: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Music"
        case .other: "Media"
        }
    }
}

enum RepeatMode: Equatable { case off, all, one }

/// The player's buttons, left to right across the top of the record.
enum MediaControl: Int, CaseIterable {
    case shuffle, previous, playPause, next, repeatMode
}

/// What's playing, as shown on the record.
struct NowPlaying: Equatable {
    var player: MediaPlayer
    var title: String
    var artist: String
    var artwork: NSImage?
    /// nil when it can't be read (media keys only).
    var isPlaying: Bool?
    var shuffle: Bool?
    var repeatMode: RepeatMode?
    /// The artwork's average colour; the buttons and record are tinted from it.
    var tint: NSColor

    /// Shuffle and repeat only exist where Orbit can read and set them.
    var controls: [MediaControl] {
        player == .other ? [.previous, .playPause, .next] : MediaControl.allCases
    }

    static let neutralTint = NSColor(srgbRed: 0.42, green: 0.36, blue: 0.34, alpha: 1)

    /// For apps Orbit can't read: the media keys still work.
    static let anyApp = NowPlaying(player: .other, title: "Now Playing", artist: "Any app",
                                   isPlaying: nil, tint: neutralTint)
}

/// Reads and controls Spotify and Music through AppleScript (macOS asks once per app),
/// and everything else through the hardware media keys.
@MainActor
final class MediaService {
    /// NSAppleScript isn't thread-safe; every script runs on this one queue.
    private let scriptQueue = DispatchQueue(label: "orbit.media.applescript")
    private var artworkCache: [String: NSImage] = [:]
    private var tintCache: [String: NSColor] = [:]

    /// The playing one of Spotify / Music, else a paused one (Spotify first), else `.anyApp`.
    /// Only players that are already running are asked, so Orbit never launches one.
    func nowPlaying() async -> NowPlaying {
        var paused: NowPlaying?
        for player in [MediaPlayer.spotify, .music] where isRunning(player) {
            guard let info = await read(player) else { continue }
            if info.isPlaying == true { return info }
            if paused == nil { paused = info }
        }
        return paused ?? .anyApp
    }

    /// Runs a button. Returns a short message when something needs the user's attention.
    func perform(_ control: MediaControl, on player: MediaPlayer) async -> String? {
        if let bundleID = player.bundleID, isRunning(player) {
            let command: String
            switch (control, player) {
            case (.playPause, _): command = "playpause"
            case (.next, _): command = "next track"
            case (.previous, _): command = "previous track"
            case (.shuffle, .spotify): command = "set shuffling to not shuffling"
            case (.shuffle, _): command = "set shuffle enabled to not shuffle enabled"
            case (.repeatMode, .spotify): command = "set repeating to not repeating"
            case (.repeatMode, _):
                command = """
                if song repeat is off then
                    set song repeat to all
                else if song repeat is all then
                    set song repeat to one
                else
                    set song repeat to off
                end if
                """
            }
            switch await run("tell application id \"\(bundleID)\"\n\(command)\nend tell") {
            case .success: return nil
            case .failure(let code) where code == -1743:
                postMediaKey(control)
                return "Allow Orbit to control \(player.name) in Privacy & Security › Automation"
            case .failure:
                break
            }
        }
        postMediaKey(control)
        return nil
    }

    // MARK: - Reading

    private func isRunning(_ player: MediaPlayer) -> Bool {
        guard let bundleID = player.bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func read(_ player: MediaPlayer) async -> NowPlaying? {
        guard let bundleID = player.bundleID else { return nil }
        // One field per line; titles never contain line feeds.
        let fields = player == .spotify
            ? "s & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (shuffling as string) & linefeed & (repeating as string) & linefeed & (artwork url of t)"
            : "s & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (shuffle enabled as string) & linefeed & (song repeat as string)"
        let script = """
        tell application id "\(bundleID)"
            set s to player state as string
            if s is "stopped" then return "stopped"
            set t to current track
            return \(fields)
        end tell
        """
        guard case .success(let descriptor) = await run(script),
              let lines = descriptor.stringValue?.components(separatedBy: "\n"),
              lines.count >= 5 else { return nil }

        let key = "\(player.name)|\(lines[1])|\(lines[2])"
        let artwork = await artwork(for: player, key: key, url: lines.count > 5 ? lines[5] : nil)
        let repeatMode: RepeatMode = switch lines[4] {
        case "true", "all": .all
        case "one": .one
        default: .off
        }
        return NowPlaying(player: player, title: lines[1], artist: lines[2], artwork: artwork,
                          isPlaying: lines[0] == "playing", shuffle: lines[3] == "true",
                          repeatMode: repeatMode, tint: tint(for: artwork, key: key))
    }

    /// Spotify gives an image URL; Music gives the image data itself. Cached per track.
    private func artwork(for player: MediaPlayer, key: String, url: String?) async -> NSImage? {
        if let cached = artworkCache[key] { return cached }
        var image: NSImage?
        if player == .spotify, let url = url.flatMap(URL.init(string:)) {
            if let (data, _) = try? await URLSession.shared.data(from: url) { image = NSImage(data: data) }
        } else if player == .music,
                  case .success(let descriptor) = await run("tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track") {
            image = NSImage(data: descriptor.data)
        }
        if let image { artworkCache[key] = image }
        return image
    }

    /// The artwork's average colour, from an 8×8 downscale.
    private func tint(for artwork: NSImage?, key: String) -> NSColor {
        if let cached = tintCache[key] { return cached }
        guard let artwork,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            return NowPlaying.neutralTint
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        artwork.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()

        var red = 0.0, green = 0.0, blue = 0.0
        for x in 0..<8 {
            for y in 0..<8 {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                red += color.redComponent; green += color.greenComponent; blue += color.blueComponent
            }
        }
        let tint = NSColor(srgbRed: red / 64, green: green / 64, blue: blue / 64, alpha: 1)
        tintCache[key] = tint
        return tint
    }

    // MARK: - Plumbing

    private enum ScriptResult {
        case success(NSAppleEventDescriptor)
        case failure(Int)
    }

    private func run(_ source: String) async -> ScriptResult {
        await withCheckedContinuation { continuation in
            scriptQueue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let result, error == nil {
                    continuation.resume(returning: .success(result))
                } else {
                    let code = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
                    continuation.resume(returning: .failure(code))
                }
            }
        }
    }

    /// The hardware media keys: macOS sends them to whichever app is playing.
    private func postMediaKey(_ control: MediaControl) {
        switch control {
        case .playPause: SystemControlService.postAuxKey(16) // NX_KEYTYPE_PLAY
        case .next: SystemControlService.postAuxKey(17) // NX_KEYTYPE_NEXT
        case .previous: SystemControlService.postAuxKey(18) // NX_KEYTYPE_PREVIOUS
        case .shuffle, .repeatMode: break // no key for these
        }
    }
}
