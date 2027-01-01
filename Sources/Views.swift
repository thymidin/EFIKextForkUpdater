import SwiftUI

struct MainView: View {
    @ObservedObject var model: Model
    @State private var adding = false
    @State private var looking: String?
    @State private var confirming: [Row] = []
    @State private var goingBack = false
    @State private var bundles: Set<String> = []
    @State private var restoring: Backup?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if model.restartNeeded {
                    Section {
                        Label(L("Redémarre pour charger les nouveaux kexts. En cas de souci : démarre sur ta clé USB, puis reviens en arrière ici.",
                                "Restart to load the new kexts. If something goes wrong, boot from your USB key and go back from here."),
                              systemImage: "arrow.clockwise.circle.fill").foregroundStyle(.orange)
                    }
                }
                Section {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("Partition EFI", "EFI partition"))
                                Text(model.efiMount.map { L("Montée dans \($0)", "Mounted at \($0)") } ?? L("Démontée", "Not mounted"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: model.efiMount == nil ? "externaldrive" : "externaldrive.fill") }
                        Spacer()
                        if model.efiMount == nil {
                            Button(L("Monter…", "Mount…")) { Task { await model.mountEFI() } }
                        } else {
                            Button(L("Ouvrir", "Open")) { model.openEFI() }
                            Button(L("Démonter", "Unmount")) { Task { await model.unmountEFI() } }
                        }
                    }
                    .disabled(model.busy != nil)
                }
                if !model.hasRead {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("Commence par lire ton EFI", "Start by reading your EFI")).font(.headline)
                            Text(L("L'appli y trouve tes kexts et les compare aux versions publiées. Elle ne modifie rien à cette étape.",
                                   "The app finds your kexts there and compares them with the published versions. Nothing is changed at this step."))
                                .foregroundStyle(.secondary)
                            Button(L("Lire l'EFI…", "Read the EFI…")) { Task { await model.readEFI() } }.buttonStyle(.borderedProminent)
                        }
                    }
                }
                if model.hasRead, model.mayHaveChanged, model.efiMount == nil, model.busy == nil, let date = model.efiRead {
                    Label(L("L'EFI a pu changer depuis cette liste, lue le \(date.formatted(.dateTime.day().month().hour().minute())). « Vérifier » la relit.",
                            "The EFI may have changed since this list was read on \(date.formatted(.dateTime.day().month().hour().minute())). “Check now” reads it again."),
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if !model.toConfirm.isEmpty {
                    Section {
                        HStack {
                            Label(L("Dépôts détectés, à confirmer : \(model.toConfirm.count)", "Detected repositories to confirm: \(model.toConfirm.count)"),
                                  systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                            Spacer()
                            Button(L("Tout confirmer", "Confirm all")) { model.confirm(model.toConfirm) }.buttonStyle(.borderedProminent)
                        }
                        .disabled(model.busy != nil)
                    }
                }
                if model.openCore.status != .unknown { Section { OpenCoreCard(model: model) } }
                ForEach(model.rows) { row in
                    Section {
                        RowView(model: model, row: row, install: { back in
                            goingBack = back
                            bundles = Set(row.kexts.map(\.bundle))
                            confirming = [row]
                        }, repositories: { looking = $0 })
                    }
                }
                if !model.orphans.isEmpty {
                    Section {
                        ForEach(model.orphans) { orphan in
                            HStack {
                                Text(orphan.bundle)
                                Text(orphan.version).foregroundStyle(.secondary)
                                Spacer()
                                Button(L("Choisir le dépôt…", "Choose repository…")) { looking = orphan.executable }
                            }
                        }
                    } header: { Text(L("Kexts sans dépôt", "Kexts without a repository")) }
                    .disabled(model.busy != nil)
                }
                if !model.backups.isEmpty {
                    Section(L("Sauvegardes", "Backups")) {
                        ForEach(model.backups) { backup in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(backup.date, format: .dateTime.day().month().year().hour().minute())
                                    Text(backup.opencore.isEmpty ? backup.kexts.joined(separator: ", ") : "OpenCore : " + backup.opencore.joined(separator: ", ")).lineLimit(3).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L("Remettre…", "Go back…")) { restoring = backup }
                                Button(L("Supprimer", "Delete")) { model.delete(backup) }
                                    .help(L("Met cette sauvegarde à la corbeille", "Moves this backup to the Trash"))
                            }
                        }
                    }
                    .disabled(model.busy != nil)
                }
                Section(L("Réglages", "Settings")) {
                    Toggle(L("Ouvrir à la connexion et surveiller les nouveautés", "Open at login and watch for new versions"),
                           isOn: Binding(get: { model.opensAtLogin }, set: { model.opensAtLogin = $0 }))
                    Button(L("Ajouter un dépôt…", "Add a repository…")) { adding = true }.disabled(!model.hasRead)
                    Toggle(L("Mettre l'appli à jour automatiquement", "Update the app automatically"),
                           isOn: Binding(get: { model.updatesItself }, set: { model.updatesItself = $0 }))
                    LabeledContent("EFIKextForkUpdater \(SelfUpdate.version)") {
                        if let new = model.newVersion {
                            Button(L("Installer la \(new.tag_name)", "Install \(new.tag_name)")) { Task { await model.updateSelf() } }.buttonStyle(.borderedProminent)
                        } else {
                            Button(L("Rechercher une mise à jour", "Check for updates")) { Task { await model.checkSelf() } }
                        }
                    }
                }
                .disabled(model.busy != nil)
            }
            .formStyle(.grouped)
            Divider()
            footer.padding(12)
        }
        .frame(minWidth: 600, minHeight: 480)
        .sheet(isPresented: Binding(get: { model.openCore.plan != nil }, set: { if !$0, model.busy == nil { model.openCore.plan = nil } })) {
            if let plan = model.openCore.plan { OpenCoreSheet(model: model, plan: plan) }
        }
        .sheet(isPresented: $adding) { AddView(model: model) }
        .sheet(isPresented: Binding(get: { looking != nil }, set: { if !$0 { looking = nil } })) { RepositoriesView(model: model, kext: looking ?? "") }
        .alert(L("Problème", "Problem"), isPresented: Binding(get: { model.message != nil && model.openCore.plan == nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
        .confirmationDialog(L("Plusieurs partitions EFI ont OpenCore. Laquelle démarre ce Mac ?",
                              "Several EFI partitions have OpenCore. Which one boots this Mac?"),
                            isPresented: Binding(get: { !model.choices.isEmpty }, set: { if !$0 { model.choices = [] } })) {
            ForEach(model.choices, id: \.self) { disk in Button(disk) { Task { await model.choosePartition(disk) } } }
        }
        .confirmationDialog(goingBack ? L("Revenir à une version plus ancienne ?", "Go back to an older version?")
                                      : L("Remplacer ces kexts dans l'EFI ?", "Replace these kexts in the EFI?"),
                            isPresented: Binding(get: { !confirming.isEmpty }, set: { if !$0 { confirming = [] } })) {
            Button(L("Sauvegarder et installer", "Back up and install")) {
                let chosen = confirming
                let back = goingBack, only = bundles
                Task { await model.install(chosen, only: only, goBack: back) }
            }
        } message: { Text(confirmation) }
        .confirmationDialog(L("Remettre ces anciens fichiers ?", "Put these older files back?"),
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button(L("Remettre", "Put back")) { if let backup = restoring { Task { await model.restore(backup) } } }
        } message: { Text(((restoring?.opencore ?? []) + (restoring?.kexts ?? [])).joined(separator: "\n")) }
    }

    private var confirmation: String {
        var lines = confirming.flatMap { row in
            row.kexts.filter { bundles.contains($0.bundle) && ($0.status == .update || goingBack && $0.status == .newer) }.map { kext in
                "\(kext.bundle) : \(kext.change)"
            }
        }
        lines += confirming.compactMap(\.warning)
        let split = confirming.filter { !goingBack && !Set(model.updatable($0)).isSubset(of: bundles) }.map(\.title)
        if !split.isEmpty {
            lines.append(L("Attention : tu ne mets à jour qu'une partie de \(split.joined(separator: ", ")), alors que ces kexts vont ensemble.",
                           "Careful: you are updating only a part of \(split.joined(separator: ", ")), and these kexts go together."))
        }
        lines.append(L("config.plist et tes boot-args ne changent pas. Garde une clé USB de secours.",
                       "config.plist and your boot-args stay as they are. Keep a rescue USB key."))
        return lines.joined(separator: "\n")
    }

    private var footer: some View {
        HStack {
            if let busy = model.busy {
                ProgressView().controlSize(.small)
                Text(busy).foregroundStyle(.secondary)
            } else if let date = model.lastCheck {
                Text(L("Vérifié le ", "Checked ") + date.formatted(.dateTime.day().month().hour().minute())).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Vérifier", "Check now")) { Task { await model.recheck() } }.disabled(model.busy != nil)
            if !model.updates.isEmpty {
                let all = model.selected.count == model.updates.flatMap(model.updatable).count
                Button(all ? L("Tout décocher", "Uncheck all") : L("Tout cocher", "Check all")) { model.selectAll(!all) }.disabled(model.busy != nil)
            }
            Button(model.selected.isEmpty ? L("Mettre à jour…", "Update…") : L("Mettre à jour (\(model.selected.count))…", "Update (\(model.selected.count))…")) {
                goingBack = false
                bundles = model.selected
                confirming = model.updates.filter { !bundles.isDisjoint(with: model.updatable($0)) }
            }
            .buttonStyle(.borderedProminent).disabled(model.busy != nil || model.selected.isEmpty)
        }
    }
}

extension Installed {
    /// « 1.0.2 → 1.0.3 », « pre-release.2 → pre-release.4 » ou « Debug → Release » quand le numéro ne change pas.
    var change: String {
        guard version == published else { return "\(version) → \(published)" }
        let new = Pick.label(publishedBuild ?? published, version: version)
        guard let origin else { return L("build non reconnu", "unknown build") + " → " + new }
        let old = Pick.label(origin.tag, version: version)
        if origin.variant == publishedVariant { return "\(old) → \(new)" }
        return old == new ? "\(origin.variant.label) → \(publishedVariant.label)" : "\(old) \(origin.variant.label) → \(new) \(publishedVariant.label)"
    }
}

/// Ce que l'EFI contient vraiment : une couleur par canal et par variante, toujours avec son nom.
struct OriginBadges: View {
    let kext: Installed
    let followed: String

    var body: some View {
        HStack(spacing: 4) {
            if let origin = kext.origin {
                let repo = origin.repo ?? followed
                if repo.lowercased() == Known.original(of: kext.executable)?.lowercased() { badge("Original", .teal).help(repo) }
                else { badge("Fork · " + (repo.split(separator: "/").dropLast().last.map(String.init) ?? repo), .indigo).help(repo) }
                switch origin.channel {
                case .release: badge("Release", .green)
                case .pre: badge("Pre-release", .orange)
                case .build: badge("Latest build", .blue)
                case .dev: badge("Dev build", .pink)
                }
                switch origin.variant {
                case .release: EmptyView()
                case .research: badge("Research", .purple)
                case .debug: badge("Debug", .red)
                }
            } else if kext.status == .update || kext.status == .newer {
                badge(L("Non reconnu", "Unknown"), .gray)
                    .help(L("Ce fichier ne correspond à aucun build publié récemment : build plus ancien, ou kext modifié.",
                            "This file matches no recently published build: an older one, or a modified kext."))
            }
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.15), in: Capsule()).fixedSize()
    }
}

/// Tous les dépôts connus d'un kext, puis ceux trouvés sur GitHub.
struct RepositoriesView: View {
    @ObservedObject var model: Model
    let kext: String
    @Environment(\.dismiss) private var dismiss
    @State private var found: [Downloader.Repository]?
    @State private var problem: String?
    @State private var link = ""

    private var known: [String] { (Dortania.usual[Dortania.product(of: kext)].map { [$0] } ?? []) + Known.repos(for: kext) }
    /// Vérifiés par l'index : ils ont vraiment publié ce kext.
    private var indexed: [String] { BuildIndex.current.repos(for: kext).filter { r in !known.contains { $0.lowercased() == r.lowercased() } } }
    private var others: [Downloader.Repository] { (found ?? []).filter { r in !(known + indexed).contains { $0.lowercased() == r.full_name.lowercased() } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Dépôts pour \(kext)", "Repositories for \(kext)")).font(.headline)
            List {
                if !known.isEmpty {
                    Section(L("Connus", "Known")) { ForEach(known, id: \.self) { line($0, detail: nil) } }
                }
                if !indexed.isEmpty {
                    Section(L("Ont publié ce kext", "Have published this kext")) { ForEach(indexed, id: \.self) { line($0, detail: nil) } }
                }
                Section(L("Trouvés sur GitHub", "Found on GitHub")) {
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                    else if found == nil { ProgressView().controlSize(.small) }
                    ForEach(others) { repo in
                        line(repo.full_name, detail: "★ \(repo.stargazers_count) · \((repo.pushed_at ?? "").prefix(10))"
                             + (repo.archived ? L(" · archivé", " · archived") : ""))
                    }
                }
            }
            .frame(height: 280)
            Text(L("L'appli vérifie que le dépôt publie bien ce kext avant de le suivre.", "The app checks that the repository publishes this kext before following it."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(L("Autre lien", "Another link"), text: $link, prompt: Text(L("Coller un lien", "Paste a link"))).textFieldStyle(.roundedBorder)
                Button(L("Ajouter", "Add")) { use(link) }.disabled(link.isEmpty)
                Button(L("Fermer", "Close"), role: .cancel) { dismiss() }
            }
        }
        .padding(20).frame(width: 520)
        .task {
            do { found = try await Downloader.search(kext) } catch { problem = error.localizedDescription }
        }
    }

    private func line(_ repo: String, detail: String?) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(repo)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if model.rows.contains(where: { $0.source.kexts.contains(kext) && $0.source.id == Source.parse(repo)?.id }) {
                Text(L("suivi", "followed")).foregroundStyle(.green)
            } else { Button(L("Utiliser", "Use")) { use(repo) } }
        }
    }

    private func use(_ repo: String) {
        dismiss()
        Task { await model.add(repo) }
    }
}

struct RowView: View {
    @ObservedObject var model: Model
    let row: Row
    /// Faux : mettre à jour. Vrai : revenir à la version publiée, plus ancienne.
    let install: (Bool) -> Void
    /// Ouvre la liste des dépôts d'un kext.
    let repositories: (String) -> Void
    @State private var showsNotes: Bool?

    private var variants: [Variant] { Set((row.offer?.variants ?? []) + [row.source.variant]).sorted() }

    var body: some View {
        Group {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.headline)
                    Text(row.source.name + (row.offer.map { " · \($0.tag) · \($0.date)" } ?? "")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                badge
                if !row.confirmed { Button(L("Confirmer", "Confirm")) { model.confirm([row]) } }
                if row.status == .update, row.confirmed { Button(L("Mettre à jour…", "Update…")) { install(false) } }
                if row.status == .newer, row.confirmed { Button(L("Revenir…", "Go back…")) { install(true) } }
                Menu {
                    if let url = row.offer.flatMap({ URL(string: $0.url) }) { Link(L("Voir en ligne", "View online"), destination: url) }
                    if !row.source.choices.isEmpty, let kext = row.source.choices.keys.sorted().first {
                        Button(L("Oublier le fichier choisi", "Forget the chosen file")) { Task { await model.choose("", for: kext, in: row.source) } }
                    }
                    ForEach(row.source.kexts, id: \.self) { kext in
                        Button(L("Autres dépôts pour \(kext)…", "Other repositories for \(kext)…")) { repositories(kext) }
                    }
                    Button(L("Ne plus suivre", "Stop following"), role: .destructive) { model.remove(row.source) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if !row.confirmed {
                Label(L("À confirmer", "To confirm") + (row.source.reason.map { " · " + $0 } ?? ""), systemImage: "questionmark.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
            // Dans un formulaire, un menu avec son titre prend toute la largeur : à deux sur une ligne, ils débordaient.
            HStack(spacing: 6) {
                Text(L("Canal", "Channel")).foregroundStyle(.secondary)
                Picker(L("Canal", "Channel"), selection: Binding(get: { row.source.channel }, set: { c in Task { await model.setChannel(c, for: row.source) } })) {
                    ForEach(row.source.channels, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
                if variants.count > 1 {
                    Text(L("Variante", "Variant")).foregroundStyle(.secondary).padding(.leading, 12)
                    Picker(L("Variante", "Variant"), selection: Binding(get: { row.source.variant }, set: { v in Task { await model.setVariant(v, for: row.source) } })) {
                        ForEach(variants, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            if row.versions.count > 1 {
                HStack(spacing: 6) {
                    Text("Version").foregroundStyle(.secondary)
                    Picker("Version", selection: Binding(get: { row.source.pinned }, set: { v in Task { await model.setVersion(v, for: row.source) } })) {
                        Text(L("La plus récente", "Newest")).tag(String?.none)
                        Divider()
                        ForEach(row.versions, id: \.tag) { version in
                            Text(version.tag + " · " + version.date + (row.kexts.contains { $0.build == version.tag } ? L(" · installée", " · installed") : ""))
                                .tag(String?.some(version.tag))
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                    Spacer(minLength: 0)
                }
                .font(.callout)
            }
            if case .failed(let text) = row.status { Text(text).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            if let warning = row.warning, row.status == .update {
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            ForEach(row.kexts) { kext in
                HStack {
                    if kext.status == .update, row.confirmed {
                        Toggle(kext.bundle, isOn: Binding(get: { model.selected.contains(kext.bundle) }, set: { model.select(kext.bundle, in: row, $0) }))
                            .toggleStyle(.checkbox).labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(kext.bundle)
                            Text(kext.version).foregroundStyle(.secondary)
                        }
                        OriginBadges(kext: kext, followed: row.source.name)
                    }
                    Spacer()
                    state(of: kext)
                    Menu {
                        Button(model.isSkipped(kext.bundle) ? L("Mettre à jour de nouveau", "Update again") : L("Ne pas mettre à jour", "Don't update")) {
                            Task { await model.toggleSkip(kext.bundle, in: row.source) }
                        }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .font(.callout)
            }
        }
        .disabled(model.busy != nil)
        if !row.changelog.isEmpty {
            DisclosureGroup(L("Changelog", "Changelog") + (row.offer.map { " · " + $0.tag } ?? ""),
                            isExpanded: Binding(get: { showsNotes ?? (row.status == .update) }, set: { showsNotes = $0 })) {
                if !row.bootArgs.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("Boot-args cités", "Boot-args mentioned")).font(.caption.bold())
                        ForEach(row.bootArgs) { arg in
                            HStack {
                                Text(arg.name).monospaced()
                                Spacer()
                                if arg.active && arg.maybeRemoved {
                                    Text(L("actif, mais peut-être retiré", "on, but maybe removed")).foregroundStyle(.orange)
                                } else {
                                    Text(arg.active ? L("actif", "on") : L("absent", "off")).foregroundStyle(arg.active ? .green : .secondary)
                                }
                            }
                            .font(.caption)
                        }
                    }
                }
                ScrollView { ChangelogText(text: row.changelog) }.frame(maxHeight: 200)
            }
        }
    }

    @ViewBuilder private func state(of kext: Installed) -> some View {
        switch kext.status {
        case .update:
            Text(kext.change).foregroundStyle(.secondary)
                .help(kext.version == kext.published && kext.build == nil
                    ? L("Ton fichier ne correspond à aucune release récente : build plus ancien, ou kext que tu as modifié.",
                        "Your file matches no recent release: an older build, or a kext you changed.") : "")
        case .newer: Text(kext.change).foregroundStyle(.secondary)
        case .skipped: Text(L("non mis à jour", "not updated")).foregroundStyle(.secondary)
        case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
        case .choose(let files):
            Menu(L("Choisir le fichier", "Choose the file")) {
                ForEach(files, id: \.self) { file in Button(file) { Task { await model.choose(file, for: kext.executable, in: row.source) } } }
            }
            .fixedSize()
        default:
            if let build = kext.build, Pick.label(build, version: kext.version) != kext.version {
                Text(Pick.label(build, version: kext.version)).foregroundStyle(.secondary)
            }
            Image(systemName: "checkmark").foregroundStyle(.green)
        }
    }

    @ViewBuilder private var badge: some View {
        switch row.status {
        case .checking: ProgressView().controlSize(.small)
        case .upToDate: Text(L("À jour", "Up to date")).foregroundStyle(.green)
        case .newer: Text(L("Plus récent", "Newer")).foregroundStyle(.secondary)
        case .absent: Text(L("Absent de l'EFI", "Not in the EFI")).foregroundStyle(.secondary)
        case .skipped: Text(L("Non mis à jour", "Not updated")).foregroundStyle(.secondary)
        case .failed: Text(L("Erreur", "Error")).foregroundStyle(.red)
        case .unknown, .update, .choose: EmptyView()
        }
    }
}

struct AddView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Ajouter un dépôt", "Add a repository")).font(.headline)
            TextField(L("Lien du dépôt", "Repository link"), text: $link, prompt: Text(verbatim: "https://github.com/laobamac/SimpleHDA"))
                .textFieldStyle(.roundedBorder).onSubmit(add)
            Text(L("L'appli ouvre ses zips et reconnaît les kexts de ton EFI. GitHub, Forgejo et Gitea.",
                   "The app opens its zips and recognizes the kexts in your EFI. GitHub, Forgejo and Gitea.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Annuler", "Cancel"), role: .cancel) { dismiss() }
                Button(L("Ajouter", "Add"), action: add).buttonStyle(.borderedProminent).disabled(link.isEmpty)
            }
        }
        .padding(20).frame(width: 460)
    }

    private func add() {
        guard !link.isEmpty else { return }
        let text = link
        dismiss()
        Task { await model.add(text) }
    }
}

/// Le Markdown des notes, ligne par ligne : titres, listes, gras et liens.
struct ChangelogText: View {
    let text: String

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                view(of: line)
            }
        }
        .font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(of line: String) -> some View {
        let clean = line.trimmingCharacters(in: .whitespaces)
        if clean.isEmpty || clean.hasPrefix("```") || clean.hasPrefix("|--") || clean.hasPrefix("| --") {
            EmptyView()
        } else if clean.hasPrefix("#") {
            Text(inline(String(clean.drop { $0 == "#" || $0 == " " }))).font(.callout.bold()).padding(.top, 5)
        } else if clean.hasPrefix("- ") || clean.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(verbatim: "•")
                Text(inline(String(clean.dropFirst(2))))
            }
            .padding(.leading, line.hasPrefix(" ") ? 12 : 0)
        } else {
            Text(inline(clean))
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
