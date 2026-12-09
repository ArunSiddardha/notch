//
//  NowPlayingModule.swift
//  Shows what is playing in Apple Music, Spotify or a browser tab (YouTube,
//  YouTube Music, Spotify Web, SoundCloud). Polls via AppleScript only while one
//  of the apps is already running (never launches them, never touches private
//  windows). Browsers are checked every 3 s (1.5 s while playing), and only when
//  nothing is playing in Music/Spotify.
//

import AppKit
import CoreAudio
import SwiftUI
import CoreServices
import CoreImage

private struct NowPlayingBrowser {
    let name: String
    let bundleID: String
    let safari: Bool
}

private struct NowPlayingWebTarget {
    let browser: NowPlayingBrowser
    let windowID: String
    let tabIndex: Int
    let url: String
}

@MainActor
final class NowPlayingModule: NotchModule {
    let id = "nowplaying"
    let title = "Now Playing"
    let symbol = "music.note"

    enum Source: String {
        case music = "Music"
        case spotify = "Spotify"
        case browser = "Browser"
        var bundleID: String {
            switch self {
            case .music: return "com.apple.Music"
            case .spotify: return "com.spotify.client"
            case .browser: return ""
            }
        }
    }

    // State (published through objectWillChange)
    fileprivate(set) var source: Source?
    fileprivate(set) var trackTitle = ""
    fileprivate(set) var artist = ""
    fileprivate(set) var artwork: NSImage?
    fileprivate(set) var isPlaying = false
    fileprivate(set) var duration: Double = 0
    fileprivate(set) var browserName = ""
    fileprivate(set) var webJSBlocked = false { didSet { if oldValue != webJSBlocked { objectWillChange.send() } } }
    fileprivate(set) var lastTitle = UserDefaults.standard.string(forKey: "notch.nowplaying.lastTitle") ?? ""
    fileprivate(set) var lastArtist = UserDefaults.standard.string(forKey: "notch.nowplaying.lastArtist") ?? ""
    fileprivate(set) var lastArtwork: NSImage?
    fileprivate var hintDismissed = UserDefaults.standard.bool(forKey: "notch.nowplaying.hintDismissed")
    private var basePosition: Double = 0
    private var baseDate = Date()

    private var timer: Timer?
    private var lastKey = ""
    private var artworkTask: Task<Void, Never>?
    private var webTarget: NowPlayingWebTarget?
    private var lastBrowserPoll = Date.distantPast

    private static let browsers: [NowPlayingBrowser] = [
        NowPlayingBrowser(name: "Chrome", bundleID: "com.google.Chrome", safari: false),
        NowPlayingBrowser(name: "Arc", bundleID: "company.thebrowser.Browser", safari: false),
        NowPlayingBrowser(name: "Brave", bundleID: "com.brave.Browser", safari: false),
        NowPlayingBrowser(name: "Edge", bundleID: "com.microsoft.edgemac", safari: false),
        NowPlayingBrowser(name: "Safari", bundleID: "com.apple.Safari", safari: true),
    ]

    var hasTrack: Bool { source != nil && !trackTitle.isEmpty }
    var livePriority: Int { hasTrack && isPlaying ? 10 : 0 }
    fileprivate var canControl: Bool { source != .browser || !webJSBlocked }
    fileprivate var showHint: Bool { source == .browser && webJSBlocked && !hintDismissed }
    fileprivate var headingText: String {
        guard let s = source else { return "Now Playing" }
        return s == .browser ? (browserName.isEmpty ? "Browser" : browserName) : s.rawValue
    }
    fileprivate var spotifyInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Source.spotify.bundleID) != nil
    }

    fileprivate func openApp(_ s: Source) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg)
    }

    fileprivate func dismissHint() {
        hintDismissed = true
        UserDefaults.standard.set(true, forKey: "notch.nowplaying.hintDismissed")
        objectWillChange.send()
    }

    /// Position now, extrapolated between polls while playing.
    fileprivate func position(at date: Date) -> Double {
        let p = isPlaying ? basePosition + date.timeIntervalSince(baseDate) : basePosition
        return duration > 0 ? min(max(p, 0), duration) : max(p, 0)
    }

    // MARK: Surfaces

    var compactLeading: AnyView? {
        guard hasTrack else { return nil }
        return AnyView(NowPlayingArtwork(image: artwork, size: 18, radius: 5))
    }

    var compactTrailing: AnyView? {
        guard hasTrack else { return nil }
        let tint = artTint ?? NotchStyle.mint
        return AnyView(VStack(spacing: 2) {
            NowPlayingEqualizer(active: isPlaying).frame(width: 18, height: 12)
            // how far into the song: a hairline in the cover's colour (redrawn once a second, only while playing)
            if isPlaying, duration > 0 {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let f = min(1, max(0, self.position(at: ctx.date) / self.duration))
                    Capsule().fill(Color.white.opacity(0.18)).frame(width: 18, height: 1.5)
                        .overlay(alignment: .leading) { Capsule().fill(tint).frame(width: max(1.5, 18 * f), height: 1.5) }
                }
            }
        })
    }

    var card: AnyView? { AnyView(NowPlayingCard(module: self)) }
    var quiet: Bool { livePriority == 0 }

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "music.lyrics", help: "Show the lyrics of the song playing now (in Apple Music or Spotify's own lyrics view, or on Musixmatch).") { [weak self] _ in
                guard let self else { return "" }
                return await Lyrics.open(title: self.trackTitle, artist: self.artist, bundleID: self.source?.bundleID ?? "")
            },
            ModuleCommand(name: "music.playpause", help: "Play or pause the current Apple Music / Spotify / browser (YouTube, SoundCloud) track.") { [weak self] _ in
                guard let self else { return "Unavailable." }
                guard self.source != nil else { return "Nothing is playing." }
                guard self.canControl else { return "Browser control is off: enable Allow JavaScript from Apple Events." }
                self.playPause()
                return self.isPlaying ? "Playing." : "Paused."
            },
            ModuleCommand(name: "music.next", help: "Skip to the next track.") { [weak self] _ in
                guard let self else { return "Unavailable." }
                guard self.source != nil else { return "Nothing is playing." }
                guard self.canControl else { return "Browser control is off: enable Allow JavaScript from Apple Events." }
                self.next()
                return "Skipped to the next track."
            },
            ModuleCommand(name: "music.previous", help: "Go back to the previous track.") { [weak self] _ in
                guard let self else { return "Unavailable." }
                guard self.source != nil else { return "Nothing is playing." }
                guard self.canControl else { return "Browser control is off: enable Allow JavaScript from Apple Events." }
                self.previous()
                return "Went to the previous track."
            },
            ModuleCommand(name: "music.now", help: "Say what is playing right now.") { [weak self] _ in
                guard let self else { return "Unavailable." }
                self.lastBrowserPoll = .distantPast
                self.poll(force: true)
                guard self.hasTrack else { return "Nothing is playing." }
                let by = self.artist.isEmpty ? "" : " by \(self.artist)"
                let src = self.source == .browser ? self.browserName : (self.source?.rawValue ?? "")
                return "\(self.isPlaying ? "Playing" : "Paused"): \(self.trackTitle)\(by) (\(src)), \(NotchStyle.clock(Int(self.position(at: Date())))) of \(NotchStyle.clock(Int(self.duration)))."
            },
        ]
    }

    // MARK: Lifecycle

    func start() {
        if ProcessInfo.processInfo.environment["NOTCH_CARDS_SNAP"] != nil {          // design review: a sample track
            source = .music; trackTitle = "Kuch Kuch Hota Hai"; artist = "Jatin–Lalit"; duration = 296; isPlaying = false
            basePosition = 104; baseDate = Date()
            let img = NSImage(size: NSSize(width: 120, height: 120)); img.lockFocus()
            NSGradient(colors: [NSColor(red: 0.85, green: 0.25, blue: 0.35, alpha: 1), NSColor(red: 0.35, green: 0.1, blue: 0.5, alpha: 1)])?
                .draw(in: NSRect(x: 0, y: 0, width: 120, height: 120), angle: -45)
            img.unlockFocus(); artwork = img
            return
        }
        // Dev test runs: never ask music apps over AppleScript (an Automation prompt would block launch).
        if ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("NOTCH_") && $0.hasSuffix("_TEST") }) { return }
        Self.refreshRunning(); poll(force: true)
        timer?.invalidate()
        // Energy: Music and Spotify announce changes, so we only need a slow safety poll.
        // Browsers can't announce, so they get the light AppleScript check inside poll().
        let dnc = DistributedNotificationCenter.default()
        for n in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            dnc.addObserver(forName: Notification.Name(n), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            }
        }
        Self.refreshRunning()
        let wsc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            wsc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { Self.refreshRunning(); self?.poll(force: true) }
            }
        }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        t.tolerance = 1.0
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Controls

    func playPause() {
        if source == .browser && webJSBlocked { return }
        control("playpause"); isPlaying.toggle(); rebase(); objectWillChange.send(); refreshSoon()
    }
    func next() { control("next track"); refreshSoon() }
    func previous() { control("previous track"); refreshSoon() }

    private func rebase() { basePosition = position(at: Date()); baseDate = Date() }

    /// Jump to a point in the track (the scrubber). Music and Spotify by AppleScript, browsers by the page's media element.
    func seek(to seconds: Double) {
        guard let s = source, duration > 0 else { return }
        let t = min(max(seconds, 0), duration - 0.5)
        if s == .browser {
            if webJSBlocked { return }
            if let w = webTarget { _ = Self.run(Self.jsScript(w, "var m=document.querySelector('video,audio');if(m){m.currentTime=\(t)}")) }
        } else {
            _ = Self.run("tell application \"\(s.rawValue)\" to set player position to \(t)")
        }
        basePosition = t; baseDate = Date(); objectWillChange.send(); refreshSoon()
    }

    /// The cover's average colour, for a soft wash behind the player (cached per image).
    fileprivate var artTint: Color? {
        guard let img = artwork else { return nil }
        if let c = tintCache, c.0 === img { return c.1 }
        var color: Color? = nil
        if let tiff = img.tiffRepresentation, let ci = CIImage(data: tiff) {
            let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])
            var px = [UInt8](repeating: 0, count: 4)
            if let out = f?.outputImage {
                CIContext(options: [.workingColorSpace: NSNull()]).render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
                color = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
            }
        }
        tintCache = (img, color)
        return color
    }
    private var tintCache: (NSImage, Color?)?

    private func control(_ verb: String) {
        guard let s = source else { return }
        if s == .browser { webControl(verb); return }
        _ = Self.run("tell application \"\(s.rawValue)\" to \(verb)")
    }

    private func refreshSoon() {
        lastBrowserPoll = .distantPast
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll(force: true) }
    }

    // MARK: Polling

    private func running(_ s: Source) -> Bool {
        Self.isRunning(s.bundleID)
    }

    /// Running apps, kept current by launch/quit notifications (no lookups per poll).
    private static var runningIDs: Set<String> = []
    static func isRunning(_ bundleID: String) -> Bool { runningIDs.contains(bundleID) }
    private static func refreshRunning() {
        runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// True when any app is sending sound to the speakers right now. One cheap CoreAudio read,
    /// so we never scan browser tabs while the Mac is silent.
    static func audioIsRunning() -> Bool {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return true }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running) == noErr else { return true }
        return running != 0
    }

    private struct Snapshot {
        var source: Source
        var playing: Bool
        var title: String
        var artist: String
        var position: Double
        var duration: Double
        var artworkURL: String
        var web: NowPlayingWebTarget? = nil
    }

    func poll(force: Bool = false) {
        // Energy gate: when the Mac is silent, nothing new can be playing. Music/Spotify
        // announce pause/track changes and quitting is a workspace event, so skip the
        // AppleScript work entirely. A paused browser card still gets the slow check.
        if !force && !Self.audioIsRunning() && source != .browser { return }
        var best: Snapshot?
        for s in [Source.music, .spotify] where running(s) && Self.mayAutomate(s.bundleID) {
            if let snap = snapshot(s) {
                if best == nil || (snap.playing && !(best?.playing ?? false)) { best = snap }
            }
        }
        if !(best?.playing ?? false) {
            let interval: TimeInterval = (source == .browser && isPlaying) ? 3.0 : 6.0
            if Date().timeIntervalSince(lastBrowserPoll) >= interval - 0.2 {
                lastBrowserPoll = Date()
                if let w = pollBrowsers(), w.playing || best == nil { best = w }
            } else if source == .browser {
                return   // keep current browser state between slower polls
            }
        }
        guard let b = best else {
            if source != nil || !trackTitle.isEmpty {
                source = nil; trackTitle = ""; artist = ""; artwork = nil; isPlaying = false; lastKey = ""
                webTarget = nil; browserName = ""; webJSBlocked = false
                objectWillChange.send()
            }
            return
        }
        let key = "\(b.source.rawValue)|\(b.title)|\(b.artist)"
        let trackChanged = key != lastKey
        let changed = trackChanged || b.playing != isPlaying || abs(b.position - position(at: Date())) > 2.5 || b.duration != duration
        source = b.source; trackTitle = b.title; artist = b.artist
        isPlaying = b.playing; duration = b.duration
        basePosition = b.position; baseDate = Date()
        webTarget = b.web
        browserName = b.web?.browser.name ?? ""
        if b.source != .browser { webJSBlocked = false }
        if trackChanged {
            lastKey = key
            artwork = nil
            lastTitle = b.title; lastArtist = b.artist
            UserDefaults.standard.set(b.title, forKey: "notch.nowplaying.lastTitle")
            UserDefaults.standard.set(b.artist, forKey: "notch.nowplaying.lastArtist")
            loadArtwork(b)
        }
        if changed { objectWillChange.send() }
    }

    private func snapshot(_ s: Source) -> Snapshot? {
        let script: String
        switch s {
        case .music:
            script = """
            tell application "Music"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as text) & "||" & (name of t) & "||" & (artist of t) & "||" & (player position as text) & "||" & (duration of t as text) & "||"
            end tell
            """
        case .spotify:
            script = """
            tell application "Spotify"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as text) & "||" & (name of t) & "||" & (artist of t) & "||" & (player position as text) & "||" & ((duration of t) / 1000 as text) & "||" & (artwork url of t)
            end tell
            """
        case .browser:
            return nil
        }
        guard let out = Self.run(script)?.stringValue, out != "stopped" else { return nil }
        let p = out.components(separatedBy: "||")
        guard p.count >= 6 else { return nil }
        return Snapshot(source: s, playing: p[0] == "playing", title: p[1], artist: p[2],
                        position: Self.num(p[3]), duration: Self.num(p[4]), artworkURL: p[5])
    }

    private static func num(_ x: String) -> Double { Double(x.replacingOccurrences(of: ",", with: ".")) ?? 0 }

    private func loadArtwork(_ b: Snapshot) {
        artworkTask?.cancel()
        switch b.source {
        case .music:
            let script = "tell application \"Music\" to return data of artwork 1 of current track"
            if let data = Self.run(script)?.data, let img = NSImage(data: data) {
                artwork = img
                lastArtwork = img
                objectWillChange.send()
            }
        case .spotify, .browser:
            guard let url = URL(string: b.artworkURL), url.scheme == "https" || url.scheme == "http" else { return }
            let key = lastKey
            artworkTask = Task { [weak self] in
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let img = NSImage(data: data), !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.lastKey == key else { return }
                    self.artwork = img
                    self.lastArtwork = img
                    self.objectWillChange.send()
                }
            }
        }
    }

    // MARK: Browsers

    private enum TabRead {
        case media(Snapshot)
        case noMedia
        case blocked
    }

    private static let readJS = "(function(){var m=document.querySelector('video,audio');if(!m)return '';var s=navigator.mediaSession&&navigator.mediaSession.metadata;var a='';if(s&&s.artwork&&s.artwork.length){a=s.artwork[s.artwork.length-1].src}var c=document.querySelector('ytd-channel-name a');return JSON.stringify({t:document.title,p:m.paused,c:m.currentTime,d:isFinite(m.duration)?m.duration:0,mt:s?s.title:'',ma:s?s.artist:'',art:a,ch:c?c.textContent.trim():''})})()"

    private func browserRunning(_ b: NowPlayingBrowser) -> Bool {
        Self.isRunning(b.bundleID)
    }

    private func pollBrowsers() -> Snapshot? {
        var pausedJS: Snapshot?
        var fallback: Snapshot?
        for br in Self.browsers where browserRunning(br) && Self.mayAutomate(br.bundleID) {
            let tabs = findTabs(br)
            var blocked = false
            for tab in tabs.prefix(6) {
                switch readTab(tab) {
                case .media(let snap):
                    if snap.playing { webJSBlocked = false; return snap }
                    if pausedJS == nil { pausedJS = snap }
                case .noMedia: continue
                case .blocked: blocked = true
                }
            }
            if blocked, fallback == nil, let t = tabs.first {
                fallback = Snapshot(source: .browser, playing: false,
                                    title: Self.cleanTitle(t.title, url: t.target.url), artist: Self.siteName(t.target.url),
                                    position: 0, duration: 0, artworkURL: Self.thumbnail(t.target.url) ?? "", web: t.target)
            }
        }
        if let p = pausedJS { webJSBlocked = false; return p }
        if let f = fallback { webJSBlocked = true; return f }
        webJSBlocked = false
        return nil
    }

    private struct FoundTab { let target: NowPlayingWebTarget; let title: String }

    private func findTabs(_ br: NowPlayingBrowser) -> [FoundTab] {
        let titleProp = br.safari ? "name" : "title"
        let script = """
        tell application id "\(br.bundleID)"
          set out to ""
          repeat with w in windows
            set m to "normal"
            try
              set m to (mode of w) as text
            end try
            if m is not "incognito" then
              set wid to (id of w) as text
              try
                set us to URL of every tab of w
                set ns to \(titleProp) of every tab of w
                repeat with i from 1 to count of us
                  set u to item i of us
                  if (u contains "youtube.com/watch") or (u contains "music.youtube.com") or (u contains "open.spotify.com") or (u contains "soundcloud.com") then
                    set out to out & wid & "||" & i & "||" & u & "||" & (item i of ns) & linefeed
                  end if
                end repeat
              end try
            end if
          end repeat
          return out
        end tell
        """
        guard let out = Self.run(script)?.stringValue else { return [] }
        var res: [FoundTab] = []
        for line in out.components(separatedBy: "\n") {
            let p = line.components(separatedBy: "||")
            guard p.count >= 4, let idx = Int(p[1]) else { continue }
            res.append(FoundTab(target: NowPlayingWebTarget(browser: br, windowID: p[0], tabIndex: idx, url: p[2]),
                                title: p[3...].joined(separator: "||")))
        }
        return res
    }

    private static func jsScript(_ t: NowPlayingWebTarget, _ js: String) -> String {
        let esc = js.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        if t.browser.safari {
            return "tell application id \"\(t.browser.bundleID)\" to return do JavaScript \"\(esc)\" in tab \(t.tabIndex) of window id \(t.windowID)"
        }
        return "tell application id \"\(t.browser.bundleID)\" to return execute (tab \(t.tabIndex) of window id \(t.windowID)) javascript \"\(esc)\""
    }

    private func readTab(_ tab: FoundTab) -> TabRead {
        guard let d = Self.run(Self.jsScript(tab.target, Self.readJS)) else { return .blocked }
        guard let str = d.stringValue, !str.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: Data(str.utf8)) as? [String: Any] else { return .noMedia }
        let url = tab.target.url
        let docTitle = (obj["t"] as? String) ?? tab.title
        let mt = (obj["mt"] as? String) ?? ""
        let ma = (obj["ma"] as? String) ?? ""
        let ch = (obj["ch"] as? String) ?? ""
        let title = mt.isEmpty ? Self.cleanTitle(docTitle, url: url) : mt
        let who = !ma.isEmpty ? ma : (!ch.isEmpty ? ch : Self.siteName(url))
        let art = Self.thumbnail(url) ?? ((obj["art"] as? String) ?? "")
        return .media(Snapshot(source: .browser, playing: !((obj["p"] as? Bool) ?? true),
                               title: title, artist: who,
                               position: (obj["c"] as? Double) ?? 0, duration: (obj["d"] as? Double) ?? 0,
                               artworkURL: art, web: tab.target))
    }

    private func webControl(_ verb: String) {
        guard let t = webTarget else { return }
        let js: String
        switch verb {
        case "next track":
            js = "var q=document.querySelector('.ytp-next-button,.next-button,[data-testid=control-button-skip-forward],.skipControl__next');if(q){q.click()}"
        case "previous track":
            js = "var q=document.querySelector('.previous-button,[data-testid=control-button-skip-back],.skipControl__previous');if(q){q.click()}else{var m=document.querySelector('video,audio');if(m){m.currentTime=0}}"
        default:
            js = "var m=document.querySelector('video,audio');if(m){if(m.paused){m.play()}else{m.pause()}}"
        }
        _ = Self.run(Self.jsScript(t, js))
    }

    private static func cleanTitle(_ raw: String, url: String) -> String {
        var t = raw
        if let r = t.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        for suffix in [" - YouTube Music", " - YouTube", " | Spotify", " - Spotify", " | SoundCloud", " on SoundCloud - Hear the world’s sounds"] {
            if t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)) }
        }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? raw : t
    }

    private static func siteName(_ url: String) -> String {
        if url.contains("music.youtube.com") { return "YouTube Music" }
        if url.contains("youtube.com") { return "YouTube" }
        if url.contains("spotify.com") { return "Spotify Web" }
        if url.contains("soundcloud.com") { return "SoundCloud" }
        return ""
    }

    private static func thumbnail(_ url: String) -> String? {
        guard url.contains("youtube.com/watch"),
              let v = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty
        else { return nil }
        return "https://i.ytimg.com/vi/\(v)/hqdefault.jpg"
    }

    /// Background polling must never raise the "Notch wants to control Music" prompt on the main thread, or wait on an app:
    /// asking macOS for permission talks to the target app and blocks while that app is busy or hung (seen 9 Dec: a
    /// 5-day-old Music froze Notch at launch). So the check runs on a background thread and its answer is cached; until an
    /// app is known to be allowed, polling simply leaves it alone. A first-time "not decided" is asked once per launch,
    /// also off the main thread (never in test copies, where nobody would answer).
    private static var automationCache: [String: (ok: Bool, at: Date)] = [:]
    private static var checking: Set<String> = []
    nonisolated private static let permissionQueue = DispatchQueue(label: "notch.nowplaying.permission", qos: .utility)
    private static var askedThisLaunch: Set<String> = []

    static func mayAutomate(_ bundleID: String) -> Bool {
        let cached = automationCache[bundleID]
        if let c = cached, Date().timeIntervalSince(c.at) < 30 { return c.ok }
        if !checking.contains(bundleID) {
            checking.insert(bundleID)
            let mayAsk = !AppDelegate.devRun && !askedThisLaunch.contains(bundleID)
            if mayAsk { askedThisLaunch.insert(bundleID) }
            // a plain GCD queue: a Task started here would inherit the main actor and block it (seen in a stack sample)
            Self.permissionQueue.async {
                var status = Self.automationStatus(bundleID, ask: false)
                if status == OSStatus(errAEEventWouldRequireUserConsent), mayAsk { status = Self.automationStatus(bundleID, ask: true) }
                let ok = status == noErr
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        automationCache[bundleID] = (ok, Date())
                        checking.remove(bundleID)
                    }
                }
            }
        }
        return cached?.ok ?? false
    }

    nonisolated static func automationStatus(_ bundleID: String, ask: Bool) -> OSStatus {
        guard let desc = NSAppleEventDescriptor(bundleIdentifier: bundleID).aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }

    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        // a hung app must not hang Notch: every script gives up after 3 s
        guard let script = NSAppleScript(source: "with timeout of 3 seconds\n" + source + "\nend timeout") else { return nil }
        let d = script.executeAndReturnError(&err)
        return err == nil ? d : nil
    }
}

// MARK: - Views

private struct NowPlayingArtwork: View {
    let image: NSImage?
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.white.opacity(0.1)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.42, weight: .medium))
                        .foregroundStyle(NotchStyle.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct NowPlayingEqualizer: View {
    let active: Bool
    private let phases: [Double] = [0.0, 1.7, 0.8, 2.6]
    private let speeds: [Double] = [5.2, 6.6, 4.4, 7.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let h = active ? 0.3 + 0.7 * (0.5 + 0.5 * sin(t * speeds[i] + phases[i])) : 0.22
                    Capsule()
                        .fill(NotchStyle.mint)
                        .frame(width: 2.5, height: 14 * h)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

private struct NowPlayingPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(NotchStyle.spring, value: configuration.isPressed)
    }
}

private struct NowPlayingPill: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 28)
                .background(Capsule().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(NowPlayingPressStyle())
    }
}

private struct NowPlayingCard: View {
    @ObservedObject var module: NowPlayingModule

    var body: some View {
        NotchStyle.card {
            VStack(alignment: .leading, spacing: 10) {
                NotchStyle.heading("music.note", module.headingText)
                if module.hasTrack { playing } else { idle }
            }
        }
        .overlay(alignment: .topLeading) {
            if module.hasTrack, let t = module.artTint {
                RadialGradient(colors: [t.opacity(0.22), .clear], center: .topLeading, startRadius: 0, endRadius: 280)
                    .blendMode(.plusLighter)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)).allowsHitTesting(false)
            }
        }
        .animation(NotchStyle.spring, value: module.isPlaying)
        .animation(NotchStyle.spring, value: module.hasTrack)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                NowPlayingArtwork(image: module.lastArtwork, size: 44, radius: 10).opacity(0.6)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not playing")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(module.lastTitle.isEmpty ? "Start something to see it here"
                         : "Last: \(module.lastTitle)" + (module.lastArtist.isEmpty ? "" : ", \(module.lastArtist)"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchStyle.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                NowPlayingPill(title: "Music") { module.openApp(.music) }
                if module.spotifyInstalled {
                    NowPlayingPill(title: "Spotify") { module.openApp(.spotify) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var playing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                NowPlayingArtwork(image: module.artwork, size: 64, radius: 12)
                    .shadow(color: (module.artTint ?? .black).opacity(0.5), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(module.trackTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(module.artist)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchStyle.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if module.canControl {
                Scrubber(module: module)
                HStack(spacing: 14) {
                    Spacer(minLength: 0)
                    Button { module.previous() } label: {
                        Image(systemName: "backward.fill").font(.system(size: 15)).frame(width: 32, height: 28)
                    }
                    Button { module.playPause() } label: {
                        Image(systemName: module.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 20)).frame(width: 36, height: 28)
                    }
                    Button { module.next() } label: {
                        Image(systemName: "forward.fill").font(.system(size: 15)).frame(width: 32, height: 28)
                    }
                    Spacer(minLength: 0)
                    Button { Task { await Lyrics.open(title: module.trackTitle, artist: module.artist, bundleID: module.source?.bundleID ?? "") } } label: {
                        Image(systemName: "quote.bubble").font(.system(size: 13)).frame(width: 28, height: 28)
                    }
                    .help("Lyrics").accessibilityLabel("Show lyrics")
                }
                .buttonStyle(NowPlayingPressStyle())
                .foregroundStyle(.white)
                VolumeRow()                              // volume + AirPlay, Apple's own route picker
            }
            if module.showHint {
                HStack(alignment: .top, spacing: 6) {
                    Text("For controls, turn on Allow JavaScript from Apple Events in the browser's developer menu.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(NotchStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { module.dismissHint() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(NowPlayingPressStyle())
                    .foregroundStyle(NotchStyle.secondary)
                }
            }
        }
    }
}

/// Progress you can grab: drag anywhere on the bar to scrub (the time follows the finger), release to jump.
private struct Scrubber: View {
    @ObservedObject var module: NowPlayingModule
    @State private var drag: Double? = nil          // 0…1 while dragging
    @State private var hover = false
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let live = module.duration > 0 ? module.position(at: ctx.date) / module.duration : 0
            let frac = min(max(drag ?? live, 0), 1)
            VStack(spacing: 4) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(Color.white.opacity(0.9)).frame(width: max(2, g.size.width * frac))
                    }
                    .frame(height: hover || drag != nil ? 6 : 3)
                    .overlay(alignment: .leading) {
                        Circle().fill(.white).frame(width: 10, height: 10)
                            .offset(x: g.size.width * frac - 5)
                            .opacity(hover || drag != nil ? 1 : 0)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in drag = Double(v.location.x / max(g.size.width, 1)) }
                        .onEnded { v in
                            module.seek(to: min(max(Double(v.location.x / max(g.size.width, 1)), 0), 1) * module.duration)
                            drag = nil
                        })
                    .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
                }
                .frame(height: 14)
                HStack {
                    Text(NotchStyle.clock(Int(frac * module.duration)))
                    Spacer()
                    Text("-" + NotchStyle.clock(Int(max(0, module.duration - frac * module.duration))))
                }
                .font(NotchStyle.number(9.5, .regular))
                .foregroundStyle(NotchStyle.secondary)
            }
        }
    }
}
