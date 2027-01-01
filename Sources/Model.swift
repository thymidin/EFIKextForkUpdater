import AppKit
import ServiceManagement
import UserNotifications

enum Status: Equatable {
    case unknown, checking, upToDate, update, newer, skipped, absent, choose([String]), failed(String)
}

struct Installed: Equatable, Identifiable {
    var bundle: String
    var executable: String
    var version: String
    var published = ""
    /// Le build exact du kext installé, puis la release et la variante proposées.
    var origin: Origin?
    var publishedVariant = Variant.release
    var build: String? { origin?.tag }
    var publishedBuild: String?
    var status: Status
    var id: String { bundle }
}

struct Row: Identifiable {
    var source: Source
    var offer: Offer?
    var status: Status = .unknown
    var kexts: [Installed] = []
    var bootArgs: [BootArg] = []
    var warning: String?
    /// Les versions du canal, de la plus récente à la plus ancienne.
    var versions: [(tag: String, date: String)] = []
    var changelog = ""
    var id: String { source.id }
    var confirmed: Bool { source.confirmed != false }
    var title: String { source.product ?? (source.kexts.isEmpty ? source.repo : source.kexts.joined(separator: " + ")) }
}

/// Un kext de l'EFI dont personne ne connaît encore le dépôt.
struct Orphan: Identifiable {
    var bundle: String
    var executable: String
    var version: String
    var repos: [String]
    var id: String { bundle }
}

struct Backup: Identifiable {
    /// Fichiers d'OpenCore remplacés, rangés comme dans EFI/.
    var opencore: [String] = []
    var url: URL
    var date: Date
    var kexts: [String]
    var id: String { url.lastPathComponent }
}

@MainActor
final class Model: ObservableObject {
    static let shared = Model()

    @Published private(set) var rows: [Row] = []
    @Published private(set) var orphans: [Orphan] = []
    @Published private(set) var backups: [Backup] = []
    @Published var busy: String?
    private(set) var isWriting = false
    @Published private(set) var efiRead: Date?
    /// L'EFI a pu changer depuis la dernière lecture : pas encore lue depuis l'ouverture, ou montée entre-temps.
    @Published private(set) var mayHaveChanged = true
    private var isReading = false
    @Published private(set) var lastCheck: Date?
    @Published var message: String?
    @Published var choices: [String] = []
    /// Dossier où l'EFI est montée, s'il y en a un.
    @Published private(set) var efiMount: String?
    private var choosingToMount = false
    @Published var openCore = OCState()
    @Published var restartNeeded = false
    @Published private(set) var newVersion: Release?

    let defaults = UserDefaults.standard
    let files = FileManager.default
    let support: URL
    let loader: Downloader
    var snapshot: URL { support.appendingPathComponent("EFI") }
    var stageFolder: URL { support.appendingPathComponent("Stage") }
    private var backupsFolder: URL { support.appendingPathComponent("Backups") }
    private var sources: [Source] { didSet { save(sources, "sources2") } }
    /// Kexts que l'utilisateur ne veut pas mettre à jour, par nom de dossier.
    private var skipped: Set<String> {
        get { Set(defaults.stringArray(forKey: "skipped") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "skipped") }
    }
    /// Kexts usuels que l'utilisateur ne veut plus suivre.
    private var dismissed: Set<String> {
        get { Set(defaults.stringArray(forKey: "dismissed") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "dismissed") }
    }
    private var devBuilds: [String: (date: Date, value: Offer)] = [:]
    private var catalog: (date: Date, value: Dortania)?
    private var oldBuilds: Data?
    /// Les mises à jour cochées, par nom de dossier.
    @Published private(set) var selected: Set<String> = []
    private var known: [String: (date: Date, value: [Release])] = [:]
    var partition: String? {
        get { defaults.string(forKey: "partition") }
        set { defaults.set(newValue, forKey: "partition") }
    }

    var updates: [Row] { rows.filter { $0.status == .update && $0.confirmed } }
    var toConfirm: [Row] { rows.filter { !$0.confirmed } }
    var hasRead: Bool { efiRead != nil }

    private init() {
        support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EFIKextForkUpdater")
        loader = Downloader(cache: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EFIKextForkUpdater"))
        sources = (defaults.data(forKey: "sources2")).flatMap { try? JSONDecoder().decode([Source].self, from: $0) } ?? []
        // config.plist contient le numéro de série : dossier réservé à l'utilisateur.
        try? files.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lastCheck = defaults.object(forKey: "lastCheck") as? Date
        rows = sources.map { Row(source: $0) }
        Catalog.use(Data(Embedded.repositories.utf8))
        for (file, use) in lists { if let data = try? Data(contentsOf: support.appendingPathComponent(file.name)) { _ = use(data) } }
        readSnapshotDate()
        loadBackups()
        findOrphans()
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private func readSnapshotDate() {
        // La toute première version ne copiait pas les kexts en entier : il faut relire l'EFI.
        guard defaults.integer(forKey: "snapshotFormat") == 3 else { efiRead = nil; return }
        let config = snapshot.appendingPathComponent("config.plist").path
        efiRead = (try? files.attributesOfItem(atPath: config))?[.modificationDate] as? Date
    }

    // MARK: Liste des dépôts et index des builds

    private let lists: [(file: (name: String, address: String), use: (Data) -> Bool)] = [
        (("repositories.json", Catalog.address), { Catalog.use($0) }), (("builds.json", BuildIndex.address), { BuildIndex.use($0) }),
    ]
    private var listsRead: Date?

    /// Relit les deux listes sur GitHub. Sans réseau, les dernières lues restent en service.
    private func refreshLists() async {
        if let listsRead, -listsRead.timeIntervalSinceNow < 1800 { return }
        for (file, use) in lists {
            guard let data = try? await Downloader.get(file.address), use(data) else { continue }
            try? data.write(to: support.appendingPathComponent(file.name))
            listsRead = Date()
        }
    }

    // MARK: Lecture de l'EFI

    /// À l'ouverture de la fenêtre : l'EFI est toujours relue, avec le mot de passe si elle n'est pas montée.
    func opened() async {
        if hasRead { await readEFI(checksAnyway: true) } else { await check() }
    }

    /// Le bouton « Vérifier ». Démontée depuis la dernière lecture, l'EFI n'a pas pu changer : pas de mot de passe pour rien.
    func recheck() async {
        await refreshMount()
        if hasRead, mayHaveChanged || efiMount != nil { await readEFI(checksAnyway: true) } else { await check() }
    }

    /// Au retour sur la fenêtre : relit l'EFI si elle est montée, sans mot de passe.
    func cameBack() async {
        if await rereadMounted() { await check() }
    }

    /// Vrai si l'EFI montée n'est plus celle de la dernière lecture.
    private func rereadMounted() async -> Bool {
        guard busy == nil, hasRead, efiMount != nil else { return false }
        busy = L("Lecture de l'EFI…", "Reading the EFI…")
        defer { busy = nil }
        let out = support.appendingPathComponent("EFI-new"), old = snapshot
        try? files.removeItem(at: out)
        guard await scanMounted(out) != nil else { return false }
        let same = await Task.detached { (try? launch("/usr/bin/diff", ["-rq", old.path, out.path])) != nil }.value
        if same { try? files.removeItem(at: out) } else {
            try? files.removeItem(at: snapshot)
            guard (try? files.moveItem(at: out, to: snapshot)) != nil else { readSnapshotDate(); return false }
            readSnapshotDate()
        }
        mayHaveChanged = false
        return !same
    }

    /// EFI déjà montée et lisible : pas besoin du mot de passe.
    private func scanMounted(_ out: URL) async -> String? {
        await refreshMount()
        // Dossier des sauvegardes encore à root : la lecture en administrateur le rend à l'utilisateur.
        guard !files.fileExists(atPath: backupsFolder.path) || files.isWritableFile(atPath: backupsFolder.path) else { return nil }
        guard let partition, let efiMount, files.isReadableFile(atPath: efiMount + "/EFI/OC/Kexts") else { return nil }
        let arguments = ["-c", Embedded.efi, "efi.sh", "scan", out.path, partition, String(getuid())]
        let text = await Task.detached { try? launch("/bin/bash", arguments) }.value
        if text == nil { try? files.removeItem(at: out) }
        return text
    }

    /// `checksAnyway` : si le mot de passe est refusé, vérifie quand même avec la dernière lecture.
    func readEFI(from chosen: String? = nil, checksAnyway: Bool = false) async {
        guard busy == nil else { return }
        busy = L("Lecture de l'EFI…", "Reading the EFI…")
        isReading = true
        defer { isReading = false }
        let out = support.appendingPathComponent("EFI-new")
        try? files.removeItem(at: out)
        do {
            let text: String
            if chosen == nil, let read = await scanMounted(out) { text = read } else {
                text = try await Root.run(["scan", out.path, chosen ?? partition ?? "auto", String(getuid())],
                                          reason: L("EFIKextForkUpdater veut lire les kexts de ta partition EFI.",
                                                    "EFIKextForkUpdater wants to read the kexts on your EFI partition."))
            }
            partition = Root.value("PART", in: text)
            try? files.removeItem(at: snapshot)
            try files.moveItem(at: out, to: snapshot)
            defaults.set(3, forKey: "snapshotFormat")
            readSnapshotDate()
            await refreshMount()
            isReading = false
            mayHaveChanged = false
            busy = nil
            await check()
        } catch {
            busy = nil
            let text = error.localizedDescription
            if let range = text.range(of: "CHOIX:") {
                choosingToMount = false
                choices = text[range.upperBound...].split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.hasPrefix("disk") }
            } else if chosen == nil, partition != nil, !(error is CancellationError) {
                partition = nil  // Les numéros de disque changent d'un démarrage à l'autre.
                await readEFI(checksAnyway: checksAnyway)
            } else if checksAnyway, error is CancellationError {
                await check()
            } else {
                show(error)
            }
        }
    }

    // MARK: Monter et démonter l'EFI

    /// Relu à chaque montage ou démontage, même fait ailleurs que dans l'appli.
    func refreshMount() async {
        guard let partition else { efiMount = nil; return }
        let info = await Task.detached { (try? launch("/usr/sbin/diskutil", ["info", partition])) ?? "" }.value
        let now = efiMountPoint(info)
        // Montée ou démontée par l'utilisateur, et pas par une lecture ou une installation de l'appli.
        if now != efiMount, !isReading, !isWriting { mayHaveChanged = true }
        efiMount = now
    }

    func mountEFI(from chosen: String? = nil) async {
        guard busy == nil else { return }
        busy = L("Montage de l'EFI…", "Mounting the EFI…")
        defer { busy = nil }
        do {
            let text = try await Root.run(["mount", chosen ?? partition ?? "auto"],
                                          reason: L("EFIKextForkUpdater veut monter ta partition EFI.", "EFIKextForkUpdater wants to mount your EFI partition."))
            partition = Root.value("PART", in: text)
            await refreshMount()
            openEFI()
        } catch {
            let text = error.localizedDescription
            if let range = text.range(of: "CHOIX:") {
                choosingToMount = true
                choices = text[range.upperBound...].split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.hasPrefix("disk") }
            } else { show(error) }
        }
    }

    func unmountEFI() async {
        guard busy == nil, let partition else { return }
        // Dernière lecture avant de démonter : ce qui a été changé à la main est vu sans mot de passe.
        let changed = await rereadMounted(), isKnown = !mayHaveChanged
        defer { if changed { Task { await check() } } }
        busy = L("Démontage de l'EFI…", "Unmounting the EFI…")
        defer { busy = nil }
        do {
            // Souvent possible sans mot de passe.
            let done = await Task.detached { (try? launch("/usr/sbin/diskutil", ["unmount", partition])) != nil }.value
            if !done {
                _ = try await Root.run(["unmount", partition],
                                       reason: L("EFIKextForkUpdater veut démonter ta partition EFI.", "EFIKextForkUpdater wants to unmount your EFI partition."))
            }
        } catch { show(error) }
        await refreshMount()
        if isKnown, efiMount == nil { mayHaveChanged = false }
    }

    func openEFI() {
        guard let efiMount else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: efiMount))
    }

    /// Réponse à « laquelle démarre ce Mac ? ».
    func choosePartition(_ disk: String) async {
        let mounting = choosingToMount
        choosingToMount = false
        if mounting { await mountEFI(from: disk) } else { await readEFI(from: disk) }
    }

    // MARK: Vérification

    /// Vérifie toutes les sources, ou une seule après un changement de réglage.
    func check(only: String? = nil, notify: Bool = false) async {
        guard busy == nil else { return }
        busy = L("Recherche des versions…", "Looking for versions…")
        defer { busy = nil }
        if only == nil { known = [:]; catalog = nil }
        if only == nil { await refreshLists() }
        let config = hasRead ? try? OCConfig(snapshot.appendingPathComponent("config.plist")) : nil
        let kexts = installedKexts()
        if only == nil, let config { await follow(kexts, config: config) }
        busy = L("Recherche des versions…", "Looking for versions…")
        if only == nil { refreshRows() }
        let shown = Set(rows.map(\.id))
        for source in sources where only == nil ? shown.contains(source.id) : only == source.id {
            set(source.id) { $0.source = source; $0.status = .checking }
            let row = await examine(source, config: config, kexts: kexts)
            set(source.id) { $0 = row }
        }
        selected.formIntersection(updates.flatMap(updatable))
        guard only == nil else { return }
        busy = L("Recherche d'OpenCore…", "Looking for OpenCore…")
        await checkOpenCore()
        lastCheck = Date()
        defaults.set(lastCheck, forKey: "lastCheck")
        newVersion = await SelfUpdate.available(loader)
        defer { Task { await autoUpdateSelf() } }
        let fresh = updates.filter { !wasAnnounced($0) }
        if notify, !fresh.isEmpty { announce(fresh) }
    }

    private func set(_ id: String, _ change: (inout Row) -> Void) {
        if let i = rows.firstIndex(where: { $0.id == id }) { change(&rows[i]) }
    }

    private func installedKexts() -> [Kext] {
        guard hasRead else { return [] }
        let folder = snapshot.appendingPathComponent("kexts")
        return ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            .compactMap { try? Kext(folder.appendingPathComponent($0)) }
    }

    private func dortania() async throws -> Dortania {
        if let catalog, -catalog.date.timeIntervalSinceNow < 600 { return catalog.value }
        let value = try await Dortania.load()
        catalog = (Date(), value)
        return value
    }

    /// La version du canal choisi.
    func offer(for source: Source) async throws -> Offer {
        if source.channel == .build, let product = source.product {
            guard let entry = try await dortania().products[product] else {
                throw Problem(L("\(product) n'est plus dans le catalogue de Dortania.", "\(product) is no longer in the Dortania catalog."))
            }
            return entry.offer
        }
        if source.channel == .dev {
            if let kept = devBuilds[source.id], -kept.date.timeIntervalSinceNow < 1800 { return kept.value }
            let offer = try await loader.devOffer(source)
            devBuilds[source.id] = (Date(), offer)
            return offer
        }
        let list = try await releases(source)
        let release = try list.first { $0.tag_name == source.pinned } ?? Pick.release(list, channel: source.channel)
        return try await Downloader.offer(release, source: source)
    }

    func releases(_ source: Source) async throws -> [Release] {
        if let kept = known[source.id], -kept.date.timeIntervalSinceNow < 600 { return kept.value }
        let list = try await loader.releases(source)
        known[source.id] = (Date(), list)
        return list
    }

    /// Le build exact du kext installé : canal, variante et release. Chaque fichier n'est cherché qu'une fois.
    /// `offered` : la version proposée, quand c'est déjà ce fichier.
    private func origin(of old: Kext, _ source: Source, offered: Offer?, macOS: Int) async -> Origin? {
        if let exact = (try? old.digest()).flatMap({ BuildIndex.current.origin(of: $0, kext: old.executable) }) { return exact }
        let list = (try? await releases(source)) ?? []
        if let offered {
            let pre = list.first { $0.tag_name == offered.tag }?.prerelease ?? false
            return Origin(tag: offered.tag, channel: !source.channel.usesReleases ? source.channel : pre ? .pre : .release, variant: source.variant)
        }
        guard let print = try? old.fingerprint().joined(separator: " ") else { return nil }
        struct Kept: Codable { var origin: Origin? }
        let key = source.id + " " + print
        var found = defaults.data(forKey: "origins").flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
        if let kept = found[key] { return kept.origin }
        busy = L("Reconnaissance de \(old.executable)…", "Recognizing \(old.executable)…")
        var origin: Origin?
        if let product = source.product {
            let latest = try? await dortania().products[product]?.offer
            origin = await loader.origin(of: old, source, in: list, builds: latest.map { [$0] } ?? [], macOS: macOS)
            if origin == nil {
                if oldBuilds == nil { oldBuilds = try? await Downloader.get(Dortania.historyAddress) }
                let builds = oldBuilds.map { Dortania.history($0, product: product, version: old.version) } ?? []
                origin = await loader.origin(of: old, source, in: [], builds: builds, macOS: macOS)
            }
        } else {
            origin = await loader.origin(of: old, source, in: list, macOS: macOS)
        }
        // Sans réseau, rien n'est conclu.
        if origin != nil || !list.isEmpty {
            found[key] = Kept(origin: origin)
            save(found, "origins")
        }
        return origin
    }

    /// Ce qui a changé depuis la version installée.
    func changelog(_ source: Source, _ offer: Offer, installed: String, build: String?) async -> String {
        var notes = ""
        if source.channel.usesReleases, let list = try? await releases(source), let release = list.first(where: { $0.tag_name == offer.tag }) {
            notes = Changelog.notes(list, from: release, after: installed, build: build)
        }
        if notes.isEmpty {
            // Pour un build de Dortania, l'adresse de la version se termine par son commit.
            let tag = source.channel == .build ? (offer.url as NSString).lastPathComponent : offer.tag
            if let file = await Changelog.file(source, tag: tag) { notes = Changelog.sections(file, after: installed) }
        }
        return notes.isEmpty ? offer.notes : notes
    }

    private func examine(_ source: Source, config: OCConfig?, kexts: [Kext]) async -> Row {
        var row = Row(source: source)
        do {
            let offer = try await offer(for: source)
            row.offer = offer
            if source.channel.usesReleases, let list = try? await releases(source) {
                row.versions = Pick.list(list, channel: source.channel).map { ($0.tag_name, String(($0.published_at ?? "").prefix(10))) }
            }
            guard let config else { return row }
            row.warning = companionWarning(source, tag: offer.tag)
            for old in kexts where source.kexts.contains(old.executable) {
                var item = Installed(bundle: old.bundle, executable: old.executable, version: old.version, status: .skipped)
                if !skipped.contains(old.bundle) {
                    do {
                        let macOS = config.macOS(for: old.bundle, current: MacOS.current)
                        let new = try await loader.kext(old.executable, of: source, in: offer, macOS: macOS)
                        let verdict = try await Task.detached { try compare(installed: old, published: new) }.value
                        item.published = new.version
                        item.status = verdict == .same ? .upToDate : verdict == .newer ? .newer : .update
                        item.publishedBuild = offer.tag
                        item.publishedVariant = source.variant
                        item.origin = await origin(of: old, source, offered: verdict == .same ? offer : nil, macOS: macOS)
                        if verdict != .same, old.version == new.version || source.pinned != nil, item.origin?.variant == source.variant,
                           let list = try? await releases(source).map(\.tag_name), item.origin?.repo.map({ Source.parse($0)?.id == source.id }) ?? true, let mine = item.build.flatMap(list.firstIndex),
                           let theirs = list.firstIndex(of: offer.tag) {
                            // Même numéro : c'est l'ordre de publication qui dit lequel est le plus récent.
                            item.status = theirs > mine ? .newer : .update
                        }
                    } catch let error as Ambiguous { item.status = .choose(error.files) }
                    catch { item.status = .failed(error.localizedDescription) }
                }
                row.kexts.append(item)
            }
            row.status = summary(row.kexts.map(\.status))
            row.changelog = await changelog(source, offer, installed: row.kexts.first?.version ?? "0", build: row.kexts.first?.build)
            row.bootArgs = Notes.bootArgs(in: row.changelog, active: config.bootArgs)
        } catch {
            row.status = .failed(error.localizedDescription)
        }
        return row
    }

    private func summary(_ all: [Status]) -> Status {
        for status in all { if case .failed = status { return status } }
        for status in all { if case .choose = status { return status } }
        if all.isEmpty { return .absent }
        for status in [Status.update, .newer, .upToDate] where all.contains(status) { return status }
        return .skipped
    }

    private func companionWarning(_ source: Source, tag: String) -> String? {
        guard let path = Known.companions[source.id], let version = Bundle(url: URL(fileURLWithPath: path))?
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
        let wanted = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard versionIsNewer(wanted, than: version) else { return nil }
        let app = (path as NSString).lastPathComponent
        return L("Mets d'abord \(app) à jour : tu as la \(version), ces kexts vont avec la \(wanted).",
                 "Update \(app) first: you have \(version), these kexts go with \(wanted).")
    }

    // MARK: Choix des mises à jour

    /// Les kexts d'une carte qui ont une mise à jour.
    func updatable(_ row: Row) -> [String] { row.kexts.filter { $0.status == .update }.map(\.bundle) }

    /// Cocher un kext coche ceux du même dépôt, faits pour aller ensemble. Chacun peut ensuite être décoché.
    func select(_ bundle: String, in row: Row, _ on: Bool) {
        if on { selected.formUnion(updatable(row)) } else { selected.remove(bundle) }
    }
    func selectAll(_ on: Bool) { selected = on ? Set(updates.flatMap(updatable)) : [] }

    // MARK: Installation

    /// `goBack` : installer aussi une version plus ancienne que celle de l'EFI, demandé exprès.
    func install(_ chosen: [Row], only bundles: Set<String>, goBack: Bool = false) async {
        guard busy == nil, let partition, !chosen.isEmpty else { return }
        busy = L("Installation…", "Installing…")
        do {
            let config = try OCConfig(snapshot.appendingPathComponent("config.plist"))
            let kexts = installedKexts()
            var items: [(bundle: String, new: Kext)] = []
            for row in chosen {
                guard let offer = row.offer else { continue }
                for old in kexts where bundles.contains(old.bundle) && row.kexts.contains(where: { $0.bundle == old.bundle && ($0.status == .update || goBack && $0.status == .newer) }) {
                    let macOS = config.macOS(for: old.bundle, current: MacOS.current)
                    items.append((old.bundle, try await loader.kext(old.executable, of: row.source, in: offer, macOS: macOS)))
                }
            }
            guard !items.isEmpty else { busy = nil; return }
            try stage(items, in: stageFolder, config: config, installed: kexts)
            try await place(partition)
            selected.subtract(bundles)
            busy = nil
            await check()
        } catch { busy = nil; show(error) }
    }

    func restore(_ backup: Backup) async {
        guard busy == nil, let partition else { return }
        busy = L("Retour en arrière…", "Going back…")
        if !backup.opencore.isEmpty {
            do {
                try? files.removeItem(at: stageFolder)
                try files.copyItem(at: backup.url.appendingPathComponent("opencore"), to: stageFolder)
                try await placeOpenCore(partition)
                busy = nil
                await check()
            } catch { busy = nil; show(error) }
            return
        }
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
        let backup = newBackupFolder()
        let kexts = snapshot.appendingPathComponent("kexts")
        isWriting = true
        defer { isWriting = false }
        _ = try await Root.run(["install", stageFolder.path, partition, backup.path, String(getuid()), kexts.path],
                               reason: L("EFIKextForkUpdater veut remplacer des kexts sur ta partition EFI.",
                                         "EFIKextForkUpdater wants to replace kexts on your EFI partition."))
        await refreshMount()
        for name in try files.contentsOfDirectory(atPath: stageFolder.path) where name.hasSuffix(".kext") {
            let target = kexts.appendingPathComponent(name)
            try? files.removeItem(at: target)
            try files.copyItem(at: stageFolder.appendingPathComponent(name), to: target)
        }
        finishedWriting()
    }

    func newBackupFolder() -> URL {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        // Créé ici et pas par le script, pour qu'il appartienne à l'utilisateur.
        try? files.createDirectory(at: backupsFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return backupsFolder.appendingPathComponent(format.string(from: Date()))
    }

    func setWriting(_ on: Bool) { isWriting = on }

    func finishedWriting() {
        restartNeeded = true
        loadBackups()
        for old in backups.dropFirst(10) { try? files.removeItem(at: old.url) }
        loadBackups()
    }

    /// À la corbeille, et pas effacée : une erreur se rattrape.
    func delete(_ backup: Backup) {
        guard busy == nil else { return }
        do { try files.trashItem(at: backup.url, resultingItemURL: nil) } catch { show(error) }
        loadBackups()
    }

    private func loadBackups() {
        let names = ((try? files.contentsOfDirectory(atPath: backupsFolder.path)) ?? []).sorted(by: >)
        backups = names.compactMap { name in
            let url = backupsFolder.appendingPathComponent(name)
            let kexts = ((try? files.contentsOfDirectory(atPath: url.appendingPathComponent("kexts").path)) ?? []).filter { $0.hasSuffix(".kext") }.sorted()
            let date = (try? files.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
            let core = url.appendingPathComponent("opencore")
            let opencore = (files.enumerator(atPath: core.path)?.compactMap { $0 as? String } ?? []).filter { path in
                var isFolder: ObjCBool = false
                return files.fileExists(atPath: core.appendingPathComponent(path).path, isDirectory: &isFolder) && !isFolder.boolValue
            }.sorted()
            return kexts.isEmpty && opencore.isEmpty ? nil : Backup(opencore: opencore, url: url, date: date ?? .distantPast, kexts: kexts)
        }
    }

    // MARK: Sources

    /// Trouve d'office le dépôt, le canal et la variante de chaque kext de l'EFI.
    /// Les kexts usuels sont suivis tout de suite, les forks sont marqués « à confirmer ».
    private func follow(_ kexts: [Kext], config: OCConfig) async {
        var tried = Set<String>()
        for old in kexts where !old.executable.isEmpty && !dismissed.contains(old.executable) && tried.insert(old.executable).inserted {
            guard !sources.contains(where: { $0.kexts.contains(old.executable) }) else { continue }
            busy = L("Recherche du dépôt de \(old.executable)…", "Looking for the repository of \(old.executable)…")
            let macOS = config.macOS(for: old.bundle, current: MacOS.current)
            let product = Dortania.product(of: old.executable)
            // Le plus sûr : ce fichier exact est dans l'index, avec son dépôt.
            if let exact = (try? old.digest()).flatMap({ BuildIndex.current.origin(of: $0, kext: old.executable) }),
               let repo = exact.repo, var source = Source.parse(repo) {
                let official = Dortania.usual[product]?.lowercased() == repo.lowercased()
                source.product = official ? product : nil
                source.kexts = [old.executable]
                source.channel = exact.channel
                source.variant = exact.variant
                if !official {
                    source.confirmed = false
                    source.reason = L("même fichier que \(exact.tag)", "same file as \(exact.tag)")
                }
                if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i].kexts.append(old.executable) }
                else if official { sources.append(source) } else { sources.insert(source, at: 0) }
                refreshRows()
                continue
            }
            if let repo = Dortania.usual[product] {
                if let i = sources.firstIndex(where: { $0.product == product }) { sources[i].kexts.append(old.executable); continue }
                let build = try? await dortania().products[product]?.offer
                let list = (try? await releases(Source(repo: repo, kexts: []))) ?? []
                var source = await loader.detectUsual(old, product: product, build: build, releases: list, macOS: macOS)
                if let origin = await origin(of: old, source, offered: nil, macOS: macOS) {
                    source.channel = origin.channel
                    source.variant = origin.variant
                }
                sources.append(source)
                refreshRows()
                continue
            }
            var candidates = Array(Known.repos(for: old.executable).compactMap(Source.parse).prefix(4))
            if candidates.isEmpty { candidates = await Downloader.guesses(old.executable) }
            guard let found = await loader.detect(old, among: candidates, releases: { try await self.releases($0) }, macOS: macOS) else { continue }
            if let i = sources.firstIndex(where: { $0.id == found.source.id }) { sources[i].kexts.append(old.executable) }
            else { sources.insert(found.source, at: 0) }
            refreshRows()
        }
        refreshRows()
    }

    func confirm(_ chosen: [Row]) {
        for row in chosen { if let i = sources.firstIndex(where: { $0.id == row.id }) { sources[i].confirmed = true } }
        refreshRows()
    }

    private func refreshRows() {
        // Un kext retiré de l'EFI n'est plus affiché. Ses réglages sont gardés, au cas où il reviendrait.
        let present = Set(installedKexts().map(\.executable))
        rows = sources.filter { !hasRead || $0.kexts.contains(where: present.contains) }.map { source in
            guard var row = rows.first(where: { $0.id == source.id }) else { return Row(source: source) }
            row.source = source
            return row
        }
        findOrphans()
    }

    private func findOrphans() {
        let owned = Set(sources.flatMap(\.kexts))
        orphans = installedKexts().filter { !$0.executable.isEmpty && !owned.contains($0.executable) }.map {
            Orphan(bundle: $0.bundle, executable: $0.executable, version: $0.version, repos: Known.repos(for: $0.executable))
        }
    }

    /// Ajoute n'importe quel dépôt : ses zips sont ouverts et comparés aux kexts de l'EFI.
    func add(_ link: String) async {
        guard busy == nil else { return }
        guard var source = Source.parse(link) else {
            message = L("Colle le lien d'un dépôt, ou auteur/nom.", "Paste a repository link, or owner/name.")
            return
        }
        busy = L("Lecture de \(source.name)…", "Reading \(source.name)…")
        do {
            if source.host == nil { source.product = Dortania.usual.first { $0.value.lowercased() == source.repo.lowercased() }?.key }
            let list = try await loader.releases(source)
            known[source.id] = (Date(), list)
            source.channel = list.contains { !$0.draft && !$0.prerelease } ? .release : .pre
            let offer: Offer
            do { offer = try await Downloader.offer(Pick.release(list, channel: source.channel), source: source) } catch {
                // Pas de release exploitable : le dernier build de développement, s'il y en a un.
                source.channel = .dev
                do { offer = try await self.offer(for: source) } catch let other { throw Problem(error.localizedDescription + "\n" + other.localizedDescription) }
            }
            if let first = offer.variants.first, !offer.variants.contains(source.variant) { source.variant = first }
            let installed = Set(installedKexts().map(\.executable))
            let inside = try await loader.contents(of: offer, source: source, installed: Array(installed), macOS: MacOS.current)
            source.kexts = inside.filter(installed.contains)
            guard !source.kexts.isEmpty else {
                let list = inside.isEmpty ? L("aucun kext", "no kext") : inside.joined(separator: ", ")
                throw Problem(L("Rien à mettre à jour dans ton EFI depuis ce dépôt. Il contient : \(list).",
                                "Nothing in your EFI can be updated from this repository. It has: \(list)."))
            }
            if source.channel != .dev, let old = installedKexts().first(where: { source.kexts.contains($0.executable) }),
               let found = await loader.detect(old, among: [source], releases: { try await self.releases($0) }, macOS: MacOS.current) {
                source.channel = found.source.channel
                source.variant = found.source.variant
            }
            source.confirmed = true
            // Un kext n'a qu'une source : la dernière choisie.
            for i in sources.indices { sources[i].kexts.removeAll(where: source.kexts.contains) }
            sources.removeAll { $0.kexts.isEmpty || $0.id == source.id }
            sources.insert(source, at: 0)
            dismissed.subtract(source.kexts)
            refreshRows()
            busy = nil
            await check(only: source.id)
        } catch { busy = nil; show(error) }
    }

    func remove(_ source: Source) {
        dismissed.formUnion(source.kexts)
        sources.removeAll { $0.id == source.id }
        refreshRows()
    }

    private func change(_ source: Source, _ edit: (inout Source) -> Void) async {
        guard busy == nil, let i = sources.firstIndex(where: { $0.id == source.id }) else { return }
        edit(&sources[i])
        await check(only: source.id)
    }
    func setChannel(_ channel: Channel, for source: Source) async { await change(source) { $0.channel = channel; $0.reason = nil; $0.pinned = nil } }
    func setVersion(_ tag: String?, for source: Source) async { await change(source) { $0.pinned = tag } }
    func setVariant(_ variant: Variant, for source: Source) async { await change(source) { $0.variant = variant } }
    func choose(_ file: String, for kext: String, in source: Source) async { await change(source) { $0.choices[kext] = file.isEmpty ? nil : file } }

    func isSkipped(_ bundle: String) -> Bool { skipped.contains(bundle) }
    func toggleSkip(_ bundle: String, in source: Source) async {
        guard busy == nil else { return }
        skipped.formSymmetricDifference([bundle])
        await check(only: source.id)
    }

    // MARK: Démarrage et notifications

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { show(error) }
        }
    }

    /// Vrai au départ : l'appli se met à jour seule, sa fenêtre fermée.
    var updatesItself: Bool {
        get { defaults.object(forKey: "updatesItself") as? Bool ?? true }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: "updatesItself")
            if newValue { Task { await autoUpdateSelf() } }
        }
    }
    /// Renseigné par la fenêtre : on ne ferme pas l'appli sous les yeux de l'utilisateur.
    var windowIsOpen = false

    /// Recherche demandée par l'utilisateur.
    func checkSelf() async {
        guard busy == nil else { return }
        busy = L("Recherche d'une mise à jour de l'appli…", "Looking for an app update…")
        newVersion = await SelfUpdate.available(loader)
        busy = nil
        if newVersion == nil { message = L("Tu as la dernière version publiée (\(SelfUpdate.version)).", "You have the latest published version (\(SelfUpdate.version)).") }
    }

    func updateSelf() async {
        guard busy == nil, let newVersion else { return }
        busy = L("Mise à jour de l'appli…", "Updating the app…")
        do { try await SelfUpdate.install(newVersion, quietly: false) } catch { busy = nil; show(error) }
    }

    /// Une version qui n'a pas pu être installée n'est pas retentée seule : le bouton reste là.
    func autoUpdateSelf() async {
        guard updatesItself, !windowIsOpen, busy == nil, !isWriting, let newVersion,
              defaults.string(forKey: "triedVersion") != newVersion.tag_name else { return }
        defaults.set(newVersion.tag_name, forKey: "triedVersion")
        busy = L("Mise à jour de l'appli…", "Updating the app…")
        do { try await SelfUpdate.install(newVersion, quietly: true) } catch { busy = nil }
    }

    private func wasAnnounced(_ row: Row) -> Bool { defaults.string(forKey: "announced " + row.id) == row.offer?.tag }

    private func announce(_ fresh: [Row]) {
        for row in fresh { defaults.set(row.offer?.tag, forKey: "announced " + row.id) }
        let content = UNMutableNotificationContent()
        content.title = L("Mise à jour de kexts", "Kext updates")
        content.body = fresh.map { "\($0.title) \($0.offer?.tag ?? "")" }.joined(separator: ", ")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func show(_ error: Error) {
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

    static func available(_ loader: Downloader) async -> Release? {
        guard let release = try? await loader.releases(Source(repo: repo, kexts: [])).first(where: { !$0.draft && !$0.prerelease }),
              versionIsNewer(String(release.tag_name.drop { $0 == "v" }), than: version) else { return nil }
        return release
    }

    static func install(_ release: Release, quietly: Bool) async throws {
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
        process.arguments = ["-c", Embedded.update, "update.sh", String(getpid()), current.path, new.path, quietly ? "quietly" : ""]
        try process.run()
        await MainActor.run { NSApp.terminate(nil) }
    }
}
