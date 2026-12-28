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
    static let yellow = NSColor(hex: 0xf9cc6c), orange = NSColor(hex: 0xf38d70), cyan = NSColor(hex: 0x85dacc)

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

    func weight(_ key: String) -> Double {
        guard let e = entries[key] else { return 0 }
        return e.weight * pow(0.5, max(0, Date().timeIntervalSince1970 - e.at) / 604_800)
    }
    func record(_ key: String) {
        entries[key] = Entry(weight: weight(key) + 1, at: Date().timeIntervalSince1970)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}

struct Ranked { let app: AppItem, hits: [Int], score: Double }

func rank(_ query: String, _ apps: [AppItem], _ usage: Usage, running: Set<String>) -> [Ranked] {
    apps.compactMap { app -> Ranked? in
        guard let m = fuzzy(query, app.name) else { return nil }
        let habit = min(log2(1 + usage.weight(app.name)) * 2, 8) + (running.contains(app.path) ? 0.5 : 0)
        return Ranked(app: app, hits: m.hits, score: m.score + habit)
    }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.app.name.lowercased() < $1.app.name.lowercased() }
}

// MARK: unit conversion

enum Units {
    private static let kinds: [[String: Double]] = [
        ["mm": 0.001, "cm": 0.01, "m": 1, "meter": 1, "metre": 1, "km": 1000, "kilometer": 1000, "kilometre": 1000, "in": 0.0254, "inch": 0.0254, "inches": 0.0254,
         "ft": 0.3048, "foot": 0.3048, "feet": 0.3048, "yd": 0.9144, "yard": 0.9144, "mi": 1609.344, "mile": 1609.344],
        ["mg": 1e-6, "g": 0.001, "gram": 0.001, "kg": 1, "kilo": 1, "kilogram": 1, "tonne": 1000, "oz": 0.028349523125, "ounce": 0.028349523125,
         "lb": 0.45359237, "lbs": 0.45359237, "pound": 0.45359237, "stone": 6.35029318],
        ["ml": 0.001, "l": 1, "liter": 1, "litre": 1, "tsp": 0.00492892159375, "tbsp": 0.01478676478125, "cup": 0.2365882365, "pint": 0.473176473, "gal": 3.785411784, "gallon": 3.785411784],
        ["m/s": 1, "km/h": 1 / 3.6, "kmh": 1 / 3.6, "kph": 1 / 3.6, "mph": 0.44704, "knot": 1852 / 3600],
        ["ms": 0.001, "s": 1, "sec": 1, "second": 1, "min": 60, "minute": 60, "h": 3600, "hr": 3600, "hour": 3600, "day": 86400, "week": 604_800],
        ["bit": 0.125, "b": 1, "byte": 1, "kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12, "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776,
         "kbit": 125, "mbit": 125_000, "gbit": 125_000_000],
        ["sqm": 1, "sqft": 0.09290304, "acre": 4046.8564224, "hectare": 10_000, "sqkm": 1e6],
    ]
    private static let degrees = ["c": "c", "celsius": "c", "f": "f", "fahrenheit": "f", "k": "k", "kelvin": "k"]

    private static func factor(_ unit: String, in kind: [String: Double]) -> Double? { kind[unit] ?? (unit.hasSuffix("s") ? kind[String(unit.dropLast())] : nil) }

    // "5 miles in km": the last in/to splits it, so "5 in in cm" works
    static func convert(_ text: String) -> (value: Double, unit: String)? {
        let t = text.lowercased().replacingOccurrences(of: "°", with: "")
        guard let split = [" in ", " to "].compactMap({ t.range(of: $0, options: .backwards) }).max(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let left = t[..<split.lowerBound].trimmingCharacters(in: .whitespaces), to = t[split.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let end = left.range(of: #"^-?[\d.,]+"#, options: .regularExpression)?.upperBound,
              let n = Double(left[..<end].replacingOccurrences(of: ",", with: "")) else { return nil }
        let from = left[end...].trimmingCharacters(in: .whitespaces)

        if let a = degrees[from], let b = degrees[to] {
            let c = a == "f" ? (n - 32) / 1.8 : a == "k" ? n - 273.15 : n
            return (tidy(b == "f" ? c * 1.8 + 32 : b == "k" ? c + 273.15 : c), b == "k" ? "K" : "°" + b.uppercased())
        }
        for kind in kinds { if let a = factor(from, in: kind), let b = factor(to, in: kind) { return (tidy(n * a / b), to) } }
        return nil
    }
    private static func tidy(_ v: Double) -> Double { Double(String(format: "%.8g", v)) ?? v }
}

// MARK: settings

// ~/.config/pop/config.json (or POP_CONFIG); read again every time pop opens
struct Config: Decodable {
    var projects: [String]?, openProject: [String]?, links: [String: [String]]?

    static func load() -> Config {
        let path = ProcessInfo.processInfo.environment["POP_CONFIG"] ?? NSHomeDirectory() + "/.config/pop/config.json"
        guard let d = FileManager.default.contents(atPath: path) else { return Config() }
        do { return try JSONDecoder().decode(Config.self, from: d) } catch { print("config ignored: \(error)"); return Config() }
    }
    var projectFolders: [String] { (projects ?? ["~/Projects"]).map { ($0 as NSString).expandingTildeInPath } }
    var projectCommand: [String] { openProject ?? ["/usr/bin/open", "-a", "Terminal", "{dir}"] }
    var quicklinks: [String: [String]] { links ?? ["gh": ["GitHub", "https://github.com/search?q={q}"], "g": ["Google", "https://www.google.com/search?q={q}"], "yt": ["YouTube", "https://www.youtube.com/results?search_query={q}"]] }
}

// MARK: clipboard history (memory only; gone when pop quits)

final class Clipboard {
    struct Item { let text: String, at: Date }
    private(set) var items: [Item] = []
    private var seen = NSPasteboard.general.changeCount, timer: Timer?

    // password managers mark what shouldn't be kept
    private static let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"].map { NSPasteboard.PasteboardType(rawValue: $0) }

    func watch() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in self?.check() }
        timer?.tolerance = 0.3
    }
    func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != seen else { return }
        seen = pb.changeCount
        guard let types = pb.types, !types.contains(where: Self.skip.contains), let s = pb.string(forType: .string) else { return }
        add(s)
    }
    func add(_ s: String) {
        guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, s.utf8.count <= 200_000 else { return }
        items.removeAll { $0.text == s }
        items.insert(Item(text: s, at: Date()), at: 0)
        var bytes = 0
        items = Array(items.prefix(200).prefix { bytes += $0.text.utf8.count; return bytes <= 4_000_000 })
    }
    func remove(_ s: String) { items.removeAll { $0.text == s } }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: listening ports

struct Port { let number: Int, pid: pid_t, name: String, folder: String }

func listeningPorts() -> [Port] {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    p.arguments = ["-nP", "+c", "0", "-a", "-u", String(getuid()), "-iTCP", "-sTCP:LISTEN", "-Fpcn"]
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return [] }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()

    var found: [String: Port] = [:], pid: pid_t = 0, name = ""
    for line in text.split(separator: "\n") {
        let v = line.dropFirst()
        switch line.first {
        case "p": pid = pid_t(v) ?? 0
        case "c": name = v.replacingOccurrences(of: "\\x20", with: " ")
        case "n": if pid > 0, let n = v.split(separator: ":").last.flatMap({ Int($0) }) { found["\(pid):\(n)"] = Port(number: n, pid: pid, name: name, folder: folder(of: pid)) }
        default: break
        }
    }
    return found.values.sorted { ($0.number, $0.pid) < ($1.number, $1.pid) }
}

// the folder a program was started in, which tells one "node" from another
func folder(of pid: pid_t) -> String {
    var info = proc_vnodepathinfo()
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0 else { return "" }
    let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    return path == "/" ? "" : (path as NSString).abbreviatingWithTildeInPath
}

// MARK: rows (every feature fills the same list)

struct Row {
    var title: String, detail = "", hits: [Int] = []
    var glyph = "", color = Chad.purple, iconPath: String?
    var dot = false, big = false
    var verb = "open", confirm = false, keepOpen = false
    var clip: String?
    var run: () -> Void
}

struct Page { var mode = "LAUNCH", color = Chad.purple, rows: [Row] = [], total: Int?, empty = "No app matches" }

// MARK: window

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }        // borderless windows refuse the keyboard by default
}

final class LauncherView: NSView {
    static let width: CGFloat = 620, head: CGFloat = 54, rowH: CGFloat = 40, foot: CGFloat = 28, maxRows = 8
    var onClose: () -> Void = {}, onResize: () -> Void = {}
    private let usage = Usage()
    let clipboard = Clipboard()
    private var apps: [AppItem] = [], running: Set<String> = [], icons: [String: NSImage] = [:], config = Config()
    private var ports: [Port]?, loadingPorts = false, asked: Set<pid_t> = []
    private var query = "", page = Page(), selected = 0, top = 0, armed = false
    private var rows: [Row] { page.rows }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // just the search line until you type
    var height: CGFloat { query.isEmpty ? Self.head : Self.head + CGFloat(max(1, min(rows.count, Self.maxRows))) * Self.rowH + Self.foot }

    func reset(_ text: String = "") {
        apps = scanApps()
        config = Config.load()
        ports = nil
        asked = []
        clipboard.check()
        running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        query = text
        refilter()
    }

    private func refilter(keepPlace: Bool = false) {
        page = results()
        selected = keepPlace ? min(selected, max(0, rows.count - 1)) : 0
        top = keepPlace ? min(top, selected) : 0
        armed = false
        onResize()
        needsDisplay = true
    }

    // the first word picks the feature; everything else is math, units or an app
    private func results() -> Page {
        let word = String(query.prefix { $0 != " " }).lowercased(), rest = query.dropFirst(word.count).trimmingCharacters(in: .whitespaces), spaced = query.contains(" ")
        switch word {
        case "": return Page()
        case "?": return help()
        case "clip": return clips(rest)
        case "port", "ports": return portList(rest)
        case "proj": return projects(rest)
        case "p" where spaced: return projects(rest)
        default: break
        }
        if spaced, let link = config.quicklinks[word], link.count == 2 { return Page(mode: "WEB", color: Chad.cyan, rows: [linkRow(link, rest)]) }

        if let c = Units.convert(query) { return answer(Calculator.format(c.value, grouped: true) + " " + c.unit, copy: Calculator.format(c.value, grouped: false)) }
        let found = rank(query, apps, usage, running: running)
        if let m = Calculator.solve(query), m.sure || found.isEmpty { return answer(Calculator.format(m.value, grouped: true), copy: Calculator.format(m.value, grouped: false)) }
        return Page(rows: found.map(appRow), total: apps.count)
    }

    private func answer(_ shown: String, copy: String) -> Page {
        Page(mode: "CALC", color: Chad.green, rows: [Row(title: shown, glyph: "\u{F01FC}", color: Chad.green, big: true, verb: "copy") { Clipboard.copy(copy) }])
    }

    private func appRow(_ r: Ranked) -> Row {
        let app = r.app, isRunning = running.contains(app.path)
        return Row(title: app.name, hits: r.hits, iconPath: app.path, dot: isRunning, verb: isRunning ? "switch" : "open") { [usage] in
            usage.record(app.name)
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init()) { _, err in
                if let err { print("could not open \(app.name): \(err.localizedDescription)") }
            }
        }
    }

    private func linkRow(_ link: [String], _ text: String) -> Row {
        let q = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let home = link[1].range(of: #"^\w+://[^/]+"#, options: .regularExpression).map { String(link[1][$0]) } ?? link[1]
        return Row(title: text.isEmpty ? "Open \(link[0])" : "\(link[0]): \(text)", glyph: "\u{F059F}", color: Chad.cyan) {
            if let u = URL(string: text.isEmpty ? home : link[1].replacingOccurrences(of: "{q}", with: q)) { NSWorkspace.shared.open(u) }
        }
    }

    private func clips(_ filter: String) -> Page {
        let found = clipboard.items.filter { filter.isEmpty || $0.text.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let rows = found.map { item in
            Row(title: item.text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " "), detail: age(item.at), glyph: "\u{F0147}", color: Chad.yellow, verb: "copy", clip: item.text) { Clipboard.copy(item.text) }
        }
        return Page(mode: "CLIP", color: Chad.yellow, rows: rows, total: clipboard.items.count, empty: clipboard.items.isEmpty ? "Nothing copied yet" : "No match")
    }
    private func age(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86400 ? "\(s / 3600)h" : "\(s / 86400)d"
    }

    private func portList(_ filter: String) -> Page {
        if ports == nil { loadPorts() }
        let found = (ports ?? []).filter { filter.isEmpty || String($0.number).hasPrefix(filter) || $0.name.lowercased().contains(filter.lowercased()) }
        let rows = found.map { p in
            Row(title: "\(p.number)  \(p.name)", detail: p.folder, glyph: "\u{F0318}", color: Chad.orange, verb: asked.contains(p.pid) ? "force stop" : "stop", confirm: true, keepOpen: true) { [weak self] in self?.stop(p) }
        }
        return Page(mode: "PORTS", color: Chad.orange, rows: rows, total: ports?.count, empty: ports == nil ? "Looking…" : filter.isEmpty ? "Nothing is listening" : "Nothing is listening on \(filter)")
    }
    private func loadPorts() {
        guard !loadingPorts else { return }
        loadingPorts = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = listeningPorts()
            DispatchQueue.main.async {
                self.loadingPorts = false
                self.ports = list
                if self.page.mode == "PORTS" { self.refilter(keepPlace: true) }
            }
        }
    }
    // asks nicely first (SIGTERM); a second stop on the same program forces it
    private func stop(_ p: Port) {
        kill(p.pid, asked.insert(p.pid).inserted ? SIGTERM : SIGKILL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.loadPorts() }
    }

    private func projects(_ filter: String) -> Page {
        let fm = FileManager.default
        let all = config.projectFolders.flatMap { dir in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.map { (name: $0, path: dir + "/" + $0) } }
            .filter { var d: ObjCBool = false; return fm.fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue }
        let found = all.compactMap { p in fuzzy(filter, p.name).map { (p: p, hits: $0.hits, score: $0.score + min(log2(1 + usage.weight("project:" + p.name)) * 2, 8)) } }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.p.name.lowercased() < $1.p.name.lowercased() }
        let command = config.projectCommand
        let rows = found.map { f in
            Row(title: f.p.name, detail: ((f.p.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath, hits: f.hits, glyph: "\u{F024B}", color: Chad.purple) { [usage] in
                usage.record("project:" + f.p.name)
                let run = Process()
                run.executableURL = URL(fileURLWithPath: (command[0] as NSString).expandingTildeInPath)
                run.arguments = command.dropFirst().map { $0.replacingOccurrences(of: "{dir}", with: f.p.path) }
                do { try run.run() } catch { print("could not open \(f.p.name): \(error.localizedDescription)") }
            }
        }
        return Page(mode: "PROJECTS", rows: rows, total: all.count, empty: all.isEmpty ? "No projects found" : "No project matches")
    }

    private func help() -> Page {
        let modes = [("clip ", "clip", "Clipboard history", "\u{F0147}", Chad.yellow), ("p ", "p name", "Open a project", "\u{F024B}", Chad.purple),
                     ("port ", "port 3000", "See and stop what uses a port", "\u{F0318}", Chad.orange), ("", "24 plus 4", "Calculator", "\u{F01FC}", Chad.green),
                     ("", "5 miles in km", "Unit conversion", "\u{F01FC}", Chad.green)]
        let links = config.quicklinks.sorted { $0.key < $1.key }.filter { $0.value.count == 2 }.map { ($0.key + " ", $0.key + " text", "Search " + $0.value[0], "\u{F059F}", Chad.cyan) }
        return Page(mode: "HELP", rows: (modes + links).map { m in
            Row(title: m.1, detail: m.2, glyph: m.3, color: m.4, verb: "try", keepOpen: true) { [weak self] in
                self?.query = m.0.isEmpty ? m.1 : m.0
                self?.refilter()
            }
        }, total: nil)
    }

    private func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        select((selected + d + rows.count) % rows.count)
    }
    private func select(_ i: Int) {
        selected = i
        armed = false
        top = min(max(top, selected - Self.maxRows + 1), selected)
        needsDisplay = true
    }

    private func open() {
        guard rows.indices.contains(selected) else { return }
        let row = rows[selected]
        if row.confirm && !armed { armed = true; needsDisplay = true; return }
        armed = false
        if !row.keepOpen { onClose() }
        row.run()
        needsDisplay = true
    }

    private func forgetClip() {
        guard rows.indices.contains(selected), let c = rows[selected].clip else { return }
        clipboard.remove(c)
        refilter(keepPlace: true)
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
                case "x": forgetClip()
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
    override func mouseMoved(with e: NSEvent) { if let i = row(at: e), i != selected { select(i) } }
    override func mouseUp(with e: NSEvent) { if let i = row(at: e) { if i != selected { select(i) }; open() } }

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
        if query.isEmpty { text(styled("Open an app, or ? for more", 17, Chad.grey), x: 62, in: head) }
        fill(Chad.purple, NSRect(x: 51 + typed, y: head.midY - 11, width: 9, height: 22))

        if !query.isEmpty { drawResults(w) }

        Chad.light.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }

    private func drawResults(_ w: CGFloat) {
        if rows.isEmpty { text(styled(page.empty, 14, Chad.grey), x: 18, in: NSRect(x: 0, y: Self.head, width: w, height: Self.rowH)) }
        for (slot, i) in (top..<min(top + Self.maxRows, rows.count)).enumerated() {
            let r = NSRect(x: 0, y: Self.head + CGFloat(slot) * Self.rowH, width: w, height: Self.rowH), row = rows[i]
            if i == selected {
                fill(Chad.one2, r)
                fill(row.color, NSRect(x: 0, y: r.minY, width: 3, height: r.height))
            }
            if let path = row.iconPath {
                icon(path).draw(in: NSRect(x: 16, y: r.midY - 12, width: 24, height: 24), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else { text(styled(row.glyph, 20, row.color), x: 18, in: r) }

            var end = w - 18
            if row.dot { end -= text(styled("\u{F444}", 11, Chad.green), x: end, in: r, right: true) + 10 }
            if !row.detail.isEmpty {
                let d = styled(row.detail, 12, Chad.grey), dw = min(d.size().width, w * 0.45)
                fit(d, NSRect(x: end - dw, y: r.minY, width: dw + 1, height: r.height), .byTruncatingHead)
                end -= dw + 14
            }
            let name = styled(row.title, row.big ? 17 : 14, Chad.fg, bold: i == selected)
            let chars = Array(row.title)
            for h in row.hits {
                let at = String(chars[..<h]).utf16.count
                name.addAttribute(.foregroundColor, value: Chad.purple, range: NSRange(location: at, length: String(chars[h]).utf16.count))
            }
            fit(name, NSRect(x: 52, y: r.minY, width: end - 52, height: r.height), .byTruncatingTail)
        }

        // statusline: mode block, count, action block
        let foot = NSRect(x: 0, y: bounds.height - Self.foot, width: w, height: Self.foot)
        fill(Chad.black2, foot)
        let mode = styled(" \(page.mode) ", 12, Chad.black, bold: true)
        fill(rows.isEmpty ? Chad.red : page.color, NSRect(x: 0, y: foot.minY, width: mode.size().width + 8, height: foot.height))
        let x = text(mode, x: 4, in: foot) + 20
        if let total = page.total { text(styled("\(rows.count)/\(total)" + (page.mode == "CLIP" && !rows.isEmpty ? "   ctrl-x forget" : ""), 12, Chad.grey), x: x, in: foot) }
        guard rows.indices.contains(selected) else { return }
        let action = styled(armed ? " again to \(rows[selected].verb) " : " \(rows[selected].verb) ", 12, Chad.fg)
        let key = styled(" \u{F0311} ", 12, Chad.black, bold: true)
        let aw = action.size().width, kw = key.size().width
        fill(Chad.light, NSRect(x: w - aw, y: foot.minY, width: aw, height: foot.height))
        fill(armed ? Chad.red : Chad.green, NSRect(x: w - aw - kw, y: foot.minY, width: kw, height: foot.height))
        text(action, x: w - aw, in: foot)
        text(key, x: w - aw - kw, in: foot)
    }

    // one line that ends in … when it's too long
    private func fit(_ s: NSMutableAttributedString, _ r: NSRect, _ mode: NSLineBreakMode) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = mode
        s.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: s.length))
        let h = s.size().height
        s.draw(with: NSRect(x: r.minX, y: r.minY + (r.height - h) / 2, width: r.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
        view.clipboard.watch()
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
    let q = args.dropFirst().joined(separator: " ")
    if let c = Units.convert(q) { print(Calculator.format(c.value, grouped: false), c.unit); break }
    guard let r = Calculator.solve(q) else { print("not math"); exit(1) }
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
