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
    case release, pre, build
    var label: String {
        switch self {
        case .release: return "Release"
        case .pre: return "Pre-release"
        case .build: return "Latest build"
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
    /// Fichiers choisis à la main quand plusieurs conviennent.
    var choices: [String: String] = [:]
    var id: String { ((host.map { $0 + "/" } ?? "") + repo).lowercased() }
    var name: String { (host.map { $0 + "/" } ?? "") + repo }
    var channels: [Channel] { product == nil ? [.release, .pre] : Channel.allCases }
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

/// Dépôts connus, proposés sans être imposés : plusieurs auteurs publient souvent le même kext.
enum Known {
    static func repos(for kext: String) -> [String] {
        switch kext {
        case "NootedRed": return ["steve12311/NootedRed", "git.chefkiss.dev/AppleHax/NootedRed"]
        case "ForbiddenItlwm", "BTLEAdvFixup": return ["retropineaple/ForbiddenItlwm"]
        case "AMDRyzenCPUPowerManagement", "SMCAMDProcessor": return ["DrogaBox/ryzenstatus-utils", "trulyspinach/SMCAMDProcessor"]
        case "AMDCCDScheduler", "GPUSensors": return ["DrogaBox/ryzenstatus-utils"]
        case "AirportItlwm", "itlwm": return ["OpenIntelWireless/itlwm", "kgp-macPro/AirportItlwm-Tahoe"]
        case "SimpleHDA": return ["laobamac/SimpleHDA"]
        case "ForgedInvariant": return ["git.chefkiss.dev/AppleHax/ForgedInvariant"]
        default: return []
        }
    }
    /// Applis à mettre à jour avant leurs kexts.
    static let companions = ["drogabox/ryzenstatus-utils": "/Applications/RyzenStatus.app"]
}

// MARK: - Catalogue de Dortania

struct Dortania {
    struct Product { var repo: String; var offer: Offer }
    var products: [String: Product] = [:]

    /// Kexts livrés dans le zip d'un autre.
    static let bundled = [
        "VirtualSMC": ["SMCBatteryManager", "SMCProcessor", "SMCSuperIO", "SMCLightSensor", "SMCDellSensors"],
        "BrcmPatchRAM": ["BlueToolFixup", "BrcmBluetoothInjector", "BrcmFirmwareData", "BrcmFirmwareRepo", "BrcmNonPatchRAM",
                         "BrcmNonPatchRAM2", "BrcmPatchRAM2", "BrcmPatchRAM3"],
        "IntelBluetoothFirmware": ["IntelBTPatcher"],
        "VoodooPS2": ["VoodooPS2Controller"],
        "VoodooI2C": ["VoodooI2CHID", "VoodooI2CELAN", "VoodooI2CSynaptics", "VoodooI2CFTE", "VoodooI2CAtmelMXT"],
        "VoodooRMI": ["RMISMBus", "RMII2C"],
    ]
    static func product(of kext: String) -> String { bundled.first { $0.value.contains(kext) }?.key ?? kext }

    init(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(L("Catalogue de Dortania illisible.", "Unreadable Dortania catalog."))
        }
        for (name, value) in root {
            guard let entry = value as? [String: Any], let version = (entry["versions"] as? [[String: Any]])?.first,
                  let commit = version["commit"] as? [String: Any], let address = commit["url"] as? String,
                  let links = version["links"] as? [String: Any] else { continue }
            let path = address.split(separator: "/").map(String.init)
            guard path.count > 3 else { continue }
            let hashes = version["hashes"] as? [String: Any] ?? [:]
            let assets = ["release", "debug"].compactMap { key -> Asset? in
                guard let link = links[key] as? String else { return nil }
                let hash = (hashes[key] as? [String: Any])?["sha256"] as? String
                return Asset(name: (link as NSString).lastPathComponent, browser_download_url: link, digest: hash.map { "sha256:" + $0 })
            }
            products[name] = Product(repo: path[2] + "/" + path[3], offer: Offer(
                tag: "\(version["version"] as? String ?? "?") (\((commit["sha"] as? String ?? "").prefix(7)))", url: address,
                notes: commit["message"] as? String ?? "", date: String((version["date_built"] as? String ?? "").prefix(10)), assets: assets))
        }
    }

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

// MARK: - Téléchargement

struct Downloader {
    var cache: URL

    static func get(_ address: String) async throws -> Data {
        guard let url = URL(string: address) else { throw Problem(L("Adresse invalide : \(address)",
                "Invalid address: \(address)")) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("EFIKextForkUpdater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return data
        case 403, 429: throw Problem(L("\(url.host ?? "") limite les requêtes pour l'instant. Réessaie dans une heure.",
                "\(url.host ?? "") is limiting requests for now. Try again in an hour."))
        case 404: throw Problem(L("Introuvable : \(address)",
                "Not found: \(address)"))
        default: throw Problem(L("\(url.host ?? "") a répondu \(code).",
                "\(url.host ?? "") answered \(code)."))
        }
    }

    static func releases(_ source: Source) async throws -> [Release] {
        let data = try await get(source.api + "/releases?per_page=15&limit=15")
        return try JSONDecoder().decode([Release].self, from: data)
    }

    /// Les zips de la release, ou à défaut ceux rangés dans le dépôt à cette étiquette.
    static func offer(_ release: Release, source: Source) async throws -> Offer {
        var assets = release.assets.filter { Pick.isKextZip($0.name) }
        if assets.isEmpty { assets = zips(inTree: try await get(source.api + "/git/trees/\(release.tag_name)?recursive=1"),
                                          source: source, tag: release.tag_name) }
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
    private func open(_ asset: Asset, source: Source, offer: Offer) async throws -> URL {
        let files = FileManager.default
        func safe(_ s: String) -> String { s.replacingOccurrences(of: "/", with: "_") }
        let folder = cache.appendingPathComponent(safe(source.id)).appendingPathComponent(safe(offer.tag)).appendingPathComponent(safe(asset.name))
        if files.fileExists(atPath: folder.path) { return folder }
        let work = cache.appendingPathComponent("tmp-" + UUID().uuidString)
        let content = work.appendingPathComponent("contenu")
        try files.createDirectory(at: content, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let zip = work.appendingPathComponent("kext.zip")
        try await Downloader.get(asset.browser_download_url).write(to: zip)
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
