// pop: a small app launcher in blink's NvChad look (replaces Spotlight's cmd+space)
// pop daemon [--key cmd+space] | pop (toggle) | pop search <text> | pop calc <math> | pop shot <file.png> [text]
import AppKit
import Carbon.HIToolbox
import notify

// MARK: theme (same shades as blink's Chad)

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

enum Chad {
    static let darker = NSColor(hex: 0x080a0e), black = NSColor(hex: 0x0b0e13), black2 = NSColor(hex: 0x12151b)
    static let one2 = NSColor(hex: 0x1f222a), light = NSColor(hex: 0x262a33)
    static let fg = NSColor(hex: 0xdedede), grey = NSColor(hex: 0x72696a)
    static let green = NSColor(hex: 0xadda78), purple = NSColor(hex: 0xa8a9eb), red = NSColor(hex: 0xfd6883)

    static func mono(_ size: CGFloat, bold: Bool = false) -> NSFont {
        NSFont(name: "JetBrainsMonoNFM-" + (bold ? "Bold" : "Regular"), size: size) ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
}

// MARK: fuzzy matching

struct Match { var score: Double; var hits: [Int] }

// best way to place the query's letters, in order, inside the name; nil if they don't fit
func fuzzy(_ query: String, _ name: String) -> Match? {
    let q = Array(query.lowercased().filter { $0 != " " }), original = Array(name)
    let n = original.map { Character($0.lowercased().first.map(String.init) ?? " ") }
    if q.isEmpty { return Match(score: 0, hits: []) }
    if q.count > n.count { return nil }

    // letters that start a word are worth more, so "vsc" finds Visual Studio Code
    let bonus = original.indices.map { j -> Double in
        if j == 0 { return 12 }
        let prev = original[j - 1], c = original[j]
        if !prev.isLetter && !prev.isNumber { return 9 }
        return prev.isLowercase && c.isUppercase ? 8 : 0
    }

    // best[i][j]: top score with query letter i sitting on name letter j; from[i][j]: where letter i-1 sat
    var best = Array(repeating: Array(repeating: -Double.infinity, count: n.count), count: q.count)
    var from = Array(repeating: Array(repeating: -1, count: n.count), count: q.count)
    for i in q.indices {
        for j in n.indices where n[j] == q[i] {
            if i == 0 { best[0][j] = 1 + bonus[j] - min(Double(j) * 0.3, 3); continue }
            for k in 0..<j where best[i - 1][k] > -.infinity {
                let gap = j - k - 1
                let s = best[i - 1][k] + 1 + (gap == 0 ? max(7, bonus[j]) : bonus[j] - min(Double(gap) * 0.5, 4))
                if s > best[i][j] { best[i][j] = s; from[i][j] = k }
            }
        }
    }
    guard let end = n.indices.max(by: { best[q.count - 1][$0] < best[q.count - 1][$1] }), best[q.count - 1][end] > -.infinity else { return nil }

    var hits = [end], j = end
    for i in stride(from: q.count - 1, to: 0, by: -1) { j = from[i][j]; hits.append(j) }
    return Match(score: best[q.count - 1][end] - Double(n.count) * 0.05, hits: hits.reversed())
}

// MARK: calculator

// one function per level: sum -> product -> sign -> power -> value, so * binds tighter than + by itself
struct Calculator {
    private var s: [Character], i = 0, operators = 0

    // nil when it isn't math; `sure` is false for a lone number, which could still be an app name
    static func solve(_ text: String) -> (value: Double, sure: Bool)? {
        var t = text.lowercased()
        for (word, op) in [("multiplied by", "*"), ("divided by", "/"), ("plus", "+"), ("minus", "-"), ("times", "*"), (" of ", "*"), ("×", "*"), ("÷", "/"), ("−", "-"), ("**", "^")] {
            t = t.replacingOccurrences(of: word, with: op)
        }
        t = t.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
        t.removeAll { $0 == " " || $0 == "=" }
        guard t.count <= 200, t.contains(where: \.isNumber) || t.contains("pi") else { return nil }
        // still typing: "24+" and "2*(3+4" already show an answer
        var unfinished = false
        while let c = t.last, "+-*/^(x.".contains(c) { t.removeLast(); unfinished = true }
        var p = Calculator(s: Array(t))
        guard let v = p.sum(), p.i == p.s.count, v.isFinite else { return nil }
        return (v, p.operators > 0 || unfinished)
    }

    private init(s: [Character]) { self.s = s }
    private mutating func take(_ options: String) -> Character? {
        guard i < s.count, options.contains(s[i]) else { return nil }
        i += 1
        return s[i - 1]
    }
    private mutating func take(word: String) -> Bool {
        guard s[i...].starts(with: word) else { return false }
        i += word.count
        return true
    }

    private mutating func sum() -> Double? {
        guard var v = product()?.value else { return nil }
        while let op = take("+-") {
            guard let r = product() else { return nil }
            operators += 1
            let by = r.percent ? v * r.value : r.value      // 200 + 10% is 220
            v += op == "+" ? by : -by
        }
        return v
    }
    private mutating func product() -> (value: Double, percent: Bool)? {
        guard var v = signed() else { return nil }
        while let op = take("*/x") {
            guard let r = signed() else { return nil }
            operators += 1
            v = (op == "/" ? v.value / r.value : v.value * r.value, false)
        }
        return v
    }
    private mutating func signed() -> (value: Double, percent: Bool)? {
        if take("-") != nil { return signed().map { (-$0.value, $0.percent) } }
        return power()
    }
    private mutating func power() -> (value: Double, percent: Bool)? {
        guard let base = value() else { return nil }
        if take("^") != nil {
            guard let e = signed() else { return nil }
            operators += 1
            return (pow(base, e.value), false)
        }
        if take("%") != nil { operators += 1; return (base / 100, true) }
        return (base, false)
    }
    private mutating func value() -> Double? {
        if take("(") != nil {
            guard let v = sum() else { return nil }
            return take(")") != nil || i == s.count ? v : nil
        }
        if take(word: "sqrt") { operators += 1; return value().map { $0.squareRoot() } }
        if take(word: "pi") { return .pi }
        let start = i
        while take("0123456789.") != nil {}
        return start == i ? nil : Double(String(s[start..<i]))
    }

    static func format(_ v: Double, grouped: Bool) -> String {
        if v != 0, abs(v) >= 1e15 || abs(v) < 1e-9 { return String(format: "%.10g", v) }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = grouped
        f.maximumFractionDigits = 10
        let s = f.string(from: v as NSNumber) ?? "\(v)"
        return s == "-0" ? "0" : s
    }
}

// MARK: apps

struct AppItem { let name: String, path: String }

let hidden: Set = ["Siri AI", "Siri", "terminal-notifier"]

// background-only apps have no window to open; remembered, so each Info.plist is read once
var helpers: [String: Bool] = [:]
func isHelper(_ path: String) -> Bool {
    if let h = helpers[path] { return h }
    let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
    let h = (info?["LSBackgroundOnly"] as? NSNumber)?.boolValue ?? ((info?["LSBackgroundOnly"] as? NSString)?.boolValue ?? false)
    helpers[path] = h
    return h
}

func scanApps() -> [AppItem] {
    let fm = FileManager.default, home = NSHomeDirectory()
    var found: [String: AppItem] = [:]
    func add(_ path: String) {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if !hidden.contains(name), found[name] == nil, !isHelper(path) { found[name] = AppItem(name: name, path: path) }
    }
    func scan(_ dir: String, deep: Bool = false) {
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !f.hasPrefix(".") {
            let p = dir + "/" + f
            if f.hasSuffix(".app") { add(p) } else if deep { scan(p) }
        }
    }
    scan("/Applications", deep: true)
    scan(home + "/Applications", deep: true)
    scan("/System/Applications", deep: true)
    scan("/System/Cryptexes/App/System/Applications")
    scan("/System/Library/CoreServices/Applications")
    add("/System/Library/CoreServices/Finder.app")
    return found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

// how often you open each app; every open fades to half its weight in a week
final class Usage {
    struct Entry: Codable { var weight: Double; var at: Double }
    private var entries: [String: Entry] = [:]
    private let file = URL(fileURLWithPath: ProcessInfo.processInfo.environment["POP_USAGE"] ?? NSHomeDirectory() + "/.local/share/pop/usage.json")

    init() { if let d = try? Data(contentsOf: file) { entries = (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:] } }

    func weight(_ app: AppItem) -> Double {
        guard let e = entries[app.name] else { return 0 }
        return e.weight * pow(0.5, max(0, Date().timeIntervalSince1970 - e.at) / 604_800)
    }
    func record(_ app: AppItem) {
        entries[app.name] = Entry(weight: weight(app) + 1, at: Date().timeIntervalSince1970)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}

struct Row { let app: AppItem, hits: [Int], score: Double }

func rank(_ query: String, _ apps: [AppItem], _ usage: Usage, running: Set<String>) -> [Row] {
    apps.compactMap { app -> Row? in
        guard let m = fuzzy(query, app.name) else { return nil }
        let habit = min(log2(1 + usage.weight(app)) * 2, 8) + (running.contains(app.path) ? 0.5 : 0)
        return Row(app: app, hits: m.hits, score: m.score + habit)
    }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.app.name.lowercased() < $1.app.name.lowercased() }
}

// MARK: window

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }        // borderless windows refuse the keyboard by default
}

final class LauncherView: NSView {
    static let width: CGFloat = 620, head: CGFloat = 54, rowH: CGFloat = 40, foot: CGFloat = 28, maxRows = 8
    var onClose: () -> Void = {}, onResize: () -> Void = {}
    private let usage = Usage()
    private var apps: [AppItem] = [], running: Set<String> = [], rows: [Row] = [], icons: [String: NSImage] = [:]
    private var query = "", selected = 0, top = 0, answer: Double?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // just the search line until you type
    var height: CGFloat { query.isEmpty ? Self.head : Self.head + CGFloat(answer != nil ? 1 : max(1, min(rows.count, Self.maxRows))) * Self.rowH + Self.foot }

    func reset(_ text: String = "") {
        apps = scanApps()
        running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        query = text
        refilter()
    }

    private func refilter() {
        rows = query.isEmpty ? [] : rank(query, apps, usage, running: running)
        answer = Calculator.solve(query).flatMap { $0.sure || rows.isEmpty ? $0.value : nil }
        if answer != nil { rows = [] }
        selected = 0
        top = 0
        onResize()
        needsDisplay = true
    }

    private func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        selected = (selected + d + rows.count) % rows.count
        top = min(max(top, selected - Self.maxRows + 1), selected)
        needsDisplay = true
    }

    private func open() {
        if let answer {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Calculator.format(answer, grouped: false), forType: .string)
            onClose()
            return
        }
        guard rows.indices.contains(selected) else { return }
        let app = rows[selected].app
        usage.record(app)
        onClose()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init()) { _, err in
            if let err { print("could not open \(app.name): \(err.localizedDescription)") }
        }
    }

    override func keyDown(with e: NSEvent) {
        let ctrl = e.modifierFlags.contains(.control), cmd = e.modifierFlags.contains(.command), opt = e.modifierFlags.contains(.option)
        switch Int(e.keyCode) {
        case kVK_Escape: onClose()
        case kVK_Return, kVK_ANSI_KeypadEnter: open()
        case kVK_DownArrow: move(1)
        case kVK_UpArrow: move(-1)
        case kVK_Tab: move(e.modifierFlags.contains(.shift) ? -1 : 1)
        case kVK_Delete:
            if cmd { query = "" } else if opt { dropWord() } else if !query.isEmpty { query.removeLast() }
            refilter()
        default:
            if ctrl {
                switch e.charactersIgnoringModifiers {
                case "n", "j": move(1)
                case "p", "k": move(-1)
                case "u": query = ""; refilter()
                case "w": dropWord(); refilter()
                case "c", "[": onClose()
                default: break
                }
            } else if !cmd, let s = e.characters, let c = s.unicodeScalars.first, c.value >= 32, !(0xF700...0xF8FF).contains(c.value), !(query.isEmpty && s == " ") {
                query += s
                refilter()
            }
        }
    }

    private func dropWord() {
        while query.last == " " { query.removeLast() }
        while let c = query.last, c != " " { _ = c; query.removeLast() }
    }

    // the mouse only picks a row once it really moves, so it can't fight the keyboard
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    private func row(at e: NSEvent) -> Int? {
        let y = convert(e.locationInWindow, from: nil).y - Self.head
        guard y >= 0, y < CGFloat(Self.maxRows) * Self.rowH else { return nil }
        let i = top + Int(y / Self.rowH)
        return rows.indices.contains(i) ? i : nil
    }
    override func mouseMoved(with e: NSEvent) { if let i = row(at: e), i != selected { selected = i; needsDisplay = true } }
    override func mouseUp(with e: NSEvent) { if answer != nil { open() } else if let i = row(at: e) { selected = i; open() } }

    // your own icons: <app name in lowercase>.icns or .png in the icons folder
    private func customIcon(_ path: String) -> NSImage? {
        let dir = ProcessInfo.processInfo.environment["POP_ICONS"] ?? NSHomeDirectory() + "/.config/pop/icons"
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return ["icns", "png"].lazy.compactMap { NSImage(contentsOfFile: "\(dir)/\(name).\($0)") }.first
    }

    // macOS shows a folder when an app is flagged "custom icon" but the icon file is gone; use the app's own icon then
    private func bundleIcon(_ path: String) -> NSImage? {
        var info = [UInt8](repeating: 0, count: 32)
        guard getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0) == 32, info[8] & 0x04 != 0,
              !FileManager.default.fileExists(atPath: path + "/Icon\r"),
              let b = Bundle(path: path), let name = b.object(forInfoDictionaryKey: "CFBundleIconFile") as? String else { return nil }
        return b.image(forResource: name)
    }

    // small bitmaps instead of full icon files, which hold every size up to 1024px
    private func icon(_ path: String) -> NSImage {
        if let i = icons[path] { return i }
        let full = customIcon(path) ?? bundleIcon(path) ?? NSWorkspace.shared.icon(forFile: path)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        full.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: NSSize(width: 24, height: 24))
        small.addRepresentation(rep)
        icons[path] = small
        return small
    }

    private func fill(_ c: NSColor, _ r: NSRect) { c.setFill(); r.fill() }
    @discardableResult
    private func text(_ s: NSAttributedString, x: CGFloat, in r: NSRect, right: Bool = false) -> CGFloat {
        let z = s.size()
        s.draw(at: NSPoint(x: right ? x - z.width : x, y: r.minY + (r.height - z.height) / 2))
        return z.width
    }
    private func styled(_ s: String, _ size: CGFloat, _ color: NSColor, bold: Bool = false) -> NSMutableAttributedString {
        NSMutableAttributedString(string: s, attributes: [.font: Chad.mono(size, bold: bold), .foregroundColor: color])
    }

    override func draw(_ dirty: NSRect) {
        let w = bounds.width
        fill(Chad.darker, bounds)

        let head = NSRect(x: 0, y: 0, width: w, height: Self.head)
        fill(Chad.black2, head)
        text(styled("\u{F0349}", 20, Chad.purple), x: 18, in: head)
        let typed = query.isEmpty ? 0 : text(styled(query, 17, Chad.fg), x: 50, in: head)
        if query.isEmpty { text(styled("Open an app", 17, Chad.grey), x: 62, in: head) }
        fill(Chad.purple, NSRect(x: 51 + typed, y: head.midY - 11, width: 9, height: 22))

        if !query.isEmpty { drawResults(w) }

        Chad.light.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }

    private func drawResults(_ w: CGFloat) {
        if let answer {
            let r = NSRect(x: 0, y: Self.head, width: w, height: Self.rowH)
            fill(Chad.one2, r)
            fill(Chad.green, NSRect(x: 0, y: r.minY, width: 3, height: r.height))
            text(styled("\u{F01FC}", 20, Chad.green), x: 18, in: r)
            text(styled(Calculator.format(answer, grouped: true), 17, Chad.fg, bold: true), x: 52, in: r)
        } else if rows.isEmpty {
            text(styled("No app matches", 14, Chad.grey), x: 18, in: NSRect(x: 0, y: Self.head, width: w, height: Self.rowH))
        }
        for (slot, i) in (top..<min(top + Self.maxRows, rows.count)).enumerated() {
            let r = NSRect(x: 0, y: Self.head + CGFloat(slot) * Self.rowH, width: w, height: Self.rowH), app = rows[i].app
            if i == selected {
                fill(Chad.one2, r)
                fill(Chad.purple, NSRect(x: 0, y: r.minY, width: 3, height: r.height))
            }
            icon(app.path).draw(in: NSRect(x: 16, y: r.midY - 12, width: 24, height: 24), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let name = styled(app.name, 14, Chad.fg, bold: i == selected)
            let chars = Array(app.name)
            for h in rows[i].hits {
                let at = String(chars[..<h]).utf16.count
                name.addAttribute(.foregroundColor, value: Chad.purple, range: NSRange(location: at, length: String(chars[h]).utf16.count))
            }
            text(name, x: 52, in: r)
            if running.contains(app.path) { text(styled("\u{F444}", 11, Chad.green), x: w - 18, in: r, right: true) }
        }

        // statusline: mode block, count, action block
        let foot = NSRect(x: 0, y: bounds.height - Self.foot, width: w, height: Self.foot)
        fill(Chad.black2, foot)
        let mode = styled(answer != nil ? " CALC " : " LAUNCH ", 12, Chad.black, bold: true)
        fill(answer != nil ? Chad.green : rows.isEmpty ? Chad.red : Chad.purple, NSRect(x: 0, y: foot.minY, width: mode.size().width + 8, height: foot.height))
        let x = text(mode, x: 4, in: foot) + 20
        if answer == nil { text(styled("\(rows.count)/\(apps.count)", 12, Chad.grey), x: x, in: foot) }
        let isRunning = rows.indices.contains(selected) && running.contains(rows[selected].app.path)
        let action = styled(answer != nil ? " copy " : isRunning ? " switch " : " open ", 12, Chad.fg)
        let key = styled(" \u{F0311} ", 12, Chad.black, bold: true)
        let aw = action.size().width, kw = key.size().width
        fill(Chad.light, NSRect(x: w - aw, y: foot.minY, width: aw, height: foot.height))
        fill(Chad.green, NSRect(x: w - aw - kw, y: foot.minY, width: kw, height: foot.height))
        text(action, x: w - aw, in: foot)
        text(key, x: w - aw - kw, in: foot)
    }
}

final class Launcher: NSObject, NSWindowDelegate {
    private let view = LauncherView(frame: NSRect(x: 0, y: 0, width: LauncherView.width, height: 400))
    private let panel: Panel
    private var topY: CGFloat = 0

    override init() {
        // nonactivating: takes the keyboard while your current app stays the active one
        panel = Panel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.contentView = view
        panel.delegate = self
        view.onClose = { [weak self] in self?.panel.orderOut(nil) }
        view.onResize = { [weak self] in self?.fit() }
    }

    func toggle() {
        if panel.isVisible { panel.orderOut(nil); return }
        guard let s = NSScreen.main ?? NSScreen.screens.first else { return }
        topY = s.frame.maxY - s.frame.height * 0.22
        panel.setFrameOrigin(NSPoint(x: (s.frame.midX - LauncherView.width / 2).rounded(), y: 0))
        view.reset()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    private func fit() {
        panel.setFrame(NSRect(x: panel.frame.minX, y: (topY - view.height).rounded(), width: LauncherView.width, height: view.height), display: false)
    }

    func windowDidResignKey(_ n: Notification) { panel.orderOut(nil) }
}

// MARK: shortcut (Carbon hotkeys need no Accessibility permission)

func parseKey(_ s: String) -> (code: UInt32, mods: UInt32)? {
    let keys = ["space": kVK_Space, "return": kVK_Return, "p": kVK_ANSI_P, "d": kVK_ANSI_D]
    let mods = ["cmd": cmdKey, "ctrl": controlKey, "opt": optionKey, "shift": shiftKey]
    var parts = s.lowercased().split(separator: "+").map(String.init)
    guard let last = parts.popLast(), let code = keys[last] else { return nil }
    var m = 0
    for p in parts { guard let v = mods[p] else { return nil }; m |= v }
    return (UInt32(code), UInt32(m))
}

// MARK: main

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let channel = "dev.whyyor.pop.toggle"

switch args.first {
case nil, "toggle":
    notify_post(channel)

case "search":
    let q = args.dropFirst().joined(separator: " ")
    for r in rank(q, scanApps(), Usage(), running: []).prefix(8) { print(String(format: "%6.2f  %@", r.score, r.app.name)) }

case "calc":
    guard let r = Calculator.solve(args.dropFirst().joined(separator: " ")) else { print("not math"); exit(1) }
    print(Calculator.format(r.value, grouped: false))

case "shot" where args.count > 1:
    let v = LauncherView(frame: NSRect(x: 0, y: 0, width: LauncherView.width, height: 400))
    v.reset(args.dropFirst(2).joined(separator: " "))
    v.setFrameSize(NSSize(width: LauncherView.width, height: v.height))
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))

case "daemon":
    let combo = args.firstIndex(of: "--key").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "cmd+space"
    guard let key = parseKey(combo) else { print("unknown key: \(combo)"); exit(1) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let launcher = Launcher()
    var token: Int32 = 0
    notify_register_dispatch(channel, &token, .main) { _ in launcher.toggle() }

    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in notify_post(channel); return noErr }, 1, &spec, nil, nil)
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(key.code, key.mods, EventHotKeyID(signature: 0x504F_5021, id: 1), GetApplicationEventTarget(), 0, &ref)
    print(status == noErr ? "ready on \(combo)" : "could not take \(combo) (error \(status))")
    app.run()

default:
    print("usage: pop [toggle] | daemon [--key cmd+space] | search <text> | calc <math> | shot <file.png> [text]")
    exit(1)
}
