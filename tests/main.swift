// Essais du cœur avec les vrais kexts publiés et une vraie structure d'EFI.
// Usage : essais <dossier EFI/OC> <cache>
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ ok: Bool, _ name: String) { print(ok ? "ok   " : "ÉCHEC", name); if !ok { failures += 1 } }
func fails(_ name: String, _ body: () throws -> Void) {
    do { try body(); check(false, name) } catch { print("ok    \(name) -> \(error.localizedDescription)") }
}

Catalog.use(try Data(contentsOf: URL(fileURLWithPath: "catalog/repositories.json")))
let oc = URL(fileURLWithPath: CommandLine.arguments[1]), cache = URL(fileURLWithPath: CommandLine.arguments[2])
let config = try OCConfig(oc.appendingPathComponent("config.plist"))
let kextsFolder = oc.appendingPathComponent("Kexts")
let installed = try FileManager.default.contentsOfDirectory(atPath: kextsFolder.path).filter { $0.hasSuffix(".kext") }
    .map { try Kext(kextsFolder.appendingPathComponent($0)) }
func efi(_ bundle: String) -> Kext { installed.first { $0.bundle == bundle }! }

func asset(_ repo: String, _ tag: String, _ name: String, _ digest: String? = nil) -> Asset {
    Asset(name: name, browser_download_url: "https://github.com/\(repo)/releases/download/\(tag)/\(name)", digest: digest)
}
func offer(_ repo: String, _ tag: String, _ names: [String], _ digests: [String: String] = [:]) -> Offer {
    Offer(tag: tag, url: "", notes: "", date: "", assets: names.map { asset(repo, tag, $0, digests[$0]) })
}
func github(_ tag: String, _ pre: Bool) -> Release {
    Release(tag_name: tag, prerelease: pre, draft: false, body: nil, html_url: "", published_at: nil, assets: [])
}
var red = Source(repo: "steve12311/NootedRed", kexts: ["NootedRed"], channel: .pre)
let wifi = Source(repo: "retropineaple/ForbiddenItlwm", kexts: ["ForbiddenItlwm", "BTLEAdvFixup"])
let ryzen = Source(repo: "DrogaBox/ryzenstatus-utils", kexts: [])
let redOffer = offer(red.repo, "v1.0.0-pre-release.4", ["NootedRed-1.0.0-DEBUG.zip", "NootedRed-1.0.0-RELEASE.zip", "NootedRed-1.0.0-RESEARCH_RELEASE.zip"])
let systems = ["Sequoia", "Sonoma", "Tahoe", "Ventura"]
let beta = offer(wifi.repo, "v0.7.0-beta.4", systems.flatMap { ["BTLEAdvFixup-0.9.13-\($0).zip", "ForbiddenItlwm-0.7.0-beta.4-\($0).zip"] },
                 ["BTLEAdvFixup-0.9.13-Tahoe.zip": "sha256:1dfa5d337fa7f2b1a4845e6417c2211a6c89f9a520cf970eabeb7b99d5baca62",
                  "BTLEAdvFixup-0.9.13-Sequoia.zip": "sha256:0000"])
let tree = #"{"tree":[{"path":"README.md"},{"path":"ReleaseAssets/AMDCCDScheduler-Kext.zip"},{"path":"ReleaseAssets/AMDRyzenCPUPowerManagement-Kexts.zip"},{"path":"ReleaseAssets/GPU-Package.zip"}]}"#
let status = Offer(tag: "v1.98.0", url: "", notes: "", date: "", assets: Downloader.zips(inTree: Data(tree.utf8), source: ryzen, tag: "v1.98.0"))

func link(_ s: String) -> String? { Source.parse(s).map { $0.name + " " + $0.api } }
check(link("https://github.com/laobamac/SimpleHDA/releases") == "laobamac/SimpleHDA https://api.github.com/repos/laobamac/SimpleHDA", "lien GitHub")
check(link("https://chefkiss.dev/applehax/forgedinvariant/") == "git.chefkiss.dev/applehax/forgedinvariant https://git.chefkiss.dev/api/v1/repos/applehax/forgedinvariant", "lien ChefKiss")
check(link("acidanthera/Lilu") == "acidanthera/Lilu https://api.github.com/repos/acidanthera/Lilu" && link("Lilu") == nil, "auteur/nom")
// Un artefact de build : kexts rangés par variante, puis zips dans un zip.
do {
    let art = cache.appendingPathComponent("artefact"), files = FileManager.default
    try? files.removeItem(at: art)
    for variant in ["Debug", "Release"] {
        try files.createDirectory(at: art.appendingPathComponent("build/" + variant), withIntermediateDirectories: true)
        try files.copyItem(at: efi("Lilu.kext").url, to: art.appendingPathComponent("build/\(variant)/Lilu.kext"))
    }
    let dev = Downloader(cache: cache), src = Source(repo: "a/b", kexts: ["Lilu"], channel: .dev)
    let assets = try await dev.contents(of: Asset(name: "Artifacts.zip", browser_download_url: art.absoluteString + (art.absoluteString.hasSuffix("/") ? "" : "/")), source: src, offer: offer("a/b", "dev", []))
    let made = Offer(tag: "dev", url: "", notes: "", date: "", assets: assets)
    check(made.variants == [.release, .debug], "build de développement : variantes Debug/ et Release/ \(assets.map(\.name))")
    let picked = try await dev.kext("Lilu", of: src, in: made, macOS: 26)
    check(picked.url.path.contains("/Release/"), "build de développement : bonne variante prise")
}
check(try Pick.release([github("a2", true), github("b1", false)], channel: .release).tag_name == "b1", "canal Release")
check(try Pick.release([github("a2", true), github("b1", false)], channel: .pre).tag_name == "a2", "canal Pre-release")
fails("que des pre-releases") { _ = try Pick.release([github("a2", true)], channel: .release) }
fails("dépôt sans release") { _ = try Pick.release([], channel: .pre) }
check(redOffer.variants == [.release, .research, .debug], "variantes publiées reconnues")
check(Variant(fileName: "DebugEnhancer-1.1.2-RELEASE.zip") == .release, "DebugEnhancer n'est pas une variante Debug")
func file(_ o: Offer, _ k: String, _ v: Variant = .release, _ m: Int = 26, _ c: String? = nil) throws -> [String] {
    try Pick.candidates(o, kext: k, variant: v, macOS: m, choice: c).map(\.name)
}
check(try file(redOffer, "NootedRed") == ["NootedRed-1.0.0-RELEASE.zip"], "NootedRed Release")
check(try file(redOffer, "NootedRed", .research) == ["NootedRed-1.0.0-RESEARCH_RELEASE.zip"], "NootedRed Research Release")
check(try file(redOffer, "NootedRed", .debug) == ["NootedRed-1.0.0-DEBUG.zip"], "NootedRed Debug")
check(try file(beta, "ForbiddenItlwm") == ["ForbiddenItlwm-0.7.0-beta.4-Tahoe.zip"], "ForbiddenItlwm Tahoe")
check(try file(beta, "BTLEAdvFixup", .release, 15) == ["BTLEAdvFixup-0.9.13-Sequoia.zip"], "BTLEAdvFixup Sequoia")
fails("macOS 27 sans kext") { _ = try file(beta, "ForbiddenItlwm", .release, 27) }
fails("variante absente") { _ = try file(beta, "ForbiddenItlwm", .debug) }
let two = offer("x/y", "1", ["AirportItlwm_v2.4.0_stable_Tahoe26.1.kext.zip", "AirportItlwm_v2.4.0_Tahoe_lite.zip"])
check(try file(two, "AirportItlwm").count == 2, "ambiguïté conservée")
check(try file(two, "AirportItlwm", .release, 26, "AirportItlwm_v2.3.0_Tahoe_lite.zip") == ["AirportItlwm_v2.4.0_Tahoe_lite.zip"], "choix retenu pour la version suivante")
check(MacOS.named(in: "AirportItlwm_v2.3.0_stable_BigSur.kext.zip") == 11, "Big Sur")
check(MacOS.fromKernel("24.0.0") == 15 && MacOS.fromKernel("25.0.0") == 26, "noyau vers macOS")
check(config.macOS(for: "BTLEAdvFixup-Sequoia.kext", current: 26) == 15, "variante Sequoia reconnue")

let loader = Downloader(cache: cache)
let names = installed.map(\.executable)
func known(_ source: Source, _ offer: Offer) async throws -> [String] {
    try await loader.contents(of: offer, source: source, installed: names, macOS: 26).filter(names.contains)
}
let foundRyzen = try await known(ryzen, status), foundWifi = try await known(wifi, beta), foundRed = try await known(red, redOffer)
check(foundRyzen == ["AMDCCDScheduler", "AMDRyzenCPUPowerManagement", "SMCAMDProcessor"], "RyzenStatus reconnu sans rien préciser \(foundRyzen)")
check(foundWifi == ["BTLEAdvFixup", "ForbiddenItlwm"] && foundRed == ["NootedRed"], "ForbiddenItlwm et NootedRed reconnus")

let catalog = try await Dortania.load()
let usual = installed.filter { catalog.products[Dortania.product(of: $0.executable)] != nil }
print("      Dortania :", usual.map(\.executable).joined(separator: " "))
print("      sans source :", installed.filter { k in !k.executable.isEmpty && !usual.contains { $0.bundle == k.bundle } }.map(\.executable).joined(separator: " "))
check(catalog.products["Lilu"]?.repo == "acidanthera/Lilu" && catalog.products["Lilu"]?.offer.variants == [.release, .debug], "catalogue Dortania")
var pairs: [(String, Kext)] = []
for old in usual {
    let product = Dortania.product(of: old.executable), entry = catalog.products[product]!
    let source = Source(repo: entry.repo, product: product, kexts: [old.executable], channel: .build)
    do {
        let new = try await loader.kext(old.executable, of: source, in: entry.offer, macOS: 26)
        print("      \(old.bundle) : \(old.version) -> \(entry.offer.tag) : \(try compare(installed: old, published: new))")
        pairs.append((old.bundle, new))
    } catch { check(false, "Dortania \(old.bundle) : \(error)") }
}
var debug = Source(repo: "acidanthera/Lilu", product: "Lilu", kexts: ["Lilu"], channel: .build, variant: .debug)
let debugLilu = try await loader.kext("Lilu", of: debug, in: catalog.products["Lilu"]!.offer, macOS: 26)
check(try compare(installed: pairs.first { $0.0 == "Lilu.kext" }!.1, published: debugLilu) == .update, "Release et Debug distinguées")

let newRed = try await loader.kext("NootedRed", of: red, in: redOffer, macOS: 26)
let newRyzen = try await loader.kext("AMDRyzenCPUPowerManagement", of: ryzen, in: status, macOS: 26)
let newBT = try await loader.kext("BTLEAdvFixup", of: wifi, in: beta, macOS: 26)
do { _ = try await loader.kext("BTLEAdvFixup", of: wifi, in: beta, macOS: 15); check(false, "SHA-256 faux refusé") }
catch { print("ok    SHA-256 faux refusé -> \(error.localizedDescription)") }
check(try compare(installed: efi("BTLEAdvFixup-Tahoe.kext"), published: newBT) == .same, "kext identique reconnu")
check(try compare(installed: efi("NootedRed.kext"), published: newRed) == .update, "NootedRed 1.0.0 -> 1.0.0 : mise à jour vue")
check(try compare(installed: newRyzen, published: efi("AMDRyzenCPUPowerManagement.kext")) == .newer, "kext plus récent reconnu")
fails("SMCAMDProcessor seul, sans son kext jumeau") {
    try config.check(new: try Kext(Downloader.kexts(in: cache).first { $0.executable == "SMCAMDProcessor" }!.url), as: "SMCAMDProcessor.kext", installed: installed, alongside: [])
}
for (bundle, kext) in [("NootedRed.kext", newRed), ("AMDRyzenCPUPowerManagement.kext", newRyzen),
                       ("SMCAMDProcessor.kext", try await loader.kext("SMCAMDProcessor", of: ryzen, in: status, macOS: 26))] { pairs.append((bundle, kext)) }

let staging = cache.appendingPathComponent("stage")
try stage(pairs.map { ($0.0, $0.1) }, in: staging, config: config, installed: installed)
check(FileManager.default.fileExists(atPath: staging.path + "/NootedRed.kext/Contents/MacOS/NootedRed"), "\(pairs.count) kexts préparés ensemble")
var vaulted = config; vaulted.vault = "Secure"
fails("Vault actif") { try vaulted.check(new: newRed, as: "NootedRed.kext", installed: installed, alongside: []) }
var oldLilu = efi("Lilu.kext"); oldLilu.info["CFBundleVersion"] = "1.0.0"
fails("Lilu trop ancien") { try config.check(new: newRed, as: "NootedRed.kext", installed: [oldLilu], alongside: []) }
fails("Lilu rétrogradé trop bas") { try config.check(new: oldLilu, as: "Lilu.kext", installed: installed, alongside: [oldLilu]) }

print("      dépôts proposés :", names.flatMap(Known.repos).count)
let notes = "Recommended:\n```text\n-NRedDisplayFix -NRedVideoFix -NRedUMA\n```\n| `NRedECFix=0` | x |\nThe obsolete `-NRedNoVCNMinOn` boot argument has been removed.\n`ioreg -l -w0`"
let args = Notes.bootArgs(in: notes, active: config.bootArgs + ["-NRedNoVCNMinOn"])
print("     ", args.map { "\($0.name)\($0.active ? "+" : "-")\($0.maybeRemoved ? "!" : "")" })
check(args.map(\.name) == ["-NRedDisplayFix", "-NRedVideoFix", "-NRedUMA", "NRedECFix=0", "-NRedNoVCNMinOn"], "boot-args lus dans les notes")
check(args.count == 5 && args[0].active && !args[2].active && args[4].active && args[4].maybeRemoved, "boot-args actifs, absents, retirés")
let log = "Lilu Changelog\n====\n#### v1.7.3\n- a\n\n#### v1.7.2\n- b\n\n#### v1.7.1\n- c\n"
check(Changelog.sections(log, after: "1.7.1") == "#### v1.7.3\n- a\n\n#### v1.7.2\n- b", "changelog depuis la version installée")
check(Changelog.sections(log, after: "1.7.3") == "#### v1.7.3\n- a", "changelog de la version actuelle")
let liluSource = await loader.detectUsual(efi("Lilu.kext"), product: "Lilu", build: catalog.products["Lilu"]!.offer, releases: [], macOS: 26)
check(liluSource.channel == .build && liluSource.variant == .release, "Lilu : Latest build proposé d'office")
check(newRed.likeness(to: newRed) == 1 && newRed.likeness(to: efi("NootedRed.kext")) > newRed.likeness(to: newRyzen), "ressemblance \(newRed.likeness(to: efi("NootedRed.kext")))")

check(Pick.label("v1.0.0-pre-release.4", version: "1.0.0") == "pre-release.4" && Pick.label("v1.98.0", version: "3.52.1") == "v1.98.0"
      && Pick.label("1.7.3", version: "1.7.3") == "1.7.3" && Pick.label("v1.0.0.5", version: "1.0.0") == "v1.0.0.5", "noms de build")
check(efiMountPoint("   Partition Type:            EFI\n   Mounted:  Yes\n   Mount Point:               /Volumes/EFI 1\n") == "/Volumes/EFI 1"
      && efiMountPoint("   Partition Type:  EFI\n   Mounted:   No\n") == nil && efiMountPoint("   Partition Type:  Apple_APFS\n   Mount Point:  /Volumes/X\n") == nil, "EFI montée ou non")
let liluDebug = await loader.origin(of: debugLilu, debug, in: [], builds: [catalog.products["Lilu"]!.offer], macOS: 26)
check(liluDebug?.channel == .build && liluDebug?.variant == .debug, "Lilu Debug de Dortania reconnu")
let past = Dortania.history(Data(#"{"Lilu":{"versions":[{"version":"1.7.3","commit":{"sha":"abcdef123","url":"https://github.com/a/b/commit/abcdef123"},"links":{"release":"https://x/L-RELEASE.zip"}},{"version":"1.7.2","commit":{"sha":"1","url":"https://github.com/a/b/commit/1"},"links":{}}]}}"#.utf8), product: "Lilu", version: "1.7.3")
check(past.map(\.tag) == ["1.7.3 (abcdef1)"], "historique Dortania")
let everyRepo = Set(Catalog.current.kexts.values.flatMap { $0.repositories + [$0.original] } + Catalog.current.dortania.values)
check(everyRepo.count > 60 && everyRepo.allSatisfy { Source.parse($0)?.name == $0 }, "\(everyRepo.count) dépôts dans la liste, liens valides")
check(!Catalog.use(Data("{}".utf8)) && !Catalog.use(Data(#"{"format":2}"#.utf8)) && Known.original(of: "SMCBatteryManager") == "acidanthera/VirtualSMC", "liste abîmée ignorée")
let same = try newRed.digest()
func made(_ r: String, _ c: Channel, _ d: String) -> BuildIndex.Build { .init(k: "NootedRed", r: r, t: r, c: c, v: .debug, d: d) }
let index = BuildIndex(builds: [same: [made("copieur/NootedRed", .release, "2026-01-01"), made("git.chefkiss.dev/AppleHax/NootedRed", .pre, "2026-02-01")]])
check(index.origin(of: same, kext: "NootedRed")?.repo == "git.chefkiss.dev/AppleHax/NootedRed" && index.origin(of: same, kext: "Lilu") == nil, "index : l'original passe avant la copie")
check(try newRed.digest() != efi("NootedRed.kext").digest() && efi("VoodooI2C.kext").digest().count == 64, "empreintes")
let atom = "<feed><entry><id>x</id><updated>2026-01-02</updated><link rel=\"alternate\" href=\"https://github.com/a/b/releases/tag/v1%2B2\"/><content type=\"html\">&lt;h3&gt;New&lt;/h3&gt;\n&lt;ul&gt;\n&lt;li&gt;&lt;code&gt;-arg&lt;/code&gt; a &amp;amp; b&lt;/li&gt;\n&lt;/ul&gt;</content></entry></feed>"
check(Web.parse(atom).first?.tag == "v1+2" && Web.text(Web.parse(atom)[0].html) == "# New\n\n- `-arg` a & b", "flux Atom \(Web.text(Web.parse(atom)[0].html).debugDescription)")

// Avec l'API GitHub, sur Actions : détection de tout l'EFI, comme dans l'appli.
if let token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"] {
    Downloader.token = token
    var report: [String] = []
    for old in installed where !old.executable.isEmpty {
        let product = Dortania.product(of: old.executable), macOS = config.macOS(for: old.bundle, current: 26)
        var source: Source?
        if let repo = Dortania.usual[product] {
            let list = (try? await Downloader.releases(Source(repo: repo, kexts: []))) ?? []
            source = await loader.detectUsual(old, product: product, build: catalog.products[product]?.offer, releases: list, macOS: macOS)
            var official = source!; official.channel = .release; official.variant = .release
            do {
                let offer = try await Downloader.offer(Pick.release(list, channel: .release), source: official)
                _ = try await loader.kext(old.executable, of: official, in: offer, macOS: macOS)
            } catch { report.append("Release officielle \(old.executable) : \(error.localizedDescription) \(list.first?.assets.map(\.name) ?? [])") }
        } else {
            source = await loader.detect(old, among: Known.repos(for: old.executable).compactMap(Source.parse), releases: { try await Downloader.releases($0) }, macOS: macOS)?.source
        }
        report.append(source.map { "\(old.bundle) -> \($0.name) \($0.channel) \($0.variant) \($0.reason ?? "")" } ?? "\(old.bundle) -> RIEN")
    }
    let reds = try await Downloader.releases(red)
    let mine = await loader.origin(of: efi("NootedRed.kext"), red, in: reds, macOS: 26)
    report.append("builds NootedRed  \(Pick.list(reds, channel: .pre).map { Pick.label($0.tag_name, version: "1.0.0") }), EFI publique : \(mine.map { "\($0.tag) \($0.channel) \($0.variant)" } ?? "non reconnu")")
    // Le site doit donner la même chose que l'API, pour les jours où elle refuse.
    for repo in ["retropineaple/ForbiddenItlwm", "steve12311/NootedRed", "acidanthera/Lilu", "laobamac/SimpleHDA", "DrogaBox/ryzenstatus-utils"] {
        let api = try await Downloader.releases(Source(repo: repo, kexts: []))
        let web = try await Web.releases(repo, feed: Web.feed(repo))
        for channel in [Channel.release, .pre] {
            let a = try? Pick.release(api, channel: channel), w = try? Pick.release(web, channel: channel)
            check(a?.tag_name == w?.tag_name && a?.assets.map(\.name).sorted() == w?.assets.map(\.name).sorted(), "site = API : \(repo) \(channel) \(a?.tag_name ?? "-") \(w?.tag_name ?? "-")")
            if a?.tag_name != w?.tag_name || a?.assets.count != w?.assets.count { report.append("SITE \(repo) \(channel) \(a?.tag_name ?? "-") \(w?.tag_name ?? "-") \(a?.assets.count ?? -1) \(w?.assets.count ?? -1)") }
        }
    }
    // Deuxième demande : servie sans l'API, même avec un jeton refusé.
    let kept = try await loader.releases(wifi)
    Downloader.token = "refus"
    let again = try await loader.releases(wifi), fresh = Source(repo: "acidanthera/NVMeFix", kexts: [])
    let refused = (try? await loader.releases(fresh))?.first?.assets.count ?? 0
    check(kept == again, "liste gardée"); check(refused > 0, "API refusée : le site prend le relais")
    report.append("gardée \(kept == again), relais \(refused) fichiers")
    print("::notice::" + report.joined(separator: "%0A"))
}
exit(failures == 0 ? 0 : 1)
