import AppKit
import ServiceManagement
import UserNotifications

/// La dernière release connue d'un dépôt.
struct Latest: Codable, Equatable {
    var tag: String
    var url: String
    var notes: String
    var date: String
}

enum Status: Equatable {
    case unknown, checking, upToDate, update, newer, absent, failed(String)
}

struct Installed: Equatable, Identifiable {
    var bundle: String
    var version: String
    var status: Status
    var id: String { bundle }
}

struct Row: Identifiable {
    var source: Source
    var latest: Latest?
    var status: Status = .unknown
    var kexts: [Installed] = []
    var bootArgs: [BootArg] = []
    var warning: String?
    var id: String { source.repo }
}

struct Backup: Identifiable {
    var url: URL
    var date: Date
    var kexts: [String]
    var id: String { url.lastPathComponent }
}

@MainActor
final class Model: ObservableObject {
    static let shared = Model()

    @Published private(set) var rows: [Row] = []
    @Published private(set) var backups: [Backup] = []
    @Published private(set) var busy: String?
    private(set) var isWriting = false
    @Published private(set) var efiRead: Date?
    @Published private(set) var lastCheck: Date?
    @Published var message: String?
    @Published var choices: [String] = []
    @Published var restartNeeded = false
    @Published private(set) var newVersion: Release?

    private let defaults = UserDefaults.standard
    private let files = FileManager.default
    private let support: URL
    private let loader: Downloader
    private var snapshot: URL { support.appendingPathComponent("EFI") }
    private var stageFolder: URL { support.appendingPathComponent("Stage") }
    private var backupsFolder: URL { support.appendingPathComponent("Backups") }
    private var sources: [Source] { didSet { save(sources, "sources") } }
    private var partition: String? {
        get { defaults.string(forKey: "partition") }
        set { defaults.set(newValue, forKey: "partition") }
    }

    var updates: [Row] { rows.filter { $0.status == .update } }
    var hasRead: Bool { efiRead != nil }

    private init() {
        support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EFIKextForkUpdater")
        loader = Downloader(cache: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EFIKextForkUpdater"))
        sources = (defaults.data(forKey: "sources")).flatMap { try? JSONDecoder().decode([Source].self, from: $0) } ?? Source.defaults
        // config.plist contient le numéro de série : dossier réservé à l'utilisateur.
        try? files.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lastCheck = defaults.object(forKey: "lastCheck") as? Date
        rows = sources.map { Row(source: $0) }
        readSnapshotDate()
        loadBackups()
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private func readSnapshotDate() {
        let config = snapshot.appendingPathComponent("config.plist").path
        efiRead = (try? files.attributesOfItem(atPath: config))?[.modificationDate] as? Date
    }

    // MARK: Lecture de l'EFI

    func readEFI(from chosen: String? = nil) async {
        guard busy == nil else { return }
        busy = L("Lecture de l'EFI…", "Reading the EFI…")
        let out = support.appendingPathComponent("EFI-new")
        try? files.removeItem(at: out)
        let names = Set(sources.flatMap(\.kexts)).sorted()
        do {
            let text = try await Root.run(["scan", out.path, chosen ?? partition ?? "auto", String(getuid())] + names,
                                          reason: L("EFIKextForkUpdater veut lire les kexts de ta partition EFI.",
                                                    "EFIKextForkUpdater wants to read the kexts on your EFI partition."))
            partition = Root.value("PART", in: text)
            try? files.removeItem(at: snapshot)
            try files.moveItem(at: out, to: snapshot)
            readSnapshotDate()
            busy = nil
            await check()
        } catch {
            busy = nil
            let text = error.localizedDescription
            if let range = text.range(of: "CHOIX:") {
                choices = text[range.upperBound...].split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.hasPrefix("disk") }
            } else if chosen == nil, partition != nil, !(error is CancellationError) {
                partition = nil  // Les numéros de disque changent d'un démarrage à l'autre.
                await readEFI()
            } else {
                show(error)
            }
        }
    }

    // MARK: Vérification

    func check(notify: Bool = false) async {
        guard busy == nil else { return }
        busy = L("Recherche sur GitHub…", "Checking GitHub…")
        defer { busy = nil }
        let before = Set(updates.map { "\($0.id) \($0.latest?.tag ?? "")" })
        let config = try? OCConfig(snapshot.appendingPathComponent("config.plist"))
        let kexts = installedKexts()
        for source in sources {
            set(source.repo) { $0.status = .checking }
            let row = await examine(source, config: config, kexts: kexts)
            set(source.repo) { $0 = row }
        }
        lastCheck = Date()
        defaults.set(lastCheck, forKey: "lastCheck")
        newVersion = await SelfUpdate.available()
        let fresh = updates.filter { !before.contains("\($0.id) \($0.latest?.tag ?? "")") && !wasAnnounced($0) }
        if notify, !fresh.isEmpty { announce(fresh) }
    }

    private func set(_ repo: String, _ change: (inout Row) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == repo }) { change(&rows[i]) }
    }

    private func installedKexts() -> [Kext] {
        let folder = snapshot.appendingPathComponent("kexts")
        return ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            .compactMap { try? Kext(folder.appendingPathComponent($0)) }
    }

    private func examine(_ source: Source, config: OCConfig?, kexts: [Kext]) async -> Row {
        var row = Row(source: source)
        do {
            let release = try await Pick.release(Downloader.releases(source.repo), for: source)
            let notes = release.body ?? ""
            row.latest = Latest(tag: release.tag_name, url: release.html_url, notes: notes, date: String((release.published_at ?? "").prefix(10)))
            save(release, "release " + source.repo)
            guard let config else { row.status = .unknown; return row }
            row.bootArgs = Notes.bootArgs(in: notes, active: config.bootArgs)
            row.warning = companionWarning(source, tag: release.tag_name)
            for old in kexts where source.kexts.contains(old.executable) {
                var item = Installed(bundle: old.bundle, version: old.version, status: .upToDate)
                do {
                    let macOS = config.macOS(for: old.bundle, current: MacOS.current)
                    let new = try await loader.kext(old.executable, of: source, in: release, macOS: macOS)
                    let verdict = try await Task.detached { try compare(installed: old, published: new) }.value
                    item.status = verdict == .same ? .upToDate : verdict == .newer ? .newer : .update
                } catch { item.status = .failed(error.localizedDescription) }
                row.kexts.append(item)
            }
            let all = row.kexts.map(\.status)
            if let failure = all.first(where: { if case .failed = $0 { return true } else { return false } }) { row.status = failure }
            else if all.isEmpty { row.status = .absent }
            else if all.contains(.update) { row.status = .update }
            else { row.status = all.contains(.newer) ? .newer : .upToDate }
        } catch {
            row.status = .failed(error.localizedDescription)
        }
        return row
    }

    private func companionWarning(_ source: Source, tag: String) -> String? {
        guard let path = source.companion, let version = Bundle(url: URL(fileURLWithPath: path))?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let wanted = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard versionIsNewer(wanted, than: version) else { return nil }
        let app = (path as NSString).lastPathComponent
        return L("Mets d'abord \(app) à jour : tu as la \(version), ces kexts vont avec la \(wanted).",
                 "Update \(app) first: you have \(version), these kexts go with \(wanted).")
    }

    // MARK: Installation

    func install(_ chosen: [Row]) async {
        guard busy == nil, let partition, !chosen.isEmpty else { return }
        busy = L("Installation…", "Installing…")
        do {
            let config = try OCConfig(snapshot.appendingPathComponent("config.plist"))
            let kexts = installedKexts()
            var items: [(bundle: String, new: Kext)] = []
            for row in chosen {
                guard let data = defaults.data(forKey: "release " + row.id) else { continue }
                let release = try JSONDecoder().decode(Release.self, from: data)
                for old in kexts where row.kexts.contains(where: { $0.bundle == old.bundle && $0.status == .update }) {
                    let macOS = config.macOS(for: old.bundle, current: MacOS.current)
                    items.append((old.bundle, try await loader.kext(old.executable, of: row.source, in: release, macOS: macOS)))
                }
            }
            try stage(items, in: stageFolder, config: config, installed: kexts)
            try await place(partition)
            busy = nil
            await check()
        } catch { busy = nil; show(error) }
    }

    func restore(_ backup: Backup) async {
        guard busy == nil, let partition else { return }
        busy = L("Retour en arrière…", "Going back…")
        do {
            let config = try OCConfig(snapshot.appendingPathComponent("config.plist"))
            let folder = backup.url.appendingPathComponent("kexts")
            let items = try backup.kexts.map { (bundle: $0, new: try Kext(folder.appendingPathComponent($0))) }
            try stage(items, in: stageFolder, config: config, installed: installedKexts())
            try await place(partition)
            busy = nil
            await check()
        } catch { busy = nil; show(error) }
    }

    /// Lance le script en administrateur, puis met à jour la copie locale de l'EFI.
    private func place(_ partition: String) async throws {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let backup = backupsFolder.appendingPathComponent(format.string(from: Date()))
        let kexts = snapshot.appendingPathComponent("kexts")
        isWriting = true
        defer { isWriting = false }
        _ = try await Root.run(["install", stageFolder.path, partition, backup.path, String(getuid()), kexts.path],
                               reason: L("EFIKextForkUpdater veut remplacer des kexts sur ta partition EFI.",
                                         "EFIKextForkUpdater wants to replace kexts on your EFI partition."))
        for name in try files.contentsOfDirectory(atPath: stageFolder.path) where name.hasSuffix(".kext") {
            let target = kexts.appendingPathComponent(name)
            try? files.removeItem(at: target)
            try files.copyItem(at: stageFolder.appendingPathComponent(name), to: target)
        }
        restartNeeded = true
        loadBackups()
        for old in backups.dropFirst(10) { try? files.removeItem(at: old.url) }
        loadBackups()
    }

    private func loadBackups() {
        let names = ((try? files.contentsOfDirectory(atPath: backupsFolder.path)) ?? []).sorted(by: >)
        backups = names.compactMap { name in
            let url = backupsFolder.appendingPathComponent(name)
            let kexts = ((try? files.contentsOfDirectory(atPath: url.appendingPathComponent("kexts").path)) ?? []).filter { $0.hasSuffix(".kext") }.sorted()
            let date = (try? files.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
            return kexts.isEmpty ? nil : Backup(url: url, date: date ?? .distantPast, kexts: kexts)
        }
    }

    // MARK: Sources

    func add(repo: String, kexts: [String], prereleases: Bool) async {
        var name = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = name.range(of: "github.com/") { name = String(name[range.upperBound...]) }
        let parts = name.split(separator: "/")
        guard parts.count >= 2, !kexts.isEmpty else {
            message = L("Il faut un dépôt (auteur/nom) et au moins un kext.", "Enter a repository (owner/name) and at least one kext.")
            return
        }
        name = "\(parts[0])/\(parts[1])"
        let source = Source(repo: name, title: kexts.joined(separator: " + "), kexts: kexts, prereleases: prereleases)
        sources.removeAll { $0.repo == name }
        sources.append(source)
        rows = sources.map { s in rows.first { $0.id == s.repo && s.repo != name } ?? Row(source: s) }
        await readEFI()  // Le binaire du nouveau kext n'a pas encore été lu.
    }

    func remove(_ source: Source) {
        sources.removeAll { $0.repo == source.repo }
        rows.removeAll { $0.id == source.repo }
    }

    func setPrereleases(_ on: Bool, for source: Source) async {
        guard busy == nil, let i = sources.firstIndex(where: { $0.repo == source.repo }) else { return }
        sources[i].prereleases = on
        set(source.repo) { $0.source.prereleases = on }
        await check()
    }

    // MARK: Démarrage et notifications

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { show(error) }
        }
    }

    func updateSelf() async {
        guard busy == nil, let newVersion else { return }
        busy = L("Mise à jour de l'appli…", "Updating the app…")
        do { try await SelfUpdate.install(newVersion) } catch { busy = nil; show(error) }
    }

    private func wasAnnounced(_ row: Row) -> Bool { defaults.string(forKey: "announced " + row.id) == row.latest?.tag }

    private func announce(_ fresh: [Row]) {
        for row in fresh { defaults.set(row.latest?.tag, forKey: "announced " + row.id) }
        let content = UNMutableNotificationContent()
        content.title = L("Mise à jour de kexts", "Kext updates")
        content.body = fresh.map { "\($0.source.title) \($0.latest?.tag ?? "")" }.joined(separator: ", ")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func show(_ error: Error) {
        if error is CancellationError { return }
        message = error.localizedDescription
    }
}

// MARK: - Script en administrateur

enum Root {
    static func run(_ arguments: [String], reason: String) async throws -> String {
        let command = (["/bin/bash", "-c", Embedded.efi, "efi.sh"] + arguments).map(quote).joined(separator: " ")
        do {
            return try await Task.detached {
                try launch("/usr/bin/osascript", [
                    "-e", "on run argv",
                    "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges without altering line endings",
                    "-e", "end run", "--", command, reason])
            }.value
        } catch {
            let text = error.localizedDescription
            if text.contains("(-128)") { throw CancellationError() }
            throw Problem(readable(text))
        }
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func value(_ key: String, in text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }

    /// Les messages du script sont écrits « français|anglais ».
    static func readable(_ text: String) -> String {
        var clean = text
        if let range = clean.range(of: "execution error: ") { clean = String(clean[range.upperBound...]) }
        clean = clean.replacingOccurrences(of: #" \(-?\d+\)$"#, with: "", options: .regularExpression)
        return clean.split(whereSeparator: \.isNewline).map { line in
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            return parts.count == 2 ? L(parts[0], parts[1]) : String(line)
        }.joined(separator: "\n")
    }
}

// MARK: - Mise à jour de l'appli

enum SelfUpdate {
    static let repo = "thymidin/EFIKextForkUpdater"
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    static func available() async -> Release? {
        guard let release = try? await Downloader.releases(repo).first(where: { !$0.draft && !$0.prerelease }),
              versionIsNewer(String(release.tag_name.drop { $0 == "v" }), than: version) else { return nil }
        return release
    }

    static func install(_ release: Release) async throws {
        let damaged = Problem(L("Le fichier de mise à jour est incomplet ou abîmé.", "The update file is incomplete or damaged."))
        guard let asset = release.assets.first(where: { $0.name == "EFIKextForkUpdater.zip" }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else { throw damaged }
        let current = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: current.deletingLastPathComponent().path),
              !current.path.contains("/AppTranslocation/") else {
            throw Problem(L("Place d'abord l'appli dans Applications.", "Move the app to Applications first."))
        }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("EFIKextForkUpdater-update-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appendingPathComponent("app.zip")
        try await Downloader.get(asset.browser_download_url).write(to: zip)
        guard try sha256(zip) == String(digest.dropFirst(7)) else { throw damaged }
        try unzip(zip, to: work)
        let new = work.appendingPathComponent("EFIKextForkUpdater.app")
        try launch("/usr/bin/codesign", ["--verify", "--strict", new.path])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Embedded.update, "update.sh", String(getpid()), current.path, new.path]
        try process.run()
        await MainActor.run { NSApp.terminate(nil) }
    }
}
