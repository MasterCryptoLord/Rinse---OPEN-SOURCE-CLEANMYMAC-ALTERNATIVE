import AppKit

private func bundleInfo(_ app: URL) -> [String: Any] {
    (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]) ?? [:]
}

/// Downloads a newer version if there is one, and returns the unpacked, checked app.
func fetchUpdate() async -> (app: URL, version: String)? {
    let info = Bundle.main.infoDictionary ?? [:]
    guard let repo = info["RinseRepo"] as? String, !repo.isEmpty, let mine = info["CFBundleShortVersionString"] as? String,
          let latest = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
    let session = URLSession(configuration: .ephemeral)
    guard let (data, _) = try? await session.data(from: latest), let release = parseRelease(data, repo: repo),
          isNewer(release.version, than: mine),
          let (zip, reply) = try? await session.download(from: release.download),
          (reply as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rinse-update-" + UUID().uuidString)
    return await background {
        run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
        try? FileManager.default.removeItem(at: zip)
        let app = folder.appendingPathComponent("Rinse.app"), new = bundleInfo(app)
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        check.arguments = ["--verify", "--strict", app.path]
        check.standardError = FileHandle.nullDevice
        guard new["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier, new["CFBundleShortVersionString"] as? String == release.version,
              (try? check.run()) != nil else { try? FileManager.default.removeItem(at: folder); return nil }
        check.waitUntilExit()
        guard check.terminationStatus == 0 else { try? FileManager.default.removeItem(at: folder); return nil }
        return (app, release.version)
    }
}

/// Quits and opens again. macOS applies a new permission only to a fresh start.
@MainActor func relaunch() -> Bool {
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: "/bin/sh")
    helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "rinse", String(getpid()), Bundle.main.bundleURL.path]
    guard (try? helper.run()) != nil else { return false }
    NSApplication.shared.terminate(nil)
    return true
}

/// Swaps in the new app and reopens it. Returns false, with the old app intact, if the swap failed.
@MainActor func installUpdate(_ app: URL) -> Bool {
    guard (try? FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: app)) != nil else { return false }
    return relaunch()
}
