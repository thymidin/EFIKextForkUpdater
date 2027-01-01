import Foundation

/// Où en est OpenCore, puis la mise à jour préparée.
struct OCState {
    var channel: Channel = .release
    var variant: Variant = .release
    var offer: Offer?
    /// « 1.0.9 (2026-12-25) », lu dans la NVRAM.
    var installed: String?
    var status: Status = .unknown
    var changelog = ""
    /// Images exigées par OpenCanopy et absentes de l'EFI.
    var missing: [String] = []
    var plan: OCPlan?
}

struct OCPlan {
    var package: OCPackage
    var modules: [OCModule]
    /// Les facultatifs cochés.
    var chosen: Set<String> = []
    var migration: ConfigMigration
    /// Clés ajoutées pour lesquelles l'utilisateur préfère la valeur d'exemple.
    var examples: Set<String> = []
    var updatesConfig = true
    var diff = ""

    /// Sans config.plist, seules des clés manquantes sont tolérées par OpenCore : une conversion ne l'est pas.
    var configIsRequired: Bool { migration.changes.contains { $0.kind == .converted || $0.kind == .moved || $0.losesSetting } }
    var losses: [ConfigChange] { migration.changes.filter(\.losesSetting) }
    var changesSomething: Bool { !files.isEmpty || !migration.changes.isEmpty && (updatesConfig || configIsRequired) }
    var files: [OCModule] { modules.filter { !$0.same && ($0.required || chosen.contains($0.path)) } }
}

extension Model {
    private var ocSource: Source { Source(repo: "acidanthera/OpenCorePkg", product: "OpenCorePkg", kexts: [], channel: openCore.channel, variant: openCore.variant) }
    private var ocCurrent: URL { snapshot.appendingPathComponent("EFI") }

    /// La version qui a démarré ce Mac : REL-109-2026-12-25.
    private func runningOpenCore() async -> (version: String, variant: Variant, text: String)? {
        let text = await Task.detached { (try? launch("/usr/sbin/nvram", ["4D1FDA02-38C7-4A6A-9CC6-4BCCA8B30102:opencore-version"])) ?? "" }.value
        guard let word = text.split(whereSeparator: \.isWhitespace).last.map(String.init) else { return nil }
        let parts = word.split(separator: "-").map(String.init)
        guard parts.count >= 5, parts[1].count >= 3, parts[1].allSatisfy(\.isNumber) else { return nil }
        let version = parts[1].map(String.init).joined(separator: ".")
        return (version, parts[0] == "DBG" ? .debug : .release, "\(version) (\(parts[2...4].joined(separator: "-")))")
    }

    /// Canal et variante proposés d'office, comme pour les kexts.
    func checkOpenCore(keepChoice: Bool = false) async {
        let program = ocCurrent.appendingPathComponent("OC/OpenCore.efi")
        guard hasRead, files.fileExists(atPath: program.path) else { openCore = OCState(); return }
        var state = openCore
        state.plan = nil
        state.status = .checking
        openCore = state
        do {
            let running = await runningOpenCore()
            state.installed = running?.text
            let exact = (try? sha256(program)).flatMap { BuildIndex.current.origin(of: $0, kext: "OpenCore") }
            if let exact { state.installed = exact.tag }
            if !keepChoice {
                if let kept = defaults.string(forKey: "ocChannel").flatMap(Channel.init) { state.channel = kept }
                else if let exact { state.channel = exact.channel }
                else if let running, let stable = try? Pick.release(await releases(ocSource), channel: .release) {
                    state.channel = versionIsNewer(running.version, than: stable.tag_name) ? .build : .release
                }
                state.variant = EFIFile.variant(program) ?? running?.variant ?? .release
            }
            openCore = state
            let offer = try await offer(for: ocSource), package = try await package(offer)
            state.offer = offer
            let modules = package.modules(current: ocCurrent, config: try PlistText(Data(contentsOf: ocCurrent.appendingPathComponent("OC/config.plist"))))
            let version = String(offer.tag.split(separator: " ").first ?? "")
            let current = exact.map { String($0.tag.split(separator: " ").first ?? "") } ?? running?.version
            state.missing = try await canopy(offer).missing(current: ocCurrent, config: PlistText(Data(contentsOf: ocCurrent.appendingPathComponent("OC/config.plist"))))
            if modules.filter(\.required).allSatisfy(\.same) { state.status = state.missing.isEmpty ? .upToDate : .update }
            else if let current, versionIsNewer(current, than: version) { state.status = .newer }
            else { state.status = .update }
            state.changelog = await changelog(ocSource, offer, installed: current ?? "0", build: nil)
        } catch { state.status = .failed(error.localizedDescription) }
        openCore = state
    }

    func setOpenCore(channel: Channel? = nil, variant: Variant? = nil) async {
        guard busy == nil else { return }
        if let channel { openCore.channel = channel; defaults.set(channel.rawValue, forKey: "ocChannel") }
        if let variant { openCore.variant = variant }
        busy = L("Recherche d'OpenCore…", "Looking for OpenCore…")
        await checkOpenCore(keepChoice: true)
        busy = nil
    }

    private func package(_ offer: Offer) async throws -> OCPackage {
        let zips = try Pick.candidates(offer, kext: nil, variant: openCore.variant, macOS: MacOS.current, choice: nil).filter { $0.name.hasPrefix("OpenCore-") }
        guard zips.count == 1 else { throw Problem(L("Archive d'OpenCore introuvable.", "OpenCore archive not found.")) }
        return try OCPackage(await loader.open(zips[0], source: ocSource, offer: offer))
    }

    // MARK: Préparation

    /// Calcule tout sans rien toucher : modules, changements de config.plist, avis d'ocvalidate.
    func prepareOpenCore() async {
        guard busy == nil, let offer = openCore.offer else { return }
        busy = L("Préparation d'OpenCore…", "Preparing OpenCore…")
        defer { busy = nil }
        do {
            let package = try await package(offer), current = ocCurrent, config = current.appendingPathComponent("OC/config.plist")
            let obstacles = try OCPackage.obstacles(current, config: OCConfig(config))
            guard obstacles.isEmpty else { throw Problem(obstacles.joined(separator: "\n")) }
            let data = try Data(contentsOf: config)
            var modules = package.modules(current: current, config: try PlistText(data))
            // Un nouvel OpenCanopy peut exiger de nouvelles images. Sans elles, le sélecteur passerait en mode texte : on n'installe pas.
            for path in try await canopy(offer).missing(current: current, config: try PlistText(data)) {
                modules.append(OCModule(path: path, group: .resources, required: true, same: false, file: try await image(path), isNew: true))
            }
            // Drivers et images publiés à part. Sans réseau, ils ne sont pas proposés.
            if let tree = try? await Downloader.get("https://api.github.com/repos/\(OCBinaryData.repo)/git/trees/master?recursive=1") {
                modules += await Task.detached { OCBinaryData.modules(current: current, tree: tree) }.value
            }
            let migration = try await migrate(data, package, offer, examples: [])
            openCore.plan = OCPlan(package: package, modules: modules, migration: migration, diff: await difference(data, migration.data))
        } catch { show(error) }
    }

    private func migrate(_ data: Data, _ package: OCPackage, _ offer: Offer, examples: Set<String>) async throws -> ConfigMigration {
        let manual = try await manual(offer), work = support.appendingPathComponent("Work")
        try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try await Task.detached {
            let samples = try package.samples.map { try PlistText(Data(contentsOf: $0)) }
            return try ConfigMigrator(samples: samples, manual: manual, validator: OCValidate(tool: package.validator)).migrate(data, examples: examples, in: work)
        }.value
    }

    /// Un fichier du code d'OpenCore, à la version précise qui est proposée.
    private func source(_ path: String, _ offer: Offer) async throws -> String {
        let tag = openCore.channel == .build ? (offer.url as NSString).lastPathComponent : offer.tag
        let file = loader.cache.appendingPathComponent("OpenCore-" + (tag + "-" + path).replacingOccurrences(of: "/", with: "_"))
        if let kept = try? String(contentsOf: file, encoding: .utf8) { return kept }
        let data = try await Downloader.get("https://raw.githubusercontent.com/acidanthera/OpenCorePkg/\(tag)/\(path)")
        try? files.createDirectory(at: loader.cache, withIntermediateDirectories: true)
        try? data.write(to: file)
        return String(decoding: data, as: UTF8.self)
    }
    private func manual(_ offer: Offer) async throws -> OCManual { OCManual(try await source("Docs/Configuration.tex", offer)) }
    private func canopy(_ offer: Offer) async throws -> OCCanopy {
        try await OCCanopy(source: source("Platform/OpenCanopy/GuiApp.c", offer), header: source("Platform/OpenCanopy/GuiApp.h", offer))
    }

    private func image(_ path: String) async throws -> URL {
        let folder = support.appendingPathComponent("Work/images"), file = folder.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_"))
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        for address in OCCanopy.addresses(path) {
            guard let data = try? await Downloader.get(address), data.count > 16, !path.hasSuffix(".icns") || data.starts(with: Data("icns".utf8)) else { continue }
            try data.write(to: file)
            return file
        }
        throw Problem(L("Le nouvel OpenCanopy exige \(path), introuvable. Sans elle, le sélecteur passerait en mode texte : rien n'est installé.",
                        "The new OpenCanopy needs \(path), which can't be found. Without it the picker would fall back to text: nothing is installed."))
    }

    private func difference(_ old: Data, _ new: Data) async -> String {
        guard old != new else { return "" }
        let work = support.appendingPathComponent("Work"), a = work.appendingPathComponent("avant.plist"), b = work.appendingPathComponent("apres.plist")
        defer { for file in [a, b] { try? files.removeItem(at: file) } }
        guard (try? old.write(to: a)) != nil, (try? new.write(to: b)) != nil else { return "" }
        let text = await Task.detached { (try? launch("/bin/sh", ["-c", "/usr/bin/diff -U2 \"$1\" \"$2\"; true", "sh", a.path, b.path])) ?? "" }.value
        return text.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
    }

    func toggleModule(_ path: String) { openCore.plan?.chosen.formSymmetricDifference([path]) }
    func toggleModules(_ paths: [String], _ on: Bool) { if on { openCore.plan?.chosen.formUnion(paths) } else { openCore.plan?.chosen.subtract(paths) } }

    /// Refait et revérifie toute la migration avec ce choix.
    func useExample(_ id: String, _ on: Bool) async {
        guard busy == nil, var plan = openCore.plan, let offer = openCore.offer else { return }
        busy = L("Vérification…", "Checking…")
        defer { busy = nil }
        do {
            if on { plan.examples.insert(id) } else { plan.examples.remove(id) }
            let data = try Data(contentsOf: ocCurrent.appendingPathComponent("OC/config.plist"))
            plan.migration = try await migrate(data, plan.package, offer, examples: plan.examples)
            plan.diff = await difference(data, plan.migration.data)
            openCore.plan = plan
        } catch { show(error) }
    }

    // MARK: Installation

    func installOpenCore() async -> Bool {
        guard busy == nil, let partition, let plan = openCore.plan, plan.changesSomething else { return false }
        busy = L("Installation d'OpenCore…", "Installing OpenCore…")
        do {
            let old = try Data(contentsOf: ocCurrent.appendingPathComponent("OC/config.plist"))
            try? files.removeItem(at: stageFolder)
            for module in plan.files {
                let target = stageFolder.appendingPathComponent(module.path)
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let file = module.file { try files.copyItem(at: file, to: target) }
                else if let address = module.address {
                    let data = try await Downloader.get(address)
                    guard SHA1.git(data) == module.sha else { throw Problem(L("\(module.path) est corrompu.", "\(module.path) is damaged.")) }
                    try data.write(to: target)
                }
                if module.path.lowercased().hasSuffix(".efi"), try !EFIFile.read(target).is64 { throw Problem(L("\(module.path) n'est pas en 64 bits.", "\(module.path) is not 64-bit.")) }
            }
            if plan.migration.data != old, plan.updatesConfig || plan.configIsRequired {
                // Dernier contrôle, sur le fichier même qui sera copié.
                let target = stageFolder.appendingPathComponent("OC/config.plist")
                try plan.migration.data.write(to: target)
                try ConfigMigrator.verify(old, Data(contentsOf: target), plan.migration.changes)
                guard try OCValidate(tool: plan.package.validator).check(target).isReadable else { throw Problem(L("ocvalidate refuse config.plist.", "ocvalidate rejects config.plist.")) }
            }
            try await placeOpenCore(partition)
            openCore.plan = nil
            busy = nil
            await check()
            return true
        } catch { busy = nil; show(error); return false }
    }

    /// `stageFolder` contient les fichiers, rangés comme dans EFI/.
    func placeOpenCore(_ partition: String) async throws {
        let backup = newBackupFolder()
        setWriting(true)
        defer { setWriting(false) }
        _ = try await Root.run(["opencore", stageFolder.path, partition, backup.path, String(getuid()), ocCurrent.path],
                               reason: L("EFIKextForkUpdater veut mettre à jour OpenCore sur ta partition EFI.", "EFIKextForkUpdater wants to update OpenCore on your EFI partition."))
        await refreshMount()
        for path in (files.enumerator(atPath: stageFolder.path)?.compactMap { $0 as? String }) ?? [] {
            let from = stageFolder.appendingPathComponent(path), to = ocCurrent.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: from.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            try? files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.removeItem(at: to)
            try files.copyItem(at: from, to: to)
            if path == "OC/config.plist" {
                let copy = snapshot.appendingPathComponent("config.plist")
                try? files.removeItem(at: copy)
                try files.copyItem(at: from, to: copy)
            }
        }
        finishedWriting()
    }
}
