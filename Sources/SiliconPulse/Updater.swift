import Foundation
import AppKit
import CryptoKit
import Observation

/// Aktualizace z GitHub Releases: najde nejnovější vydání, stáhne DMG, ověří SHA-256
/// uvedený v poznámkách k vydání, nahradí aplikaci a znovu ji spustí.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    static let repo = "pmalecek/SiliconPulse"

    /// Neviditelná značka chyb při instalaci (ty se ukazují i v dashboardu), nezávislá na jazyce.
    static let installErrorPrefix = "\u{200B}"
    static func isInstallError(_ msg: String) -> Bool { msg.hasPrefix(installErrorPrefix) }
    private static let checkInterval: TimeInterval = 12 * 3600

    struct Release: Equatable {
        let version: String
        let dmgURL: URL
        let sha256: String?
        let page: URL
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading
        case installing
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var lastCheck: Date?

    /// Kontrolovat automaticky po spuštění a každých 12 h.
    var autoCheck: Bool {
        get { access(keyPath: \.autoCheck); return UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }
        set { withMutation(keyPath: \.autoCheck) { UserDefaults.standard.set(newValue, forKey: "autoCheckUpdates") } }
    }

    /// Nainstalovat nalezenou aktualizaci bez dotazu.
    var autoInstall: Bool {
        get { access(keyPath: \.autoInstall); return UserDefaults.standard.bool(forKey: "autoInstallUpdates") }
        set { withMutation(keyPath: \.autoInstall) { UserDefaults.standard.set(newValue, forKey: "autoInstallUpdates") } }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var timer: Timer?

    func startAutomaticChecks() {
        guard timer == nil else { return }
        Task { try? await Task.sleep(for: .seconds(5)); await self.checkIfEnabled() }
        let t = Timer(timeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.checkIfEnabled() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func checkIfEnabled() async {
        guard autoCheck else { return }
        if let last = lastCheck, Date().timeIntervalSince(last) < Self.checkInterval { return }
        await check()
        if autoInstall, case .available(let release) = state { await install(release) }
    }

    // MARK: Kontrola

    func check() async {
        if case .downloading = state { return }
        if case .installing = state { return }
        state = .checking
        lastCheck = Date()
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("SiliconPulse-Updater", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.message(L("GitHub neodpověděl", "GitHub did not respond")) }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
                  let assets = json["assets"] as? [[String: Any]],
                  let dmg = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                  let dmgURL = (dmg["browser_download_url"] as? String).flatMap(URL.init(string:))
            else { throw UpdateError.message(L("Vydání nemá instalátor", "Release has no installer")) }

            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let notes = json["body"] as? String ?? ""
            let release = Release(version: version, dmgURL: dmgURL, sha256: Self.sha256(in: notes), page: page)
            state = Self.isNewer(version, than: Self.currentVersion) ? .available(release) : .upToDate
        } catch {
            state = .failed(Self.describe(error))
        }
    }

    /// Porovnání verzí po číslech („1.0.10“ > „1.0.9“).
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Kontrolní součet z poznámek k vydání („SHA-256: `…`“).
    private static func sha256(in notes: String) -> String? {
        guard let r = notes.range(of: "SHA-256:\\s*`?([0-9a-fA-F]{64})", options: .regularExpression) else { return nil }
        return String(notes[r].suffix(64)).lowercased()
    }

    // MARK: Instalace

    func install(_ release: Release) async {
        state = .downloading
        do {
            let (tmp, response) = try await URLSession.shared.download(from: release.dmgURL)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.message(L("Stažení selhalo", "Download failed")) }

            // Ověření integrity: bez kontrolního součtu ani s nesouhlasným nic neinstalujeme.
            guard let expected = release.sha256 else { throw UpdateError.message(Self.installErrorPrefix + L("Vydání nemá kontrolní součet", "Release has no checksum")) }
            let digest = SHA256.hash(data: try Data(contentsOf: tmp)).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { throw UpdateError.message(Self.installErrorPrefix + L("Kontrolní součet nesouhlasí", "Checksum mismatch")) }

            state = .installing
            let target = Bundle.main.bundleURL
            try await Task.detached { try Self.replaceApp(at: target, withDMG: tmp) }.value
            Self.relaunch(target)
        } catch {
            state = .failed(Self.describe(error))
        }
    }

    /// Připojí DMG, zkopíruje aplikaci vedle stávající a atomicky ji nahradí.
    nonisolated private static func replaceApp(at target: URL, withDMG dmg: URL) throws {
        let fm = FileManager.default
        let parent = target.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path) else {
            throw UpdateError.message(Self.installErrorPrefix + L("Do složky \(parent.path) nelze zapisovat. Přesuňte aplikaci do složky Aplikace.", "Can’t write to \(parent.path). Move the app to the Applications folder."))
        }
        let mount = fm.temporaryDirectory.appendingPathComponent("SiliconPulse-update-\(UUID().uuidString)")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let source = mount.appendingPathComponent("SiliconPulse.app")
        guard fm.fileExists(atPath: source.path) else { throw UpdateError.message(Self.installErrorPrefix + L("V instalátoru chybí aplikace", "Installer does not contain the app")) }

        // Kopie na stejný svazek jako cíl, aby byla výměna atomická.
        let staged = parent.appendingPathComponent(".SiliconPulse-update.app")
        try? fm.removeItem(at: staged)
        try run("/usr/bin/ditto", [source.path, staged.path])
        _ = try fm.replaceItemAt(target, withItemAt: staged)
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard p.terminationStatus == 0 else { throw UpdateError.message("\(URL(fileURLWithPath: tool).lastPathComponent) selhal: \(out.prefix(200))") }
        return out
    }

    private static func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    enum UpdateError: Error { case message(String) }

    private static func describe(_ error: Error) -> String {
        if case UpdateError.message(let m) = error { return m }
        return error.localizedDescription
    }
}
