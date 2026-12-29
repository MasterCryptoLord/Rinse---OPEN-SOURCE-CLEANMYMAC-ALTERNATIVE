import Foundation

struct Release: Equatable { let version: String; let download: URL }

func isNewer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
        if l != r { return l > r }
    }
    return false
}

/// Reads GitHub's description of the latest release. Only accepts a download from Rinse's own repository.
func parseRelease(_ data: Data, repo: String) -> Release? {
    guard let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let tag = info["tag_name"] as? String, tag.hasPrefix("v"),
          let assets = info["assets"] as? [[String: Any]],
          let link = assets.first(where: { $0["name"] as? String == "Rinse.zip" })?["browser_download_url"] as? String,
          link.lowercased() == "https://github.com/\(repo)/releases/download/\(tag)/Rinse.zip".lowercased(), let url = URL(string: link) else { return nil }
    return Release(version: String(tag.dropFirst()), download: url)
}
