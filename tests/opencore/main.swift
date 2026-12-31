// Essais de la mise à jour d'OpenCore, avec les vraies versions et le vrai ocvalidate.
// Usage : essais <version à installer, décompressée> <Configuration.tex> <config.plist à jour> <dossier EFI> <anciens Sample.plist...>
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok   " : "ÉCHEC", name); if !ok { failures += 1 } }
func fails(_ name: String, _ body: () throws -> Void) {
    do { try body(); check(false, name) } catch { print("ok    \(name) -> \(error.localizedDescription.prefix(160))") }
}
let a = CommandLine.arguments
let package = try OCPackage(URL(fileURLWithPath: a[1]))
let manual = OCManual(try String(contentsOf: URL(fileURLWithPath: a[2]), encoding: .utf8))
let samples = try package.samples.map { try PlistText(Data(contentsOf: $0)) }
let migrator = ConfigMigrator(samples: samples, manual: manual, validator: OCValidate(tool: package.validator))
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-" + UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let mine = try Data(contentsOf: URL(fileURLWithPath: a[3]))

// 1. La documentation donne une valeur neutre à chaque réglage de l'exemple.
var unclear: [String] = []
func visit(_ v: PlistValue, _ path: [String]) {
    switch v {
    case .leaf: if manual.failsafe(path, like: v) == nil { unclear.append(path.joined(separator: "/") + (v.isNeutral ? "" : " (!)")) }
    case .dict(let e): if !["DeviceProperties/Add", "DeviceProperties/Delete", "NVRAM/Add", "NVRAM/Delete", "NVRAM/LegacySchema"].contains(path.joined(separator: "/")) {
        e.filter { !$0.0.hasPrefix("#") }.forEach { visit($0.1, path + [$0.0]) } }
    case .array(let i): i.forEach { visit($0, path) }
    }
}
visit(samples[0].root.value, [])
print("      sans valeur neutre dans la doc :", Set(unclear).sorted().joined(separator: ", "))

// 2. Une configuration à jour n'est pas touchée, au bit près.
let kept = try migrator.migrate(mine, in: folder)
check(kept.data == mine && kept.changes.isEmpty, "config.plist déjà à jour : identique au bit près")

// 3. De vraies anciennes configurations sont adaptées.
for path in a.dropFirst(5) {
    let old = try Data(contentsOf: URL(fileURLWithPath: path)), name = (path as NSString).lastPathComponent
    do {
        let result = try migrator.migrate(old, in: folder)
        let added = result.changes.filter { $0.kind == .added }.count, removed = result.changes.filter { $0.kind == .removed }.count
        check(try migrator.migrate(result.data, in: folder).changes.isEmpty, "\(name) : \(added) ajouts, \(removed) retraits, \(result.changes.count - added - removed) reprises, puis stable")
    } catch { check(false, "\(name) : \(error.localizedDescription)") }
}

// 4. Ta configuration, vieillie : les clés récentes enlevées, des anciennes remises. Les réglages personnels doivent tous survivre.
let text = try PlistText(mine)
func entry(_ path: [String]) -> PlistText.Node.Entry {
    let parent = path.dropLast().reduce(text.root) { n, p in n.tag == "array" ? n.items[Int(p)!] : n[p]! }
    return parent.entries.first { $0.key == path.last! }!
}
var edits = [["Booter", "Quirks", "ClearTaskSwitchBit"], ["PlatformInfo", "Generic", "DeviceColors"], ["UEFI", "Unload"], ["Misc", "Serial"], ["Misc", "Boot", "LauncherOption"]]
    .map { text.removing(entry($0)) }
for i in text.root["UEFI"]!["Drivers"]!.items.indices { edits.append(text.removing(entry(["UEFI", "Drivers", String(i), "HideVerbose"]))) }
edits += text.adding([("SerialInit", .bool(true))], to: text.root["Misc"]!["Debug"]!)
edits += text.adding([("AllowNvramReset", .bool(true)), ("BootProtect", .leaf(tag: "string", text: "Bootstrap"))], to: text.root["Misc"]!["Security"]!)
let aged = text.applying(edits)
let back = try migrator.migrate(aged, in: folder)
let new = try PlistText(back.data).root
check(new["Misc"]!["Serial"]!["Init"]!.tag == "true", "SerialInit repris dans Misc/Serial/Init")
check(new["Misc"]!["Boot"]!["LauncherOption"]!.text == "Full", "BootProtect repris dans LauncherOption")
check(back.changes.contains { $0.path == "Misc/Security/AllowNvramReset" && $0.losesSetting && $0.note != nil }, "AllowNvramReset : perte signalée")
check(back.changes.filter(\.losesSetting).count == 1, "aucune autre perte")
let before = ConfigMigrator.flatten(text.root.value), after = ConfigMigrator.flatten(new.value)
let moved = before.filter { after[$0.key] != $0.value }.keys.sorted()
print("      différences avec l'original :", moved.joined(separator: ", "))
check(moved.allSatisfy { $0.hasPrefix("/Misc/Serial/") || $0 == "/Misc/Boot/LauncherOption" || $0 == "/PlatformInfo/Generic/DeviceColors" }, "tous les réglages personnels gardés (\(before.count) valeurs)")

// Chaque réglage enlevé tour à tour : il revient à sa valeur neutre, et rien d'autre ne bouge.
var tried = 0, refused: [String] = [], damaged: [String] = [], silent = 0
func each(_ node: PlistText.Node, _ path: [String]) throws {
    guard !["DeviceProperties/Add", "DeviceProperties/Delete", "NVRAM/Add", "NVRAM/Delete", "NVRAM/LegacySchema"].contains(path.joined(separator: "/")) else { return }
    for item in node.entries where !item.key.hasPrefix("#") {
        let full = path + [item.key], name = full.joined(separator: "/")
        tried += 1
        do {
            let result = try migrator.migrate(text.applying([text.removing(item)]), in: folder)
            let now = ConfigMigrator.flatten(try PlistText(result.data).root.value)
            if result.changes.isEmpty { silent += 1 }
            let other = Set(before.keys).union(now.keys).filter { before[$0] != now[$0] && $0 != "/" + name && !$0.hasPrefix("/" + name + "/") }
            if !other.isEmpty { damaged.append(name) }
        } catch { refused.append(name) }
        try each(item.node, full)
    }
    for (i, item) in node.items.enumerated() where i < 3 { try each(item, path + [String(i)]) }
}
try each(text.root, [])
check(damaged.isEmpty && tried > 200, "\(tried) réglages enlevés un par un : rien d'autre n'a bougé \(damaged)")
print("      dont \(silent) facultatifs pour OpenCore ; refusés par prudence : \(refused)")

// 5. Les refus.
let legacy = text.applying(text.adding([("LegacyEnable", .bool(true))], to: text.root["NVRAM"]!))
fails("NVRAM émulée ancienne") { _ = try migrator.migrate(legacy, in: folder) }
fails("fichier tronqué") { _ = try migrator.migrate(mine.prefix(mine.count - 200), in: folder) }
fails("clé en double") { _ = try PlistText(Data("<plist><dict><key>A</key><true/><key>A</key><false/></dict></plist>".utf8)) }
var lying = back.changes
lying.removeLast()
fails("changement non annoncé") { try ConfigMigrator.verify(aged, back.data, lying) }
fails("valeur abîmée") { try ConfigMigrator.verify(mine, Data(String(decoding: mine, as: UTF8.self).replacingOccurrences(of: "<integer>5</integer>", with: "<integer>6</integer>").utf8), []) }
fails("ocvalidate absent") { _ = try OCValidate(tool: URL(fileURLWithPath: "/usr/bin/true")).check(URL(fileURLWithPath: a[3])) }

// 6. Les fichiers.
let efi = URL(fileURLWithPath: a[4])
let modules = package.modules(current: efi, config: text)
for m in modules { print("      \(m.required ? "obligatoire" : "facultatif ") \(m.path)\(m.same ? " (identique)" : "")") }
check(modules.filter(\.required).map(\.path).contains("OC/Drivers/OpenRuntime.efi") && modules.first?.path == "OC/OpenCore.efi", "OpenRuntime obligatoire")
check(modules.contains { $0.path == "BOOT/BOOTx64.efi" }, "BOOTx64.efi d'OpenCore reconnu")
check(!modules.contains { $0.path.contains("HfsPlus.efi") }, "HfsPlus.efi laissé à OcBinaryData")
check(EFIFile.variant(efi.appendingPathComponent("OC/OpenCore.efi")) == .release, "variante d'OpenCore reconnue")
check(try OCPackage.obstacles(efi, config: OCConfig(URL(fileURLWithPath: a[3]))).isEmpty, "aucun obstacle")
var signed = [UInt8](try Data(contentsOf: efi.appendingPathComponent("OC/OpenCore.efi")))
let pe = Int(signed[0x3C]) | Int(signed[0x3D]) << 8
signed[pe + 24 + 112 + 36] = 8
let signedFile = folder.appendingPathComponent("signed.efi")
try Data(signed).write(to: signedFile)
check(try EFIFile.read(signedFile).signed, "signature Secure Boot vue")
check(SHA1.git(Data("hello\n".utf8)) == "ce013625030ba8dba906f756967f9e9ca394464a", "empreinte Git")
// 7. Les images exigées par OpenCanopy, lues dans son code (GuiApp.c et GuiApp.h à côté de Configuration.tex).
let code = URL(fileURLWithPath: a[2]).deletingLastPathComponent()
let canopy = try OCCanopy(source: String(contentsOf: code.appendingPathComponent("GuiApp.c"), encoding: .utf8), header: String(contentsOf: code.appendingPathComponent("GuiApp.h"), encoding: .utf8))
print("      icônes exigées :", canopy.icons.joined(separator: " "))
let bare = folder.appendingPathComponent("EFI")
try FileManager.default.copyItem(at: efi, to: bare)
for theme in ["GoldenGate", "Chardonnay", "Syrah"] { try? FileManager.default.removeItem(at: bare.appendingPathComponent("OC/Resources/Image/Acidanthera/\(theme)/Lock.icns")) }
let lacking = canopy.missing(current: bare, config: text)
print("      absentes :", lacking.joined(separator: " "))
check(["GoldenGate", "Chardonnay", "Syrah"].allSatisfy { t in lacking.contains("OC/Resources/Image/Acidanthera/\(t)/Lock.icns") }, "image obligatoire absente vue dans chaque thème")
check(!canopy.icons.contains("SdCard") && !canopy.icons.contains("Windows"), "images facultatives non exigées")
let textMode = PlistText.Edit(range: 0..<0, text: "")
let external = String(decoding: text.applying([textMode]), as: UTF8.self).replacingOccurrences(of: "<string>External</string>", with: "<string>Builtin</string>")
check(canopy.missing(current: bare, config: try PlistText(Data(external.utf8))).isEmpty, "sans OpenCanopy, rien n'est ajouté")
fails("code d'OpenCanopy illisible") { _ = try OCCanopy(source: "", header: "") }
exit(failures == 0 ? 0 : 1)
