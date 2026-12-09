//
//  OverlayGraphic.swift
//  Live graphics engine: Claude writes a small HTML/SVG/CSS/JS snippet and it
//  plays right on the user's screen (animations, charts, physics, maths,
//  3D-feel illustrations, wireframes).
//
//  Runs inside Notch itself, so it needs no extra permissions. Locked down:
//  a Content-Security-Policy blocks every network request and external file,
//  there is no bridge to native code, and it is view-only (clicks pass
//  through to the user's apps). Every snippet sits in the same glass panel
//  with the same colours and type, so it always looks like part of Notch.
//

import SwiftUI
import WebKit

enum GraphicTemplate {
    /// Notch's own hand-drawn type (Virgil, SIL OFL 1.1, bundled with its licence), as a data URL.
    static let handFontURL: String = {
        guard let u = Bundle.main.url(forResource: "Virgil-Regular", withExtension: "woff2"),
              let d = try? Data(contentsOf: u) else { return "" }
        return "data:font/woff2;base64," + d.base64EncodedString()
    }()

    /// three.js (MIT, bundled with its licence) + Notch's clay-studio kit, inlined only for 3D graphics.
    static let threeJS: String = {
        let load = { (n: String, e: String) -> String in
            Bundle.main.url(forResource: n, withExtension: e).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        return "<script>" + load("three.min", "js") + "</script><script>" + load("kit3d", "js") + "</script>"
    }()

    /// KaTeX (MIT, bundled with its licence; fonts embedded) for real math, inlined only when a graphic uses it.
    static let mathJS: String = {
        let load = { (n: String, e: String) -> String in
            Bundle.main.url(forResource: n, withExtension: e).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        return "<style>" + load("katex-inline", "css") + "</style><script>" + load("katex.min", "js") + "</script>"
    }()

    /// Paper style: a warm sheet with a faint grid, handwritten type, pastel shapes with darker
    /// outlines of the same hue, ink lines. Works the same over light and dark apps.
    /// Shown the moment a graphic starts streaming, in its final place and look, until the real one arrives.
    static let sketching = #"""
    <svg viewBox="0 0 600 300" width="100%" height="100%" data-notch-pending="1">
    <style>
     .sk{fill:none;stroke:var(--line);stroke-width:2.2;stroke-linecap:round;stroke-dasharray:700;stroke-dashoffset:700;animation:sk 2.4s ease-in-out infinite}
     .sk.b{animation-delay:.4s;opacity:.7}.sk.c{animation-delay:.8s;opacity:.5}
     @keyframes sk{0%{stroke-dashoffset:700}55%{stroke-dashoffset:0}100%{stroke-dashoffset:-700}}
     .sktx{font:500 15px -apple-system,system-ui;fill:var(--muted);animation:pulse 1.6s ease-in-out infinite}
     @keyframes pulse{50%{opacity:.45}}
    </style>
    <path class="sk" d="M70 190 C 150 110, 230 230, 310 150 S 470 100, 530 170"/>
    <path class="sk b" d="M110 230 C 210 200, 330 250, 490 215"/>
    <path class="sk c" d="M150 120 C 230 90, 330 100, 430 80"/>
    <text class="sktx" x="300" y="285" text-anchor="middle">Sketching it for you…</text>
    </svg>
    """#

    /// Art directions beyond the hand sketch: each redefines the theme variables, background and type,
    /// so the same Kit classes (label, tag, lead, num, caption) look native in every style.
    static func styleCSS(_ look: String) -> String {
        let noWobble = "[filter=\"url(#rough)\"]{filter:none}"
        switch look {
        case "cutaway":
            return """
            body{--ink:#EEF2F7;--muted:#8D99AB;--line:rgba(238,242,247,.42);--accent:#FF9A3D;--chip:rgba(14,19,27,.82);
              --blue:#5CC8FF;--blue-f:rgba(92,200,255,.18);--salmon:#FF7A6B;--salmon-f:rgba(255,122,107,.18);--purple:#A495FF;--purple-f:rgba(164,149,255,.18);
              --orange:#FF9A3D;--orange-f:rgba(255,154,61,.2);--green:#5EE0A0;--green-f:rgba(94,224,160,.18);--grey:#7D8898;--grey-f:rgba(125,136,152,.22);
              --yellow:#FFD25E;--yellow-f:rgba(255,210,94,.2);font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:radial-gradient(120% 100% at 25% 0%,#1D2533 0%,#0E131B 72%)!important;border-radius:14px}
            #title{font:600 19px/1.2 -apple-system,"SF Pro Display",system-ui;letter-spacing:-.01em}
            svg text,.label{font-family:-apple-system,system-ui} .label{font-size:13.5px}
            #caption{font:500 14.5px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "blueprint":
            return """
            body{--ink:#F1F7FF;--muted:rgba(241,247,255,.66);--line:rgba(241,247,255,.6);--accent:#FFD25E;--chip:rgba(13,59,107,.85);
              --blue:#9FD8FF;--blue-f:rgba(255,255,255,.08);--salmon:#FFB3A6;--salmon-f:rgba(255,255,255,.08);--purple:#CFC6FF;--purple-f:rgba(255,255,255,.08);
              --orange:#FFD25E;--orange-f:rgba(255,210,94,.14);--green:#A6F0C6;--green-f:rgba(255,255,255,.08);--grey:rgba(241,247,255,.7);--grey-f:rgba(255,255,255,.06);
              --yellow:#FFD25E;--yellow-f:rgba(255,210,94,.16);font:13px/1.35 ui-monospace,"SF Mono",Menlo,monospace}
            #frame{background-color:#0D3B6B!important;background-image:linear-gradient(rgba(255,255,255,.055) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.055) 1px,transparent 1px),linear-gradient(rgba(255,255,255,.12) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.12) 1px,transparent 1px)!important;background-size:16px 16px,16px 16px,80px 80px,80px 80px!important;border-radius:6px}
            #title{font:600 15px/1.2 ui-monospace,"SF Mono",Menlo;letter-spacing:.08em;text-transform:uppercase}
            svg text,.label,.tag{font-family:ui-monospace,"SF Mono",Menlo,monospace} .label{font-size:12.5px}
            #caption{font:500 13px ui-monospace,"SF Mono",Menlo} #caption .step{border-radius:3px;border-width:1.5px}
            \(noWobble)
            """
        case "flat":
            return """
            body{--ink:#FFFFFF;--muted:rgba(255,255,255,.72);--line:rgba(255,255,255,.5);--accent:#FFD93D;--chip:rgba(30,27,80,.85);
              --blue:#3FA9F5;--blue-f:#3FA9F5;--salmon:#FF6F61;--salmon-f:#FF6F61;--purple:#9B7BFF;--purple-f:#9B7BFF;
              --orange:#FFA630;--orange-f:#FFA630;--green:#3DDC97;--green-f:#3DDC97;--grey:#5B5F97;--grey-f:#3B3A78;
              --yellow:#FFD93D;--yellow-f:#FFD93D;font:600 14px/1.3 ui-rounded,"SF Pro Rounded",-apple-system,system-ui}
            #frame{background:linear-gradient(165deg,#2A2468 0%,#17143F 100%)!important;border-radius:16px}
            #title{font:700 21px/1.15 ui-rounded,"SF Pro Rounded",system-ui}
            svg text,.label,.tag{font-family:ui-rounded,"SF Pro Rounded",system-ui;font-weight:700}
            #caption{font:600 15px ui-rounded,"SF Pro Rounded",system-ui}
            [stroke-width="3"]{stroke-width:0} \(noWobble)
            """
        case "editorial":
            return """
            body{--ink:#121212;--muted:#6E6E6E;--line:#B9B6AE;--accent:#D0402B;--chip:rgba(251,250,246,.9);
              --blue:#2F6DB5;--blue-f:#DCE6F2;--salmon:#D0402B;--salmon-f:#F6DCD6;--purple:#6B5BB5;--purple-f:#E3DFF2;
              --orange:#D9822B;--orange-f:#F7E3CC;--green:#2E8B57;--green-f:#D8ECDF;--grey:#9B9B9B;--grey-f:#E9E7E1;
              --yellow:#E3B505;--yellow-f:#FBF0C4;font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:#FBFAF6!important;border-radius:10px}
            #title{font:600 22px/1.15 ui-serif,"New York",Georgia,serif;letter-spacing:-.01em;padding-bottom:6px;border-bottom:1px solid #E2DFD6;margin:0 22px;padding-left:0!important}
            svg text,.label{font-family:-apple-system,system-ui} .label{font-size:13px} .num{font-family:ui-serif,"New York",Georgia;font-weight:600}
            #caption{font:14px -apple-system,system-ui;color:#3A3A3A} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "math":
            // 3Blue1Brown / Manim: near-black, thin bright strokes, colour-coded terms (Manim palette).
            return """
            body{--ink:#F2F2F2;--muted:rgba(242,242,242,.62);--line:rgba(255,255,255,.28);--accent:#F4D345;--chip:rgba(20,20,22,.85);
              --blue:#58C4DD;--blue-f:rgba(88,196,221,.2);--salmon:#FC6255;--salmon-f:rgba(252,98,85,.2);--purple:#9A72AC;--purple-f:rgba(154,114,172,.22);
              --orange:#E1A158;--orange-f:rgba(225,161,88,.2);--green:#83C167;--green-f:rgba(131,193,103,.2);--grey:#888;--grey-f:rgba(255,255,255,.07);
              --yellow:#F4D345;--yellow-f:rgba(244,211,69,.22);font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:#17181B!important;border-radius:14px}
            #title{font:600 19px/1.2 -apple-system,"SF Pro Display",system-ui}
            svg text,.label{font-family:ui-serif,"New York",Georgia,serif;font-style:italic} .label{font-size:15px}
            .katex{color:#F2F2F2} .hl{background:rgba(244,211,69,.22)}
            .kgrid .cell{border-color:rgba(255,255,255,.14)} .tok{border-color:rgba(255,255,255,.25)}
            #caption{font:500 14.5px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "specimen":
            // Anatomical / natural-history plate: parchment, fine engraved ink, hatching, thin italic serif labels.
            return """
            body{--ink:#2A1F14;--muted:#6E5B45;--line:#8C7558;--accent:#9C2F2F;--chip:rgba(239,228,204,.9);
              --blue:#2F5C9C;--blue-f:rgba(47,92,156,.16);--salmon:#9C2F2F;--salmon-f:rgba(156,47,47,.16);--purple:#5E3F7A;--purple-f:rgba(94,63,122,.14);
              --orange:#A8662A;--orange-f:rgba(168,102,42,.16);--green:#4E6B35;--green-f:rgba(78,107,53,.16);--grey:#8C7558;--grey-f:rgba(140,117,88,.14);
              --yellow:#B8902A;--yellow-f:rgba(184,144,42,.18);font:14px/1.35 ui-serif,"New York",Georgia,serif}
            #frame{background:radial-gradient(130% 110% at 50% 30%,#F3EAD5 0%,#E6D7B6 100%)!important;border-radius:8px}
            #title{font:italic 500 21px/1.2 ui-serif,"New York",Georgia,serif}
            svg text,.label,.tag{font-family:ui-serif,"New York",Georgia,serif} .label{font-style:italic;font-size:14px}
            .tag{text-transform:none;letter-spacing:.02em;font-style:italic;font-weight:500;font-size:13px}
            #caption{font:italic 15px ui-serif,"New York",Georgia,serif}
            """
        case "glass":
            // Stripe / Linear product illustration: deep gradient, frosted cards, gradient strokes, soft glow.
            return """
            body{--ink:#F5F7FF;--muted:rgba(245,247,255,.62);--line:rgba(160,175,255,.4);--accent:#8B7CFF;--chip:rgba(20,18,40,.8);
              --blue:#6AA8FF;--blue-f:rgba(106,168,255,.16);--salmon:#FF7AB6;--salmon-f:rgba(255,122,182,.16);--purple:#8B7CFF;--purple-f:rgba(139,124,255,.18);
              --orange:#FFB86B;--orange-f:rgba(255,184,107,.16);--green:#4FE3B5;--green-f:rgba(79,227,181,.16);--grey:#8E94B8;--grey-f:rgba(255,255,255,.07);
              --yellow:#FFE27A;--yellow-f:rgba(255,226,122,.16);font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:radial-gradient(90% 80% at 80% 0%,rgba(139,124,255,.35),transparent 60%),radial-gradient(80% 70% at 0% 100%,rgba(79,227,181,.18),transparent 60%),#0C0B1D!important;border-radius:16px}
            #title{font:600 19px/1.2 -apple-system,"SF Pro Display",system-ui;letter-spacing:-.01em}
            svg text,.label{font-family:-apple-system,system-ui} .label{font-size:13.5px}
            #caption{font:500 14.5px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "keynote":
            // Dark tech keynote: near-black stage, hairline grid, ONE accent, giant number.
            return """
            body{--ink:#F5F5F7;--muted:#8E8E93;--line:rgba(255,255,255,.16);--accent:#2997FF;--chip:rgba(10,10,12,.85);
              --blue:#2997FF;--blue-f:rgba(41,151,255,.16);--salmon:#8E8E93;--salmon-f:rgba(255,255,255,.06);--purple:#8E8E93;--purple-f:rgba(255,255,255,.06);
              --orange:#8E8E93;--orange-f:rgba(255,255,255,.06);--green:#8E8E93;--green-f:rgba(255,255,255,.06);--grey:#48484A;--grey-f:rgba(255,255,255,.05);
              --yellow:#F5F5F7;--yellow-f:rgba(255,255,255,.08);font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background-color:#0A0A0C!important;background-image:linear-gradient(rgba(255,255,255,.035) 1px,transparent 1px),linear-gradient(90deg,rgba(255,255,255,.035) 1px,transparent 1px)!important;background-size:40px 40px!important;border-radius:16px}
            #title{font:600 20px/1.2 -apple-system,"SF Pro Display",system-ui;letter-spacing:-.02em}
            svg text,.label{font-family:-apple-system,"SF Pro Display",system-ui} .num{font-family:-apple-system,"SF Pro Display";font-weight:700;letter-spacing:-.03em}
            #caption{font:500 14.5px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "terminal":
            // HUD & terminal: monospace on a character grid, two colours max, dim grid lines.
            return """
            body{--ink:#C8F7DC;--muted:rgba(200,247,220,.55);--line:rgba(57,255,136,.35);--accent:#39FF88;--chip:rgba(6,12,9,.85);
              --blue:#39FF88;--blue-f:rgba(57,255,136,.10);--salmon:#FFB547;--salmon-f:rgba(255,181,71,.12);--purple:#39FF88;--purple-f:rgba(57,255,136,.08);
              --orange:#FFB547;--orange-f:rgba(255,181,71,.12);--green:#39FF88;--green-f:rgba(57,255,136,.10);--grey:rgba(200,247,220,.4);--grey-f:rgba(255,255,255,.04);
              --yellow:#FFB547;--yellow-f:rgba(255,181,71,.12);font:13px/1.4 ui-monospace,"SF Mono",Menlo,monospace}
            #frame{background-color:#070C09!important;background-image:linear-gradient(rgba(57,255,136,.05) 1px,transparent 1px),linear-gradient(90deg,rgba(57,255,136,.05) 1px,transparent 1px)!important;background-size:12px 20px!important;border-radius:10px}
            #title{font:600 14px/1.3 ui-monospace,"SF Mono",Menlo;letter-spacing:.06em;text-transform:uppercase;color:var(--accent)}
            svg text,.label,.tag,.num{font-family:ui-monospace,"SF Mono",Menlo,monospace} .label{font-size:12.5px}
            #caption{font:500 13px ui-monospace,"SF Mono",Menlo} #caption .step{border-radius:2px;border-width:1.5px}
            \(noWobble)
            """
        case "isometric":
            // Isometric miniature world: soft studio backdrop, 3 tones per material, builds itself.
            return """
            body{--ink:#2B2A33;--muted:#76737F;--line:#B8B3A8;--accent:#FF6B4A;--chip:rgba(247,244,238,.9);
              --blue:#5B8DEF;--blue-f:#DCE6FB;--salmon:#FF6B4A;--salmon-f:#FFE1D9;--purple:#8B7CF6;--purple-f:#E6E1FD;
              --orange:#F59E0B;--orange-f:#FDECC8;--green:#22A06B;--green-f:#D3F0E2;--grey:#A39E94;--grey-f:#ECE8E1;
              --yellow:#F2C94C;--yellow-f:#FCF1C8;font:14px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:radial-gradient(120% 90% at 50% 20%,#FBF9F5 0%,#ECE7DE 100%)!important;border-radius:16px}
            #title{font:650 20px/1.2 ui-rounded,"SF Pro Rounded",-apple-system,system-ui}
            svg text,.label{font-family:ui-rounded,"SF Pro Rounded",-apple-system,system-ui;font-weight:600} .label{font-size:13px}
            #caption{font:500 14.5px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "screencast":
            // Living UI: the app rebuilt in HTML/SVG with real copy, a cursor that moves and clicks.
            return """
            body{--ink:#1D1D1F;--muted:#6E6E73;--line:#D2D2D7;--accent:#0A84FF;--chip:rgba(255,255,255,.92);
              --blue:#0A84FF;--blue-f:#E5F1FF;--salmon:#FF453A;--salmon-f:#FFE5E3;--purple:#5E5CE6;--purple-f:#EBEBFD;
              --orange:#FF9F0A;--orange-f:#FFF1DA;--green:#30D158;--green-f:#DFF8E6;--grey:#AEAEB2;--grey-f:#F2F2F7;
              --yellow:#FFD60A;--yellow-f:#FFF8D1;font:13px/1.35 -apple-system,"SF Pro Text",system-ui}
            #frame{background:linear-gradient(180deg,#F5F5F7,#ECECEF)!important;border-radius:14px}
            #title{font:600 17px/1.2 -apple-system,"SF Pro Display",system-ui}
            svg text,.label{font-family:-apple-system,system-ui} .label{font-size:12.5px}
            #caption{font:500 14px -apple-system,system-ui} #caption .step{border-width:1.5px;font-size:12px}
            \(noWobble)
            """
        case "watercolor":
            // Watercolour & ink: textured warm paper, painted washes that bleed past the ink, boiling line.
            return """
            body{--ink:#2F2A26;--muted:#7A6F66;--line:#8C8076;--accent:#C8553D;--chip:rgba(244,238,225,.9);
              --blue:#4F7CAC;--blue-f:#9FC2E0;--salmon:#C8553D;--salmon-f:#EBA690;--purple:#7D6CA8;--purple-f:#C2B6DF;
              --orange:#D98F3D;--orange-f:#F2C48D;--green:#5E8C61;--green-f:#A9CDA5;--grey:#9A8F86;--grey-f:#D9CFC4;
              --yellow:#D9B44A;--yellow-f:#F2DE95;font:15px/1.35 Hand,"Bradley Hand",system-ui}
            #frame{background-color:#F4EEE1!important;background-image:radial-gradient(circle at 20% 30%,rgba(160,130,90,.07),transparent 40%),radial-gradient(circle at 80% 70%,rgba(160,130,90,.08),transparent 45%)!important;border-radius:12px}
            #title{font:24px/1.15 Hand,"Bradley Hand",system-ui}
            """
        case "line":
            // Single line & live drawing: one ink line draws itself on clean paper, one colour flood at the end.
            return """
            body{--ink:#141414;--muted:#6B6B6B;--line:#141414;--accent:#FF5A36;--chip:rgba(250,249,246,.9);
              --blue:#141414;--blue-f:#FFE3DB;--salmon:#FF5A36;--salmon-f:#FFE3DB;--purple:#141414;--purple-f:#FFE3DB;
              --orange:#FF5A36;--orange-f:#FFE3DB;--green:#141414;--green-f:#FFE3DB;--grey:#9A9A9A;--grey-f:#F1F0EC;
              --yellow:#FF5A36;--yellow-f:#FFE3DB;font:15px/1.35 Hand,"Bradley Hand",system-ui}
            #frame{background:#FAF9F6!important;border-radius:12px}
            #title{font:23px/1.15 Hand,"Bradley Hand",system-ui}
            """
        default:
            return ""
        }
    }

    /// The model sometimes names its own element "stage"/"frame"/"title"/"caption", the ids of the card's
    /// containers; then its script edits the container and wipes the drawing. Rename its ids (and the
    /// references to them) so both work.
    static func guardReservedIDs(_ html: String) -> String {
        var h = html
        for r in ["stage", "frame", "title", "caption"] where h.contains("id=\"\(r)\"") || h.contains("id='\(r)'") {
            let u = "u-" + r
            for (x, y) in [("id=\"\(r)\"", "id=\"\(u)\""), ("id='\(r)'", "id='\(u)'"), ("'\(r)'", "'\(u)'"),
                           ("\"#\(r)\"", "\"#\(u)\""), ("'#\(r)'", "'#\(u)'"), ("getElementById(\"\(r)\")", "getElementById(\"\(u)\")")] {
                h = h.replacingOccurrences(of: x, with: y)
            }
        }
        return h
    }

    static func page(title: String, body rawBody: String, bare: Bool, board: Bool = false, look: String = "") -> String {
        let body = guardReservedIDs(rawBody)
        let safeTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'\(rawBody.contains("data-notch-live") ? " 'unsafe-eval'" : ""); style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:">
        <style>
        @font-face{font-family:Hand;src:url(\(handFontURL)) format("woff2")}
        :root{
          --ink:#1E1E1E;--muted:#6B6B63;--line:#9A968C;--paper:#F7F2E7;--grid:rgba(60,50,30,.05);
          --blue:#5E9BD6;--blue-f:#CFE2F3;--salmon:#D0907E;--salmon-f:#F7D5C9;--purple:#8473D8;--purple-f:#D9D2F6;
          --orange:#E0913A;--orange-f:#FBE0BA;--green:#4FA86B;--green-f:#D3ECD9;--grey:#9A968C;--grey-f:#E6E2DA;
          --yellow:#E8C547;--yellow-f:#FFF1B8;
          /* older names still work */
          --mint:var(--green);--violet:var(--purple);--pink:var(--salmon);--amber:var(--orange);--card:var(--grey-f)}
        *{box-sizing:border-box}
        html,body{margin:0;height:100%;background:transparent;color:var(--ink);overflow:hidden;
              font:15px/1.35 Hand,"Bradley Hand",-apple-system,system-ui;-webkit-font-smoothing:antialiased}
        #frame{position:absolute;inset:0;display:flex;flex-direction:column;overflow:hidden;
              \(bare ? "" : "border-radius:14px;background-color:var(--paper);background-image:linear-gradient(var(--grid) 1px,transparent 1px),linear-gradient(90deg,var(--grid) 1px,transparent 1px);background-size:24px 24px;")
              animation:in .24s cubic-bezier(.2,.8,.2,1) both}
        #title{padding:16px 190px 0 22px;font-size:23px;line-height:1.15}
        \(bare ? "body{--ink:#FFFFFF;--muted:rgba(255,255,255,.85)} svg text,#caption{paint-order:stroke;stroke:rgba(0,0,0,.6);stroke-width:3.5px;stroke-linejoin:round;text-shadow:0 1px 3px rgba(0,0,0,.6)}" : "")
        \(board ? "body{--ink:#F4F1EA;--muted:rgba(244,241,234,.7);--line:rgba(244,241,234,.45);--grid:rgba(255,255,255,.035);--blue-f:rgba(94,155,214,.25);--salmon-f:rgba(208,144,126,.25);--purple-f:rgba(132,115,216,.25);--orange-f:rgba(224,145,58,.25);--green-f:rgba(79,168,107,.25);--grey-f:rgba(154,150,140,.2);--yellow-f:rgba(232,197,71,.25)} #frame{background-color:rgba(26,28,33,.94)!important} #caption .step{border-color:var(--ink)}" : "")
        .tag{font:600 11.5px/1 -apple-system,"SF Pro Text",system-ui;letter-spacing:.02em;fill:var(--ink)}
        .tag-sub{font:400 11.5px/1 -apple-system,system-ui;fill:var(--muted)}
        .lead{stroke:var(--line);stroke-width:1;fill:none} .leaddot{fill:var(--ink)}
        #stage{position:relative;flex:1;min-height:0}
        #frame.has-caption #stage{margin-bottom:48px}
        svg{overflow:visible}
        svg text{fill:var(--ink);font-family:Hand,"Bradley Hand",system-ui}
        /* Kit classes */
        .label{font-size:15px;fill:var(--ink)}
        .muted{fill:var(--muted);color:var(--muted)}
        .chip{display:inline-block;padding:4px 10px;border-radius:6px;background:var(--grey-f);font-size:15px}
        .num{font-size:28px;font-variant-numeric:tabular-nums}
        .ink{stroke:var(--ink);stroke-width:2.2;fill:none;stroke-linecap:round;stroke-linejoin:round}
        #caption{position:absolute;left:22px;right:22px;bottom:14px;z-index:5;font-size:17px;color:var(--ink);
              display:flex;gap:10px;align-items:center;min-height:24px}
        #caption .step{flex:none;width:24px;height:24px;border-radius:50%;border:2px solid var(--ink);
              font-size:14px;display:grid;place-items:center}
        #caption .text{transition:opacity .3s}
        .reveal{opacity:0;transition:opacity .25s}
        .reveal.on{opacity:1}
        .draw{opacity:0;stroke-dasharray:var(--len,1000);stroke-dashoffset:var(--len,1000);transition:stroke-dashoffset .3s ease-out,opacity .05s}
        .draw.on{opacity:1;stroke-dashoffset:0}
        /* math */
        .katex{font-size:1.95em;color:var(--ink)} .katex .reveal{opacity:0;transition:opacity .35s} .katex .reveal.on{opacity:1}
        .c-blue{color:var(--blue)!important} .c-salmon{color:var(--salmon)!important} .c-purple{color:var(--purple)!important}
        .c-orange{color:var(--orange)!important} .c-green{color:var(--green)!important}
        .hl{background:rgba(255,214,51,.35);border-radius:4px;padding:0 2px}
        .kgrid{display:grid;gap:4px;font-size:14px} .kgrid .h{color:var(--muted);text-align:center;align-self:center}
        .kgrid .cell{border-radius:7px;display:grid;place-items:center;font-variant-numeric:tabular-nums;color:var(--ink);
              border:1.5px solid rgba(0,0,0,.12);transform:scale(.6);opacity:0;transition:transform .35s cubic-bezier(.2,.9,.3,1.3),opacity .3s,background .5s}
        .kgrid .cell.on{transform:none;opacity:1}
        .tok{display:inline-block;padding:4px 12px;margin:3px;border-radius:999px;background:var(--grey-f);border:1.5px solid var(--grey);font-size:16px}
        @keyframes in{from{opacity:0;transform:scale(.98)}to{opacity:1;transform:none}}
        \(bare ? "" : styleCSS(look))
        </style><script>\(kitJS)</script>\(body.contains("Kit3D") || body.contains("THREE.") ? threeJS : "")\(body.contains("Kit.tex") || body.contains("katex") ? mathJS : "")</head><body><div id="frame">
        \(safeTitle.isEmpty || bare ? "" : "<div id=\"title\">\(safeTitle)</div>")
        <div id="stage">\(body)</div></div></body></html>
        """
    }
}

extension GraphicTemplate {
    /// Small helper kit so every graphic looks consistent and polished. Documented in the prompt.
    static let kitJS = #"""
    window.Kit=(function(){
      const NS='http://www.w3.org/2000/svg';
      const defs=`<defs>
        <linearGradient id="gMint" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#DDF2E3"/><stop offset="1" stop-color="#C8E8D1"/></linearGradient>
        <linearGradient id="gBlue" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#DCEAF7"/><stop offset="1" stop-color="#C6DBF0"/></linearGradient>
        <linearGradient id="gViolet" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#E4DEF9"/><stop offset="1" stop-color="#D2C9F3"/></linearGradient>
        <linearGradient id="gPink" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FADFD6"/><stop offset="1" stop-color="#F4CDBF"/></linearGradient>
        <linearGradient id="gAmber" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FDE7C6"/><stop offset="1" stop-color="#F9D7A6"/></linearGradient>
        <linearGradient id="gSteel" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#EEEBE5"/><stop offset="1" stop-color="#DCD8CF"/></linearGradient>
        <radialGradient id="gSphere" cx=".35" cy=".3" r=".75"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#C6DBF0"/></radialGradient>
        <filter id="rough" x="-5%" y="-5%" width="110%" height="110%"><feTurbulence type="fractalNoise" baseFrequency="0.042" numOctaves="2" seed="11" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="2.6"/></filter>
        <filter id="glow" x="-30%" y="-30%" width="160%" height="160%"><feDropShadow dx="0" dy="2" stdDeviation="3" flood-color="#000" flood-opacity=".12"/></filter>
        <filter id="soft" x="-20%" y="-20%" width="140%" height="160%"><feDropShadow dx="0" dy="3" stdDeviation="4" flood-color="#5a4a2a" flood-opacity=".14"/></filter>
        <linearGradient id="gMetal" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#E9EEF4"/><stop offset=".45" stop-color="#B9C3CF"/><stop offset=".55" stop-color="#9AA5B3"/><stop offset="1" stop-color="#6E7988"/></linearGradient>
        <linearGradient id="gMetalDark" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#7A8594"/><stop offset=".5" stop-color="#4A5361"/><stop offset="1" stop-color="#262C35"/></linearGradient>
        <linearGradient id="gLox" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#A6E6FF"/><stop offset=".5" stop-color="#4FB4E8"/><stop offset="1" stop-color="#1E6FA6"/></linearGradient>
        <linearGradient id="gFuel" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFD98A"/><stop offset=".5" stop-color="#F0A23C"/><stop offset="1" stop-color="#B8621A"/></linearGradient>
        <linearGradient id="gPlume" x1="1" y1="0" x2="0" y2="0"><stop offset="0" stop-color="#FFF6D8"/><stop offset=".25" stop-color="#FFB547"/><stop offset=".65" stop-color="#FF6A2B" stop-opacity=".55"/><stop offset="1" stop-color="#FF4A1C" stop-opacity="0"/></linearGradient>
        <radialGradient id="gHot" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#FFF4CF"/><stop offset=".4" stop-color="#FFB547"/><stop offset="1" stop-color="#FF5A1F" stop-opacity="0"/></radialGradient>
        <radialGradient id="gCool" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#E6F8FF"/><stop offset=".45" stop-color="#5CC8FF"/><stop offset="1" stop-color="#1E6FA6" stop-opacity="0"/></radialGradient>
        <filter id="bloom" x="-40%" y="-40%" width="180%" height="180%"><feGaussianBlur in="SourceGraphic" stdDeviation="4" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter>
        <pattern id="hatch" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><path d="M0 0 V6" stroke="currentColor" stroke-width="1.2" opacity=".45"/></pattern>
        <marker id="arrowHot" viewBox="0 0 12 12" refX="10" refY="6" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M1,1 L10,6 L1,11 Z" fill="#FF9A3D"/></marker>
        <marker id="arrowCool" viewBox="0 0 12 12" refX="10" refY="6" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M1,1 L10,6 L1,11 Z" fill="#5CC8FF"/></marker>
        <marker id="arrowInk" viewBox="0 0 12 12" refX="10" refY="6" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M1,1 L10,6 L1,11 Z" style="fill:var(--ink)"/></marker>
        <linearGradient id="gGlass" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#FFFFFF" stop-opacity=".16"/><stop offset="1" stop-color="#FFFFFF" stop-opacity=".04"/></linearGradient>
        <linearGradient id="gEdge" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#6AA8FF"/><stop offset=".5" stop-color="#8B7CFF"/><stop offset="1" stop-color="#FF7AB6"/></linearGradient>
        <filter id="wash" x="-10%" y="-10%" width="120%" height="120%"><feTurbulence id="washNoise" type="fractalNoise" baseFrequency="0.045" numOctaves="2" seed="2" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="7" result="d"/><feGaussianBlur in="d" stdDeviation="1.6"/></filter>
        <filter id="inkline" x="-5%" y="-5%" width="110%" height="110%"><feTurbulence id="inkNoise" type="fractalNoise" baseFrequency="0.06" numOctaves="1" seed="5" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="2.2"/></filter>
        <marker id="arrow" viewBox="0 0 12 12" refX="10" refY="6" markerWidth="9" markerHeight="9" orient="auto-start-reverse"><path d="M1,1 L10,6 L1,11" fill="none" style="stroke:var(--ink)" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></marker>
      </defs>`;
      // Inject shared gradients/filters into every inline <svg> so url(#gMint), filter="url(#glow)", marker-end="url(#arrow)" just work.
      function injectDefs(){document.querySelectorAll('#stage svg:not([data-kit])').forEach(s=>{s.setAttribute('data-kit','1');s.insertAdjacentHTML('afterbegin',defs);});}
      document.addEventListener('DOMContentLoaded',injectDefs);
      let cap=null;
      function caption(n,text){
        const stage=document.getElementById('stage');
        if(!cap){cap=document.createElement('div');cap.id='caption';cap.innerHTML='<div class="step"></div><div class="text"></div>';
          const frame=document.getElementById('frame'); frame.classList.add('has-caption'); frame.appendChild(cap);}
        const t=cap.querySelector('.text');t.style.opacity=0;
        setTimeout(()=>{cap.querySelector('.step').textContent=n;t.textContent=text;t.style.opacity=1;},180);
      }
      // Play a story: [{at:seconds, step:'1', say:'Air comes in', show:'#fan', run:fn}], looping.
      function story(beats,loopAfter){
        const total=loopAfter||((beats[beats.length-1].at||0)+4);
        function play(){
          injectDefs();
          document.querySelectorAll('.reveal,.draw').forEach(e=>e.classList.remove('on'));
          beats.forEach(b=>setTimeout(()=>{
            if(b.say)caption(b.step||'',b.say);
            if(b.show)document.querySelectorAll(b.show).forEach(e=>{ if(e._reveal) e._reveal();
              if(e.classList.contains('draw')&&e.getTotalLength)e.style.setProperty('--len',e.getTotalLength());
              requestAnimationFrame(()=>e.classList.add('on'));});
            if(b.run)b.run();
          },(b.at||0)*1000));
        }
        const go=()=>{play();setInterval(play,total*1000);};
        document.readyState==='loading'?document.addEventListener('DOMContentLoaded',go):go();
      }
      // requestAnimationFrame loop with elapsed seconds.
      function loop(fn){const t0=performance.now();(function f(t){fn((t-t0)/1000);requestAnimationFrame(f);})(t0);}
      const ease=t=>t<.5?4*t*t*t:1-Math.pow(-2*t+2,3)/2;
      const lerp=(a,b,t)=>a+(b-a)*t;
      // Math: render LaTeX into an element. Tag parts with \\htmlClass{reveal s1 c-blue}{Q} to colour and reveal them per beat.
      function tex(target, latex, o){
        const el = typeof target==='string'?document.querySelector(target):target;
        if(window.katex) katex.render(latex, el, {displayMode: !(o&&o.inline), trust: true, strict: false, throwOnError: false});
        else el.textContent = latex;
        return el;
      }
      // A matrix / heatmap that fills in cell by cell. o: {rows, cols, values, color:'blue'|..., digits, show:'.s3', size}
      function grid(target, o){
        const el = typeof target==='string'?document.querySelector(target):target;
        const R=o.values.length, C=o.values[0].length, size=o.size||52, digits=o.digits??2;
        const hue={blue:[94,155,214],salmon:[208,144,126],purple:[132,115,216],green:[79,168,107],orange:[224,145,58]}[o.color||'blue'];
        const flat=o.values.flat(), mx=Math.max(...flat), mn=Math.min(...flat);
        el.className='kgrid'; el.style.gridTemplateColumns=`auto repeat(${C}, ${size}px)`;
        el.innerHTML='';
        el.insertAdjacentHTML('beforeend','<div></div>'+ (o.cols||[]).map(c=>`<div class="h">${c}</div>`).join(''));
        const cells=[];
        for(let r=0;r<R;r++){
          el.insertAdjacentHTML('beforeend',`<div class="h" style="text-align:right;padding-right:6px">${(o.rows||[])[r]??''}</div>`);
          for(let c=0;c<C;c++){
            const v=o.values[r][c], t=mx===mn?0.6:(v-mn)/(mx-mn);
            const d=document.createElement('div'); d.className='cell'; d.style.height=size*0.8+'px';
            d.style.background=`rgba(${hue[0]},${hue[1]},${hue[2]},${0.12+0.7*t})`;
            d.textContent=typeof v==='number'?v.toFixed(digits):v; el.appendChild(d); cells.push(d);
          }
        }
        const reveal=()=>cells.forEach((d,i)=>setTimeout(()=>d.classList.add('on'),i*70));
        el._reveal=reveal; el._cells=cells;
        if(!o.show) reveal();
        return el;
      }
      function setGrid(el, values, digits){ el._cells.forEach((d,i)=>{ const v=values.flat()[i]; d.textContent=v.toFixed(digits??2); }); }
      function tokens(target, words){
        const el = typeof target==='string'?document.querySelector(target):target;
        el.innerHTML=words.map(w=>`<span class="tok">${w}</span>`).join(''); return el;
      }
      const softmax=row=>{const m=Math.max(...row);const e=row.map(x=>Math.exp(x-m));const s=e.reduce((a,b)=>a+b,0);return e.map(x=>x/s);};
      const matmul=(A,B)=>A.map(r=>B[0].map((_,j)=>r.reduce((s,v,k)=>s+v*B[k][j],0)));
      const T=A=>A[0].map((_,j)=>A.map(r=>r[j]));
      // Memory: a finished one-shot animation that keeps fill:'both' holds its own GPU layer at card size × Retina
      // for as long as the card is open (~400 MB measured on big drawings). Bake the end state and drop the animation.
      if(!Element.prototype._notchFlat){ const A=Element.prototype.animate; Element.prototype._notchFlat=true;
        Element.prototype.animate=function(k,o){ const a=A.call(this,k,o);
          const inf=o&&typeof o==='object'&&(o.iterations===Infinity||o.iterations==='Infinity');
          if(!inf) a.finished.then(()=>{ try{a.commitStyles();}catch(_){} a.cancel(); }).catch(()=>{});
          return a; }; }
      // ---- Motion kit (rules from the best Claude motion-graphics styles) ----
      const EASE={pop:'cubic-bezier(0.34,1.56,0.64,1)',keynote:'cubic-bezier(.16,1,.3,1)',swiss:'cubic-bezier(.7,0,.2,1)',out:'cubic-bezier(.2,.8,.2,1)'};
      const $$=s=>typeof s==='string'?[...document.querySelectorAll(s)]:(s.length!==undefined?[...s]:[s]);
      function prep(e){e.style.transformBox='fill-box';e.style.transformOrigin='center';}
      // Flat explainer pop: overshoot, settles in ~12 frames, groups staggered 2-4 frames.
      function pop(sel,delay=0,stagger=0.09){$$(sel).forEach((e,i)=>{prep(e);e.animate([{transform:'scale(.55)',opacity:0},{transform:'scale(1)',opacity:1}],{duration:420,delay:(delay+i*stagger)*1000,easing:EASE.pop,fill:'both'});});}
      // Counter that lands on the exact value.
      function count(sel,to,o={}){const e=$$(sel)[0];if(!e)return;const dur=(o.dur??1.2)*1000,d=o.decimals??0,t0=performance.now()+(o.delay??0)*1000;
        (function f(t){const u=Math.min(1,Math.max(0,(t-t0)/dur)),k=1-Math.pow(1-u,3);e.textContent=(o.prefix??'')+(u>=1?to:to*k).toLocaleString(o.locale??'en-US',{minimumFractionDigits:d,maximumFractionDigits:d})+(o.suffix??'');if(u<1)requestAnimationFrame(f);})(performance.now());}
      // Bars grow from the baseline (20 frames, ease-out), staggered.
      function grow(sel,o={}){$$(sel).forEach((e,i)=>{e.style.transformBox='fill-box';e.style.transformOrigin=o.horizontal?'left center':'center bottom';
        e.animate([{transform:o.horizontal?'scaleX(0)':'scaleY(0)'},{transform:'none'}],{duration:660,delay:((o.delay??0)+i*(o.stagger??0.12))*1000,easing:EASE.out,fill:'both'});});}
      // Single line drawing: one stroke at a steady pace with the pen tip riding it.
      function drawLine(sel,o={}){const p=$$(sel)[0];if(!p)return;const L=p.getTotalLength(),speed=o.speed??520,dur=L/speed*1000,t0=performance.now()+(o.delay??0)*1000;
        p.style.strokeDasharray=L;p.style.strokeDashoffset=L;p.style.strokeLinecap='round';
        let pen=null;if(o.pen!==false){pen=document.createElementNS(NS,'circle');pen.setAttribute('r',o.penR??5);pen.setAttribute('fill',o.penColor??'#FF5A36');p.parentNode.appendChild(pen);}
        (function f(t){const u=Math.min(1,Math.max(0,(t-t0)/dur));p.style.strokeDashoffset=L*(1-u);if(pen){const q=p.getPointAtLength(L*u);pen.setAttribute('cx',q.x);pen.setAttribute('cy',q.y);pen.style.opacity=u>0&&u<1?1:0;}
          if(u<1)requestAnimationFrame(f);else if(o.fill){const f2=$$(o.fill)[0];if(f2)f2.animate([{opacity:0},{opacity:1}],{duration:350,fill:'both'});}})(performance.now());}
      // Living UI cursor: eased moves (~0.8 s), 8-frame pause, click ripple. pts=[{x,y,click:true,at:seconds}]
      function cursor(svgSel,pts,o={}){const svg=$$(svgSel)[0];if(!svg)return;const g=document.createElementNS(NS,'g');
        g.innerHTML='<path d="M0 0 L0 17 L4.5 13 L8 20.5 L11 19 L7.6 11.8 L13 11.8 Z" fill="#111" stroke="#fff" stroke-width="1.3" stroke-linejoin="round"/>';svg.appendChild(g);
        let x=pts[0].x,y=pts[0].y;g.setAttribute('transform',`translate(${x},${y})`);
        pts.slice(1).forEach(pt=>{setTimeout(()=>{const x0=x,y0=y,t0=performance.now(),D=800;(function f(t){const u=Math.min(1,(t-t0)/D),k=u<.5?4*u*u*u:1-Math.pow(-2*u+2,3)/2;
          x=x0+(pt.x-x0)*k;y=y0+(pt.y-y0)*k;g.setAttribute('transform',`translate(${x},${y})`);if(u<1)requestAnimationFrame(f);
          else if(pt.click)setTimeout(()=>{const r=document.createElementNS(NS,'circle');r.setAttribute('cx',x);r.setAttribute('cy',y);r.setAttribute('r',4);r.setAttribute('fill','none');r.setAttribute('stroke','#0A84FF');r.setAttribute('stroke-width',2);svg.insertBefore(r,g);
            r.animate([{r:4,opacity:1},{r:22,opacity:0}],{duration:520,easing:'ease-out',fill:'both'});},270);})(t0);},(pt.at??0)*1000);});}
      // HUD numbers: cycle random glyphs 6-10 frames, then settle.
      function scramble(sel,final,o={}){const e=$$(sel)[0];if(!e)return;const G='0123456789ABCDEF#%$';let n=0;
        setTimeout(()=>{const id=setInterval(()=>{n++;if(n>=(o.frames??9)){clearInterval(id);e.textContent=final;return;}e.textContent=String(final).split('').map(c=>c===' '?' ':G[Math.random()*G.length|0]).join('');},33);},(o.delay??0)*1000);}
      // HUD lock-on: brackets close in 3 steps (wide, tighter, locked) around an element's box.
      function lockOn(sel,o={}){const e=$$(sel)[0];if(!e)return;const svg=e.ownerSVGElement||e;const b=e.getBBox(),c=o.color??'#39FF88',L=10;
        const g=document.createElementNS(NS,'g');svg.appendChild(g);const pad=[26,12,4];
        const draw=p=>{const x0=b.x-p,y0=b.y-p,x1=b.x+b.width+p,y1=b.y+b.height+p;g.innerHTML=[[x0,y0,1,1],[x1,y0,-1,1],[x0,y1,1,-1],[x1,y1,-1,-1]].map(([x,y,sx,sy])=>`<path d="M${x+sx*L} ${y} L${x} ${y} L${x} ${y+sy*L}" fill="none" stroke="${c}" stroke-width="2" stroke-linecap="square"/>`).join('');};
        pad.forEach((p,i)=>setTimeout(()=>draw(p),((o.delay??0)+i*0.12)*1000));}
      // Isometric: project (x,y,z) grid units to screen; isoBox draws a 3-tone block that drops in with a bounce.
      function iso(x,y,z,s=26,ox=0,oy=0){return [ox+(x-y)*s*0.866, oy+(x+y)*s*0.5-z*s];}
      function isoBox(svgSel,o){const svg=$$(svgSel)[0];if(!svg)return null;const s=o.s??26,ox=o.ox??300,oy=o.oy??120,x=o.x,y=o.y,z=o.z??0,w=o.w??1,d=o.d??1,h=o.h??1;
        const P=(a,b,c)=>iso(a,b,c,s,ox,oy).join(','),g=document.createElementNS(NS,'g');
        const t=o.tones??['#F4F1EA','#D9D3C7','#B9B1A3'];
        g.innerHTML=`<polygon points="${P(x,y,z+h)} ${P(x+w,y,z+h)} ${P(x+w,y+d,z+h)} ${P(x,y+d,z+h)}" fill="${t[0]}"/>`+
          `<polygon points="${P(x,y+d,z)} ${P(x+w,y+d,z)} ${P(x+w,y+d,z+h)} ${P(x,y+d,z+h)}" fill="${t[1]}"/>`+
          `<polygon points="${P(x+w,y,z)} ${P(x+w,y+d,z)} ${P(x+w,y+d,z+h)} ${P(x+w,y,z+h)}" fill="${t[2]}"/>`;
        if(o.part)g.setAttribute('data-part',o.part);svg.appendChild(g);
        g.animate([{transform:'translateY(-40px)',opacity:0},{transform:'translateY(4px)',opacity:1,offset:.7},{transform:'none',opacity:1}],{duration:560,delay:(o.delay??0)*1000,easing:'ease-out',fill:'both'});return g;}
      // Keynote light sweep: the object is revealed by a soft band of light and stays lit.
      function sweep(sel,o={}){$$(sel).forEach((e,i)=>{e.animate([{clipPath:'inset(0 100% 0 0)',filter:'brightness(1.8)'},{clipPath:'inset(0 0 0 0)',filter:'brightness(1.25)',offset:.7},{clipPath:'inset(0 0 0 0)',filter:'brightness(1)'}],
        {duration:1100,delay:((o.delay??0)+i*0.15)*1000,easing:EASE.keynote,fill:'both'});});}
      // Watercolour: washes bleed in (15-25 frames) and the ink line "boils" 12x a second.
      function wash(sel,o={}){$$(sel).forEach((e,i)=>{e.setAttribute('filter','url(#wash)');e.animate([{opacity:0,transform:'scale(.97)'},{opacity:o.opacity??0.85,transform:'none'}],{duration:700,delay:((o.delay??0)+i*0.2)*1000,easing:'ease-out',fill:'both'});});}
      function boil(){const a=document.getElementById('inkNoise'),b=document.getElementById('washNoise');let k=0;setInterval(()=>{k=(k+1)%3;a&&a.setAttribute('seed',5+k);b&&b.setAttribute('seed',2+k);},83);}

      // Clickable parts: every element with data-part="Name" can be clicked to zoom into it.
      function reportParts(){
        let P=[...document.querySelectorAll('[data-part]')].map(e=>{const r=e.getBoundingClientRect();return {label:e.dataset.part,x:r.left,y:r.top,w:r.width,h:r.height};});
        // safety net: no marked parts → every short label in the drawing becomes clickable
        if(!P.length){P=[...document.querySelectorAll('#stage svg text')].map(t=>{const s=(t.textContent||'').trim(),r=t.getBoundingClientRect();
          return {label:s,x:r.left-10,y:r.top-8,w:r.width+20,h:r.height+16};}).filter(p=>p.label.length>=2&&p.label.length<=32&&!/^[\d\s.,%~≈×x+-]+$/.test(p.label)&&p.w>14&&getComputedStyle(document.body).opacity!=='0');}
        try{if(window.__extraParts)P=P.concat(window.__extraParts());}catch(e){}
        try{window.webkit.messageHandlers.notchParts.postMessage(P);}catch(e){}
      }
      document.addEventListener('DOMContentLoaded',()=>{[400,1500,4000,9000].forEach(t=>setTimeout(reportParts,t));});
      return {caption,story,loop,ease,lerp,NS,tex,grid,setGrid,tokens,softmax,matmul,T,reportParts,EASE,pop,count,grow,drawLine,cursor,scramble,lockOn,iso,isoBox,sweep,wash,boil};
    })();
    """#
}


// MARK: - Live graphics: the card runs a graphic while Claude is still writing it.
extension GraphicTemplate {
    /// Runner injected into a live card (statement-by-statement execution; see NotchLive in the JS).
    static let liveJS = ##"""
// NotchLive: runs a graphic while Claude is still writing it (Notch's own code).
// Swift calls NotchLive.feed(htmlSoFar, done) with the whole prefix each time; feeding is idempotent.
// - Markup (before <script>) is shown as it arrives, as a faint pencil "ghost" of the picture.
// - The script runs one complete top-level statement at a time, in one global scope
//   (top-level const/let/class become var so later statements see earlier names).
//   A statement that doesn't parse yet waits for more text; any runtime error stops the live run
//   and reports 'failed', so Swift falls back to the normal full render when the answer is complete.
window.NotchLive = (function () {
  let shown = '', scriptStart = -1, consumed = 0, failed = null, finished = false, ghostOn = false, statements = 0, errors = 0;
  const post = (m) => { try { window.webkit.messageHandlers.notchLive.postMessage(m); } catch (e) {} };
  const stage = () => document.getElementById('stage');
  const dropPlaceholder = () => { const p = document.querySelector('[data-notch-pending]'); if (p) { p.remove(); post({ first: statements }); } };

  function ghost(on) {
    if (on === ghostOn) return; ghostOn = on;
    document.documentElement.classList.toggle('live-ghost', on);
  }

  // ---- statement scanner: ends of complete top-level statements in src[from..] ----
  const CONT = '.?:+-*/&|,)]=<>%^!';
  function nextNonSpace(src, i) { while (i < src.length && /\s/.test(src[i])) i++; return i; }
  function scan(src, from, done) {
    const ends = []; let i = from, depth = 0; const stack = [];   // stack: '(' '[' '{' or '`' (template) / '${'
    let lastSig = '';
    while (i < src.length) {
      const c = src[i], top = stack[stack.length - 1];
      if (top === '`') {                                // inside a template literal
        if (c === '\\') { i += 2; continue; }
        if (c === '`') { stack.pop(); lastSig = '`'; i++; continue; }
        if (c === '$' && src[i + 1] === '{') { stack.push('${'); i += 2; continue; }
        i++; continue;
      }
      if (c === '/' && src[i + 1] === '/') { const n = src.indexOf('\n', i); if (n < 0) { i = src.length; break; } i = n; continue; }
      if (c === '/' && src[i + 1] === '*') { const n = src.indexOf('*/', i + 2); if (n < 0) { i = src.length; break; } i = n + 2; continue; }
      if (c === '"' || c === "'") {
        let j = i + 1; while (j < src.length && src[j] !== c) { if (src[j] === '\\') j++; if (src[j] === '\n') break; j++; }
        if (j >= src.length) { i = src.length; break; }   // string not closed yet
        i = j + 1; lastSig = c; continue;
      }
      if (c === '`') { stack.push('`'); i++; continue; }
      if (c === '(' || c === '[' || c === '{') { stack.push(c); depth++; lastSig = c; i++; continue; }
      if (c === ')' || c === ']' || c === '}') {
        const t = stack.pop();
        if (t === '${') { lastSig = '}'; i++; continue; }    // back inside the template
        depth--; lastSig = c; i++;
        if (depth === 0 && c === '}') {                 // a block ended: a statement unless the code goes on
          const k = nextNonSpace(src, i);
          if (k >= src.length) { if (done) ends.push(i); continue; }
          const rest = src.slice(k, k + 8);
          if (/^(else|catch|finally|while)\b/.test(rest) || CONT.includes(src[k]) || src[k] === '(') continue;
          ends.push(i);
        }
        continue;
      }
      if (depth === 0 && stack.length === 0) {
        if (c === ';') { ends.push(i + 1); lastSig = ';'; i++; continue; }
        if (c === '\n') {
          const k = nextNonSpace(src, i);
          if (k >= src.length) { if (done && lastSig && lastSig !== ';') ends.push(i); i++; continue; }
          if (lastSig && !CONT.includes(lastSig) && lastSig !== ';' && !CONT.includes(src[k]) &&
              !/^(else|catch|finally)\b/.test(src.slice(k, k + 8))) ends.push(i);
          i++; continue;
        }
      }
      if (!/\s/.test(c)) lastSig = c;
      i++;
    }
    if (done) { const k = nextNonSpace(src, from); const last = ends.length ? ends[ends.length - 1] : from; if (nextNonSpace(src, last) < src.length && k < src.length) ends.push(src.length); }
    return ends;
  }

  // top-level const/let/class -> var, so the next statement (run separately) still sees the name
  const LEAD = /^(\s*(?:\/\/[^\n]*\n|\/\*[\s\S]*?\*\/)?)*/;   // leading spaces and comments
  function globalize(code) {
    const lead = code.match(LEAD)[0], rest = code.slice(lead.length);
    return lead + rest
      .replace(/^(?:const|let)(\s)/, 'var$1')
      .replace(/^class\s+([A-Za-z_$][\w$]*)/, 'var $1 = class $1');
  }

  function run(code) {
    const g = globalize(code);
    try { new Function(g); } catch (e) { return 'wait'; }      // not a complete statement yet
    try { (0, eval)(g); statements++; if (statements % 2 === 0) post({ progress: statements }); return 'ok'; }
    catch (e) {
      // one bad statement (a model slip like a one-point profile) shouldn't lose the whole picture:
      // skip it and keep drawing; give up only when several go wrong
      errors = (errors || 0) + 1; console.warn('skipped statement:', e && e.message);
      if (errors <= 3) { statements++; return 'ok'; }
      failed = String(e && e.message || e); post({ failed, statements }); return 'fail';
    }
  }

  function showMarkup(markup, final) {
    // cut at the last complete tag so the browser never sees half a tag
    const cut = final ? markup : markup.slice(0, markup.lastIndexOf('>') + 1);
    if (cut.length <= shown.length && !final) return;
    if (!cut.trim()) return;
    shown = cut;
    const st = stage(); if (!st) return;
    dropPlaceholder();
    ghost(true);
    st.innerHTML = cut;                                  // the parser closes any open tags for us
  }

  function feed(html, done) {
    if (failed || finished) return { failed, finished, statements };
    const s = html.search(/<script[\s>]/i);
    if (s < 0) { showMarkup(html, done); if (done) { finished = true; ghost(false); post({ finished, statements }); } return { finished, statements }; }
    if (scriptStart < 0) {
      const gt = html.indexOf('>', s); if (gt < 0) { showMarkup(html.slice(0, s), false); return {}; }
      if (/<script[\s>]/i.test(html.slice(gt))) { /* fine: we only look at the first script */ }
      showMarkup(html.slice(0, s), true);
      scriptStart = gt + 1; consumed = scriptStart;
      // a second <script> would need full rendering; checked on done
    }
    let end = html.slice(scriptStart).search(/<\/script>/i);
    const closed = end >= 0;
    const src = closed ? html.slice(0, scriptStart + end) : html;
    const isDone = done || closed;
    for (const e of scan(src, consumed, isDone)) {
      const code = src.slice(consumed, e);
      if (!code.trim()) { consumed = e; continue; }
      dropPlaceholder();
      const r = run(code);
      if (r === 'wait') break;
      if (r === 'fail') return { failed, statements };
      consumed = e;
    }
    if (done) {
      const tail = src.slice(consumed);
      if (tail.trim()) { const r = run(tail); if (r === 'wait') { failed = 'syntax error near the end'; post({ failed, statements }); return { failed }; } if (r === 'fail') return { failed }; }
      const after = closed ? html.slice(scriptStart + end + 9) : '';
      if (/<script[\s>]/i.test(after)) { failed = 'more than one script'; post({ failed, statements }); return { failed }; }
      finished = true;
      if (!storyOn) setTimeout(() => ghost(false), 400);
      try { Kit.reportParts && [300, 1500, 4000].forEach(t => setTimeout(Kit.reportParts, t)); } catch (e) {}
      post({ finished, statements });
      try { window.dispatchEvent(new Event('notchlivedone')); } catch (e) {}
    }
    return { failed, finished, statements };
  }
  // Kit.story starts the narrated reveal: the ghost sketch hands over to the real beats.
  // Unrevealed parts stay faint through the first play, then the normal loop takes over.
  let storyOn = false;
  function storyStarted(beats) {
    storyOn = true;
    const last = Math.max(0, ...(beats || []).map(b => b.at || 0));
    setTimeout(() => ghost(false), (last + 1.2) * 1000);
  }
  const CSS = '.live-ghost #stage .reveal:not(.on),.live-ghost #stage .draw:not(.on){opacity:.26!important;stroke-dashoffset:0!important;transition:opacity .35s}';
  function install() {
    const st = document.createElement('style'); st.textContent = CSS; document.head.appendChild(st);
    if (window.Kit && Kit.story && !Kit.story.__live) { const orig = Kit.story; Kit.story = function (b, l) { storyStarted(b); return orig.apply(this, arguments); }; Kit.story.__live = true; }
    post({ ready: true });
  }
  document.readyState === 'loading' ? document.addEventListener('DOMContentLoaded', install) : install();
  // The final title (the card was created before it was known).
  function setTitle(t) {
    let el = document.getElementById('title');
    if (!el) { const fr = document.getElementById('frame'); if (!fr) return; el = document.createElement('div'); el.id = 'title'; fr.insertBefore(el, fr.firstChild); }
    if (el.textContent !== t) el.textContent = t;
  }
  return { feed, storyStarted, setTitle, scan, globalize, get state() { return { failed, finished, statements, consumed }; } };
})();

"""##
    /// Body of a live card: the sketching placeholder until the first real part arrives, plus the runner.
    static let liveBody = sketching + "<i data-notch-live hidden></i><script>" + liveJS + "</script>"
    /// three.js + Kit3D as plain script, injected into a live card once the stream shows a 3D scene.
    static let threeRaw: String = {
        let load = { (n: String, e: String) -> String in
            Bundle.main.url(forResource: n, withExtension: e).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        return load("three.min", "js") + "\n;\n" + load("kit3d", "js")
    }()
    /// KaTeX for a live card: its CSS as a <style> plus the script.
    static let mathRaw: String = {
        let load = { (n: String, e: String) -> String in
            Bundle.main.url(forResource: n, withExtension: e).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
        let css = load("katex-inline", "css")
        let data = (try? JSONSerialization.data(withJSONObject: [css])) ?? Data("[\"\"]".utf8)
        return "(function(){var s=document.createElement('style');s.textContent=" + String(decoding: data, as: UTF8.self) + "[0];document.head.appendChild(s);})();\n" + load("katex.min", "js")
    }()
}

/// Feeds the html written so far to the live card's web view. One live graphic at a time.
@MainActor final class LiveGraphic: NSObject, WKScriptMessageHandler {
    static let shared = LiveGraphic()
    /// Settings switch (defaults on): `defaults write com.feynixai.notch notch.liveGraphics -bool NO` turns it off.
    static var enabled: Bool { UserDefaults.standard.object(forKey: "notch.liveGraphics") as? Bool ?? true }
    private weak var view: WKWebView?
    private var latest = "", title = ""
    private var ready = false, doneFed = false, injected3D = false, injectedMath = false
    private(set) var failed = false, finished = false
    private var lastPush = Date.distantPast, pushedLen = -1
    private var log: Bool { ProcessInfo.processInfo.environment["NOTCH_LOG"] == "1" }
    private var t0 = Date()
    /// Called if the run breaks after the finished graphic took over the card.
    var onFailed: (() -> Void)?
    /// Called as the live graphic grows: (statements run, is it 3D).
    var onProgress: ((Int, Bool) -> Void)?

    /// A new answer's graphic started streaming.
    func begin() {
        view = nil; latest = ""; title = ""; ready = false; doneFed = false; injected3D = false; injectedMath = false
        failed = false; finished = false; pushedLen = -1; t0 = Date(); titleSent = ""
    }
    /// The live card is healthy enough to keep when the graphic is complete.
    var canAdopt: Bool { view != nil && !failed }
    func attach(_ v: WKWebView) { view = v; ready = false }
    /// Used when the model leaves the graphic's optional title out (it sometimes does): the answer's first
    /// "## " heading, else the question. A card never finishes without a heading.
    var fallbackTitle = ""
    static func titleFrom(answer: String) -> String? {
        answer.split(separator: "\n").first { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
    }
    static func titleFrom(question q: String) -> String {
        var t = q.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?.!")))
        if t.count > 60 { t = String(t.prefix(57)) + "…" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    /// The written answer arrived: its heading becomes the fallback, and fills a finished card that has none.
    func adoptAnswerHeading(_ answer: String) {
        guard let h = Self.titleFrom(answer: answer), !h.isEmpty else { return }
        fallbackTitle = h
        if doneFed && title.isEmpty { title = h; push() }
    }
    func update(_ html: String, done: Bool, title: String = "") {
        latest = html; if done { doneFed = true; self.title = title.isEmpty ? fallbackTitle : title }
        push()
    }
    private var titleSent = ""
    private func push() {
        // the title comes with the answer's last update, which can arrive after the graphic already finished drawing:
        // set it even then (it used to be dropped, leaving the card without a heading)
        if ready, let v = view, !title.isEmpty, title != titleSent, finished || failed {
            titleSent = title
            if let d = try? JSONSerialization.data(withJSONObject: [title]) { v.evaluateJavaScript("NotchLive.setTitle(" + String(decoding: d, as: UTF8.self) + "[0])") }
        }
        guard ready, let v = view, !failed, !finished else { return }
        if pushedLen == latest.count && !doneFed { return }
        if !injected3D, latest.contains("Kit3D") || latest.contains("THREE.") { injected3D = true; v.evaluateJavaScript(GraphicTemplate.threeRaw) }
        if !injectedMath, latest.contains("Kit.tex") || latest.contains("katex") { injectedMath = true; v.evaluateJavaScript(GraphicTemplate.mathRaw) }
        guard let data = try? JSONSerialization.data(withJSONObject: [latest, title]) else { return }
        pushedLen = latest.count
        if !title.isEmpty { titleSent = title }
        v.evaluateJavaScript("(function(a){ if(a[1]) NotchLive.setTitle(a[1]); NotchLive.feed(a[0], \(doneFed)); })(" + String(decoding: data, as: UTF8.self) + ")")
    }
    nonisolated func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        let body = m.body as? [String: Any] ?? [:]
        MainActor.assumeIsolated {
            guard let v = self.view, m.webView === v else { return }
            if body["ready"] as? Bool == true {
                ready = true
                if log { print("TIMING live card ready at \(String(format: "%.2f", Date().timeIntervalSince(t0)))s") }
                push()
            }
            if let f = body["failed"] as? String {
                failed = true
                if log { print("LIVE failed after \(body["statements"] ?? 0) statements: \(f)") }
                if doneFed { onFailed?() }
            }
            if body["finished"] as? Bool == true {
                finished = true
                if log { print("TIMING live graphic finished at \(String(format: "%.2f", Date().timeIntervalSince(t0)))s, \(body["statements"] ?? 0) statements") }
            }
            if let n = body["progress"] as? Int { onProgress?(n, injected3D) }
            if let n = body["first"] as? Int, log { print("TIMING live first part at \(String(format: "%.2f", Date().timeIntervalSince(t0)))s (\(n))") }
        }
    }
}

/// A transparent, view-only web view for one graphic.
struct WebGraphic: NSViewRepresentable {
    let html: String
    /// Card id + where the card sits on the overlay: clickable parts (data-part) are reported to DiagramHit.
    var id: UUID? = nil
    var origin: CGPoint = .zero

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var id: UUID?
        var origin: CGPoint = .zero
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let id, let parts = m.body as? [[String: Any]] else { return }
            let o = origin
            let frames: [(label: String, rect: CGRect)] = parts.compactMap { p in
                guard let l = p["label"] as? String, let x = p["x"] as? Double, let y = p["y"] as? Double,
                      let w = p["w"] as? Double, let h = p["h"] as? Double, w > 2, h > 2 else { return nil }
                return (l, CGRect(x: o.x + x, y: o.y + y, width: w, height: h))
            }
            Task { @MainActor in DiagramHit.frames[id] = frames }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Live card views by element id, so the overlay can talk to a card (turn a 3D model, hover a part).
    final class Weak { weak var view: WKWebView?; init(_ v: WKWebView) { view = v } }
    @MainActor static var views: [UUID: Weak] = [:]
    @MainActor static func js(_ id: UUID, _ script: String) { views[id]?.view?.evaluateJavaScript(script) }

    /// One shared web process for all of Notch's graphics (saves ~50 MB per extra graphic).
    static let pool = WKProcessPool()

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.processPool = Self.pool
        cfg.websiteDataStore = .nonPersistent()          // nothing stored on disk
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        context.coordinator.id = id
        context.coordinator.origin = origin
        if id != nil { cfg.userContentController.add(context.coordinator, name: "notchParts") }
        let live = html.contains("data-notch-live")
        if live { cfg.userContentController.add(LiveGraphic.shared, name: "notchLive") }
        let v = PassThroughWebView(frame: .zero, configuration: cfg)
        if live { LiveGraphic.shared.attach(v) }
        v.setValue(false, forKey: "drawsBackground")     // transparent over the screen
        v.allowsMagnification = false
        v.loadHTMLString(html, baseURL: nil)
        if let id { Self.views[id] = Weak(v) }
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        if context.coordinator.origin != origin {
            context.coordinator.origin = origin
            v.evaluateJavaScript("window.Kit && Kit.reportParts && Kit.reportParts()")     // card moved: re-report part positions
        }
    }

    static func dismantleNSView(_ v: WKWebView, coordinator: Coordinator) {
        v.configuration.userContentController.removeScriptMessageHandler(forName: "notchParts")
        if let id = coordinator.id { MainActor.assumeIsolated { _ = WebGraphic.views.removeValue(forKey: id) } }
        v.configuration.userContentController.removeScriptMessageHandler(forName: "notchLive")
        v.stopLoading()
        v.loadHTMLString("", baseURL: nil)               // stop timers/animations right away
    }
}

/// Never takes clicks: the user keeps using their apps under the graphic.
final class PassThroughWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
}

struct GraphicView: View {
    let el: OverlayElement
    let screen: CGSize

    var body: some View {
        let hasRect = el.rect.width >= 120 && el.rect.height >= 80
        let size = hasRect ? el.rect.size : CGSize(width: 560, height: 360)
        let origin = hasRect
            ? CGPoint(x: min(max(8, el.rect.minX), screen.width - size.width - 8),
                      y: min(max(36, el.rect.minY), screen.height - size.height - 8))
            : CGPoint(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2)
        WebGraphic(html: GraphicTemplate.page(title: el.title, body: el.html, bare: el.bare, board: el.look == "board", look: el.look),
                   id: el.bare ? nil : el.id, origin: origin)
            .id(el.id)                                   // a new version gets a fresh view (cross-fade)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topTrailing) {
                if el.refining {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Making it better…").font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 12).padding(.trailing, 84)          // left of the pin and × buttons
                    .transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(el.bare ? 0 : 0.2), radius: 24, y: 8)
            .offset(x: origin.x, y: origin.y)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}
