import Foundation
func checkReleases() {
    check(isNewer("1.2.10", than: "1.2.9") && isNewer("1.3", than: "1.2.9") && !isNewer("1.2", than: "1.2.0") && !isNewer("1.1.9", than: "1.2"), "compares versions")
    func json(_ tag: String, _ link: String) -> Data { Data("{\"tag_name\":\"\(tag)\",\"assets\":[{\"name\":\"Rinse.zip\",\"browser_download_url\":\"\(link)\"}]}".utf8) }
    let good = "https://github.com/me/rinse/releases/download/v1.2.3/Rinse.zip"
    check(parseRelease(json("v1.2.3", good), repo: "me/rinse")?.version == "1.2.3", "reads a release")
    check(parseRelease(json("v1.2.3", good.replacingOccurrences(of: "me/", with: "other/")), repo: "me/rinse") == nil, "refuses a download from anywhere else")
    check(parseRelease(Data("{}".utf8), repo: "me/rinse") == nil && parseRelease(Data("x".utf8), repo: "me/rinse") == nil, "ignores broken replies")
}
