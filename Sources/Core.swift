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

/// Un dépôt GitHub. Tous ses kexts sont mis à jour ensemble.
struct Source: Codable, Identifiable, Equatable {
    var repo: String
    var title: String
    var kexts: [String]
    /// NootedRed (steve12311) ne publie que des préversions.
    var prereleases: Bool
    /// Kext -> fichier zip rangé dans le dépôt, lu à l'étiquette de la release (RyzenStatus).
    var files: [String: String] = [:]
    /// Appli à mettre à jour avant les kexts.
    var companion: String?
    var id: String { repo }

    static let defaults = [
        Source(repo: "steve12311/NootedRed", title: "NootedRed", kexts: ["NootedRed"], prereleases: true),
        Source(repo: "retropineaple/ForbiddenItlwm", title: "ForbiddenItlwm + BTLEAdvFixup",
               kexts: ["ForbiddenItlwm", "BTLEAdvFixup"], prereleases: false),
        Source(repo: "DrogaBox/ryzenstatus-utils", title: "RyzenStatus",
               kexts: ["AMDRyzenCPUPowerManagement", "SMCAMDProcessor", "AMDCCDScheduler"], prereleases: false,
               files: ["AMDRyzenCPUPowerManagement": "ReleaseAssets/AMDRyzenCPUPowerManagement-Kexts.zip",
                       "SMCAMDProcessor": "ReleaseAssets/AMDRyzenCPUPowerManagement-Kexts.zip",
                       "AMDCCDScheduler": "ReleaseAssets/AMDCCDScheduler-Kext.zip"],
               companion: "/Applications/RyzenStatus.app"),
    ]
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

// MARK: - macOS

enum MacOS {
    static let names = [13: "Ventura", 14: "Sonoma", 15: "Sequoia", 26: "Tahoe"]
    static var current: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }
    /// Darwin 24 = macOS 15, Darwin 25 = macOS 26.
    static func fromKernel(_ kernel: String) -> Int? {
        guard let darwin = Int(kernel.split(separator: ".").first ?? ""), darwin >= 20 else { return nil }
        return darwin >= 25 ? darwin + 1 : darwin - 9
    }
    static func named(in text: String) -> Int? {
        names.first { text.range(of: $0.value, options: .caseInsensitive) != nil }?.key
    }
}

// MARK: - Choix de la release et du fichier

enum Pick {
    static func release(_ list: [Release], for source: Source) throws -> Release {
        let usable = list.filter { r in
            !r.draft && (!source.files.isEmpty || r.assets.contains { $0.name.hasSuffix(".zip") })
        }
        if let found = usable.first(where: { source.prereleases || !$0.prerelease }) { return found }
        throw Problem(usable.isEmpty ? L("Ce dépôt ne publie aucun kext à télécharger.",
                "This repository publishes no kext to download.")
                                     : L("Ce dépôt n'a que des préversions : active « Préversions ».",
                "This repository only has pre-releases: turn on “Pre-releases”."))
    }

    /// Le bon zip : ni debug, ni research, et celui de la bonne version de macOS quand il y en a un par version.
    static func asset(_ assets: [Asset], kext: String, macOS: Int) throws -> Asset {
        let banned = ["debug", "research", "dsym", "source"]
        var zips = assets.filter { a in
            let n = a.name.lowercased()
            return n.hasSuffix(".zip") && !banned.contains { n.contains($0) }
        }
        let own = zips.filter { $0.name.lowercased().hasPrefix(kext.lowercased()) }
        if !own.isEmpty { zips = own }
        if zips.contains(where: { MacOS.named(in: $0.name) != nil }) {
            zips = zips.filter { MacOS.named(in: $0.name) == macOS }
            if zips.isEmpty { throw Problem(L("Pas de version de \(kext) pour macOS \(macOS) dans cette release.",
                "No \(kext) build for macOS \(macOS) in this release.")) }
        }
        guard zips.count == 1 else {
            throw Problem(zips.isEmpty ? L("Aucun zip pour \(kext) dans cette release.",
                "No zip for \(kext) in this release.")
                                       : L("Plusieurs zips possibles pour \(kext) : \(zips.map(\.name).joined(separator: ", ")).",
                "Several zips could be \(kext): \(zips.map(\.name).joined(separator: ", "))."))
        }
        return zips[0]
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

    func binaryHash() throws -> String { try sha256(url.appendingPathComponent("Contents/MacOS/\(executable)")) }
    func infoHash() throws -> String { try sha256(url.appendingPathComponent("Contents/Info.plist")) }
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
        case 403, 429: throw Problem(L("GitHub limite les requêtes pour l'instant. Réessaie dans une heure.",
                "GitHub is limiting requests for now. Try again in an hour."))
        case 404: throw Problem(L("Introuvable sur GitHub : \(address)",
                "Not found on GitHub: \(address)"))
        default: throw Problem(L("GitHub a répondu \(code).",
                "GitHub answered \(code)."))
        }
    }

    static func releases(_ repo: String) async throws -> [Release] {
        let data = try await get("https://api.github.com/repos/\(repo)/releases?per_page=15")
        return try JSONDecoder().decode([Release].self, from: data)
    }

    /// Le kext d'une release, décompressé. Un zip déjà téléchargé et vérifié n'est pas repris.
    func kext(_ name: String, of source: Source, in release: Release, macOS: Int) async throws -> Kext {
        var address = "", label = "", digest: String?
        if let file = source.files[name] {
            address = "https://raw.githubusercontent.com/\(source.repo)/\(release.tag_name)/\(file)"
            label = (file as NSString).lastPathComponent
        } else {
            let asset = try Pick.asset(release.assets, kext: name, macOS: macOS)
            address = asset.browser_download_url
            label = asset.name
            digest = asset.digest
        }
        let folder = cache.appendingPathComponent(source.repo.replacingOccurrences(of: "/", with: "_"))
            .appendingPathComponent(release.tag_name).appendingPathComponent(label)
        let files = FileManager.default
        if !files.fileExists(atPath: folder.path) {
            let work = cache.appendingPathComponent("tmp-" + UUID().uuidString)
            let content = work.appendingPathComponent("contenu")
            try files.createDirectory(at: content, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: work) }
            let zip = work.appendingPathComponent("kext.zip")
            try await Downloader.get(address).write(to: zip)
            if let digest, digest.hasPrefix("sha256:"), try sha256(zip) != String(digest.dropFirst(7)) {
                throw Problem(L("\(label) est corrompu (empreinte SHA-256).",
                "\(label) is damaged (SHA-256)."))
            }
            try unzip(zip, to: content)
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: content, to: folder)
        }
        return try Downloader.find(name, in: folder)
    }

    static func find(_ name: String, in folder: URL) throws -> Kext {
        let paths = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
        for path in paths.sorted(by: { $0.count < $1.count })
        where path.hasSuffix(".kext") && !path.contains("__MACOSX") && !path.contains(".dSYM") {
            if let kext = try? Kext(folder.appendingPathComponent(path)), kext.executable == name { return kext }
        }
        throw Problem(L("\(name).kext est absent du fichier téléchargé.",
                "\(name).kext is not in the downloaded file."))
    }
}

// MARK: - Comparaison et préparation

enum Verdict: String, Codable { case same, update, newer }

/// Les numéros ne suffisent pas : NootedRed reste à 1.0.0 et ForbiddenItlwm à 0.7.0 d'une préversion à l'autre.
func compare(installed: Kext, published: Kext) throws -> Verdict {
    if try installed.binaryHash() == published.binaryHash() { return .same }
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
