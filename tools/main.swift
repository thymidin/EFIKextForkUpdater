// Fabrique builds.json : à qui appartient chaque kext publié par les dépôts de la liste, leurs forks et Dortania.
// Usage : index <repositories.json> <dossier du résultat> <minutes>
// Ce qui a déjà été ouvert n'est pas repris : seen.json le retient. Le reste attend la fois suivante.
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
let arguments = CommandLine.arguments
Catalog.use(try Data(contentsOf: URL(fileURLWithPath: arguments[1])))
Downloader.token = ProcessInfo.processInfo.environment["GITHUB_TOKEN"]
let output = URL(fileURLWithPath: arguments[2])
let deadline = Date().addingTimeInterval((Double(arguments[3]) ?? 30) * 60)
let buildsFile = output.appendingPathComponent("builds.json"), seenFile = output.appendingPathComponent("seen.json")

struct Job: Sendable { var asset: Asset; var repo: String; var tag: String; var channel: Channel; var date: String; var kexts: Set<String> }
struct Result: Sendable { var job: Job; var found: [(String, String)]?; }

if let data = try? Data(contentsOf: buildsFile) { BuildIndex.use(data) }
var index = BuildIndex.current
var seen = (try? Data(contentsOf: seenFile)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
func key(_ asset: Asset) -> String { asset.browser_download_url + " " + (asset.digest ?? "") }

// 1. Quels kexts chercher dans quel dépôt. Un dépôt livre parfois la copie d'un kext qui n'est pas le sien : elle ne compte pas.
var wanted: [String: Set<String>] = [:], limits: [String: Int] = [:]
let catalog = Catalog.current
for (kext, entry) in catalog.kexts { for repo in entry.repositories + [entry.original] { wanted[repo, default: []].insert(kext) } }
for (product, repo) in catalog.dortania { wanted[repo, default: []].formUnion([product] + (catalog.bundled[product] ?? [])) }

// Dépôts à explorer : tout ce qu'ils publient, sauf les copies de kexts qui ont déjà un dépôt d'origine ailleurs.
let owned = Set(catalog.kexts.keys).union(catalog.dortania.keys).union(catalog.bundled.values.joined())
let explored = Set((catalog.extra ?? []).filter { wanted[$0] == nil })
for repo in explored { wanted[repo] = []; limits[repo] = 15 }

var searched = Set<String>()
for kext in (Array(catalog.kexts.keys) + Array(catalog.dortania.keys)).sorted() {
    guard let original = Known.original(of: kext), searched.insert(kext).inserted else { continue }
    let family = wanted[original] ?? [kext]
    if let found = try? await Downloader.search(kext) {
        for repo in found.filter({ $0.stargazers_count >= 2 && !$0.name.lowercased().contains("guide") }).prefix(8)
        where !wanted.keys.contains(where: { $0.lowercased() == repo.full_name.lowercased() }) || limits[repo.full_name] != nil {
            wanted[repo.full_name, default: []].formUnion(family.union([kext]))
            limits[repo.full_name] = 10
        }
    }
    try? await Task.sleep(nanoseconds: 2_200_000_000)  // 30 recherches par minute au plus.
}
print("\(wanted.count) dépôts, dont \(limits.count) trouvés par recherche")

// 2. Les fichiers pas encore ouverts.
var jobs: [Job] = [], channels: [String: Channel] = [:], silent: [String] = []
for (repo, kexts) in wanted.sorted(by: { $0.key < $1.key }) {
    guard let source = Source.parse(repo), let list = try? await Downloader.releases(source, count: limits[repo] ?? 60) else { silent.append(repo); continue }
    if list.isEmpty { if limits[repo] == nil { silent.append(repo) }; continue }
    for release in list where !release.draft {
        let channel: Channel = release.prerelease ? .pre : .release
        channels[repo + " " + release.tag_name] = channel
        guard let offer = try? await Downloader.offer(release, source: source) else { continue }
        for asset in offer.assets where !seen.contains(key(asset)) {
            jobs.append(Job(asset: asset, repo: repo, tag: release.tag_name, channel: channel, date: offer.date, kexts: kexts))
        }
    }
}
if let history = try? await Downloader.get(Dortania.historyAddress) {
    for (product, repo) in catalog.dortania {
        for offer in Dortania.history(history, product: product, version: nil).prefix(25) {
            for asset in offer.assets where !seen.contains(key(asset)) {
                jobs.append(Job(asset: asset, repo: repo, tag: offer.tag, channel: .build, date: offer.date, kexts: wanted[repo] ?? []))
            }
        }
    }
}
// OpenCore lui-même : ses releases et ses derniers builds.
let openCore = "acidanthera/OpenCorePkg"
if let list = try? await Downloader.releases(Source(repo: openCore, kexts: []), count: 20) {
    for release in list { for asset in release.assets where Pick.isKextZip(asset.name) && !seen.contains(key(asset)) {
        jobs.append(Job(asset: asset, repo: openCore, tag: release.tag_name, channel: .release, date: String((release.published_at ?? "").prefix(10)), kexts: ["OpenCore"]))
    } }
}
if let history = try? await Downloader.get(Dortania.historyAddress) {
    for offer in Dortania.history(history, product: "OpenCorePkg", version: nil).prefix(40) { for asset in offer.assets where !seen.contains(key(asset)) {
        jobs.append(Job(asset: asset, repo: openCore, tag: offer.tag, channel: .build, date: offer.date, kexts: ["OpenCore"]))
    } }
}
// Une pre-release devenue release garde son fichier.
for (digest, builds) in index.builds {
    index.builds[digest] = builds.map { var b = $0; if b.c != .build, let c = channels[b.r + " " + b.t] { b.c = c }; return b }
}
jobs.sort { $0.date > $1.date }
print("\(jobs.count) fichiers à ouvrir")

// 3. Ouvrir, prendre l'empreinte, effacer.
func examine(_ job: Job) async -> Result {
    let files = FileManager.default, work = files.temporaryDirectory.appendingPathComponent("index-" + UUID().uuidString)
    defer { try? files.removeItem(at: work) }
    let data: Data
    do { data = try await Downloader.get(job.asset.browser_download_url) } catch { return Result(job: job, found: nil) }
    do {
        let zip = work.appendingPathComponent("a.zip"), folder = work.appendingPathComponent("a")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: zip)
        try unzip(zip, to: folder)
        if job.repo == openCore {
            let program = folder.appendingPathComponent("X64/EFI/OC/OpenCore.efi")
            return Result(job: job, found: files.fileExists(atPath: program.path) ? [("OpenCore", try sha256(program))] : [])
        }
        return Result(job: job, found: try Downloader.kexts(in: folder).filter { kext in
            if job.kexts.contains(kext.executable) { return true }
            guard explored.contains(job.repo) else { return false }
            return !owned.contains(kext.executable) || job.repo.lowercased().contains(kext.executable.lowercased())
        }.map { ($0.executable, try $0.digest()) })
    } catch { return Result(job: job, found: []) }
}

var next = 0, opened = 0, failed = 0
await withTaskGroup(of: Result.self) { group in
    func add() {
        guard next < jobs.count, Date() < deadline else { return }
        let job = jobs[next]
        next += 1
        group.addTask { await examine(job) }
    }
    for _ in 0..<6 { add() }
    while let result = await group.next() {
        if let found = result.found {
            opened += 1
            seen.insert(key(result.job.asset))
            for (kext, digest) in found where !digest.isEmpty {
                let build = BuildIndex.Build(k: kext, r: result.job.repo, t: result.job.tag, c: result.job.channel,
                                             v: Variant(fileName: result.job.asset.name), d: result.job.date)
                if !(index.builds[digest] ?? []).contains(build) { index.builds[digest, default: []].append(build) }
            }
        } else { failed += 1 }
        add()
    }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
try encoder.encode(index).write(to: buildsFile)
try encoder.encode(seen.sorted()).write(to: seenFile)
let known = Set(index.builds.values.joined().map(\.r)), forks = limits.keys.filter(known.contains).sorted()
print("::notice::\(index.builds.count) kexts reconnus, \(known.count) dépôts. Ouverts \(opened), échecs \(failed), restants \(jobs.count - next)."
      + "%0AForks trouvés par recherche : \(forks.joined(separator: ", "))%0ASans release : \(silent.sorted().joined(separator: ", "))")
