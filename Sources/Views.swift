import SwiftUI

struct MainView: View {
    @ObservedObject var model: Model
    @State private var adding = false
    @State private var confirming: [Row] = []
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
                if !model.hasRead {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L("Commence par lire ton EFI", "Start by reading your EFI")).font(.headline)
                            Text(L("L'appli y trouve tes kexts et les compare à ceux de GitHub. Elle ne modifie rien à cette étape.",
                                   "The app finds your kexts there and compares them with GitHub. Nothing is changed at this step."))
                                .foregroundStyle(.secondary)
                            Button(L("Lire l'EFI…", "Read the EFI…")) { Task { await model.readEFI() } }.buttonStyle(.borderedProminent)
                        }
                    }
                }
                ForEach(model.rows) { row in
                    Section {
                        RowView(row: row, busy: model.busy != nil,
                                update: { confirming = [row] },
                                prereleases: { on in Task { await model.setPrereleases(on, for: row.source) } },
                                remove: { model.remove(row.source) })
                    }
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
                    Toggle(L("Ouvrir à la connexion et surveiller GitHub", "Open at login and watch GitHub"),
                           isOn: Binding(get: { model.opensAtLogin }, set: { model.opensAtLogin = $0 }))
                    LabeledContent(L("EFI lue", "EFI read")) {
                        HStack {
                            if let date = model.efiRead { Text(date, format: .dateTime.day().month().hour().minute()) }
                            Button(L("Relire…", "Read again…")) { Task { await model.readEFI() } }
                        }
                    }
                    Button(L("Ajouter un dépôt…", "Add a repository…")) { adding = true }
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
            ForEach(model.choices, id: \.self) { disk in Button(disk) { Task { await model.readEFI(from: disk) } } }
        }
        .confirmationDialog(L("Remplacer ces kexts dans l'EFI ?", "Replace these kexts in the EFI?"),
                            isPresented: Binding(get: { !confirming.isEmpty }, set: { if !$0 { confirming = [] } })) {
            Button(L("Sauvegarder et installer", "Back up and install")) {
                let chosen = confirming
                Task { await model.install(chosen) }
            }
        } message: { Text(confirmation) }
        .confirmationDialog(L("Remettre ces anciens kexts ?", "Put these older kexts back?"),
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button(L("Remettre", "Put back")) { if let backup = restoring { Task { await model.restore(backup) } } }
        } message: { Text(restoring?.kexts.joined(separator: "\n") ?? "") }
    }

    private var confirmation: String {
        var lines = confirming.map { row in
            "\(row.latest?.tag ?? "") : " + row.kexts.filter { $0.status == .update }.map(\.bundle).joined(separator: ", ")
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
            Button(L("Tout mettre à jour…", "Update all…")) { confirming = model.updates }
                .buttonStyle(.borderedProminent).disabled(model.busy != nil || model.updates.isEmpty)
        }
    }
}

struct RowView: View {
    let row: Row
    let busy: Bool
    let update: () -> Void
    let prereleases: (Bool) -> Void
    let remove: () -> Void
    @State private var showsNotes = false

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.source.title).font(.headline)
                Text(row.source.repo + (row.latest.map { " · \($0.tag) · \($0.date)" } ?? "")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            badge
            if row.status == .update { Button(L("Mettre à jour…", "Update…"), action: update).disabled(busy) }
            Menu {
                Toggle(L("Préversions", "Pre-releases"), isOn: Binding(get: { row.source.prereleases }, set: { prereleases($0) }))
                if let url = row.latest.flatMap({ URL(string: $0.url) }) { Link(L("Voir sur GitHub", "View on GitHub"), destination: url) }
                Divider()
                Button(L("Ne plus suivre", "Stop following"), role: .destructive, action: remove)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(busy)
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
                switch kext.status {
                case .update: Text(L("à mettre à jour", "update available")).foregroundStyle(.blue)
                case .newer: Text(L("plus récent que GitHub", "newer than GitHub")).foregroundStyle(.secondary)
                case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
                default: Image(systemName: "checkmark").foregroundStyle(.green)
                }
            }
            .font(.callout)
        }
        if let latest = row.latest, !latest.notes.isEmpty {
            DisclosureGroup(L("Notes et boot-args", "Notes and boot-args"), isExpanded: $showsNotes) {
                ForEach(row.bootArgs) { arg in
                    HStack {
                        Text(arg.name).font(.callout.monospaced())
                        Spacer()
                        if arg.active && arg.maybeRemoved {
                            Text(L("actif, mais peut-être retiré", "on, but maybe removed")).foregroundStyle(.orange)
                        } else {
                            Text(arg.active ? L("actif", "on") : L("absent", "off")).foregroundStyle(arg.active ? .green : .secondary)
                        }
                    }
                    .font(.caption)
                }
                ScrollView {
                    Text(latest.notes).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
        }
    }

    @ViewBuilder private var badge: some View {
        switch row.status {
        case .checking: ProgressView().controlSize(.small)
        case .upToDate: Text(L("À jour", "Up to date")).foregroundStyle(.green)
        case .newer: Text(L("Plus récent", "Newer")).foregroundStyle(.secondary)
        case .absent: Text(L("Absent de l'EFI", "Not in the EFI")).foregroundStyle(.secondary)
        case .failed: Text(L("Erreur", "Error")).foregroundStyle(.red)
        case .unknown, .update: EmptyView()
        }
    }
}

struct AddView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var repo = ""
    @State private var kexts = ""
    @State private var prereleases = false

    var body: some View {
        Form {
            TextField(L("Dépôt GitHub", "GitHub repository"), text: $repo, prompt: Text(verbatim: "acidanthera/Lilu"))
            TextField(L("Kexts, séparés par une virgule", "Kexts, separated by commas"), text: $kexts, prompt: Text(verbatim: "Lilu"))
            Toggle(L("Préversions", "Pre-releases"), isOn: $prereleases)
            HStack {
                Spacer()
                Button(L("Annuler", "Cancel"), role: .cancel) { dismiss() }
                Button(L("Ajouter", "Add")) {
                    let names = kexts.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".kext", with: "") }.filter { !$0.isEmpty }
                    dismiss()
                    Task { await model.add(repo: repo, kexts: names, prereleases: prereleases) }
                }
                .buttonStyle(.borderedProminent).disabled(repo.isEmpty || kexts.isEmpty)
            }
        }
        .formStyle(.grouped).frame(width: 460)
    }
}
