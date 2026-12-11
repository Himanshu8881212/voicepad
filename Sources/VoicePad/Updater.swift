import AppKit
import CryptoKit
import Security

/// Updates from GitHub Releases. Checks the latest release a few times a day; when it is newer, downloads
/// VoicePad.dmg in the background, checks it against the release's VoicePad.dmg.sha256 and that it really is
/// VoicePad at that version, and stages the new app next to the running one. Restart swaps them.
/// Besides web lookups (off by default), the only network traffic in VoicePad, and it can be turned off.
final class Updater {
    enum State: Equatable { case idle, downloading(String), ready(String), failed(String) }
    private(set) var state = State.idle { didSet { onChange?() } }   // main thread only
    var onChange: (() -> Void)?
    var installWhenReady = false        // `--update-now`: install as soon as an update is staged (used to test updating)

    private static let latest = URL(string: "https://api.github.com/repos/Himanshu8881212/voicepad/releases/latest")!
    private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private var staged: URL?
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        check()
        timer = .scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.check() }
    }
    func stop() { timer?.invalidate(); timer = nil }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String, assets: [Asset]
    }

    func check() {
        switch state { case .downloading, .ready: return; default: break }
        var request = URLRequest(url: Self.latest); request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data, let release = try? JSONDecoder().decode(Release.self, from: data), release.tag_name.hasPrefix("v") else { return }
            let version = String(release.tag_name.dropFirst())
            func asset(_ name: String) -> URL? { release.assets.first { $0.name == name }?.browser_download_url }
            guard Version.isNewer(version, than: self.current), let dmg = asset("VoicePad.dmg"), let sum = asset("VoicePad.dmg.sha256") else { return }
            DispatchQueue.main.async { self.download(version, dmg, sum) }
        }.resume()
    }

    /// The folder holding VoicePad.app, if the app can replace itself there (not a read-only or translocated copy).
    private var folder: URL? {
        let dir = Bundle.main.bundleURL.deletingLastPathComponent()
        guard !dir.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: dir.path) else { return nil }
        return dir
    }

    private func download(_ version: String, _ dmg: URL, _ sum: URL) {
        guard let folder else { state = .failed("Move VoicePad to Applications to update automatically"); return }
        state = .downloading(version)
        URLSession.shared.dataTask(with: sum) { data, _, _ in
            let expected = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: " ").first.map { $0.lowercased() }
            URLSession.shared.downloadTask(with: dmg) { file, _, _ in
                // The downloaded file is deleted when this handler returns, so stage it here.
                let result = Result { try self.stage(file, expected: expected, version: version, into: folder) }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let app): self.staged = app; self.state = .ready(version); if self.installWhenReady { self.installAndRestart() }
                    case .failure(let error): self.state = .failed(error.localizedDescription)
                    }
                }
            }.resume()
        }.resume()
    }

    private struct Failure: LocalizedError { let errorDescription: String? }

    private func stage(_ file: URL?, expected: String?, version: String, into folder: URL) throws -> URL {
        guard let file, let expected else { throw Failure(errorDescription: "The update didn't download") }
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard digest == expected else { throw Failure(errorDescription: "The update didn't match its checksum") }
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("VoicePad-update-\(UUID().uuidString)")
        try run("/usr/bin/hdiutil", "attach", file.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path)
        defer { try? run("/usr/bin/hdiutil", "detach", mount.path, "-force") }
        let app = mount.appendingPathComponent("VoicePad.app")
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version
        else { throw Failure(errorDescription: "The download isn't VoicePad \(version)") }
        try run("/usr/bin/codesign", "--verify", "--deep", "--strict", app.path)
        guard Self.signedLikeMe(app) else { throw Failure(errorDescription: "The update isn't signed by VoicePad's certificate") }
        // Staged beside the running app (same volume, so the swap is a rename). Older staged copies go.
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix(".VoicePad-update") { try? FileManager.default.removeItem(at: old) }
        let staged = folder.appendingPathComponent(".VoicePad-update-\(version).app")
        try run("/usr/bin/ditto", app.path, staged.path)
        return staged
    }

    /// The update must satisfy this app's own designated requirement, i.e. be signed with the same certificate.
    /// An ad-hoc build's requirement is its own hash, which no other build can meet, so it is skipped once,
    /// for the move from ad-hoc to signed releases.
    static func signedLikeMe(_ app: URL) -> Bool {
        var me: SecStaticCode?, requirement: SecRequirement?, text: CFString?, other: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &me) == errSecSuccess, let me,
              SecCodeCopyDesignatedRequirement(me, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess else { return false }
        if (text as String? ?? "").hasPrefix("cdhash") { return true }
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &other) == errSecSuccess, let other else { return false }
        return SecStaticCodeCheckValidity(other, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    private func run(_ tool: String, _ args: String...) throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(errorDescription: "\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus))") }
    }

    /// Quits; a small shell script waits for VoicePad to exit, swaps in the staged app (putting the old one
    /// back if that fails) and opens it.
    func installAndRestart() {
        guard case .ready = state, let staged else { return }
        let app = Bundle.main.bundleURL.path, pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "$3"
        if mv "$1" "$3"; then mv "$2" "$1" || mv "$3" "$1"; fi
        rm -rf "$3"; open "$1"
        """
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", app, staged.path, app + ".old"]
        do { try p.run() } catch { state = .failed("Couldn't restart: \(error.localizedDescription)"); return }
        NSApp.terminate(nil)
    }
}

enum Version {
    /// "2.10" is newer than "2.9.1"; missing parts count as 0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
