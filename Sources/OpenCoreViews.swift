import SwiftUI

/// La carte d'OpenCore dans la fenêtre principale.
struct OpenCoreCard: View {
    @ObservedObject var model: Model
    @State private var showsNotes = false

    var body: some View {
        let state = model.openCore
        Group {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenCore").font(.headline)
                    Text([state.installed.map { L("installé : ", "installed: ") + $0 }, state.offer.map { L("proposé : ", "offered: ") + $0.tag + " · " + $0.date }]
                        .compactMap { $0 }.joined(separator: " → ")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                switch state.status {
                case .checking: ProgressView().controlSize(.small)
                case .upToDate: Text(L("À jour", "Up to date")).foregroundStyle(.green)
                case .newer: Text(L("Plus récent", "Newer")).foregroundStyle(.secondary)
                case .failed: Text(L("Erreur", "Error")).foregroundStyle(.red)
                default: EmptyView()
                }
                if state.status == .update || state.status == .upToDate {
                    Button(state.status == .update ? L("Préparer la mise à jour…", "Prepare the update…") : L("Modules facultatifs…", "Optional modules…")) {
                        Task { await model.prepareOpenCore() }
                    }
                }
            }
            HStack(spacing: 6) {
                Text(L("Canal", "Channel")).foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { state.channel }, set: { c in Task { await model.setOpenCore(channel: c) } })) {
                    ForEach([Channel.release, .build], id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
                Text(L("Variante", "Variant")).foregroundStyle(.secondary).padding(.leading, 12)
                Picker("", selection: Binding(get: { state.variant }, set: { v in Task { await model.setOpenCore(variant: v) } })) {
                    ForEach([Variant.release, .debug], id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
                Spacer(minLength: 0)
            }
            .font(.callout)
            if !state.missing.isEmpty, state.status == .update {
                Label(L("Il manque \(state.missing.count) images exigées par OpenCanopy : sans elles, le sélecteur passe en mode texte. La mise à jour les ajoute.",
                        "\(state.missing.count) images that OpenCanopy needs are missing: without them the picker falls back to text. The update adds them."),
                      systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            }
            if case .failed(let text) = state.status { Text(text).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
        }
        .disabled(model.busy != nil)
        if !state.changelog.isEmpty {
            DisclosureGroup("Changelog", isExpanded: $showsNotes) { ScrollView { ChangelogText(text: state.changelog) }.frame(maxHeight: 200) }
        }
    }
}

/// Tout ce qui va changer, avant de toucher à l'EFI.
struct OpenCoreSheet: View {
    @ObservedObject var model: Model
    let plan: OCPlan
    @State private var hasKey = false
    @State private var acceptsLosses = false
    @State private var showsDiff = false

    private func modules(_ group: OCModule.Group) -> [OCModule] { plan.modules.filter { $0.group == group && !$0.same && !$0.required } }
    private var usesConfig: Bool { plan.updatesConfig || plan.configIsRequired }
    private var isReady: Bool { plan.changesSomething && hasKey && (plan.losses.isEmpty || acceptsLosses) && model.busy == nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(L("Obligatoires : ils doivent être de la même version", "Required: they must be the same version")) {
                    let required = plan.modules.filter { $0.required }
                    ForEach(required) { module in
                        HStack {
                            Image(systemName: module.same ? "checkmark" : "arrow.triangle.2.circlepath").foregroundStyle(module.same ? .green : .blue)
                            Text(module.path)
                            Spacer()
                            Text(module.same ? L("déjà à jour", "already up to date") : module.isNew ? L("image exigée, à ajouter", "needed image, to add") : L("à remplacer", "to replace")).foregroundStyle(.secondary)
                        }
                    }
                }
                let optional = plan.modules.filter { !$0.required && !$0.same && $0.group != .resources }
                if !optional.isEmpty {
                    Section(L("Facultatifs : coche ce que tu veux", "Optional: check what you want")) {
                        ForEach(optional) { module in
                            Toggle(isOn: Binding(get: { plan.chosen.contains(module.path) }, set: { _ in model.toggleModule(module.path) })) {
                                Text(module.path)
                                Text(note(module)).font(.caption).foregroundStyle(.secondary)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                let images = modules(.resources).map(\.path)
                if !images.isEmpty {
                    Section(L("Images du sélecteur", "Picker images")) {
                        Toggle(isOn: Binding(get: { Set(images).isSubset(of: plan.chosen) }, set: { model.toggleModules(images, $0) })) {
                            Text(L("\(images.count) images et polices d'OcBinaryData", "\(images.count) images and fonts from OcBinaryData"))
                            Text(L("Si tu as retouché ton thème, laisse décoché : tes images seraient remplacées.", "If you changed your theme, leave this off: your images would be replaced."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                configuration
                Section {
                    if !plan.losses.isEmpty {
                        Toggle(L("J'accepte de perdre les réglages marqués en orange", "I accept losing the settings marked in orange"), isOn: $acceptsLosses).toggleStyle(.checkbox)
                    }
                    Toggle(L("J'ai une clé USB de secours qui démarre ce Mac", "I have a rescue USB key that boots this Mac"), isOn: $hasKey).toggleStyle(.checkbox)
                } footer: {
                    Text(L("Tout EFI/OC et EFI/BOOT est sauvegardé avant. Les anciens fichiers restent aussi sur l'EFI, dans EFIKextForkUpdater/opencore-precedent.",
                           "All of EFI/OC and EFI/BOOT is backed up first. The old files also stay on the EFI, in EFIKextForkUpdater/opencore-precedent.")).font(.caption)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let busy = model.busy { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary) }
                Spacer()
                Button(L("Annuler", "Cancel"), role: .cancel) { model.openCore.plan = nil }.disabled(model.busy != nil)
                Button(L("Sauvegarder et installer", "Back up and install")) { Task { _ = await model.installOpenCore() } }
                    .buttonStyle(.borderedProminent).disabled(!isReady)
            }
            .padding(12)
        }
        .frame(width: 640, height: 640)
        .alert(L("Problème", "Problem"), isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
    }

    private func note(_ module: OCModule) -> String {
        switch module.group {
        case .drivers: return L("Driver d'OpenCore, désactivé dans ta configuration", "OpenCore driver, off in your configuration")
        case .tools: return L("Outil d'OpenCore", "OpenCore tool")
        default: return L("Publié à part, dans OcBinaryData", "Published separately, in OcBinaryData")
        }
    }

    @ViewBuilder private var configuration: some View {
        Section("config.plist") {
            if plan.migration.changes.isEmpty {
                Label(L("Aucun changement nécessaire : il n'est pas touché.", "No change needed: it is left alone."), systemImage: "checkmark.seal.fill").foregroundStyle(.green)
            } else {
                Label(L("Adapté et accepté par ocvalidate. Tes autres réglages sont identiques.", "Adapted and accepted by ocvalidate. Your other settings are identical."),
                      systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                Toggle(isOn: Binding(get: { usesConfig }, set: { model.openCore.plan?.updatesConfig = $0 })) {
                    Text(L("Mettre à jour config.plist", "Update config.plist"))
                    if plan.configIsRequired {
                        Text(L("Obligatoire : cette version ne lit plus certains de tes réglages.", "Required: this version no longer reads some of your settings.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox).disabled(plan.configIsRequired)
                ForEach(plan.migration.changes) { change in ConfigChangeRow(model: model, change: change, usesExample: plan.examples.contains(change.id)) }
                if !plan.diff.isEmpty {
                    DisclosureGroup(L("Voir le détail ligne par ligne", "See it line by line"), isExpanded: $showsDiff) {
                        ScrollView([.vertical, .horizontal]) {
                            Text(plan.diff).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 240)
                    }
                }
            }
            if !plan.migration.advice.isEmpty {
                DisclosureGroup(L("Conseils d'ocvalidate sur tes réglages actuels (\(plan.migration.advice.count))", "ocvalidate advice on your current settings (\(plan.migration.advice.count))")) {
                    ForEach(plan.migration.advice, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
            }
        }
    }
}

struct ConfigChangeRow: View {
    @ObservedObject var model: Model
    let change: ConfigChange
    let usesExample: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.caption2.weight(.semibold)).foregroundStyle(color).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color.opacity(0.15), in: Capsule()).fixedSize()
                Text(change.path.replacingOccurrences(of: "/", with: " › ")).font(.callout.monospaced())
                Spacer()
                Text(value).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            if let note = change.note { Text(note).font(.caption).foregroundStyle(change.losesSetting ? .orange : .secondary) }
            if !change.help.isEmpty { Text(change.help).font(.caption).foregroundStyle(.secondary).lineLimit(3).help(change.help) }
            if let sample = change.sample, change.kind == .added {
                Toggle(L("Prendre plutôt la valeur d'exemple d'OpenCore : \(sample.summary)", "Use OpenCore's sample value instead: \(sample.summary)"),
                       isOn: Binding(get: { usesExample }, set: { on in Task { await model.useExample(change.id, on) } }))
                    .toggleStyle(.checkbox).font(.caption).disabled(model.busy != nil)
            }
        }
    }

    private var value: String {
        switch change.kind {
        case .added, .moved: return change.new?.summary ?? ""
        case .removed: return L("était ", "was ") + (change.old?.summary ?? "")
        case .converted: return change.old?.summary ?? ""
        }
    }
    private var label: String {
        switch change.kind {
        case .added: return L("Nouveau", "New")
        case .removed: return L("Supprimé", "Removed")
        case .moved: return L("Déplacé", "Moved")
        case .converted: return L("Converti", "Converted")
        }
    }
    private var color: Color {
        switch change.kind {
        case .added: return .green
        case .removed: return change.losesSetting ? .orange : .gray
        case .moved, .converted: return .blue
        }
    }
}
