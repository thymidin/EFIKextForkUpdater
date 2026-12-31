import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

let french = Locale.preferredLanguages.first?.hasPrefix("fr") ?? false
func L(_ fr: String, _ en: String) -> String { french ? fr : en }

struct Problem: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// MARK: - Sources

enum Channel: String, Codable, CaseIterable {
    /// `build` : la dernière compilation de Dortania.
    var usesReleases: Bool { self == .release || self == .pre }
    /// `dev` : le dernier commit compilé par l'intégration continue du dépôt, sans release.
    case release, pre, build, dev
    var label: String {
        switch self {
        case .release: return "Release"
        case .pre: return "Pre-release"
        case .build: return "Latest build"
        case .dev: return "Dev build"
        }
    }
}

enum Variant: String, Codable, CaseIterable, Comparable {
    case release, research, debug
    var label: String {
        switch self {
        case .release: return "Release"
        case .research: return "Research Release"
        case .debug: return "Debug"
        }
    }
    static func < (a: Variant, b: Variant) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }

    /// Par mots entiers : DebugEnhancer-1.1.2-RELEASE.zip est une version Release.
    init(fileName: String) {
        let words = fileName.lowercased().split { !$0.isLetter }
        self = words.contains { $0.hasPrefix("research") } ? .research : words.contains("debug") ? .debug : .release
    }
}

/// D'où viennent un ou plusieurs kexts. Ceux d'une même source sont mis à jour ensemble.
struct Source: Codable, Identifiable, Equatable {
    /// auteur/nom
    var repo: String
    /// Serveur Forgejo ou Gitea ; rien pour GitHub.
    var host: String?
    /// Nom dans le catalogue de Dortania, pour les kexts usuels.
    var product: String?
    /// Exécutables suivis, reconnus dans l'EFI.
    var kexts: [String]
    var channel: Channel = .release
    var variant: Variant = .release
    /// Release choisie à la main ; rien pour suivre la plus récente.
    var pinned: String?
    /// Fichiers choisis à la main quand plusieurs conviennent.
    var choices: [String: String] = [:]
    /// Faux tant que l'utilisateur n'a pas confirmé un dépôt détecté par l'appli.
    var confirmed: Bool? = true
    /// Pourquoi ce dépôt a été proposé.
    var reason: String?
    var id: String { ((host.map { $0 + "/" } ?? "") + repo).lowercased() }
    var name: String { (host.map { $0 + "/" } ?? "") + repo }
    var channels: [Channel] { product == nil ? [.release, .pre, .dev] : Channel.allCases }
    var api: String { host.map { "https://\($0)/api/v1/repos/\(repo)" } ?? "https://api.github.com/repos/\(repo)" }
    func raw(_ path: String, tag: String) -> String {
        host.map { "https://\($0)/\(repo)/raw/tag/\(tag)/\(path)" } ?? "https://raw.githubusercontent.com/\(repo)/\(tag)/\(path)"
    }

    /// Accepte auteur/nom ou n'importe quel lien d'une page du dépôt.
    static func parse(_ text: String) -> Source? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www."] where rest.lowercased().hasPrefix(prefix) { rest = String(rest.dropFirst(prefix.count)) }
        rest = String(rest.prefix { $0 != "?" && $0 != "#" })
        var parts = rest.split(separator: "/").map(String.init)
        var host: String?
        if parts.count > 2, parts[0].contains(".") {
            host = parts.removeFirst().lowercased()
            if host == "github.com" { host = nil }
            if host == "chefkiss.dev" { host = "git.chefkiss.dev" }  // Les pages du site ont les mêmes noms que les dépôts.
        }
        let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard parts.count >= 2, parts.prefix(2).allSatisfy({ $0.rangeOfCharacter(from: valid.inverted) == nil }) else { return nil }
        if parts[1].hasSuffix(".git") { parts[1] = String(parts[1].dropLast(4)) }
        return Source(repo: parts[0] + "/" + parts[1], host: host, kexts: [])
    }
}

struct Asset: Codable, Equatable {
    var name: String
    var browser_download_url: String
    var digest: String?
    /// Une seconde adresse pour le même fichier.
    var alternate: String?
}

struct Release: Codable, Equatable {
    var tag_name: String
    var prerelease: Bool
    var draft: Bool
    var body: String?
    var html_url: String
    var published_at: String?
    var assets: [Asset]
}

/// Une version à télécharger, qu'elle vienne d'une release GitHub ou de Dortania.
struct Offer: Codable, Equatable {
    var tag: String
    var url: String
    var notes: String
    var date: String
    var assets: [Asset]
    var variants: [Variant] { Set(assets.map { Variant(fileName: $0.name) }).sorted() }
}

// MARK: - Liste des dépôts et index des builds

/// catalog/repositories.json : relu sur GitHub par l'appli, pour s'enrichir sans nouvelle version.
struct Catalog: Codable {
    struct Entry: Codable { var original: String; var repositories: [String] }
    var format = 1
    /// Dépôt d'origine de chaque kext, puis tous ceux à proposer, du plus suivi au moins suivi.
    var kexts: [String: Entry] = [:]
    /// Kexts compilés par Dortania et leur dépôt officiel.
    var dortania: [String: String] = [:]
    /// Kexts livrés dans le zip d'un autre.
    var bundled: [String: [String]] = [:]
    /// Zips rangés dans le dépôt plutôt que dans les releases.
    var files: [String: [String]] = [:]
    /// Applis à mettre à jour avant leurs kexts.
    var companions: [String: String] = [:]
    /// Autres dépôts que l'index ouvre pour y reconnaître des kexts.
    var extra: [String]?

    nonisolated(unsafe) static var current = Catalog()
    static let address = "https://raw.githubusercontent.com/thymidin/EFIKextForkUpdater/main/catalog/repositories.json"

    /// Une liste abîmée ou d'un format à venir est ignorée.
    @discardableResult
    static func use(_ data: Data) -> Bool {
        guard let new = try? JSONDecoder().decode(Catalog.self, from: data), new.format == 1, !new.kexts.isEmpty, !new.dortania.isEmpty else { return false }
        current = new
        return true
    }
}

/// builds.json : à qui appartient chaque kext publié. Fabriqué chaque jour par GitHub Actions (tools/main.swift).
struct BuildIndex: Codable {
    struct Build: Codable, Equatable {
        var k: String, r: String, t: String, c: Channel, v: Variant, d: String
    }
    var format = 1
    /// Empreinte des programmes du kext -> builds qui le contiennent.
    var builds: [String: [Build]] = [:]

    nonisolated(unsafe) static var current = BuildIndex()
    static let address = "https://raw.githubusercontent.com/thymidin/EFIKextForkUpdater/catalog/builds.json"

    @discardableResult
    static func use(_ data: Data) -> Bool {
        guard let new = try? JSONDecoder().decode(BuildIndex.self, from: data), new.format == 1, !new.builds.isEmpty else { return false }
        current = new
        return true
    }

    /// Le même fichier est parfois repris ailleurs : le dépôt d'origine d'abord, puis une release, puis le plus ancien.
    func origin(of digest: String, kext: String) -> Origin? {
        let original = Known.original(of: kext)?.lowercased()
        func rank(_ b: Build) -> (Int, Int, String) { (b.r.lowercased() == original ? 0 : 1, b.c == .release ? 0 : b.c == .build ? 1 : 2, b.d) }
        return builds[digest]?.filter { $0.k == kext }.min { rank($0) < rank($1) }.map { Origin(tag: $0.t, channel: $0.c, variant: $0.v, repo: $0.r) }
    }

    /// Les dépôts où l'index a vraiment trouvé ce kext.
    func repos(for kext: String) -> [String] {
        Set(builds.values.joined().filter { $0.k == kext }.map(\.r)).sorted { $0.lowercased() < $1.lowercased() }
    }
}

enum Known {
    /// Ceux de la liste, sinon ceux où l'index a trouvé ce kext.
    static func repos(for kext: String) -> [String] { Catalog.current.kexts[kext]?.repositories ?? BuildIndex.current.repos(for: kext) }
    static func original(of kext: String) -> String? {
        Catalog.current.kexts[kext]?.original ?? Catalog.current.dortania[Dortania.product(of: kext)]
    }
    static var files: [String: [String]] { Catalog.current.files }
    static var companions: [String: String] { Catalog.current.companions }
}

// MARK: - Catalogue de Dortania

struct Dortania {
    struct Product { var repo: String; var offer: Offer }
    var products: [String: Product] = [:]

    static var usual: [String: String] { Catalog.current.dortania }
    static func product(of kext: String) -> String { Catalog.current.bundled.first { $0.value.contains(kext) }?.key ?? kext }

    init(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(L("Catalogue de Dortania illisible.", "Unreadable Dortania catalog."))
        }
        for (name, value) in root {
            guard let entry = value as? [String: Any], let version = (entry["versions"] as? [[String: Any]])?.first,
                  let commit = version["commit"] as? [String: Any], let address = commit["url"] as? String,
                  let links = version["links"] as? [String: Any] else { continue }
            let path = address.split(separator: "/").map(String.init)
            guard path.count > 3, let offer = Dortania.offer(version) else { continue }
            products[name] = Product(repo: path[2] + "/" + path[3], offer: offer)
        }
    }

    private static func offer(_ version: [String: Any]) -> Offer? {
        guard let commit = version["commit"] as? [String: Any], let address = commit["url"] as? String, let links = version["links"] as? [String: Any]
        else { return nil }
        let hashes = version["hashes"] as? [String: Any] ?? [:]
        let assets = ["release", "debug"].compactMap { key -> Asset? in
            guard let link = links[key] as? String else { return nil }
            let hash = (hashes[key] as? [String: Any])?["sha256"] as? String
            return Asset(name: (link as NSString).lastPathComponent, browser_download_url: link, digest: hash.map { "sha256:" + $0 })
        }
        return Offer(tag: "\(version["version"] as? String ?? "?") (\((commit["sha"] as? String ?? "").prefix(7)))", url: address,
                     notes: commit["message"] as? String ?? "", date: String((version["date_built"] as? String ?? "").prefix(10)), assets: assets)
    }

    /// Les anciens builds d'un kext portant ce numéro, du plus récent au plus ancien.
    static func history(_ data: Data, product: String, version: String?) -> [Offer] {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let all = (root?[product] as? [String: Any])?["versions"] as? [[String: Any]] ?? []
        return all.filter { version == nil || $0["version"] as? String == version }.compactMap(offer)
    }
    static let historyAddress = "https://raw.githubusercontent.com/dortania/build-repo/builds/config.json"

    static func load() async throws -> Dortania {
        try Dortania(await Downloader.get("https://raw.githubusercontent.com/dortania/build-repo/builds/latest.json"))
    }
}

// MARK: - macOS

enum MacOS {
    static let names = [10: "Catalina", 11: "BigSur", 12: "Monterey", 13: "Ventura", 14: "Sonoma", 15: "Sequoia", 26: "Tahoe"]
    static var current: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }
    /// Darwin 24 = macOS 15, Darwin 25 = macOS 26.
    static func fromKernel(_ kernel: String) -> Int? {
        guard let darwin = Int(kernel.split(separator: ".").first ?? ""), darwin >= 20 else { return nil }
        return darwin >= 25 ? darwin + 1 : darwin - 9
    }
    static func named(in text: String) -> Int? {
        let compact = text.lowercased().filter { $0.isLetter }
        return names.first { compact.contains($0.value.lowercased()) }?.key
    }
}

// MARK: - Choix de la release et du fichier

/// Plusieurs fichiers contiennent le même kext : à l'utilisateur de choisir, une fois.
struct Ambiguous: LocalizedError {
    var kext: String
    var files: [String]
    var errorDescription: String? { L("Choisis le fichier de \(kext).", "Choose the file for \(kext).") }
}

enum Pick {
    static func isKextZip(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasSuffix(".zip") && !n.contains("dsym") && !n.contains("source")
    }

    static func release(_ list: [Release], channel: Channel) throws -> Release {
        let usable = list.filter { !$0.draft }
        if let found = usable.first(where: { channel != .release || !$0.prerelease }) { return found }
        throw Problem(usable.isEmpty ? L("Ce dépôt n'a publié aucune release.", "This repository has not published any release.")
                                     : L("Ce dépôt n'a que des pre-releases : choisis ce canal.", "This repository only has pre-releases: choose that channel."))
    }

    /// Les releases d'un canal, de la plus récente à la plus ancienne.
    static func list(_ list: [Release], channel: Channel) -> [Release] { list.filter { !$0.draft && (channel != .release || !$0.prerelease) } }

    /// Le nom d'un build quand le numéro ne change pas : v1.0.0-pre-release.4 devient pre-release.4.
    static func label(_ tag: String, version: String) -> String {
        let bare = String(tag.drop { $0 == "v" || $0 == "V" })
        guard bare.hasPrefix(version) else { return tag }
        let rest = bare.dropFirst(version.count)
        if rest.first?.isNumber ?? false || rest.first == "." && (rest.dropFirst().first?.isNumber ?? false) { return tag }
        let name = rest.drop { !$0.isLetter && !$0.isNumber }
        return name.isEmpty ? bare : String(name)
    }

    /// Un nom de fichier sans ses numéros, pour retrouver le même choix dans la release suivante.
    static func pattern(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: #"\d+|alpha|beta|rc|pre"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[-_.]+"#, with: "-", options: .regularExpression)
    }

    /// Les zips qui peuvent contenir ce kext, du plus sûr au plus large.
    static func candidates(_ offer: Offer, kext: String?, variant: Variant, macOS: Int, choice: String?) throws -> [Asset] {
        var zips = offer.assets.filter { Variant(fileName: $0.name) == variant }
        guard !zips.isEmpty else {
            throw Problem(L("Pas de variante \(variant.label) dans cette version.", "No \(variant.label) variant in this version."))
        }
        if let kext {
            let own = zips.filter { a in
                let n = a.name.lowercased(), k = kext.lowercased()
                return n.hasPrefix(k) && !(n.dropFirst(k.count).first?.isLetter ?? false)
            }
            if !own.isEmpty { zips = own }
        }
        let fitting = zips.filter { MacOS.named(in: $0.name) == macOS }
        let neutral = zips.filter { MacOS.named(in: $0.name) == nil }
        zips = fitting.isEmpty ? neutral : (kext == nil ? fitting + neutral : fitting)
        if zips.isEmpty {
            throw Problem(L("Pas de version de \(kext ?? "") pour macOS \(macOS) dans cette release.", "No \(kext ?? "") build for macOS \(macOS) in this release."))
        }
        if let choice {
            if let exact = zips.first(where: { $0.name == choice }) { return [exact] }
            let same = zips.filter { pattern($0.name) == pattern(choice) }
            if same.count == 1 { return same }
        }
        return zips
    }
}

func versionIsNewer(_ a: String, than b: String) -> Bool {
    a.compare(b, options: .numeric) == .orderedDescending
}

// MARK: - Kexts et config.plist

struct Kext {
    var url: URL
    var info: [String: Any]
    var bundle: String { url.lastPathComponent }
    var identifier: String { info["CFBundleIdentifier"] as? String ?? "" }
    var version: String { info["CFBundleVersion"] as? String ?? "?" }
    var executable: String { info["CFBundleExecutable"] as? String ?? "" }
    var libraries: [String: String] { info["OSBundleLibraries"] as? [String: String] ?? [:] }

    init(_ url: URL) throws {
        self.url = url
        guard let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]
        else { throw Problem(L("Info.plist illisible dans \(url.lastPathComponent).",
                "Unreadable Info.plist in \(url.lastPathComponent).")) }
        info = plist
    }

    /// Empreinte de tous les programmes du kext, greffons compris.
    func fingerprint() throws -> [String] {
        let paths = (FileManager.default.enumerator(atPath: url.path)?.compactMap { $0 as? String } ?? []).filter { path in
            let parts = path.split(separator: "/")
            return parts.count > 2 && parts[parts.count - 2] == "MacOS" && !parts[parts.count - 1].hasPrefix(".")
        }.sorted()
        guard !paths.isEmpty else { return [] }
        let text = try launch("/usr/bin/shasum", ["-a", "256"] + paths.map { url.path + "/" + $0 })
        return zip(paths, text.split(whereSeparator: \.isNewline)).map { $0 + " " + $1.prefix(64) }
    }
}

extension Kext {
    /// La clé de ce kext dans l'index : l'empreinte de son programme, ou de tous s'il a des greffons.
    func digest() throws -> String {
        let all = try fingerprint()
        guard all.count > 1 else { return String(all.first?.suffix(64) ?? "") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("efikext-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(all.joined(separator: "\n").utf8).write(to: file)
        return try sha256(file)
    }
}

struct OCConfig {
    struct Entry { var bundle, executable, plist, minKernel: String; var enabled: Bool }
    var entries: [Entry] = []
    var bootArgs: [String] = []
    var vault = "Optional"

    init(_ url: URL) throws {
        guard let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
        else { throw Problem(L("config.plist illisible.",
                "Unreadable config.plist.")) }
        for item in (root["Kernel"] as? [String: Any])?["Add"] as? [[String: Any]] ?? [] {
            entries.append(Entry(bundle: item["BundlePath"] as? String ?? "", executable: item["ExecutablePath"] as? String ?? "",
                                 plist: item["PlistPath"] as? String ?? "", minKernel: item["MinKernel"] as? String ?? "",
                                 enabled: item["Enabled"] as? Bool ?? false))
        }
        let nvram = (root["NVRAM"] as? [String: Any])?["Add"] as? [String: Any]
        let apple = nvram?["7C436110-AB2A-4BBB-A880-FE41995C9F82"] as? [String: Any]
        bootArgs = (apple?["boot-args"] as? String ?? "").split(separator: " ").map(String.init)
        vault = ((root["Misc"] as? [String: Any])?["Security"] as? [String: Any])?["Vault"] as? String ?? "Optional"
    }

    /// macOS visé par un kext de l'EFI : son nom de dossier, puis MinKernel, puis ce Mac.
    func macOS(for bundle: String, current: Int) -> Int {
        MacOS.named(in: bundle)
            ?? entries.first { $0.bundle == bundle }.flatMap { MacOS.fromKernel($0.minKernel) }
            ?? current
    }

    /// Refuse un kext qu'OpenCore ne pourrait pas charger avec la configuration actuelle.
    func check(new: Kext, as bundle: String, installed: [Kext], alongside: [Kext]) throws {
        guard vault == "Optional" else {
            throw Problem(L("OpenCore Vault est actif (\(vault)) : changer un kext empêcherait le démarrage.",
                "OpenCore Vault is on (\(vault)): changing a kext would stop the Mac from booting."))
        }
        for entry in entries where entry.bundle == bundle || entry.bundle.hasPrefix(bundle + "/") {
            let base = new.url.path + entry.bundle.dropFirst(bundle.count)
            for path in [entry.executable, entry.plist] where !path.isEmpty {
                guard FileManager.default.fileExists(atPath: base + "/" + path) else {
                    throw Problem(L("\(bundle) a changé de structure : \(path) n'existe plus. config.plist serait à revoir.",
                "\(bundle) has a new layout: \(path) is gone. config.plist would need a change."))
                }
            }
        }
        for other in installed where other.bundle != bundle && !alongside.contains(where: { $0.executable == other.executable }) {
            if let needed = other.libraries[new.identifier], versionIsNewer(needed, than: new.version) {
                throw Problem(L("\(other.executable) a besoin de \(new.executable) \(needed), ce serait \(new.version).",
                                "\(other.executable) needs \(new.executable) \(needed), this would be \(new.version)."))
            }
        }
        for (identifier, needed) in new.libraries {
            guard let library = alongside.first(where: { $0.identifier == identifier })
                    ?? installed.first(where: { $0.identifier == identifier }) else { continue }
            if versionIsNewer(needed, than: library.version) {
                throw Problem(L("\(new.executable) demande \(library.executable) \(needed), tu as \(library.version). Mets-le à jour d'abord.",
                "\(new.executable) needs \(library.executable) \(needed), you have \(library.version). Update it first."))
            }
        }
    }
}

// MARK: - Boot-args cités dans les notes

struct BootArg: Identifiable, Equatable {
    var name: String
    var active: Bool
    var maybeRemoved: Bool
    var id: String { name }
}

enum Notes {
    static func bootArgs(in notes: String, active: [String]) -> [BootArg] {
        func key(_ s: String) -> String { s.split(separator: "=").first.map(String.init) ?? s }
        let activeKeys = Set(active.map(key))
        var result: [BootArg] = []
        let code = try! NSRegularExpression(pattern: "(?<!`)(`+)(?!`)(.+?)(?<!`)\\1(?!`)", options: .dotMatchesLineSeparators)
        let valid = try! NSRegularExpression(pattern: "^(-[A-Za-z][A-Za-z0-9_]{3,}|[A-Za-z][A-Za-z0-9_]{3,}=[A-Za-z0-9<>]+)$")
        for match in code.matches(in: notes, range: NSRange(notes.startIndex..., in: notes)) {
            guard let whole = Range(match.range, in: notes), let inner = Range(match.range(at: 2), in: notes) else { continue }
            let around = notes[notes.lineRange(for: whole)].lowercased()
            let removed = ["been removed", "obsolete", "deprecated", "no longer needed"].contains { around.contains($0) }
            for word in notes[inner].split(whereSeparator: \.isWhitespace).map(String.init)
            where valid.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil {
                if let i = result.firstIndex(where: { $0.name == word }) {
                    if removed { result[i].maybeRemoved = true }
                } else {
                    result.append(BootArg(name: word, active: activeKeys.contains(key(word)), maybeRemoved: removed))
                }
            }
        }
        return result
    }
}

// MARK: - Outils

@discardableResult
func launch(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process(), out = Pipe()
    let err = FileManager.default.temporaryDirectory.appendingPathComponent("efikext-" + UUID().uuidString)
    _ = FileManager.default.createFile(atPath: err.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: err) }
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = out
    process.standardError = try FileHandle(forWritingTo: err)
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let text = (try? String(contentsOf: err, encoding: .utf8)) ?? ""
        throw Problem(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return String(decoding: data, as: UTF8.self)
}

func sha256(_ file: URL) throws -> String {
    String(try launch("/usr/bin/shasum", ["-a", "256", file.path]).prefix(64))
}

func unzip(_ zip: URL, to folder: URL) throws {
    #if os(macOS)
    try launch("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
    try launch("/usr/bin/xattr", ["-cr", folder.path])
    #else
    try launch("/usr/bin/unzip", ["-qo", zip.path, "-d", folder.path])
    #endif
}

/// Où une partition EFI est montée. Une autre partition qui aurait pris son numéro ne compte pas.
func efiMountPoint(_ info: String) -> String? {
    func value(_ key: String) -> String? {
        info.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix(key + ":") }
            .map { $0.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) }
    }
    guard value("Partition Type") == "EFI", let point = value("Mount Point"), point.hasPrefix("/") else { return nil }
    return point
}

// MARK: - Téléchargement

struct Downloader {
    var cache: URL
    /// Pour les essais automatiques seulement.
    nonisolated(unsafe) static var token: String?

    static func get(_ address: String) async throws -> Data { try await fetch(address).data }

    static func fetch(_ address: String) async throws -> (data: Data, url: URL?) {
        if address.hasPrefix("file://"), let url = URL(string: address) { return (try Data(contentsOf: url), url) }
        guard let url = URL(string: address) else { throw Problem(L("Adresse invalide : \(address)",
                "Invalid address: \(address)")) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("EFIKextForkUpdater", forHTTPHeaderField: "User-Agent")
        if let token, url.host == "api.github.com" { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return (data, response.url)
        case 403, 429: throw Problem(L("\(url.host ?? "") limite les requêtes pour l'instant. Réessaie dans une heure.",
                "\(url.host ?? "") is limiting requests for now. Try again in an hour."))
        case 404: throw Problem(L("Introuvable : \(address)",
                "Not found: \(address)"))
        default: throw Problem(L("\(url.host ?? "") a répondu \(code).",
                "\(url.host ?? "") answered \(code)."))
        }
    }

    static func releases(_ source: Source, count: Int = 15) async throws -> [Release] {
        let data = try await get(source.api + "/releases?per_page=\(count)&limit=\(min(count, 50))")
        return try JSONDecoder().decode([Release].self, from: data)
    }

    /// Les releases, en ménageant l'API de GitHub, limitée à 60 requêtes par heure sans compte.
    /// Le flux Atom du dépôt n'a pas cette limite : l'API n'est appelée que s'il a changé.
    func releases(_ source: Source) async throws -> [Release] {
        guard source.host == nil else { return try await Downloader.releases(source) }
        struct Kept: Codable { var feed: String; var date: Date; var list: [Release] }
        let file = cache.appendingPathComponent("releases").appendingPathComponent(source.id.replacingOccurrences(of: "/", with: "_") + ".json")
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        let feed = try? await Web.feed(source.repo)
        let signature = (feed ?? []).map { $0.tag + " " + $0.updated }.joined(separator: "\n")
        if let kept, feed == nil || kept.feed == signature, -kept.date.timeIntervalSinceNow < 86_400 { return kept.list }
        do {
            let list = try await Downloader.releases(source)
            // Une release toute neuve peut encore attendre ses fichiers : elle sera redemandée.
            if !(list.first?.assets.isEmpty ?? false) || Known.files[source.id] != nil {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(Kept(feed: signature, date: Date(), list: list)).write(to: file)
            }
            return list
        } catch {
            if let feed, let list = try? await Web.releases(source.repo, feed: feed) { return list }
            if let kept { return kept.list }
            throw error
        }
    }

    /// Les zips de la release, ou à défaut ceux rangés dans le dépôt à cette étiquette.
    static func offer(_ release: Release, source: Source) async throws -> Offer {
        var assets = release.assets.filter { Pick.isKextZip($0.name) }
        if assets.isEmpty, source.host == nil, Known.files[source.id] == nil {
            assets = ((try? await Web.assets(source.repo, tag: release.tag_name)) ?? []).filter { Pick.isKextZip($0.name) }
        }
        if assets.isEmpty {
            if let paths = Known.files[source.id] {
                assets = paths.map { Asset(name: ($0 as NSString).lastPathComponent, browser_download_url: source.raw($0, tag: release.tag_name), digest: nil) }
            } else {
                assets = zips(inTree: try await get(source.api + "/git/trees/\(release.tag_name)?recursive=1"), source: source, tag: release.tag_name)
            }
        }
        guard !assets.isEmpty else { throw Problem(L("Cette release ne contient aucun zip.", "This release has no zip.")) }
        return Offer(tag: release.tag_name, url: release.html_url, notes: release.body ?? "",
                     date: String((release.published_at ?? "").prefix(10)), assets: assets)
    }

    static func zips(inTree data: Data, source: Source, tag: String) -> [Asset] {
        struct Tree: Decodable { struct Node: Decodable { var path: String }; var tree: [Node] }
        return ((try? JSONDecoder().decode(Tree.self, from: data))?.tree ?? []).map(\.path).filter(Pick.isKextZip).map { path in
            let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            return Asset(name: (path as NSString).lastPathComponent,
                         browser_download_url: source.raw(escaped, tag: tag), digest: nil)
        }
    }

    /// Le bon kext d'une version. Si plusieurs zips conviennent, c'est leur contenu qui tranche.
    func kext(_ name: String, of source: Source, in offer: Offer, macOS: Int) async throws -> Kext {
        let zips = try Pick.candidates(offer, kext: name, variant: source.variant, macOS: macOS, choice: source.choices[name])
        guard zips.count <= 8 else { throw Ambiguous(kext: name, files: zips.map(\.name)) }
        var found: [(file: String, kext: Kext)] = []
        for zip in zips {
            let folder = try await open(zip, source: source, offer: offer)
            if let kext = Downloader.kexts(in: folder).first(where: { $0.executable == name }) { found.append((zip.name, kext)) }
        }
        if found.count > 1 { throw Ambiguous(kext: name, files: found.map(\.file)) }
        guard let only = found.first else {
            throw Problem(L("\(name).kext est absent de cette version.", "\(name).kext is not in this version."))
        }
        return only.kext
    }

    /// Tous les kexts d'une version, pour reconnaître ceux que l'EFI contient déjà.
    func contents(of offer: Offer, source: Source, installed: [String], macOS: Int) async throws -> [String] {
        var zips = try Pick.candidates(offer, kext: nil, variant: source.variant, macOS: macOS, choice: nil)
        if zips.count > 8 { zips = zips.filter { z in installed.contains { z.name.lowercased().hasPrefix($0.lowercased()) } } }
        var names: [String] = []
        for zip in zips.prefix(12) { names += Downloader.kexts(in: try await open(zip, source: source, offer: offer)).map(\.executable) }
        return Array(Set(names)).sorted()
    }

    /// Télécharge, contrôle et décompresse un zip. Un zip déjà ouvert n'est pas repris.
    func open(_ asset: Asset, source: Source, offer: Offer) async throws -> URL {
        let files = FileManager.default
        func safe(_ s: String) -> String { s.replacingOccurrences(of: "/", with: "_") }
        // Un dossier déjà ouvert : le contenu d'un build de développement.
        if asset.browser_download_url.hasSuffix("/"), let local = URL(string: asset.browser_download_url), local.isFileURL { return local }
        // Une release « alpha » permanente change de fichier sans changer de nom : l'empreinte les distingue.
        let print = asset.digest.map { "-" + $0.replacingOccurrences(of: "sha256:", with: "").prefix(12) } ?? ""
        let folder = cache.appendingPathComponent(safe(source.id)).appendingPathComponent(safe(offer.tag)).appendingPathComponent(safe(asset.name) + print)
        if files.fileExists(atPath: folder.path) { return folder }
        let work = cache.appendingPathComponent("tmp-" + UUID().uuidString)
        let content = work.appendingPathComponent("contenu")
        try files.createDirectory(at: content, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let zip = work.appendingPathComponent("kext.zip")
        do { try await Downloader.get(asset.browser_download_url).write(to: zip) } catch {
            guard let other = asset.alternate else { throw error }
            try await Downloader.get(other).write(to: zip)
        }
        if let digest = asset.digest, digest.hasPrefix("sha256:"), try sha256(zip) != String(digest.dropFirst(7)) {
            throw Problem(L("\(asset.name) est corrompu (empreinte SHA-256).", "\(asset.name) is damaged (SHA-256)."))
        }
        try unzip(zip, to: content)
        try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: content, to: folder)
        return folder
    }

    /// Les kexts d'un dossier, sans les greffons rangés dans un autre kext.
    static func kexts(in folder: URL) -> [Kext] {
        (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).sorted()
            .filter { $0.hasSuffix(".kext") && !$0.contains(".kext/") && !$0.contains("__MACOSX") && !$0.contains(".dSYM") }
            .compactMap { try? Kext(folder.appendingPathComponent($0)) }.filter { !$0.executable.isEmpty }
    }
}

// MARK: - Pages web de GitHub, sans limite horaire

enum Web {
    struct Entry { var tag: String; var updated: String; var html: String }

    static func all(_ pattern: String, in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }

    static func feed(_ repo: String) async throws -> [Entry] {
        parse(String(decoding: try await Downloader.get("https://github.com/\(repo)/releases.atom"), as: UTF8.self))
    }

    static func parse(_ atom: String) -> [Entry] {
        all("<entry>(.*?)</entry>", in: atom).compactMap { entry in
            guard let tag = all("/releases/tag/([^\"]+)\"", in: entry).first?.removingPercentEncoding else { return nil }
            return Entry(tag: tag, updated: all("<updated>(.*?)</updated>", in: entry).first ?? "",
                         html: all("<content[^>]*>(.*?)</content>", in: entry).first ?? "")
        }
    }

    /// La même liste que l'API, lue sur le site quand l'API refuse. Seules la dernière stable et la plus récente ont leurs fichiers.
    static func releases(_ repo: String, feed: [Entry]) async throws -> [Release] {
        let page = "https://github.com/\(repo)/releases"
        let latest = (try? await Downloader.fetch(page + "/latest"))?.url.flatMap { url in
            url.path.contains("/releases/tag/") ? url.lastPathComponent : nil
        }
        let stable = feed.firstIndex { $0.tag == latest }
        var list: [Release] = []
        for (i, entry) in feed.enumerated() {
            let early = entry.tag.range(of: "alpha|beta|rc|pre", options: [.regularExpression, .caseInsensitive]) != nil
            let prerelease = i != stable && (stable == nil || i < stable! || early)
            var assets: [Asset] = []
            if i == 0 || i == stable { assets = try await Web.assets(repo, tag: entry.tag) }
            list.append(Release(tag_name: entry.tag, prerelease: prerelease, draft: false, body: text(entry.html),
                                html_url: page + "/tag/" + entry.tag, published_at: entry.updated, assets: assets))
        }
        return list
    }

    /// Les fichiers d'une release.
    static func assets(_ repo: String, tag: String) async throws -> [Asset] {
        let tag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        let html = String(decoding: try await Downloader.get("https://github.com/\(repo)/releases/expanded_assets/\(tag)"), as: UTF8.self)
        var assets: [Asset] = []
        for path in all("href=\"(/[^\"]+/releases/download/[^\"]+)\"", in: html) where !assets.contains(where: { $0.browser_download_url.hasSuffix(path) }) {
            let name = (path as NSString).lastPathComponent
            assets.append(Asset(name: name.removingPercentEncoding ?? name, browser_download_url: "https://github.com" + path, digest: nil))
        }
        return assets
    }

    static func text(_ html: String) -> String {
        func plain(_ s: String) -> String {
            [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        }
        var s = plain(html)
        for (pattern, new) in [("\\n+", " "), ("<li[^>]*>", "\n- "), ("<h[1-6][^>]*>", "\n\n# "), ("</?code[^>]*>", "`"), ("<tr[^>]*>|<br[^>]*>|<p[^>]*>|</h[1-6]>|</ul>", "\n"),
                               ("</t[dh]>", " "), ("<[^>]+>", ""), ("- \\s*\\n+", "- "), (" *\\n *", "\n"), ("\\n{3,}", "\n\n")] {
            s = s.replacingOccurrences(of: pattern, with: new, options: .regularExpression)
        }
        return plain(s).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Builds de développement

/// Ce que l'intégration continue d'un dépôt a compilé depuis ses derniers commits, sans en faire une release.
extension Downloader {
    private static func isWanted(_ artifact: String) -> Bool {
        let n = artifact.lowercased()
        return !["dsym", "source", "log", "screen", "report", "coverage"].contains { n.contains($0) }
    }

    func devOffer(_ source: Source) async throws -> Offer {
        let raw = try await source.host == nil ? githubDev(source) : forgejoDev(source)
        var assets: [Asset] = []
        for asset in raw.assets.prefix(8) { assets += try await contents(of: asset, source: source, offer: raw) }
        guard !assets.isEmpty else { throw Problem(L("Le dernier build de développement ne contient aucun kext.", "The latest dev build has no kext.")) }
        var offer = raw
        offer.assets = assets
        return offer
    }

    /// Un artefact contient des zips, ou directement des kexts, parfois rangés par variante (Debug/, Release/).
    func contents(of asset: Asset, source: Source, offer: Offer) async throws -> [Asset] {
        let folder = try await open(asset, source: source, offer: offer), base = String(asset.name.dropLast(4))
        let paths = (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).sorted()
        let zips = paths.filter { Pick.isKextZip($0) && !$0.contains(".kext/") }
        if !zips.isEmpty { return zips.map { Asset(name: ($0 as NSString).lastPathComponent, browser_download_url: folder.appendingPathComponent($0).absoluteString) } }
        let folders = Set(Downloader.kexts(in: folder).map { $0.url.deletingLastPathComponent().path }).sorted()
        return folders.map { path in
            let inside = path.dropFirst(folder.path.count).split(separator: "/").map(String.init)
            return Asset(name: ([base] + inside).joined(separator: "-") + ".zip", browser_download_url: URL(fileURLWithPath: path, isDirectory: true).absoluteString)
        }
    }

    private func githubDev(_ source: Source) async throws -> Offer {
        struct Info: Decodable { var default_branch: String }
        struct List: Decodable {
            struct Artifact: Decodable {
                struct Run: Decodable { var id: Int; var repository_id: Int; var head_repository_id: Int; var head_branch: String?; var head_sha: String }
                var id: Int, name: String, expired: Bool, digest: String?, created_at: String?, workflow_run: Run?
            }
            var artifacts: [Artifact]
        }
        struct Run: Decodable { var conclusion: String?; var event: String }
        let branch = try JSONDecoder().decode(Info.self, from: await Downloader.get(source.api)).default_branch
        let all = try JSONDecoder().decode(List.self, from: await Downloader.get(source.api + "/actions/artifacts?per_page=100")).artifacts
        // Seulement la branche principale du dépôt lui-même : jamais le code proposé par quelqu'un d'autre.
        let own = all.filter { a in
            guard let run = a.workflow_run else { return false }
            return !a.expired && run.repository_id == run.head_repository_id && run.head_branch == branch && Downloader.isWanted(a.name)
        }
        for id in Array(Set(own.compactMap { $0.workflow_run?.id })).sorted(by: >).prefix(3) {
            let run = try JSONDecoder().decode(Run.self, from: await Downloader.get(source.api + "/actions/runs/\(id)"))
            guard run.conclusion == "success", !run.event.hasPrefix("pull_request") else { continue }
            let artifacts = own.filter { $0.workflow_run?.id == id }, sha = artifacts[0].workflow_run!.head_sha
            // GitHub demande un compte pour télécharger un artefact. nightly.link le relaie ; l'empreinte donnée par GitHub garantit que c'est le bon.
            let assets = artifacts.filter { $0.digest?.hasPrefix("sha256:") ?? false }.map { a in
                Asset(name: a.name.lowercased().hasSuffix(".zip") ? a.name : a.name + ".zip",
                      browser_download_url: "https://nightly.link/\(source.repo)/actions/artifacts/\(a.id).zip", digest: a.digest,
                      alternate: "https://nightly.link/\(source.repo)/actions/runs/\(id)/" + (a.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? a.name) + ".zip")
            }
            guard !assets.isEmpty else { continue }
            return Offer(tag: "dev " + sha.prefix(7), url: "https://github.com/\(source.repo)/commit/\(sha)", notes: await commits(source, branch: branch),
                         date: String((artifacts[0].created_at ?? "").prefix(10)), assets: assets)
        }
        throw Problem(L("Ce dépôt n'a pas de build de développement récent sur sa branche \(branch).", "This repository has no recent dev build on its \(branch) branch."))
    }

    /// Forgejo, comme le serveur de ChefKiss : ses « nightlies » sont les artefacts de ses actions.
    private func forgejoDev(_ source: Source) async throws -> Offer {
        struct Info: Decodable { var default_branch: String }
        struct List: Decodable {
            struct Task: Decodable { var head_branch: String, head_sha: String, run_number: Int, event: String, status: String, created_at: String? }
            var workflow_runs: [Task]
        }
        struct Artifacts: Decodable { struct One: Decodable { var name: String; var status: String? }; var artifacts: [One] }
        let site = "https://\(source.host!)/\(source.repo)"
        let branch = try JSONDecoder().decode(Info.self, from: await Downloader.get(source.api)).default_branch
        let tasks = try JSONDecoder().decode(List.self, from: await Downloader.get(source.api + "/actions/tasks?limit=50")).workflow_runs
        var tried = Set<Int>(), last: Error?
        for task in tasks.sorted(by: { $0.run_number > $1.run_number })
        where task.status == "success" && task.head_branch == branch && !task.event.hasPrefix("pull_request") && tried.count < 5 && tried.insert(task.run_number).inserted {
            do {
                let page = "\(site)/actions/runs/\(task.run_number)/artifacts"
                let found = try JSONDecoder().decode(Artifacts.self, from: await Downloader.get(page)).artifacts
                let assets = found.filter { $0.status != "expired" && Downloader.isWanted($0.name) }.map { a in
                    Asset(name: a.name.lowercased().hasSuffix(".zip") ? a.name : a.name + ".zip",
                          browser_download_url: page + "/" + (a.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? a.name))
                }
                guard !assets.isEmpty else { continue }
                return Offer(tag: "dev " + task.head_sha.prefix(7), url: "\(site)/commit/\(task.head_sha)", notes: "", date: String((task.created_at ?? "").prefix(10)), assets: assets)
            } catch { last = error }
        }
        throw last ?? Problem(L("Pas de nightly récente sur \(source.name).", "No recent nightly on \(source.name)."))
    }

    /// Les derniers commits, lus sur le site pour ne pas entamer la limite de l'API.
    private func commits(_ source: Source, branch: String) async -> String {
        guard let data = try? await Downloader.get("https://github.com/\(source.repo)/commits/\(branch).atom") else { return "" }
        return Web.all("<entry>(.*?)</entry>", in: String(decoding: data, as: UTF8.self)).prefix(15).compactMap { entry in
            guard let title = Web.all("<title>(.*?)</title>", in: entry).first else { return nil }
            return "- " + Web.text(title) + " (" + (Web.all("<updated>(.*?)</updated>", in: entry).first ?? "").prefix(10) + ")"
        }.joined(separator: "\n")
    }
}

// MARK: - Détection du dépôt, du canal et de la variante

/// Le build exact d'un kext installé.
struct Origin: Codable, Equatable {
    var tag: String
    var channel: Channel
    var variant: Variant
    /// Rien : le dépôt suivi.
    var repo: String?
}

struct Detection { var source: Source; var exact: Bool }

extension Kext {
    /// Les textes lisibles du programme : deux compilations d'un même fork en partagent presque tous.
    func texts() -> Set<String> {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("Contents/MacOS/\(executable)")) else { return [] }
        var found = Set<String>(), current: [UInt8] = []
        for byte in data.prefix(4_000_000) {
            if byte >= 32 && byte < 127 { current.append(byte); continue }
            if current.count >= 6 && current.count < 200 { found.insert(String(decoding: current, as: UTF8.self)) }
            current.removeAll(keepingCapacity: true)
        }
        return found
    }
    func likeness(to other: Kext) -> Double {
        let a = texts(), b = other.texts()
        let all = a.union(b).count
        return all == 0 ? 0 : Double(a.intersection(b).count) / Double(all)
    }
}

extension Downloader {
    /// La variante d'une version qui est exactement ce kext, s'il y en a une.
    private func match(_ old: Kext, _ source: Source, _ offer: Offer, macOS: Int) async -> Variant? {
        for variant in offer.variants {
            var trial = source
            trial.variant = variant
            if let new = try? await kext(old.executable, of: trial, in: offer, macOS: macOS), (try? compare(installed: old, published: new)) == .same { return variant }
        }
        return nil
    }

    /// D'où vient exactement ce kext : les builds de Dortania donnés, puis les releases.
    /// Quand des releases portent son numéro, seules celles-là sont ouvertes.
    func origin(of old: Kext, _ source: Source, in list: [Release], builds: [Offer] = [], macOS: Int) async -> Origin? {
        for build in builds.prefix(6) {
            if let variant = await match(old, source, build, macOS: macOS) { return Origin(tag: build.tag, channel: .build, variant: variant) }
        }
        let usable = list.filter { !$0.draft }, named = usable.filter { $0.tag_name.contains(old.version) }
        for release in (named.isEmpty ? usable : named).prefix(12) {
            guard let offer = try? await Downloader.offer(release, source: source) else { continue }
            if let variant = await match(old, source, offer, macOS: macOS) {
                return Origin(tag: release.tag_name, channel: release.prerelease ? .pre : .release, variant: variant)
            }
        }
        return nil
    }

    /// Kext usuel : même fichier que Dortania, ou plus récent que la release officielle -> Latest build.
    func detectUsual(_ old: Kext, product: String, build: Offer?, releases: [Release], macOS: Int) async -> Source {
        var source = Source(repo: Dortania.usual[product] ?? "", product: product, kexts: [old.executable])
        if let build, let variant = await match(old, source, build, macOS: macOS) {
            source.channel = .build
            source.variant = variant
        } else if let stable = try? Pick.release(releases, channel: .release) {
            if versionIsNewer(old.version, than: String(stable.tag_name.drop { !$0.isNumber })) { source.channel = .build }
        } else if build != nil { source.channel = .build }
        return source
    }

    /// Entre plusieurs dépôts : celui qui a publié ce fichier exact, sinon celui dont le programme est le plus proche.
    func detect(_ old: Kext, among candidates: [Source], releases: (Source) async throws -> [Release], macOS: Int) async -> Detection? {
        var best: (source: Source, likeness: Double)?
        for candidate in candidates {
            var source = candidate
            source.kexts = [old.executable]
            source.confirmed = false
            let list = (try? await releases(source)) ?? []
            guard let newest = try? Pick.release(list, channel: .pre) else {
                // Aucune release : reste ce que compile son intégration continue.
                source.channel = .dev
                guard let offer = try? await devOffer(source) else { continue }
                if let variant = await match(old, source, offer, macOS: macOS) { source.variant = variant }
                else if let first = offer.variants.first, !offer.variants.contains(source.variant) { source.variant = first }
                guard let new = try? await kext(old.executable, of: source, in: offer, macOS: macOS) else { continue }
                let near = candidates.count > 1 ? old.likeness(to: new) : 0
                source.reason = L("ce dépôt n'a que des builds de développement", "this repository only has dev builds")
                if near > (best?.likeness ?? -1) { best = (source, near) }
                continue
            }
            let stable = try? Pick.release(list, channel: .release)
            source.channel = stable == nil ? .pre : .release
            var closest: Double?
            for release in [stable, newest.tag_name == stable?.tag_name ? nil : newest].compactMap({ $0 }) {
                guard let offer = try? await Downloader.offer(release, source: source) else { continue }
                if let variant = await match(old, source, offer, macOS: macOS) {
                    source.channel = release.prerelease ? .pre : .release
                    source.variant = variant
                    source.reason = L("même fichier que \(release.tag_name)", "same file as \(release.tag_name)")
                    return Detection(source: source, exact: true)
                }
                guard let new = try? await kext(old.executable, of: source, in: offer, macOS: macOS) else { continue }
                // Plus récent que la release stable : il vient forcément d'une pre-release.
                if !release.prerelease, newest.prerelease, versionIsNewer(old.version, than: new.version) { source.channel = .pre }
                closest = max(closest ?? 0, candidates.count > 1 ? old.likeness(to: new) : 1)
            }
            guard let closest else { continue }
            source.reason = candidates.count > 1 ? L("le plus proche : \(Int(closest * 100)) % de textes en commun", "closest: \(Int(closest * 100))% of texts in common")
                                                 : L("dépôt connu pour ce kext", "known repository for this kext")
            if closest > (best?.likeness ?? -1) { best = (source, closest) }
        }
        return best.map { Detection(source: $0.source, exact: false) }
    }

    struct Repository: Decodable, Identifiable {
        var full_name: String, name: String, archived: Bool, stargazers_count: Int, pushed_at: String?, description: String?
        var id: String { full_name }
    }

    /// Les dépôts GitHub qui portent le nom d'un kext, forks compris, les plus suivis d'abord.
    static func search(_ kext: String) async throws -> [Repository] {
        struct Found: Decodable { var items: [Repository] }
        let data = try await get("https://api.github.com/search/repositories?q=\(kext)+in:name+fork:true&sort=stars&per_page=30")
        return try JSONDecoder().decode(Found.self, from: data).items
    }

    /// Pour un kext inconnu : les trois premiers dépôts qui ont exactement son nom.
    static func guesses(_ kext: String) async -> [Source] {
        ((try? await search(kext)) ?? []).filter { !$0.archived && $0.name.lowercased() == kext.lowercased() }.prefix(3).compactMap { Source.parse($0.full_name) }
    }
}

// MARK: - Changelog

enum Changelog {
    /// Les sections plus récentes que la version installée, ou au moins la première.
    static func sections(_ text: String, after installed: String) -> String {
        let title = try! NSRegularExpression(pattern: #"^#{1,4}\s*\[?v?(\d[\w.]*)"#)
        var result: [String] = [], count = 0
        for line in text.components(separatedBy: "\n") {
            let line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if let match = title.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), let range = Range(match.range(at: 1), in: line) {
                if count > 0, count >= 6 || !versionIsNewer(String(line[range]), than: installed) { break }
                count += 1
            }
            if count > 0 { result.append(line) }
        }
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Les notes des releases publiées depuis la version installée.
    static func notes(_ list: [Release], from release: Release, after installed: String, build: String? = nil) -> String {
        let rest = list.drop { $0.tag_name != release.tag_name }.filter { !$0.draft && (release.prerelease || !$0.prerelease) }
        var parts: [String] = []
        for (i, item) in rest.prefix(8).enumerated() {
            if i > 0, let build { if item.tag_name == build { break } }
            else if i > 0, !versionIsNewer(String(item.tag_name.drop { !$0.isNumber }), than: installed) { break }
            let body = (item.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { parts.append(rest.count > 1 && !body.hasPrefix("# ") ? "# \(item.tag_name)\n\(body)" : body) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Le fichier Changelog.md du dépôt, à cette étiquette ou ce commit.
    static func file(_ source: Source, tag: String) async -> String? {
        let base = source.host == nil ? "https://raw.githubusercontent.com/\(source.repo)/\(tag)/" : source.raw("", tag: tag)
        for name in ["Changelog.md", "CHANGELOG.md"] {
            if let data = try? await Downloader.get(base + name) { return String(decoding: data, as: UTF8.self) }
        }
        return nil
    }
}

// MARK: - Comparaison et préparation

enum Verdict: String, Codable { case same, update, newer }

/// Les numéros ne suffisent pas : NootedRed reste à 1.0.0 et ForbiddenItlwm à 0.7.0 d'une préversion à l'autre.
func compare(installed: Kext, published: Kext) throws -> Verdict {
    if try installed.fingerprint() == published.fingerprint() { return .same }
    return versionIsNewer(installed.version, than: published.version) ? .newer : .update
}

/// Prépare le dossier donné au script : les nouveaux kexts, sous les noms de dossier déjà utilisés dans l'EFI.
func stage(_ items: [(bundle: String, new: Kext)], in folder: URL, config: OCConfig, installed: [Kext]) throws {
    let files = FileManager.default
    try? files.removeItem(at: folder)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    for item in items {
        try config.check(new: item.new, as: item.bundle, installed: installed, alongside: items.map(\.new))
        try files.copyItem(at: item.new.url, to: folder.appendingPathComponent(item.bundle))
    }
}
