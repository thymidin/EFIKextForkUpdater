import SwiftUI

struct MainView: View {
    @ObservedObject var model: Model
    @State private var adding = false
    @State private var confirming: [Row] = []
    @State private var goingBack = false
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
                ForEach(model.rows) { row in
                    Section {
                        RowView(model: model, row: row) { back in goingBack = back; confirming = [row] }
                    }
                }
                if !model.orphans.isEmpty {
                    Section {
                        ForEach(model.orphans) { orphan in
                            HStack {
                                Text(orphan.bundle)
                                Text(orphan.version).foregroundStyle(.secondary)
                                Spacer()
                                Menu(L("Choisir le dépôt", "Choose repository")) {
                                    ForEach(orphan.repos, id: \.self) { repo in Button(repo) { Task { await model.add(repo) } } }
                                    if !orphan.repos.isEmpty { Divider() }
                                    Button(L("Coller un lien…", "Paste a link…")) { adding = true }
                                }
                                .fixedSize()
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
                                    Text(backup.kexts.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L("Remettre…", "Go back…")) { restoring = backup }
                            }
                        }
                    }
                }
                Section(L("Réglages", "Settings")) {
                    Toggle(L("Ouvrir à la connexion et surveiller les nouveautés", "Open at login and watch for new versions"),
                           isOn: Binding(get: { model.opensAtLogin }, set: { model.opensAtLogin = $0 }))
                    LabeledContent(L("EFI lue", "EFI read")) {
                        HStack {
                            if let date = model.efiRead { Text(date, format: .dateTime.day().month().hour().minute()) }
                            Button(L("Relire…", "Read again…")) { Task { await model.readEFI() } }
                        }
                    }
                    Button(L("Ajouter un dépôt…", "Add a repository…")) { adding = true }.disabled(!model.hasRead)
                    if let new = model.newVersion {
                        Button(L("Installer EFIKextForkUpdater \(new.tag_name)", "Install EFIKextForkUpdater \(new.tag_name)")) {
                            Task { await model.updateSelf() }
                        }
                    }
                }
                .disabled(model.busy != nil)
            }
            .formStyle(.grouped)
            Divider()
            footer.padding(12)
        }
        .frame(minWidth: 520, minHeight: 480)
        .sheet(isPresented: $adding) { AddView(model: model) }
        .alert(L("Problème", "Problem"), isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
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
                let back = goingBack
                Task { await model.install(chosen, goBack: back) }
            }
        } message: { Text(confirmation) }
        .confirmationDialog(L("Remettre ces anciens kexts ?", "Put these older kexts back?"),
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button(L("Remettre", "Put back")) { if let backup = restoring { Task { await model.restore(backup) } } }
        } message: { Text(restoring?.kexts.joined(separator: "\n") ?? "") }
    }

    private var confirmation: String {
        var lines = confirming.flatMap { row in
            row.kexts.filter { $0.status == .update || goingBack && $0.status == .newer }.map { kext in
                "\(kext.bundle) : \(kext.change)"
            }
        }
        lines += confirming.compactMap(\.warning)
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
            Button(L("Vérifier", "Check now")) { Task { await model.check() } }.disabled(model.busy != nil)
            Button(L("Tout mettre à jour…", "Update all…")) { goingBack = false; confirming = model.updates }
                .buttonStyle(.borderedProminent).disabled(model.busy != nil || model.updates.isEmpty)
        }
    }
}

extension Installed {
    /// « 1.0.2 → 1.0.3 », ou « pre-release.2 → pre-release.4 » quand le numéro ne change pas.
    var change: String {
        guard version == published else { return "\(version) → \(published)" }
        let new = Pick.label(publishedBuild ?? published, version: version)
        return (build.map { Pick.label($0, version: version) } ?? L("build non reconnu", "unknown build")) + " → " + new
    }
}

struct RowView: View {
    @ObservedObject var model: Model
    let row: Row
    /// Faux : mettre à jour. Vrai : revenir à la version publiée, plus ancienne.
    let install: (Bool) -> Void
    @State private var showsNotes: Bool?

    /// Les autres auteurs connus de ces kexts.
    private var others: [String] {
        Array(Set(row.source.kexts.flatMap(Known.repos))).filter { Source.parse($0)?.id != row.source.id }.sorted()
    }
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
                    ForEach(others, id: \.self) { repo in
                        Button(L("Utiliser \(repo)", "Use \(repo)")) { Task { await model.add(repo) } }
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
                    Text(kext.bundle)
                    Text(kext.version).foregroundStyle(.secondary)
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
            if let build = kext.build { Text(Pick.label(build, version: kext.version)).foregroundStyle(.secondary) }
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
