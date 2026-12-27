// Essais du cœur avec les vrais kexts publiés et une vraie structure d'EFI.
// Usage : essais <dossier EFI/OC> <cache>
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok   " : "ÉCHEC", name); if !ok { failures += 1 } }
func fails(_ name: String, _ body: () throws -> Void) {
    do { try body(); check(false, name) } catch { print("ok    \(name) -> \(error.localizedDescription)") }
}

let oc = URL(fileURLWithPath: CommandLine.arguments[1]), cache = URL(fileURLWithPath: CommandLine.arguments[2])
let config = try OCConfig(oc.appendingPathComponent("config.plist"))
let kextsFolder = oc.appendingPathComponent("Kexts")
let installed = try FileManager.default.contentsOfDirectory(atPath: kextsFolder.path).filter { $0.hasSuffix(".kext") }
    .map { try Kext(kextsFolder.appendingPathComponent($0)) }
func efi(_ bundle: String) -> Kext { installed.first { $0.bundle == bundle }! }

func asset(_ repo: String, _ tag: String, _ name: String, _ digest: String? = nil) -> Asset {
    Asset(name: name, browser_download_url: "https://github.com/\(repo)/releases/download/\(tag)/\(name)", digest: digest)
}
func release(_ repo: String, _ tag: String, _ pre: Bool, _ names: [String], _ digests: [String: String] = [:]) -> Release {
    Release(tag_name: tag, prerelease: pre, draft: false, body: nil, html_url: "", published_at: nil,
            assets: names.map { asset(repo, tag, $0, digests[$0]) })
}

let noted = Source.defaults[0], wifi = Source.defaults[1], ryzen = Source.defaults[2]
let nred = release(noted.repo, "v1.0.0-pre-release.4", true,
                   ["NootedRed-1.0.0-DEBUG.zip", "NootedRed-1.0.0-RELEASE.zip", "NootedRed-1.0.0-RESEARCH_RELEASE.zip"])
let systems = ["Sequoia", "Sonoma", "Tahoe", "Ventura"]
let beta = release(wifi.repo, "v0.7.0-beta.4", false,
                   systems.flatMap { ["BTLEAdvFixup-0.9.13-\($0).zip", "ForbiddenItlwm-0.7.0-beta.4-\($0).zip"] } + ["SHA256SUMS.txt"],
                   ["BTLEAdvFixup-0.9.13-Tahoe.zip": "sha256:1dfa5d337fa7f2b1a4845e6417c2211a6c89f9a520cf970eabeb7b99d5baca62",
                    "BTLEAdvFixup-0.9.13-Sequoia.zip": "sha256:0000"])
let alpha = release(wifi.repo, "v0.8.0-alpha.2", true, ["ForbiddenItlwm-0.8.0-alpha.2-Tahoe.zip"])
let status = release(ryzen.repo, "v1.98.0", false, ["RyzenStatus-1.98.0.dmg"])

check(try Pick.release([nred], for: noted) == nred, "NootedRed : préversion acceptée")
check(try Pick.release([alpha, beta], for: wifi) == beta, "ForbiddenItlwm : l'alpha est ignorée")
check(try Pick.release([status], for: ryzen) == status, "RyzenStatus : release sans zip acceptée")
fails("dépôt sans release") { _ = try Pick.release([], for: wifi) }
check(try Pick.asset(nred.assets, kext: "NootedRed", macOS: 26).name == "NootedRed-1.0.0-RELEASE.zip", "NootedRed : zip RELEASE")
check(try Pick.asset(beta.assets, kext: "ForbiddenItlwm", macOS: 26).name.hasSuffix("4-Tahoe.zip"), "ForbiddenItlwm : zip Tahoe")
check(try Pick.asset(beta.assets, kext: "BTLEAdvFixup", macOS: 15).name.hasSuffix("13-Sequoia.zip"), "BTLEAdvFixup : zip Sequoia")
fails("macOS 27 sans kext") { _ = try Pick.asset(beta.assets, kext: "ForbiddenItlwm", macOS: 27) }
check(MacOS.fromKernel("24.0.0") == 15 && MacOS.fromKernel("25.0.0") == 26, "noyau vers macOS")
check(config.macOS(for: "BTLEAdvFixup-Sequoia.kext", current: 26) == 15, "variante Sequoia reconnue")
check(config.macOS(for: "NootedRed.kext", current: 26) == 26, "kext sans variante")

let loader = Downloader(cache: cache)
let newRyzen = try await loader.kext("AMDRyzenCPUPowerManagement", of: ryzen, in: status, macOS: 26)
let newSMC = try await loader.kext("SMCAMDProcessor", of: ryzen, in: status, macOS: 26)
let newCCD = try await loader.kext("AMDCCDScheduler", of: ryzen, in: status, macOS: 26)
let newBT = try await loader.kext("BTLEAdvFixup", of: wifi, in: beta, macOS: 26)
let newWifi = try await loader.kext("ForbiddenItlwm", of: wifi, in: beta, macOS: 26)
let newRed = try await loader.kext("NootedRed", of: noted, in: nred, macOS: 26)
do { _ = try await loader.kext("BTLEAdvFixup", of: wifi, in: beta, macOS: 15); check(false, "SHA-256 faux refusé") }
catch { print("ok    SHA-256 faux refusé -> \(error.localizedDescription)") }

let pairs: [(String, Kext)] = [("AMDRyzenCPUPowerManagement.kext", newRyzen), ("SMCAMDProcessor.kext", newSMC),
    ("AMDCCDScheduler.kext", newCCD), ("BTLEAdvFixup-Tahoe.kext", newBT), ("ForbiddenItlwm-Tahoe.kext", newWifi), ("NootedRed.kext", newRed)]
for (bundle, new) in pairs {
    let old = efi(bundle)
    print("      \(bundle) : \(old.version) -> \(new.version) : \(try compare(installed: old, published: new))  libs \(new.libraries.filter { !$0.key.hasPrefix("com.apple") })")
}
check(try compare(installed: newRed, published: newRed) == .same, "kext identique reconnu")
check(try compare(installed: newRyzen, published: efi("AMDRyzenCPUPowerManagement.kext")) == .newer, "kext plus récent jamais rétrogradé")

let staging = cache.appendingPathComponent("stage")
try stage(pairs.map { ($0.0, $0.1) }, in: staging, config: config, installed: installed)
check(FileManager.default.fileExists(atPath: staging.path + "/BTLEAdvFixup-Tahoe.kext/Contents/MacOS/BTLEAdvFixup"), "noms de l'EFI conservés")
var vaulted = config; vaulted.vault = "Secure"
fails("Vault actif") { try vaulted.check(new: newRed, as: "NootedRed.kext", installed: installed, alongside: []) }
var oldLilu = efi("Lilu.kext"); oldLilu.info["CFBundleVersion"] = "1.0.0"
fails("Lilu trop ancien") { try config.check(new: newRed, as: "NootedRed.kext", installed: [oldLilu], alongside: []) }

let notes = "Recommended:\n```text\n-NRedDisplayFix -NRedVideoFix -NRedUMA\n```\n| `NRedECFix=0` | x |\nThe obsolete `-NRedNoVCNMinOn` boot argument has been removed.\n`ioreg -l -w0`"
let args = Notes.bootArgs(in: notes, active: config.bootArgs + ["-NRedNoVCNMinOn"])
print("     ", args.map { "\($0.name)\($0.active ? "+" : "-")\($0.maybeRemoved ? "!" : "")" })
check(args.map(\.name) == ["-NRedDisplayFix", "-NRedVideoFix", "-NRedUMA", "NRedECFix=0", "-NRedNoVCNMinOn"], "boot-args lus dans les notes")
check(args.count == 5 && args[0].active && !args[2].active && args[4].active && args[4].maybeRemoved, "boot-args actifs, absents, retirés")
exit(failures == 0 ? 0 : 1)
