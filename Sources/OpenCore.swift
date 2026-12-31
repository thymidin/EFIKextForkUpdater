import Foundation

// Mise à jour d'OpenCore et de config.plist.
//
// Règle : ocvalidate, l'outil officiel livré avec chaque version d'OpenCore, est le seul juge.
//  - seules les clés qu'il dit manquantes sont ajoutées, seules celles qu'il dit inconnues sont enlevées ;
//  - une clé ajoutée reçoit la valeur qu'OpenCore utilise déjà quand elle manque (« Failsafe » dans sa documentation) ;
//  - le reste du fichier garde son texte d'origine, au caractère près ;
//  - au moindre doute, rien n'est installé.

// MARK: - config.plist, en gardant son texte

/// Une valeur à écrire dans un plist.
indirect enum PlistValue: Equatable {
    case dict([(String, PlistValue)]), array([PlistValue]), leaf(tag: String, text: String)

    static func == (a: PlistValue, b: PlistValue) -> Bool { a.render("") == b.render("") }
    static func bool(_ on: Bool) -> PlistValue { .leaf(tag: on ? "true" : "false", text: "") }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// `indent` : les blancs au début de la ligne où la valeur est écrite.
    func render(_ indent: String) -> String {
        switch self {
        case .leaf(let tag, _) where tag == "true" || tag == "false": return "<\(tag)/>"
        case .leaf(let tag, let text): return "<\(tag)>\(text)</\(tag)>"
        case .dict(let entries) where entries.isEmpty: return "<dict/>"
        case .array(let items) where items.isEmpty: return "<array/>"
        case .dict(let entries):
            return "<dict>\n" + entries.map { "\(indent)\t<key>\(PlistValue.escape($0.0))</key>\n\(indent)\t\($0.1.render(indent + "\t"))\n" }.joined() + indent + "</dict>"
        case .array(let items):
            return "<array>\n" + items.map { "\(indent)\t\($0.render(indent + "\t"))\n" }.joined() + indent + "</array>"
        }
    }

    /// Pour l'affichage.
    var summary: String {
        switch self {
        case .leaf(let tag, _) where tag == "true" || tag == "false": return tag
        case .leaf(_, let text): return text.isEmpty ? L("vide", "empty") : text
        case .dict(let entries): return "{\(entries.count)}"
        case .array(let items): return "[\(items.count)]"
        }
    }
    /// Faux, 0 ou vide : la perdre ne change rien.
    var isNeutral: Bool {
        switch self {
        case .leaf("false", _): return true
        case .leaf("true", _): return false
        case .leaf(_, let text): return ["", "0"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .dict(let entries): return entries.allSatisfy { $0.1.isNeutral }
        case .array(let items): return items.isEmpty
        }
    }
}

/// Un plist XML dont on connaît la place exacte de chaque élément.
struct PlistText {
    final class Node {
        struct Entry { var key: String; var keyStart: Int; var node: Node }
        var tag = "", text = "", start = 0, end = 0
        var entries: [Entry] = [], items: [Node] = []
        subscript(_ key: String) -> Node? { entries.first { $0.key == key }?.node }
        var value: PlistValue {
            switch tag {
            case "dict": return .dict(entries.map { ($0.key, $0.node.value) })
            case "array": return .array(items.map(\.value))
            default: return .leaf(tag: tag, text: text)
            }
        }
    }

    let bytes: [UInt8]
    let root: Node

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        var parser = Parser(bytes: bytes)
        root = try parser.document()
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0
        init(bytes: [UInt8]) { self.bytes = bytes }

        func fail(_ why: String) -> Problem {
            let line = bytes.prefix(at).filter { $0 == 10 }.count + 1
            return Problem(L("config.plist illisible, ligne \(line) (\(why)).", "Unreadable config.plist, line \(line) (\(why))."))
        }
        func starts(_ s: String, at i: Int) -> Bool {
            let u = Array(s.utf8)
            return i + u.count <= bytes.count && Array(bytes[i..<(i + u.count)]) == u
        }
        func find(_ s: String, from i: Int) -> Int? {
            let first = s.utf8.first!
            var i = i
            while i < bytes.count { if bytes[i] == first, starts(s, at: i) { return i }; i += 1 }
            return nil
        }
        mutating func skip() throws {
            while at < bytes.count {
                if [32, 9, 10, 13].contains(bytes[at]) { at += 1 }
                else if starts("<!--", at: at) {
                    guard let close = find("-->", from: at) else { throw fail("commentaire") }
                    at = close + 3
                } else { return }
            }
        }
        /// Lit une balise : nom, fermante, vide.
        mutating func tag() throws -> (name: String, closing: Bool, empty: Bool) {
            guard at < bytes.count, bytes[at] == 60, let close = find(">", from: at) else { throw fail("balise") }
            var inside = String(decoding: bytes[(at + 1)..<close], as: UTF8.self)
            at = close + 1
            let closing = inside.hasPrefix("/"), empty = inside.hasSuffix("/")
            if closing { inside.removeFirst() }
            if empty { inside.removeLast() }
            return (inside.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "", closing, empty)
        }
        mutating func content(_ name: String) throws -> String {
            guard let close = find("<", from: at) else { throw fail(name) }
            let text = String(decoding: bytes[at..<close], as: UTF8.self)
            at = close
            let end = try tag()
            guard end.closing, end.name == name else { throw fail(name) }
            return text
        }
        mutating func value() throws -> Node {
            try skip()
            let node = Node()
            node.start = at
            let open = try tag()
            guard !open.closing else { throw fail(open.name) }
            node.tag = open.name
            switch open.name {
            case "dict":
                if open.empty { break }
                while true {
                    try skip()
                    if starts("</", at: at) { guard try tag().name == "dict" else { throw fail("dict") }; break }
                    let keyStart = at
                    let key = try tag()
                    guard key.name == "key", !key.closing else { throw fail("key") }
                    let raw = key.empty ? "" : try content("key")
                    let name = raw.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                        .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
                    guard node[name] == nil else { throw fail(L("clé en double : \(name)", "duplicate key: \(name)")) }
                    node.entries.append(.init(key: name, keyStart: keyStart, node: try value()))
                }
            case "array":
                if open.empty { break }
                while true {
                    try skip()
                    if starts("</", at: at) { guard try tag().name == "array" else { throw fail("array") }; break }
                    node.items.append(try value())
                }
            case "true", "false":
                if !open.empty { _ = try content(open.name) }
            case "string", "data", "integer", "real", "date":
                if !open.empty { node.text = try content(open.name) }
            default: throw fail(open.name)
            }
            node.end = at
            return node
        }
        mutating func document() throws -> Node {
            guard !starts("bplist", at: 0) else {
                throw Problem(L("config.plist est au format binaire : enregistre-le en XML.", "config.plist is binary: save it as XML."))
            }
            guard let open = find("<plist", from: 0) else { throw fail("plist") }
            at = open
            _ = try tag()
            let root = try value()
            guard root.tag == "dict" else { throw fail("dict") }
            try skip()
            guard try tag().name == "plist" else { throw fail("plist") }
            return root
        }
    }

    struct Edit { var range: Range<Int>; var text: String }

    /// Les blancs qui précèdent un élément sur sa ligne.
    func indent(of position: Int) -> String {
        var i = position
        while i > 0, bytes[i - 1] == 32 || bytes[i - 1] == 9 { i -= 1 }
        return i == 0 || bytes[i - 1] == 10 ? String(decoding: bytes[i..<position], as: UTF8.self) : "\t"
    }

    func applying(_ edits: [Edit]) -> Data {
        var out: [UInt8] = [], at = 0
        let ordered = edits.enumerated().sorted {
            ($0.element.range.lowerBound, $0.element.range.isEmpty ? 0 : 1, $0.offset) < ($1.element.range.lowerBound, $1.element.range.isEmpty ? 0 : 1, $1.offset)
        }
        for (_, edit) in ordered {
            precondition(edit.range.lowerBound >= at, "modifications qui se chevauchent")
            out += bytes[at..<edit.range.lowerBound]
            out += Array(edit.text.utf8)
            at = edit.range.upperBound
        }
        return Data(out + bytes[at...])
    }

    /// Ajoute des clés à un dictionnaire, à leur place alphabétique quand il est trié.
    func adding(_ new: [(String, PlistValue)], to dict: Node) -> [Edit] {
        guard let first = dict.entries.first else {
            return [Edit(range: dict.start..<dict.end, text: PlistValue.dict(new).render(indent(of: dict.start)))]
        }
        let keys = dict.entries.map(\.key), sorted = zip(keys, keys.dropFirst()).allSatisfy { $0.lowercased() <= $1.lowercased() }
        let space = indent(of: first.keyStart)
        return new.sorted { $0.0 < $1.0 }.map { key, value in
            let text = "<key>\(PlistValue.escape(key))</key>\n\(space)\(value.render(space))"
            if sorted, let next = dict.entries.first(where: { $0.key.lowercased() > key.lowercased() }) {
                return Edit(range: next.keyStart..<next.keyStart, text: text + "\n" + space)
            }
            let end = dict.entries.last!.node.end
            return Edit(range: end..<end, text: "\n" + space + text)
        }
    }

    func removing(_ entry: Node.Entry) -> Edit {
        var end = entry.node.end
        while end < bytes.count, [32, 9, 10, 13].contains(bytes[end]) { end += 1 }
        // Devant la fermeture du dictionnaire, son retrait est gardé.
        if bytes[end] == 60, bytes[end + 1] == 47 {
            var start = entry.keyStart
            while start > 0, [32, 9, 10, 13].contains(bytes[start - 1]) { start -= 1 }
            return Edit(range: start..<entry.node.end, text: "")
        }
        return Edit(range: entry.keyStart..<end, text: "")
    }
}

// MARK: - Documentation d'OpenCore

/// Configuration.tex : type, valeur neutre et description de chaque réglage.
struct OCManual {
    struct Setting { var type: String; var failsafe: String; var help: String }
    private var settings: [String: Setting] = [:]

    init(_ tex: String) {
        let lines = tex.components(separatedBy: "\n")
        func inside(_ line: String, _ command: String) -> String? {
            guard line.hasPrefix("\\\(command){"), let end = line.firstIndex(of: "}") else { return nil }
            return String(line[line.index(line.startIndex, offsetBy: command.count + 2)..<end])
        }
        var section = "", part = ""
        for (i, raw) in lines.enumerated() {
            if let name = inside(raw, "section") { section = name; part = ""; continue }
            if let name = inside(raw, "subsection") { part = name; continue }
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\\texttt{"), line.hasSuffix("}\\\\"), i + 2 < lines.count, lines[i + 1].contains("\\textbf{Type}") else { continue }
            let key = String(line.dropFirst(8).dropLast(3))
            var type = "", failsafe = "", help = ""
            for next in lines[(i + 1)..<min(i + 14, lines.count)] {
                let text = next.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("\\textbf{Type}") { type = OCManual.plain(text) }
                else if text.hasPrefix("\\textbf{Failsafe}") { failsafe = OCManual.plain(text) }
                else if text.hasPrefix("\\textbf{Description}") { help = OCManual.plain(text) }
                else if !help.isEmpty { if text.isEmpty { break }; help += " " + OCManual.plain(text) }
            }
            settings["\(section)|\(part)|\(key)"] = Setting(type: type, failsafe: failsafe, help: help)
        }
    }

    private static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: #"^\\textbf\{\w+\}:\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\(texttt|textbf|textit|emph)\{([^}]*)\}"#, with: "$2", options: .regularExpression)
            .replacingOccurrences(of: #"\\\\$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\href\{[^}]*\}\{([^}]*)\}"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// `path` : le chemin d'une clé, sans les numéros des éléments de listes.
    func setting(_ path: [String]) -> Setting? {
        guard let section = path.first, let key = path.last, path.count > 1 else { return nil }
        var parts = ["Properties"]
        if path.count > 2 {
            let parent = path[1]
            parts = ["Entries", "Tools"].contains(parent) && section == "Misc" ? ["Entry Properties"] : ["\(parent) Properties"]
        }
        return parts.lazy.compactMap { settings["\(section)|\($0)|\(key)"] }.first
    }

    /// La valeur neutre, dans le type du Sample. Rien si la documentation n'est pas claire.
    func failsafe(_ path: [String], like sample: PlistValue) -> PlistValue? {
        guard case .leaf(let tag, _) = sample, let setting = setting(path) else { return nil }
        // « Any (Apply to any supported architecture) » : l'explication entre parenthèses ne compte pas.
        let word = setting.failsafe.components(separatedBy: " (")[0].trimmingCharacters(in: .whitespaces)
        switch tag {
        case "true", "false":
            guard setting.type.contains("boolean") else { return nil }
            return word == "false" ? .bool(false) : word == "true" ? .bool(true) : nil
        case "integer":
            guard setting.type.contains("integer") else { return nil }
            if word.hasPrefix("0x"), let n = Int(word.dropFirst(2), radix: 16) { return .leaf(tag: "integer", text: String(n)) }
            return Int(word).map { .leaf(tag: "integer", text: String($0)) }
        case "string":
            guard setting.type.contains("string") else { return nil }
            return .leaf(tag: "string", text: word == "Empty" ? "" : PlistValue.escape(word))
        case "data":
            if word == "Empty" || word == "All zero" { return .leaf(tag: "data", text: "") }
            guard word.hasPrefix("0x"), word.count % 2 == 0, word.count > 2 else { return nil }
            let digits = Array(word.dropFirst(2)), bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...($0 + 1)]), radix: 16) }
            return bytes.count * 2 == digits.count ? .leaf(tag: "data", text: Data(bytes).base64EncodedString()) : nil
        default: return nil
        }
    }
}

// MARK: - ocvalidate

struct OCValidate {
    struct Report {
        /// « clé contexte »
        var missing: Set<String> = [], unknown: Set<String> = []
        /// Ce que le format ne permet pas de lire.
        var broken: [String] = []
        /// Conseils et erreurs de réglage.
        var advice: [String] = []
        var isReadable: Bool { missing.isEmpty && unknown.isEmpty && broken.isEmpty }
    }
    var tool: URL

    func check(_ config: URL) throws -> Report {
        let process = Process(), out = Pipe()
        process.executableURL = tool
        process.arguments = [config.path]
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        // Sans cette ligne, l'outil n'est pas allé au bout : son silence ne vaut pas accord.
        guard process.terminationReason == .exit, text.contains("Completed validating") else {
            throw Problem(L("ocvalidate n'a pas pu vérifier config.plist.", "ocvalidate could not check config.plist.") + "\n" + String(text.suffix(400)))
        }
        let report = OCValidate.parse(text)
        guard process.terminationStatus == 0 || !report.isReadable || !report.advice.isEmpty else {
            throw Problem(L("ocvalidate a échoué sans dire pourquoi.", "ocvalidate failed without saying why."))
        }
        return report
    }

    static func parse(_ text: String) -> Report {
        var report = Report()
        let schema = try! NSRegularExpression(pattern: #"^OCS: (Missing key|No schema for) (.+?)(?: at \d+ index)?, context <(.*?)>!"#)
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            if let m = schema.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let kind = Range(m.range(at: 1), in: line), let key = Range(m.range(at: 2), in: line), let context = Range(m.range(at: 3), in: line) {
                let id = "\(line[key]) \(line[context])"
                if line[kind] == "Missing key" { report.missing.insert(id) } else { report.unknown.insert(id) }
            } else if line.hasPrefix("OCS:") { report.broken.append(line) }
            else if !["NOTE:", "Completed validating", "Serialisation returns", "Serialization returns"].contains(where: line.hasPrefix) { report.advice.append(line) }
        }
        return report
    }
}

// MARK: - Migration

struct ConfigChange: Identifiable {
    enum Kind { case added, removed, moved, converted }
    var kind: Kind
    var path: String
    var old: PlistValue?
    var new: PlistValue?
    /// La valeur du fichier d'exemple d'OpenCore, quand elle diffère.
    var sample: PlistValue?
    var help = ""
    var note: String?
    /// Un réglage actif disparaît sans équivalent : l'utilisateur doit l'accepter.
    var losesSetting = false
    var id: String { path }
}

struct ConfigMigration {
    var data: Data
    var changes: [ConfigChange]
    /// Conseils d'ocvalidate sur des réglages que l'utilisateur avait déjà.
    var advice: [String]
}

struct ConfigMigrator {
    var samples: [PlistText]
    var manual: OCManual
    var validator: OCValidate

    /// Dictionnaires au contenu libre : leurs clés sont des noms de variables ou d'appareils.
    private static let free = ["DeviceProperties/Add", "DeviceProperties/Delete", "NVRAM/Add", "NVRAM/Delete", "NVRAM/LegacySchema"]

    /// Réglages déplacés ou renommés d'une version à l'autre.
    private struct Move { var to: String; var convert: (PlistValue) -> PlistValue? }
    private static let moves: [String: Move] = [
        "Misc/Debug/SerialInit": Move(to: "Misc/Serial/Init") { $0 },
        "PlatformInfo/Generic/AdviseWindows": Move(to: "PlatformInfo/Generic/AdviseFeatures") { $0 },
        "Misc/Security/BootProtect": Move(to: "Misc/Boot/LauncherOption") {
            guard case .leaf("string", let text) = $0 else { return nil }
            return .leaf(tag: "string", text: text.hasPrefix("Bootstrap") ? "Full" : "Disabled")
        },
        "UEFI/Audio/AudioOut": Move(to: "UEFI/Audio/AudioOutMask") {
            guard case .leaf("integer", let text) = $0, let n = Int(text), (0..<63).contains(n) else { return nil }
            return .leaf(tag: "integer", text: String(1 << n))
        },
    ]
    private static var notes: [String: String] { [
        "Misc/Security/AllowNvramReset": L("Remplacé par le driver ResetNvramEntry.efi, à ajouter dans UEFI > Drivers.", "Replaced by the ResetNvramEntry.efi driver, to add in UEFI > Drivers."),
        "Misc/Security/AllowToggleSip": L("Remplacé par le driver ToggleSipEntry.efi, à ajouter dans UEFI > Drivers.", "Replaced by the ToggleSipEntry.efi driver, to add in UEFI > Drivers."),
        "UEFI/Audio/VolumeAmplifier": L("Remplacé par MaximumGain, MinimumAssistGain et MinimumAudibleGain.", "Replaced by MaximumGain, MinimumAssistGain and MinimumAudibleGain."),
        "UEFI/Audio/MinimumVolume": L("Remplacé par MaximumGain, MinimumAssistGain et MinimumAudibleGain.", "Replaced by MaximumGain, MinimumAssistGain and MinimumAudibleGain."),
    ] }
    /// Sans leur remplaçant, le Mac peut ne plus démarrer correctement : à faire à la main.
    private static var blockers: [String: String] { [
        "NVRAM/LegacyEnable": L("NVRAM émulée : elle demande maintenant le driver OpenVariableRuntimeDxe.efi. Adapte cette partie à la main d'après la documentation d'OpenCore.",
                                "Emulated NVRAM: it now needs the OpenVariableRuntimeDxe.efi driver. Change this part by hand, following OpenCore's documentation."),
    ] }

    private struct Work { var edits: [PlistText.Edit] = []; var changes: [ConfigChange] = [] }

    /// `examples` : les clés ajoutées pour lesquelles l'utilisateur préfère la valeur d'exemple.
    func migrate(_ original: Data, examples: Set<String> = [], in folder: URL) throws -> ConfigMigration {
        let file = folder.appendingPathComponent("check.plist")
        defer { try? FileManager.default.removeItem(at: file) }
        func judge(_ data: Data) throws -> OCValidate.Report { try data.write(to: file); return try validator.check(file) }

        let before = try judge(original)
        if before.isReadable { return ConfigMigration(data: original, changes: [], advice: before.advice) }

        let config = try PlistText(original)
        var work = Work()
        try walk(config, config.root, samples.map(\.root), path: [], report: before, examples: examples, work: &work)
        try applyMoves(config, &work, before)
        let data = config.applying(try edits(config, work))

        // 1. Le fichier obtenu se lit, et seules les clés annoncées ont changé.
        try Self.verify(original, data, work.changes)
        // 2. ocvalidate ne trouve plus rien à redire au format.
        let after = try judge(data)
        guard after.isReadable else {
            let left = after.missing.map { L("manque \($0)", "missing \($0)") } + after.unknown.map { L("inconnu \($0)", "unknown \($0)") } + after.broken
            throw Problem(L("config.plist ne peut pas être adapté automatiquement à cette version. Rien n'a été changé.",
                            "config.plist can't be adapted to this version automatically. Nothing was changed.") + "\n" + left.sorted().prefix(12).joined(separator: "\n"))
        }
        return ConfigMigration(data: data, changes: work.changes.sorted { $0.path < $1.path }, advice: after.advice)
    }

    // MARK: Parcours

    private func plain(_ path: [String]) -> [String] { path.filter { Int($0) == nil } }

    private func walk(_ text: PlistText, _ node: PlistText.Node, _ models: [PlistText.Node], path: [String], report: OCValidate.Report,
                      examples: Set<String>, work: inout Work) throws {
        guard !Self.free.contains(path.joined(separator: "/")) else { return }
        let context = plain(path).last ?? "root"
        if node.tag == "dict" {
            let dicts = models.filter { $0.tag == "dict" }
            var known: [String: [PlistText.Node]] = [:]
            for model in dicts { for entry in model.entries where !entry.key.hasPrefix("#") { known[entry.key, default: []].append(entry.node) } }
            for key in known.keys.sorted() where node[key] == nil && (report.missing.contains("\(key) \(context)") || path.isEmpty) {
                let full = path + [key], id = full.joined(separator: "/"), example = known[key]![0].value
                let neutral = try self.neutral(plain(full), example)
                let differs = neutral != example
                work.changes.append(ConfigChange(kind: .added, path: id, new: differs && examples.contains(id) ? example : neutral,
                                                 sample: differs && !containsArray(example) ? example : nil, help: manual.setting(plain(full))?.help ?? ""))
            }
            for entry in node.entries where !entry.key.hasPrefix("#") {
                let full = path + [entry.key], id = full.joined(separator: "/")
                if let next = known[entry.key] {
                    try walk(text, entry.node, next, path: full, report: report, examples: examples, work: &work)
                } else if report.unknown.contains("\(entry.key) \(context)") {
                    let value = entry.node.value, name = plain(full).joined(separator: "/")
                    if let why = Self.blockers[name], !value.isNeutral { throw Problem("\(name)\n\(why)") }
                    work.changes.append(ConfigChange(kind: .removed, path: id, old: value, note: Self.notes[name], losesSetting: !value.isNeutral))
                }
            }
        } else if node.tag == "array" {
            let items = models.filter { $0.tag == "array" }.flatMap(\.items)
            for (i, item) in node.items.enumerated() {
                let full = path + [String(i)]
                if item.tag == "dict" { try walk(text, item, items, path: full, report: report, examples: examples, work: &work) }
                else if item.tag == "string", path == ["UEFI", "Drivers"], items.contains(where: { $0.tag == "dict" }) {
                    // Avant la 0.7.3, un driver était un simple nom, désactivé par un #.
                    let off = item.text.hasPrefix("#")
                    var entries: [(String, PlistValue)] = []
                    for entry in items.first(where: { $0.tag == "dict" })!.entries {
                        switch entry.key {
                        case "Path": entries.append(("Path", .leaf(tag: "string", text: off ? String(item.text.dropFirst()) : item.text)))
                        case "Enabled": entries.append(("Enabled", .bool(!off)))
                        default: entries.append((entry.key, try neutral(["UEFI", "Drivers", entry.key], entry.node.value)))
                        }
                    }
                    work.changes.append(ConfigChange(kind: .converted, path: full.joined(separator: "/"), old: item.value, new: .dict(entries)))
                }
            }
        }
    }

    private func containsArray(_ value: PlistValue) -> Bool { if case .leaf = value { return false } else { return true } }

    /// La valeur qu'OpenCore prend quand la clé manque. Une liste est vide, un dictionnaire a des valeurs neutres.
    private func neutral(_ path: [String], _ example: PlistValue) throws -> PlistValue {
        switch example {
        case .array: return .array([])
        case .dict(let entries):
            if Self.free.contains(path.joined(separator: "/")) { return .dict([]) }
            return .dict(try entries.filter { !$0.0.hasPrefix("#") }.map { ($0.0, try neutral(path + [$0.0], $0.1)) })
        case .leaf:
            if let value = manual.failsafe(path, like: example) { return value }
            // Le fichier d'exemple ne sert que s'il est lui-même neutre.
            if example.isNeutral { return example }
            throw Problem(L("Valeur par défaut introuvable pour \(path.joined(separator: "/")) : config.plist n'est pas modifié.",
                            "No known default for \(path.joined(separator: "/")): config.plist is left alone."))
        }
    }

    // MARK: Déplacements

    private func applyMoves(_ config: PlistText, _ work: inout Work, _ report: OCValidate.Report) throws {
        for i in work.changes.indices where work.changes[i].kind == .removed {
            guard let move = Self.moves[work.changes[i].path], let old = work.changes[i].old, let value = move.convert(old) else { continue }
            let target = move.to.components(separatedBy: "/")
            if let j = work.changes.firstIndex(where: { $0.kind == .added && $0.path == move.to }) {
                work.changes[j].new = value
                work.changes[j].old = old
                work.changes[j].sample = nil
                work.changes[j].kind = .moved
                work.changes[j].note = L("Vient de \(work.changes[i].path)", "From \(work.changes[i].path)")
            } else if let j = work.changes.firstIndex(where: { $0.kind == .added && $0.path == target.dropLast().joined(separator: "/") }),
                      case .dict(let entries)? = work.changes[j].new {
                // Le dictionnaire qui l'accueille est lui-même nouveau.
                work.changes[j].new = .dict(entries.map { $0.0 == target.last! ? ($0.0, value) : $0 })
                work.changes[j].note = L("\(target.last!) vient de \(work.changes[i].path)", "\(target.last!) comes from \(work.changes[i].path)")
            } else { continue }
            work.changes[i].losesSetting = false
            work.changes[i].note = L("Repris dans \(move.to)", "Kept in \(move.to)")
        }
        // Un réglage remplacé par un driver ou d'autres valeurs reste une perte à accepter.
    }

    // MARK: Écriture

    private static func node(_ root: PlistText.Node, _ path: [String]) -> PlistText.Node? {
        path.reduce(root) { node, part in
            guard let node else { return nil }
            if node.tag == "array" { return Int(part).flatMap { node.items.indices.contains($0) ? node.items[$0] : nil } }
            return node[part]
        }
    }

    private func edits(_ config: PlistText, _ work: Work) throws -> [PlistText.Edit] {
        var edits: [PlistText.Edit] = [], additions: [String: [(String, PlistValue)]] = [:]
        for change in work.changes {
            let path = change.path.components(separatedBy: "/"), parent = Array(path.dropLast())
            switch change.kind {
            case .added, .moved: additions[parent.joined(separator: "/"), default: []].append((path.last!, change.new!))
            case .removed:
                guard let entry = Self.node(config.root, parent)?.entries.first(where: { $0.key == path.last! }) else { throw Problem(change.path) }
                edits.append(config.removing(entry))
            case .converted:
                guard let node = Self.node(config.root, path) else { throw Problem(change.path) }
                edits.append(.init(range: node.start..<node.end, text: change.new!.render(config.indent(of: node.start))))
            }
        }
        for (parent, new) in additions {
            let path = parent.isEmpty ? [] : parent.components(separatedBy: "/")
            guard let dict = Self.node(config.root, path), dict.tag == "dict" else { throw Problem(parent) }
            let gone = Set(work.changes.filter { $0.kind == .removed && $0.path.hasPrefix(parent + "/") }.compactMap { $0.path.components(separatedBy: "/").last })
            // Si tout le dictionnaire disparaît en même temps, il est réécrit d'un bloc.
            if !dict.entries.isEmpty, dict.entries.allSatisfy({ gone.contains($0.key) }) {
                edits.removeAll { $0.range.lowerBound >= dict.start && $0.range.upperBound <= dict.end }
                edits.append(.init(range: dict.start..<dict.end, text: PlistValue.dict(new).render(config.indent(of: dict.start))))
            } else { edits += config.adding(new, to: dict) }
        }
        return edits
    }

    // MARK: Contrôle

    /// Toutes les valeurs d'un plist, avec leur chemin.
    static func flatten(_ value: PlistValue, _ path: String = "") -> [String: String] {
        switch value {
        case .leaf(let tag, let text): return [path: tag + ":" + text]
        case .dict(let entries): return entries.reduce(into: [path: "dict"]) { $0.merge(flatten($1.1, path + "/" + $1.0)) { a, _ in a } }
        case .array(let items): return items.enumerated().reduce(into: [path: "array \(items.count)"]) { $0.merge(flatten($1.element, path + "/\($1.offset)")) { a, _ in a } }
        }
    }

    /// Compare l'ancien et le nouveau fichier valeur par valeur : hors des changements annoncés, tout doit être identique.
    static func verify(_ original: Data, _ data: Data, _ changes: [ConfigChange]) throws {
        let wrong = { (what: String) in Problem(L("Contrôle de config.plist échoué (\(what)). Rien n'a été changé.", "config.plist failed its check (\(what)). Nothing was changed.")) }
        // Lu par macOS, et pas seulement par notre propre lecteur.
        guard let system = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let systemOld = try PropertyListSerialization.propertyList(from: original, format: nil) as? [String: Any] else { throw wrong("plist") }
        var old = flatten(try PlistText(original).root.value), new = flatten(try PlistText(data).root.value)
        func drop(_ path: String, from flat: inout [String: String]) { flat = flat.filter { $0.key != path && !$0.key.hasPrefix(path + "/") } }
        for change in changes {
            let path = "/" + change.path
            if change.kind != .added && change.kind != .moved { drop(path, from: &old) }
            if let value = change.new {
                let expected = flatten(value, path)
                guard expected.allSatisfy({ new[$0.key] == $0.value }) else { throw wrong(change.path) }
                drop(path, from: &new)
            }
        }
        if let key = Set(old.keys).union(new.keys).first(where: { old[$0] != new[$0] }) { throw wrong(key) }
        // Le même contrôle, avec le lecteur de macOS.
        let touched = Set(changes.map { $0.path.components(separatedBy: "/")[0] })
        for key in Set(systemOld.keys).union(system.keys) where !touched.contains(key) {
            guard let a = systemOld[key] as? NSObject, let b = system[key] as? NSObject, a.isEqual(b) else { throw wrong(key) }
        }
    }
}

// MARK: - Fichiers d'OpenCore

struct OCModule: Identifiable, Equatable {
    enum Group: Int, Comparable {
        case core, drivers, tools, extra, resources
        static func < (a: Group, b: Group) -> Bool { a.rawValue < b.rawValue }
    }
    /// Chemin dans EFI/, comme OC/Drivers/OpenRuntime.efi.
    var path: String
    var group: Group
    /// Doit être de la même version qu'OpenCore.efi.
    var required: Bool
    /// Déjà identique à la version proposée.
    var same: Bool
    /// Fichier local, ou adresse à télécharger.
    var file: URL?
    var address: String?
    var sha: String?
    /// Absent de l'EFI, et exigé par la nouvelle version.
    var isNew = false
    var id: String { path }
}

enum EFIFile {
    /// Vérifie qu'un programme EFI est bien pour PC 64 bits. `signed` : il porte une signature Secure Boot.
    static func read(_ url: URL) throws -> (is64: Bool, signed: Bool) {
        let data = [UInt8](try Data(contentsOf: url))
        func number(_ at: Int, _ size: Int) -> Int { at + size <= data.count ? (0..<size).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } : 0 }
        let pe = number(0x3C, 4)
        guard data.count > 512, data[0] == 0x4D, data[1] == 0x5A, number(pe, 4) == 0x4550 else {
            throw Problem(L("\(url.lastPathComponent) n'est pas un programme EFI valable.", "\(url.lastPathComponent) is not a valid EFI program."))
        }
        let optional = pe + 24
        return (number(pe + 4, 2) == 0x8664 && number(optional, 2) == 0x20B, number(optional + 112 + 4 * 8 + 4, 4) > 0)
    }

    static func contains(_ url: URL, _ text: String, wide: Bool = false) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return data.range(of: wide ? Data(text.utf8.flatMap { [$0, 0] }) : Data(text.utf8)) != nil
    }

    /// OpenCore.efi porte un modèle de version qui dit sa variante.
    static func variant(_ openCore: URL) -> Variant? {
        contains(openCore, "DBG-XXX-YYYY-MM-DD") ? .debug : contains(openCore, "REL-XXX-YYYY-MM-DD") ? .release : nil
    }
}

struct OCPackage {
    /// Dossier décompressé d'une version d'OpenCore.
    var folder: URL
    var efi: URL { folder.appendingPathComponent("X64/EFI") }
    var samples: [URL] { ["Sample.plist", "SampleCustom.plist"].map { folder.appendingPathComponent("Docs/" + $0) } }
    var validator: URL {
        #if os(macOS)
        folder.appendingPathComponent("Utilities/ocvalidate/ocvalidate")
        #else
        folder.appendingPathComponent("Utilities/ocvalidate/ocvalidate.linux")
        #endif
    }

    init(_ folder: URL) throws {
        self.folder = folder
        let files = FileManager.default
        for path in ["X64/EFI/BOOT/BOOTx64.efi", "X64/EFI/OC/OpenCore.efi", "X64/EFI/OC/Drivers/OpenRuntime.efi"] {
            guard files.fileExists(atPath: folder.appendingPathComponent(path).path), try EFIFile.read(folder.appendingPathComponent(path)).is64 else {
                throw Problem(L("Cette version d'OpenCore est incomplète (\(path)).", "This OpenCore version is incomplete (\(path))."))
            }
        }
        for url in samples + [validator] where !files.fileExists(atPath: url.path) {
            throw Problem(L("Cette version d'OpenCore est incomplète (\(url.lastPathComponent)).", "This OpenCore version is incomplete (\(url.lastPathComponent))."))
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: validator.path)
    }

    /// Les raisons de ne pas toucher à cet OpenCore.
    static func obstacles(_ current: URL, config: OCConfig) throws -> [String] {
        let openCore = current.appendingPathComponent("OC/OpenCore.efi")
        let program = try EFIFile.read(openCore)
        var found: [String] = []
        if !program.is64 { found.append(L("OpenCore 32 bits : non pris en charge.", "32-bit OpenCore: not supported.")) }
        if program.signed {
            found.append(L("Ton OpenCore.efi est signé pour UEFI Secure Boot : le nouveau devrait être signé avec ta clé.",
                           "Your OpenCore.efi is signed for UEFI Secure Boot: the new one would need your key."))
        }
        if config.vault != "Optional" { found.append(L("OpenCore Vault est actif (\(config.vault)).", "OpenCore Vault is on (\(config.vault)).")) }
        return found
    }

    /// Les fichiers à remplacer. Rien n'est jamais ajouté à l'EFI : seuls les fichiers déjà présents comptent.
    func modules(current: URL, config: PlistText) -> [OCModule] {
        let files = FileManager.default
        func same(_ path: String) -> Bool { files.contentsEqual(atPath: current.appendingPathComponent(path).path, andPath: efi.appendingPathComponent(path).path) }
        func names(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: current.appendingPathComponent(folder).path)) ?? []).filter { $0.lowercased().hasSuffix(".efi") && !$0.hasPrefix(".") }.sorted()
        }
        var list = [OCModule(path: "OC/OpenCore.efi", group: .core, required: true, same: same("OC/OpenCore.efi"), file: efi.appendingPathComponent("OC/OpenCore.efi"))]
        // BOOTx64.efi peut être celui de Windows ou d'un autre chargeur : il n'est remplacé que si c'est celui d'OpenCore.
        if let name = names("BOOT").first(where: { $0.lowercased() == "bootx64.efi" }),
           EFIFile.contains(current.appendingPathComponent("BOOT/" + name), "EFI\\OC\\OpenCore.efi", wide: true) {
            let new = efi.appendingPathComponent("BOOT/BOOTx64.efi")
            list.append(OCModule(path: "BOOT/" + name, group: .core, required: true,
                                 same: files.contentsEqual(atPath: current.appendingPathComponent("BOOT/" + name).path, andPath: new.path), file: new))
        }
        var enabled = Set<String>()
        for item in config.root["UEFI"]?["Drivers"]?.items ?? [] {
            if item.tag == "dict", item["Enabled"]?.tag == "true", let path = item["Path"]?.text { enabled.insert(path.lowercased()) }
            if item.tag == "string", !item.text.hasPrefix("#") { enabled.insert(item.text.lowercased()) }
        }
        for (folder, group) in [("OC/Drivers", OCModule.Group.drivers), ("OC/Tools", .tools)] {
            for name in names(folder) {
                let path = folder + "/" + name, new = efi.appendingPathComponent(path)
                guard files.fileExists(atPath: new.path) else { continue }
                list.append(OCModule(path: path, group: group, required: group == .drivers && enabled.contains(name.lowercased()), same: same(path), file: new))
            }
        }
        return list
    }
}

/// Les images sans lesquelles OpenCanopy renonce et laisse place au mode texte. La liste change d'une version à l'autre :
/// elle est lue dans son code, à la version exacte qui sera installée.
struct OCCanopy {
    var icons: [String]
    var labels: [String]

    init(source: String, header: String) throws {
        func names(_ prefix: String) -> [String: String] {
            let regex = try! NSRegularExpression(pattern: #"\[(\#(prefix)_\w+)\]\s*=\s*"([^"]+)""#)
            return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).reduce(into: [:]) { list, m in
                if let key = Range(m.range(at: 1), in: source), let name = Range(m.range(at: 2), in: source) { list[String(source[key])] = String(source[name]) }
            }
        }
        let known = names("ICON")
        guard let start = header.range(of: "ICON_CURSOR,"), let end = header.range(of: "ICON_NUM_MANDATORY", range: start.lowerBound..<header.endIndex) else {
            throw Problem(L("Images exigées par OpenCanopy introuvables dans son code.", "Could not find the images OpenCanopy needs in its code."))
        }
        let keys = header[start.lowerBound..<end.lowerBound].split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" }).map(String.init)
        icons = []
        for key in keys where key != "ICON_NUM_SYS" {
            guard let name = known[key] else { throw Problem("OpenCanopy : \(key)") }
            if !icons.contains(name) { icons.append(name) }
        }
        labels = names("LABEL").values.sorted()
        guard icons.count > 10, icons.contains("HardDrive"), labels.count > 8 else { throw Problem("OpenCanopy : \(icons)") }
        icons.append("ExtHardDrive")  // Sans elle, l'icône de disque est refusée.
    }

    /// Les images absentes de l'EFI, thème par thème. Vide si OpenCanopy n'est pas utilisé.
    func missing(current: URL, config: PlistText) -> [String] {
        let files = FileManager.default, misc = config.root["Misc"]?["Boot"]
        let drivers = config.root["UEFI"]?["Drivers"]?.items ?? []
        let isUsed = drivers.contains { ($0["Path"]?.text ?? $0.text).lowercased().hasSuffix("opencanopy.efi") && ($0.tag == "string" || $0["Enabled"]?.tag == "true") }
        guard isUsed, misc?["PickerMode"]?.text == "External" else { return [] }
        let images = current.appendingPathComponent("OC/Resources/Image")
        func folders(_ url: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: url.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        var themes = folders(images).flatMap { vendor in folders(images.appendingPathComponent(vendor)).map { vendor + "/" + $0 } }
            .filter { files.fileExists(atPath: images.appendingPathComponent($0 + "/Cursor.icns").path) }
        let chosen = misc?["PickerVariant"]?.text ?? "Auto"
        let active = ["Auto", "Default", ""].contains(chosen) ? "Acidanthera/GoldenGate" : chosen.replacingOccurrences(of: "\\", with: "/")
        if !themes.contains(where: { $0.lowercased() == active.lowercased() }) { themes.append(active) }
        let wanted = themes.flatMap { theme in icons.map { "OC/Resources/Image/\(theme)/\($0).icns" } }
            + labels.flatMap { ["OC/Resources/Label/\($0).lbl", "OC/Resources/Label/\($0).l2x"] }
        return wanted.filter { !files.fileExists(atPath: current.appendingPathComponent($0).path) }
    }

    /// Où trouver une image : dans le même thème d'OcBinaryData, sinon dans GoldenGate.
    static func addresses(_ path: String) -> [String] {
        let root = "https://raw.githubusercontent.com/\(OCBinaryData.repo)/master/", inside = String(path.dropFirst(3))
        var list = [inside]
        if inside.hasPrefix("Resources/Image/") { list.append("Resources/Image/Acidanthera/GoldenGate/" + (inside as NSString).lastPathComponent) }
        return list.map { root + ($0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0) }
    }
}

/// OcBinaryData : HfsPlus.efi, ext4 et les images du sélecteur, publiés à part d'OpenCore.
enum OCBinaryData {
    static let repo = "acidanthera/OcBinaryData"

    /// Les fichiers de l'EFI qui y ont une version différente.
    static func modules(current: URL, tree: Data) -> [OCModule] {
        struct Tree: Decodable { struct Node: Decodable { var path: String; var type: String; var sha: String }; var tree: [Node] }
        let files = FileManager.default
        return ((try? JSONDecoder().decode(Tree.self, from: tree))?.tree ?? []).filter { $0.type == "blob" }.compactMap { node in
            let driver = node.path.hasPrefix("Drivers/") && node.path.hasSuffix(".efi")
            guard driver || ["Resources/Image/", "Resources/Font/", "Resources/Label/"].contains(where: node.path.hasPrefix) else { return nil }
            let path = "OC/" + node.path, local = current.appendingPathComponent(path)
            guard files.fileExists(atPath: local.path), let data = try? Data(contentsOf: local) else { return nil }
            let address = "https://raw.githubusercontent.com/\(repo)/master/" + (node.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? node.path)
            return OCModule(path: path, group: driver ? .extra : .resources, required: false, same: SHA1.git(data) == node.sha, address: address, sha: node.sha)
        }
    }
}

/// L'empreinte que Git donne à un fichier, pour comparer sans télécharger.
enum SHA1 {
    static func git(_ data: Data) -> String { hex([UInt8]("blob \(data.count)\0".utf8) + [UInt8](data)) }

    static func hex(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        var bytes = message + [0x80]
        while bytes.count % 64 != 56 { bytes.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8(truncatingIfNeeded: (message.count * 8) >> shift)) }
        var w = [UInt32](repeating: 0, count: 80)
        func rotate(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
        for chunk in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 { w[i] = (0..<4).reduce(0) { $0 << 8 | UInt32(bytes[chunk + i * 4 + $1]) } }
            for i in 16..<80 { w[i] = rotate(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
            var (a, b, c, d, e) = (h[0], h[1], h[2], h[3], h[4])
            for i in 0..<80 {
                let (f, k): (UInt32, UInt32) = i < 20 ? (b & c | ~b & d, 0x5A827999) : i < 40 ? (b ^ c ^ d, 0x6ED9EBA1)
                    : i < 60 ? (b & c | b & d | c & d, 0x8F1BBCDC) : (b ^ c ^ d, 0xCA62C1D6)
                let t = rotate(a, 5) &+ f &+ e &+ k &+ w[i]
                (e, d, c, b, a) = (d, c, rotate(b, 30), a, t)
            }
            h = zip(h, [a, b, c, d, e]).map { $0 &+ $1 }
        }
        return h.map { let s = String($0, radix: 16); return String(repeating: "0", count: 8 - s.count) + s }.joined()
    }
}
