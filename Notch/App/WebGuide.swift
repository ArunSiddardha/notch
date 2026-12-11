//
//  WebGuide.swift
//  Doing things WITH the user on the real web: Notch opens a page in its own clean browser window (WebKit, nothing
//  stored: none of the user's accounts, tabs or history), finds the real controls on the page, rings them with the
//  pen, and can click, type and scroll there without touching the user's mouse or keyboard.
//
//  Google Maps on top of that: Notch sets the map's centre and zoom itself (Google keeps them), so it knows exactly
//  where every stop or search result sits on screen (Web Mercator, the same maths Google uses) and can mark it.
//  Trip planning shows each day's real walking or driving route; "find good bike rentals" runs Google Maps' own
//  search and reads the real results (name, rating, reviews, position) so Notch can pick and mark the best ones.
//
//  The window is Notch's own, so demo recordings and Notch's screenshots never reach the user's own browser.
//

import AppKit
import CoreLocation
import SwiftUI
import WebKit

@MainActor
final class WebGuide {
    static let shared = WebGuide()
    weak var overlay: OverlayController?
    weak var places: PlacesModule?


    /// The last things found on the page ([n] in web.look) and on the map (maps.search).
    struct Found { let n: Int; let text: String; let rect: CGRect }      // rect in page (CSS) pixels
    struct Spot { let n: Int; let name: String; let coord: CLLocationCoordinate2D; let info: String }
    private var found: [Found] = []
    private var spots: [Spot] = []
    private var lastSearch: (what: String, url: String)?
    /// The trip view on screen ("day 1" / "all"), so the map follows the plan when stops are added.
    private var tripArgs: String?
    private var shownStops = ""            // the stops the map shows now
    private var tripRunning = false, tripPending = false
    private var showingSearch = false

    private func stopsFor(_ args: String) -> [FoundPlace] {
        guard let places else { return [] }
        let day = Int(args.lowercased().components(separatedBy: CharacterSet.decimalDigits.inverted).joined())
        return places.results.filter { day == nil || places.days[$0.n] == day }
    }

    /// Stops were added or changed: redraw the open trip view if it no longer matches the plan.
    func refreshTrip() async {
        guard isOpen, let a = tripArgs, !showingSearch else { return }
        if tripRunning { tripPending = true; return }
        guard stopsFor(a).map(\.name).joined(separator: "|") != shownStops else { return }
        _ = await trip(a)
    }


    // MARK: Commands for the AI

    var commands: [ModuleCommand] {
        [
            ModuleCommand(name: "web.open", help: "Open a web page in Notch's own browser window (clean: none of the user's accounts) so you can do it WITH them: find, mark, click, type there. args: a full https URL. For a web search use https://www.google.com/search?q=... Returns the page title and its visible controls, numbered.") { [weak self] a in
                await self?.open(a) ?? ""
            },
            ModuleCommand(name: "web.look", help: "List what is visible now in Notch's browser window: buttons, links, fields, headings, numbered [n]. Use before web.mark / web.click.") { [weak self] _ in
                await self?.look() ?? ""
            },
            ModuleCommand(name: "web.mark", help: "Ring real things on the page in Notch's browser with the pen and a short label, for the step the user should do now. args: 'n or exact text | 3-5 word label; …' (n from web.look). Clears the previous step's marks.") { [weak self] a in
                await self?.mark(a) ?? ""
            },
            ModuleCommand(name: "web.click", help: "Click a control in Notch's browser window (not the user's mouse). Only when the user asked you to do it. args: n from web.look or its exact text. Never pays, buys, sends or submits.") { [weak self] a in
                await self?.click(a) ?? ""
            },
            ModuleCommand(name: "web.type", help: "Type into a field in Notch's browser window. args: 'n or field text | what to type' and add ' | enter' to press Return after.") { [weak self] a in
                await self?.type(a) ?? ""
            },
            ModuleCommand(name: "web.scroll", help: "Scroll Notch's browser window. args: down or up.") { [weak self] a in
                await self?.scroll(a) ?? ""
            },
            ModuleCommand(name: "web.read", help: "Read the text of the page open in Notch's browser window (first ~5000 characters).") { [weak self] _ in
                await self?.read() ?? ""
            },
            ModuleCommand(name: "maps.trip", help: "Show the trip on the REAL Google Maps in Notch's browser and mark it: args 'all' (every stop, numbered by day) or 'day N' (that day's real walking/driving route, each stop ringed with its time). Uses the stops already pinned with place.pin. The timetable docks beside it.") { [weak self] a in
                await self?.trip(a) ?? ""
            },
            ModuleCommand(name: "maps.search", help: "Search Google Maps itself (the user's own Google, real live results) and read the results: args 'what | where' e.g. 'bike rental | Gion, Kyoto'. Empty where = around the trip's stops. Returns numbered results with rating, reviews and type. Then pick the 2-3 genuinely best (rating AND number of reviews AND near their stops) and maps.mark them.") { [weak self] a in
                await self?.search(a) ?? ""
            },
            ModuleCommand(name: "maps.mark", help: "Ring results from the last maps.search on the map, each with a 3-5 word why. args: 'n | why; n | why' e.g. '2 | 4.9★, 283 reviews; 4 | closest to Gion'. The map moves so all of them are in view.") { [weak self] a in
                await self?.markSpots(a) ?? ""
            },
        ]
    }

    // MARK: Browser window (Notch's own, so recordings and screenshots never reach the user's own browser)

    private var window: NSPanel?
    private var web: WKWebView?
    private let nav = NavWatcher()
    private var loadToken = 0
    private var loaded: CheckedContinuation<Void, Never>?
    var isOpen: Bool { window?.isVisible == true && web != nil }

    /// The display Notch draws on (the one with the notch).
    private var display: CGRect { (NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main)?.notchFrame ?? CGRect(x: 0, y: 0, width: 1512, height: 982) }

    /// Where the window goes, in points from the display's top-left: under the notch and its answer card,
    /// leaving room on the right for the trip timetable.
    private func windowRect() -> CGRect {
        let f = display
        let side: CGFloat = TripBoard.shared.isVisible ? 470 : 0
        let top: CGFloat = min(220, f.height * 0.2)
        return CGRect(x: 24, y: top, width: f.width - 48 - side, height: f.height - top - 28)
    }

    private func placeWindow() {
        guard let window else { return }
        let r = windowRect(), f = display
        window.setFrame(NSRect(x: f.minX + r.minX, y: f.maxY - r.maxY, width: r.width, height: r.height), display: true, animate: window.isVisible)
    }

    private func makeWindow() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                        styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.title = "Notch"
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()          // clean: no accounts, nothing kept after it closes
        cfg.userContentController.addUserScript(WKUserScript(source: Self.nagJS, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        let w = WKWebView(frame: p.contentView?.bounds ?? .zero, configuration: cfg)
        w.autoresizingMask = [.width, .height]
        w.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        w.navigationDelegate = nav
        nav.onFinish = { [weak self] in self?.finishLoad() }
        nav.onTitle = { [weak p] t in p?.title = t.isEmpty ? "Notch" : t }
        p.contentView = w
        window = p; web = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { _ in
            Task { @MainActor in WebGuide.shared.overlay?.clear(); TripBoard.shared.setCompact(false) }
        }
    }

    private func finishLoad() { loaded?.resume(); loaded = nil }

    private func bringFront() { window?.orderFrontRegardless() }

    private func go(_ url: String, extra: Double = 1.2) async -> Bool {
        guard let u = URL(string: url) else { return false }
        if web == nil { makeWindow() }
        guard let web, let window else { return false }
        placeWindow()
        let firstShow = !window.isVisible
        var cover: NSImageView?
        if !firstShow {
            bringFront()
            // a still of the current page sits on top while the next one loads: no white flash
            if let img = try? await web.takeSnapshot(configuration: nil) {
                let v = NSImageView(frame: web.bounds); v.image = img; v.imageScaling = .scaleAxesIndependently
                v.autoresizingMask = [.width, .height]; web.addSubview(v); cover = v
            }
        }
        loadToken += 1
        let token = loadToken
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            finishLoad()
            loaded = c
            web.load(URLRequest(url: u))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if WebGuide.shared.loadToken == token { WebGuide.shared.finishLoad() }
            }
        }
        if firstShow {
            // appear once the page has something on it (never a blank white window)
            // a load can "finish" before anything is painted (Maps draws its tiles later): wait for real content
            for _ in 0..<20 {
                let ready = await eval("(() => { const t = (document.body && document.body.innerText || '').trim().length; const c = document.querySelector('canvas'); return t > 200 || (c && c.width > 200); })()") as? Bool ?? false
                if ready { break }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            window.alphaValue = 0
            window.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.35; window.animator().alphaValue = 1 }, completionHandler: nil)
        }
        await dismissNags()
        if let cover {
            try? await Task.sleep(nanoseconds: 1_200_000_000)        // the map tiles draw in
            NSAnimationContext.runAnimationGroup({ c in c.duration = 0.35; cover.animator().alphaValue = 0 }, completionHandler: { cover.removeFromSuperview() })
        }
        try? await Task.sleep(nanoseconds: UInt64(extra * 1_000_000_000))
        return true
    }

    /// The site's own pop-ups that would cover what Notch is showing ("Use Google Maps in Chrome", "Help us improve",
    /// "Continue your trip on your phone", cookie walls) are closed as they appear, for the page's whole life.
    /// Only "no thanks"-type buttons, never anything that acts.
    private static let nagJS = """
    (() => { const no = ['no thanks', 'not now', 'reject all', 'dismiss', 'no, thanks'];
      const sweep = () => {
        for (const b of document.querySelectorAll('button,[role=button]')) {
          const t = (b.innerText || b.getAttribute('aria-label') || '').trim().toLowerCase();
          if (no.includes(t) && b.getClientRects().length) b.click();
        }
        for (const el of document.querySelectorAll('div')) {
          const tx = (el.innerText || '').trim();
          if (tx.length > 220 || !(/^New!/.test(tx) || /continue your trip/i.test(tx))) continue;
          if (!el.getClientRects().length) continue;
          let up = el, x = null;
          for (let i = 0; i < 5 && up && !x; i++, up = up.parentElement)
            x = up.querySelector('button[aria-label*=lose i],button[aria-label*=ismiss i]');
          if (x) x.click(); else el.style.display = 'none';
        }
      };
      sweep(); setInterval(sweep, 700);
    })();
    """

    private func dismissNags() async { _ = await eval(Self.nagJS.replacingOccurrences(of: "sweep(); setInterval(sweep, 700);", with: "sweep();")) }

    private func settle(extra: Double = 1.0) async {
        try? await Task.sleep(nanoseconds: UInt64(extra * 1_000_000_000))
    }

    private func eval(_ js: String) async -> Any? {
        guard let web else { return nil }
        return try? await web.evaluateJavaScript(js)
    }

    /// The page's top-left corner on screen (points from the display's top-left) and its size.
    private func viewport() async -> (origin: CGPoint, size: CGSize)? {
        guard let web, let win = web.window else { return nil }
        let r = win.convertToScreen(web.convert(web.bounds, to: nil)), f = display
        return (CGPoint(x: r.minX - f.minX, y: f.maxY - r.maxY), r.size)
    }

    private static func js(_ s: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)).flatMap { $0 }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }
    private func pointerClick(_ x: CGFloat, _ y: CGFloat) async {
        _ = await eval("""
        ((x, y) => { const e = document.elementFromPoint(x, y); if (!e) return false;
          for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup'])
            e.dispatchEvent(new MouseEvent(t, {bubbles: true, cancelable: true, clientX: x, clientY: y, view: window}));
          e.click(); return true })(\(x), \(y))
        """)
    }

    // MARK: Page

    private static let lookJS = """
    (() => { const out = [], seen = new Set();
      const q = 'a,button,input,select,textarea,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[role=radio],[role=option],[role=switch],h1,h2,h3,label';
      for (const e of document.querySelectorAll(q)) {
        const r = e.getBoundingClientRect();
        if (r.width < 4 || r.height < 4 || r.bottom < 0 || r.right < 0 || r.top > innerHeight || r.left > innerWidth) continue;
        const st = getComputedStyle(e); if (st.visibility === 'hidden' || st.opacity === '0') continue;
        const t = (e.getAttribute('aria-label') || e.innerText || e.value || e.placeholder || e.title || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
        if (!t) continue;
        const k = t + '|' + Math.round(r.x / 8) + ',' + Math.round(r.y / 8); if (seen.has(k)) continue; seen.add(k);
        const kind = e.tagName === 'INPUT' || e.tagName === 'TEXTAREA' ? 'field' : /^H\\d$/.test(e.tagName) ? 'heading' : e.tagName === 'A' ? 'link' : 'button';
        out.push([t, kind, r.x, r.y, r.width, r.height]);
        if (out.length >= 70) break;
      }
      return out; })()
    """

    private func refreshFound() async {
        let raw = await eval(Self.lookJS) as? [[Any]] ?? []
        found = raw.enumerated().compactMap { i, row in
            guard row.count == 6, let t = row[0] as? String else { return nil }
            let n = row[2...5].map { CGFloat(($0 as? NSNumber)?.doubleValue ?? 0) }
            return Found(n: i + 1, text: t, rect: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
        }
        // keep the kind in the text the AI sees
        kinds = raw.map { ($0.count > 1 ? $0[1] as? String : nil) ?? "" }
    }
    private var kinds: [String] = []

    private func listing(limit: Int = 45) -> String {
        found.prefix(limit).map { "[\($0.n)] \($0.text)\(kinds.indices.contains($0.n - 1) ? " (\(kinds[$0.n - 1]))" : "")" }.joined(separator: "\n")
    }

    func open(_ raw: String) async -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: s), let sch = u.scheme?.lowercased(), ["http", "https"].contains(sch) else {
            return "web.open needs a full https:// address."
        }
        guard await go(s) else { NSWorkspace.shared.open(u); return "Couldn't open Notch's window, so it opened in the browser; guide with words." }
        overlay?.clear()
        await refreshFound()
        let title = await eval("document.title") as? String ?? ""
        return "Opened \(title.isEmpty ? s : title) in Notch's browser window. Visible now:\n\(listing())"
    }

    func look() async -> String {
        guard isOpen else { return "Notch's browser window isn't open. Use web.open first." }
        await refreshFound()
        return found.isEmpty ? "Nothing clickable is visible (still loading? try again)." : listing(limit: 70)
    }

    /// "12" or a piece of visible text → the thing on the page.
    private func target(_ s: String) async -> Found? {
        let key = s.trimmingCharacters(in: .whitespaces)
        if let n = Int(key) { return found.first { $0.n == n } }
        await refreshFound()
        let k = key.lowercased()
        return found.first { $0.text.lowercased() == k } ?? found.first { $0.text.lowercased().contains(k) }
    }

    func mark(_ args: String) async -> String {
        guard isOpen, let vp = await viewport() else { return "Notch's browser window isn't open. Use web.open first." }
        var els: [[String: Any]] = [], done: [String] = [], missing: [String] = []
        for part in args.split(separator: ";") {
            let bits = part.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let what = bits.first, !what.isEmpty else { continue }
            guard let f = await target(what) else { missing.append(what); continue }
            let r = f.rect.insetBy(dx: -10, dy: -8).offsetBy(dx: vp.origin.x, dy: vp.origin.y)
            els.append(["type": "circle", "x": r.minX, "y": r.minY, "width": r.width, "height": r.height,
                        "title": bits.count > 1 ? bits[1] : ""])
            done.append(f.text)
        }
        draw(els)
        var out = done.isEmpty ? "Marked nothing." : "Marked on screen: \(done.joined(separator: ", "))."
        if !missing.isEmpty { out += " Not found on the page: \(missing.joined(separator: ", ")) (use web.look numbers)." }
        return out
    }

    private static let neverClick = ["pay", "buy", "purchase", "checkout", "place order", "order now", "submit", "send", "delete", "confirm booking", "book now", "reserve"]

    func click(_ args: String) async -> String {
        guard isOpen else { return "Notch's browser window isn't open. Use web.open first." }
        guard let f = await target(args) else { return "Couldn't find \(args) on the page. Use web.look." }
        if Self.neverClick.contains(where: { f.text.lowercased().contains($0) }) {
            return "Not clicking \"\(f.text)\": that one is for the user to press. Mark it with web.mark and let them."
        }
        await pointerClick(f.rect.midX, f.rect.midY)
        await settle(extra: 1.5)
        await refreshFound()
        return "Clicked \"\(f.text)\". Visible now:\n\(listing(limit: 30))"
    }

    func type(_ args: String) async -> String {
        guard isOpen else { return "Notch's browser window isn't open. Use web.open first." }
        let bits = args.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard bits.count >= 2, let f = await target(bits[0]) else { return "Use 'field | text'. Field not found: use web.look." }
        let enter = bits.count > 2 && bits[2].lowercased() == "enter"
        _ = await eval("""
        ((x, y, text, enter) => { const e = document.elementFromPoint(x, y); if (!e) return false;
          const f = (e.closest('input,textarea,[contenteditable=true]') || (e.querySelector && e.querySelector('input,textarea')) || e);
          f.focus();
          if ('value' in f) {
            const d = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(f), 'value');
            d && d.set ? d.set.call(f, text) : (f.value = text);
            f.dispatchEvent(new Event('input', {bubbles: true})); f.dispatchEvent(new Event('change', {bubbles: true}));
          } else { document.execCommand('insertText', false, text) }
          if (enter) {
            for (const t of ['keydown', 'keypress', 'keyup'])
              f.dispatchEvent(new KeyboardEvent(t, {key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true}));
            if (f.form && f.form.requestSubmit) f.form.requestSubmit();
          }
          return true })(\(f.rect.midX), \(f.rect.midY), \(Self.js(bits[1])), \(enter))
        """)
        await settle(extra: enter ? 2.0 : 0.4)
        await refreshFound()
        return "Typed into \"\(f.text)\". Visible now:\n\(listing(limit: 30))"
    }

    func scroll(_ args: String) async -> String {
        guard isOpen, let vp = await viewport() else { return "Notch's browser window isn't open." }
        let up = args.lowercased().contains("up")
        _ = await eval("""
        ((x, y, dy) => { let e = document.elementFromPoint(x, y);
          while (e && e !== document.body) { const s = getComputedStyle(e);
            if ((s.overflowY === 'auto' || s.overflowY === 'scroll') && e.scrollHeight > e.clientHeight) { e.scrollBy({top: dy, behavior: 'smooth'}); return true }
            e = e.parentElement }
          window.scrollBy({top: dy, behavior: 'smooth'}); return true })(\(vp.size.width * 0.25), \(vp.size.height / 2), \(up ? -600 : 600))
        """)
        try? await Task.sleep(nanoseconds: 600_000_000)
        await refreshFound()
        return "Scrolled \(up ? "up" : "down"). Visible now:\n\(listing(limit: 30))"
    }

    func read() async -> String {
        guard isOpen else { return "Notch's browser window isn't open." }
        let t = await eval("document.body ? document.body.innerText.replace(/\\n{3,}/g, '\\n\\n').slice(0, 5000) : ''") as? String ?? ""
        return t.isEmpty ? "The page has no text yet." : t
    }

    // MARK: Google Maps

    /// Web Mercator, in world pixels at zoom z (Google's own projection, 256 px tiles).
    private static func world(_ c: CLLocationCoordinate2D, _ z: Double) -> CGPoint {
        let s = 256 * pow(2, z)
        let lat = min(max(c.latitude, -85), 85) * .pi / 180
        return CGPoint(x: (c.longitude + 180) / 360 * s, y: (1 - log(tan(lat) + 1 / cos(lat)) / .pi) / 2 * s)
    }
    private static func coord(_ p: CGPoint, _ z: Double) -> CLLocationCoordinate2D {
        let s = 256 * pow(2, z)
        let lng = p.x / s * 360 - 180
        let lat = atan(sinh(.pi * (1 - 2 * p.y / s))) * 180 / .pi
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    /// Centre and whole zoom that frame these points in the part of the map not covered by Google's side panel.
    private func frame(_ pts: [CLLocationCoordinate2D], panel: CGFloat) -> (CLLocationCoordinate2D, Int) {
        let r = windowRect()
        let w = r.width, h = r.height - 30
        let a = pts.map { Self.world($0, 0) }
        let minX = a.map(\.x).min() ?? 0, maxX = a.map(\.x).max() ?? 0
        let minY = a.map(\.y).min() ?? 0, maxY = a.map(\.y).max() ?? 0
        let aw = max(200, w - panel - 260), ah = max(200, h - 200)
        var z = 15.0
        if maxX - minX > 0 || maxY - minY > 0 {
            z = floor(log2(min(aw / max(maxX - minX, 1e-9), ah / max(maxY - minY, 1e-9))))
        }
        z = min(max(z, 10), 17)
        let s = pow(2, z)
        // the points' middle goes to the middle of the free map area (right of the panel)
        let mid = CGPoint(x: (minX + maxX) / 2 * s - panel / 2, y: (minY + maxY) / 2 * s + 10)
        return (Self.coord(mid, z), Int(z))
    }

    /// Where Google Maps is looking now (it writes it into the address: @lat,lng,15z).
    private func mapView() async -> (center: CLLocationCoordinate2D, zoom: Double)? {
        guard let href = await eval("location.href") as? String,
              let m = href.range(of: #"@(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?),(\d+(?:\.\d+)?)z"#, options: .regularExpression) else { return nil }
        let nums = href[m].dropFirst().dropLast().split(separator: ",").compactMap { Double($0) }
        guard nums.count == 3 else { return nil }
        return (CLLocationCoordinate2D(latitude: nums[0], longitude: nums[1]), nums[2])
    }

    /// A place on the map → a point on screen.
    private func screenPoint(_ c: CLLocationCoordinate2D) async -> CGPoint? {
        guard let vp = await viewport(), let v = await mapView() else { return nil }
        let p = Self.world(c, v.zoom), o = Self.world(v.center, v.zoom)
        let x = vp.size.width / 2 + (p.x - o.x), y = vp.size.height / 2 + (p.y - o.y)
        guard x > 0, y > 0, x < vp.size.width, y < vp.size.height else { return nil }
        return CGPoint(x: vp.origin.x + x, y: vp.origin.y + y)
    }

    private static func fmt(_ c: CLLocationCoordinate2D) -> String { String(format: "%.6f,%.6f", c.latitude, c.longitude) }
    private static func pathPart(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "+").addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) ?? s
    }

    private func stopName(_ p: FoundPlace) -> String {
        let it = p.item
        guard let n = it.name, !n.isEmpty else { return it.placemark.location.map { Self.fmt($0.coordinate) } ?? "" }
        let town = it.placemark.locality ?? it.placemark.administrativeArea ?? ""
        return town.isEmpty || n.contains(town) ? n : "\(n), \(town)"
    }

    func trip(_ args: String) async -> String {
        guard let places, !places.results.isEmpty else { return "No trip stops yet: pin them with place.pin first." }
        tripArgs = args; showingSearch = false
        tripRunning = true
        defer {
            tripRunning = false
            if tripPending { tripPending = false; Task { await self.refreshTrip() } }
        }
        let a = args.lowercased()
        let day = Int(a.components(separatedBy: CharacterSet.decimalDigits.inverted).joined())
        let stops = stopsFor(args)
        shownStops = stops.map(\.name).joined(separator: "|")
        let pts = stops.compactMap { $0.item.placemark.location?.coordinate }
        guard pts.count == stops.count, !stops.isEmpty else { return "Those stops have no map position yet." }
        TripBoard.shared.setCompact(true)
        if !TripBoard.shared.isVisible { TripBoard.shared.show(places) }

        let url: String, panel: CGFloat
        if let day, stops.count > 1 {
            // that day's real route, in Google's own directions (walking when it's a short city day)
            let span = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + CLLocation(latitude: $1.0.latitude, longitude: $1.0.longitude).distance(from: CLLocation(latitude: $1.1.latitude, longitude: $1.1.longitude)) }
            let walk = span < 4500
            panel = 470
            let (c, z) = frame(pts, panel: panel)
            url = "https://www.google.com/maps/dir/" + stops.map { Self.pathPart(stopName($0)) }.joined(separator: "/")
                + "/@\(Self.fmt(c)),\(z)z/data=!4m2!4m1!3e\(walk ? 2 : 0)"
            _ = day
        } else {
            panel = 0
            let (c, z) = frame(pts, panel: panel)
            url = "https://www.google.com/maps/@\(Self.fmt(c)),\(z)z"
        }
        guard await go(url, extra: 3.0) else { return places.openGoogleRoute() }
        // each stop ringed where it really is, with its time and name
        var els: [[String: Any]] = []
        for (s, c) in zip(stops, pts) {
            guard let p = await screenPoint(c) else { continue }
            var label = stopName(s).components(separatedBy: ",").first ?? ""
            if let t = places.times[s.n] { label = "\(t) · \(label)" } else if day == nil, let d = places.days[s.n] { label = "Day \(d) · \(label)" }
            els.append(["type": "circle", "x": p.x - 24, "y": p.y - 24, "width": 48, "height": 48, "title": label])
        }
        draw(els)
        var summary = ""
        if day != nil {
            summary = await eval("(() => { const e = document.querySelector('[id^=section-directions-trip-0]'); return e ? e.innerText.replace(/\\s+/g, ' ').slice(0, 160) : '' })()") as? String ?? ""
        }
        let what = day.map { "Day \($0)'s route" } ?? "the whole trip"
        return "Google Maps is showing \(what) with \(els.count) stops ringed on screen." + (summary.isEmpty ? "" : " Google says: \(summary).")
    }

    private static let resultsJS = """
    JSON.stringify([...document.querySelectorAll('a[href*="/maps/place/"]')].slice(0, 12).map(a => {
      const m = a.href.match(/!3d(-?[\\d.]+)!4d(-?[\\d.]+)/);
      const card = a.closest('[role=article]') || a.parentElement;
      const t = (card.innerText || '').replace(/\\s+/g, ' ');
      const name = a.getAttribute('aria-label') || '';
      return [name, m ? +m[1] : null, m ? +m[2] : null, t.replace(name, '').replace(name, '').trim().slice(0, 110)];
    }))
    """

    func search(_ args: String) async -> String {
        let bits = args.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let what = bits.first, !what.isEmpty else { return "Use 'what | where'." }
        let whereText = bits.count > 1 ? bits[1] : ""
        var q = what
        if !whereText.isEmpty { q += " near \(whereText)" }
        var url = "https://www.google.com/maps/search/\(Self.pathPart(q))/"
        let trip = places?.results.compactMap { $0.item.placemark.location?.coordinate } ?? []
        if !trip.isEmpty, whereText.isEmpty {      // a named place: let Google centre the search on it
            let (c, z) = frame(trip, panel: 470)
            url += "@\(Self.fmt(c)),\(max(z, 14))z"
        }
        if places?.isPlan == true || TripBoard.shared.isVisible { TripBoard.shared.setCompact(true) }   // never let Maps cover a wide board
        guard await go(url, extra: 3.0) else { return "Couldn't open Google Maps." }
        lastSearch = (q, url)
        showingSearch = true
        var rows: [[Any]] = []
        for _ in 0..<6 {
            if let s = await eval(Self.resultsJS) as? String, let d = s.data(using: .utf8),
               let r = try? JSONSerialization.jsonObject(with: d) as? [[Any]], !r.isEmpty { rows = r; break }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        spots = rows.enumerated().compactMap { i, r in
            guard r.count == 4, let name = r[0] as? String, let la = (r[1] as? NSNumber)?.doubleValue, let lo = (r[2] as? NSNumber)?.doubleValue else { return nil }
            return Spot(n: i + 1, name: name, coord: CLLocationCoordinate2D(latitude: la, longitude: lo), info: r[3] as? String ?? "")
        }
        overlay?.clear()
        guard !spots.isEmpty else { return "Google Maps showed no list for \(q) (maybe one exact place). Use web.read to see the page." }
        let near: (Spot) -> String = { s in
            guard !trip.isEmpty else { return "" }
            let here = CLLocation(latitude: s.coord.latitude, longitude: s.coord.longitude)
            let d = trip.map { here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }.min() ?? 0
            return String(format: " · %.1f km from the nearest stop", d / 1000)
        }
        return "Google Maps results for \(q):\n" + spots.map { "\($0.n). \($0.name) — \($0.info)\(near($0))" }.joined(separator: "\n")
    }

    func markSpots(_ args: String) async -> String {
        guard !spots.isEmpty else { return "Run maps.search first." }
        var picks: [(Spot, String)] = []
        for part in args.split(separator: ";") {
            let bits = part.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let k = bits.first, let s = spots.first(where: { "\($0.n)" == k || $0.name.lowercased().contains(k.lowercased()) }) else { continue }
            picks.append((s, bits.count > 1 ? bits[1] : ""))
        }
        guard !picks.isEmpty else { return "None of those are in the last results." }
        // move the map so every pick (and the trip, if there is one) is in view, then ring them
        let trip = places?.results.compactMap { $0.item.placemark.location?.coordinate } ?? []
        var onScreen = true
        for (s, _) in picks where await screenPoint(s.coord) == nil { onScreen = false }
        if !onScreen, let last = lastSearch {
            let (c, z) = frame(picks.map(\.0.coord) + trip, panel: 470)
            let base = last.url.components(separatedBy: "/@").first ?? last.url
            _ = await go(base.hasSuffix("/") ? base + "@\(Self.fmt(c)),\(z)z" : base + "/@\(Self.fmt(c)),\(z)z", extra: 2.5)
        }
        var els: [[String: Any]] = []
        for (s, why) in picks {
            guard let p = await screenPoint(s.coord) else { continue }
            let name = s.name.count > 26 ? String(s.name.prefix(24)) + "…" : s.name
            // Google draws a result's pin head ~18 pt above the place itself: ring the head
            els.append(["type": "circle", "x": p.x - 23, "y": p.y - 41, "width": 46, "height": 46,
                        "title": why.isEmpty ? name : "\(name) · \(why)"])
        }
        draw(els)
        return "Ringed \(els.count) on the map: \(picks.map { $0.0.name }.joined(separator: ", "))."
    }

    // MARK: Pen

    private func draw(_ els: [[String: Any]]) {
        guard let overlay else { return }
        overlay.clear()
        guard !els.isEmpty, let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let m = ScreenMapping(displayFrame: screen.notchFrame, pointsPerPixelX: 1, pointsPerPixelY: 1, offset: .zero)
        _ = overlay.show(spec: ["elements": Self.untangle(els, width: screen.notchFrame.width)], mapping: m)
    }

    /// Ring labels never sit on each other or on another ring: each ring's title becomes its own label,
    /// moved up or down (or to the ring's left) until it is clear.
    static func untangle(_ els: [[String: Any]], width: CGFloat) -> [[String: Any]] {
        func rect(_ e: [String: Any]) -> CGRect {
            func n(_ k: String) -> CGFloat { CGFloat((e[k] as? NSNumber)?.doubleValue ?? 0) }
            return CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
        }
        let rings = els.map(rect)
        var taken: [CGRect] = rings.map { $0.insetBy(dx: 4, dy: 4) }
        var out: [[String: Any]] = []
        for (e, r) in zip(els, rings) {
            var ring = e
            guard let t = e["title"] as? String, !t.isEmpty else { out.append(e); continue }
            ring["title"] = ""
            out.append(ring)
            let w = CGFloat(t.count) * 7.6 + 26, h: CGFloat = 30
            var spot: CGRect? = nil
            for side in [1.0, -1.0] {
                let x = side > 0 ? r.maxX + 20 : r.minX - 20 - w
                guard x > 8, x + w < width - 8 else { continue }
                for dy in [0, -36, 36, -72, 72, -108, 108] as [CGFloat] {
                    let c = CGRect(x: x, y: r.minY - 18 - h / 2 + dy, width: w, height: h)
                    if !taken.contains(where: { $0.intersects(c.insetBy(dx: -4, dy: -3)) }) { spot = c; break }
                }
                if spot != nil { break }
            }
            let c = spot ?? CGRect(x: min(r.maxX + 20, width - w - 8), y: r.minY - 18 - h / 2, width: w, height: h)
            taken.append(c)
            out.append(["type": "label", "x": c.minX, "y": c.minY, "width": w, "height": h, "title": t])
        }
        return out
    }

    /// The chat was reset or Notch is quitting: close Notch's web window.
    func close() {
        loadToken += 1; finishLoad()
        window?.orderOut(nil)
        web?.stopLoading()
        web = nil; window = nil
        TripBoard.shared.setCompact(false)
    }
}

/// Page loads finishing, and the page title for the window bar.
final class NavWatcher: NSObject, WKNavigationDelegate {
    var onFinish: (@MainActor () -> Void)?
    var onTitle: (@MainActor (String) -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let t = webView.title ?? ""
        MainActor.assumeIsolated { onFinish?(); onTitle?(t) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { MainActor.assumeIsolated { onFinish?() } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { MainActor.assumeIsolated { onFinish?() } }
}

/// Registers the web guide's commands like any other Notch feature (no card, nothing in the notch).
@MainActor
final class WebGuideModule: NotchModule {
    let id = "webguide"
    let title = "Web guide"
    let symbol = "safari"
    var livePriority: Int { 0 }
    var compactLeading: AnyView? { nil }
    var compactTrailing: AnyView? { nil }
    var card: AnyView? { nil }
    var quiet: Bool { true }
    var glanceLine: String? { nil }
    var commands: [ModuleCommand] { WebGuide.shared.commands }
    func start() {}
}
