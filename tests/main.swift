import Foundation
var fails = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { fails += 1 } }
let fm = FileManager.default
let home = CommandLine.arguments[1] + "/home"
func put(_ p: String, _ n: Int, _ byte: UInt8 = 1, age: Double = 0) {
    let path = home + "/" + p
    try! fm.createDirectory(atPath: parentPath(path), withIntermediateDirectories: true)
    _ = fm.createFile(atPath: path, contents: Data(repeating: byte, count: n))
    if age > 0 { try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age * 86400)], ofItemAtPath: path) }
}
func plist(_ p: String, _ d: [String: Any]) {
    put(p, 0)
    try! PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0).write(to: URL(fileURLWithPath: home + "/" + p))
}
// Junk
put("Library/Caches/Foo App/a", 3_000_000); put("Library/Caches/com.apple.x/a", 10); put("Library/Caches/Google/a", 5000)
put("Library/Caches/com.spotify.client/a", 5000); put("Library/Caches/pip/p", 2_000_000); put("Library/Caches/ms-playwright/c", 9000)
put("precious/x", 100_000); try! fm.createDirectory(atPath: home + "/Library/Logs", withIntermediateDirectories: true)
try! fm.createSymbolicLink(atPath: home + "/Library/Logs/link", withDestinationPath: home + "/precious")
try! fm.createDirectory(atPath: home + "/.npm", withIntermediateDirectories: true)
try! fm.createSymbolicLink(atPath: home + "/.npm/_cacache", withDestinationPath: home + "/precious")
put("Downloads/old.dmg", 5000, age: 40); put("Downloads/new.dmg", 5000); put("Downloads/old.txt", 50, age: 40)
put("Downloads/old.pkg", 5000, age: 40); put("Downloads/new.pkg", 5000); put("Downloads/sub/Deep.DMG", 10); put("Desktop/desk.dmg", 10)
put("Downloads/Some.app/Contents/in.dmg", 10); put("Documents/private.dmg", 10); put("precious/target.dmg", 10); put("Downloads/.hid.dmg", 10)
try! fm.createSymbolicLink(atPath: home + "/Downloads/linked", withDestinationPath: home + "/precious")
try! fm.createSymbolicLink(atPath: home + "/Downloads/link.dmg", withDestinationPath: home + "/precious/target.dmg")
let run = runningNames([(id: "com.google.Chrome", name: "Google Chrome"), (id: "com.spotify.client", name: "Spotify")])
var junk = scanJunk(home: home, running: run)
func names(_ id: String) -> [String] { junk.first { $0.id == id }!.items.map { lastPart($0.path) } }
check(names("caches") == ["Foo App"], "caches: skips Apple, running apps and separately listed: \(names("caches"))")
check(names("npm").isEmpty, "a symlinked junk folder is not entered")
check(names("installers") == ["old.pkg"], "only old installers")
check(Set(names("dmg")) == ["old.dmg", "new.dmg", "Deep.DMG", "desk.dmg"], "DMG files in Downloads and Desktop only: \(names("dmg"))")
check(!junk.first { $0.id == "dmg" }!.on && junk.first { $0.id == "dmg" }!.toTrash, "DMG files are not ticked at first and go to the Trash")
check(junk.first { $0.id == "caches" }!.bytes >= 3_000_000, "cache size")
deleteJunk(junk.flatMap { $0.items.map { $0.path } } + [home + "/precious", home + "/Library/Caches", home + "/Downloads/old.dmg"], home: home)
check(!exists(home + "/Library/Caches/Foo App") && !exists(home + "/Library/Caches/pip/p"), "junk deleted")
check(exists(home + "/precious/x") && exists(home + "/Library/Caches/com.apple.x/a") && exists(home + "/Library/Caches/Google/a"), "everything else survives")
check(!exists(home + "/Library/Logs/link"), "a symlink is removed without touching its target")
check(["Downloads/old.dmg", "Downloads/sub/Deep.DMG", "Desktop/desk.dmg", "Downloads/old.pkg"].allSatisfy { exists(home + "/" + $0) }, "installers are never deleted outright")
// Safety
for p in [home, home + "/Library", home + "/Documents", home + "/Library/Preferences", "/System/x", "/", home + "/a/../../x", home + "/Library/Keychains/a/b", "/Applications", "/Applications/Utilities", "/etc/passwd", home + "x/y"] {
    check(!canRemove(p, home: home), "refuses \(p.replacingOccurrences(of: home, with: "~"))")
}
check(canRemove("/Applications/Foo.app", home: home) && canRemove(home + "/Downloads/a", home: home), "allows ordinary items")
// Apps
for (n, id) in [("Foo", "com.maker.foo"), ("Foo Beta", "com.maker.foo.beta"), ("Mail", "com.apple.mail"), ("Twin", "com.t.twin"), ("Twin Copy", "com.t.twin")] {
    plist("Applications/\(n).app/Contents/Info.plist", ["CFBundleIdentifier": id])
}
for p in ["Preferences/com.maker.foo.plist", "Preferences/com.maker.foo.beta.plist", "Preferences/com.maker.foobar.plist", "Application Support/Foo/d", "Application Support/Food/d",
          "Group Containers/ABCDE12345.com.maker.foo/d", "Containers/com.maker.foo.helper/d", "Preferences/com.t.twin.plist"] { put("Library/" + p, 100) }
let apps = scanApps(folders: [home + "/Applications"], home: home, ownID: "local.rinse")
let foo = apps.first { $0.name == "Foo" }!
check(foo.leftovers.map(lastPart) == ["Foo", "com.maker.foo.plist", "com.maker.foo.helper", "ABCDE12345.com.maker.foo"], "leftovers of Foo: \(foo.leftovers.map(lastPart))")
check(apps.first { $0.name == "Foo Beta" }!.leftovers.map(lastPart) == ["com.maker.foo.beta.plist"], "leftovers of Foo Beta")
check(apps.first { $0.name == "Twin" }!.leftovers.isEmpty, "shared data is kept while a second copy exists")
check(!apps.contains { $0.name == "Mail" }, "Apple apps are not offered")
// Duplicates
put("Documents/a.bin", 2_000_000, 7, age: 9); put("Documents/sub/b.bin", 2_000_000, 7, age: 3); put("Desktop/c.bin", 2_000_000, 8)
put("Documents/x.app/d.bin", 2_000_000, 7)
var mid = Data(repeating: 7, count: 2_000_000); mid[1_000_000] = 9; try! mid.write(to: URL(fileURLWithPath: home + "/Desktop/almost.bin"))
try! fm.linkItem(atPath: home + "/Documents/a.bin", toPath: home + "/Desktop/hard.bin")
try! fm.removeItem(atPath: home + "/Desktop/hard.bin")
let dups = findDuplicates(in: ["Documents", "Desktop"].map { home + "/" + $0 })
check(dups.count == 1 && dups[0].files.map { lastPart($0.path) } == ["a.bin", "b.bin"], "exact duplicates only, oldest first")
let all = Set(dups[0].files.map { $0.path })
check(removableCopies(dups, chosen: all).isEmpty, "never removes every copy")
check(removableCopies(dups, chosen: [home + "/Documents/sub/b.bin"]).count == 1, "removes a chosen copy")
put("Documents/a.bin", 2_000_000, 5)
check(removableCopies(dups, chosen: [home + "/Documents/sub/b.bin"]).isEmpty, "refuses if the kept copy changed since the scan")
// Space
let space = scanSpace(root: home, largerThan: 1_500_000)
check(contents(of: home, in: space).allSatisfy { $0.bytes > 0 } && space.folders[home]! == contents(of: home, in: space).reduce(0) { $0 + $1.bytes }, "folder totals add up")
check(!space.large.contains { $0.path.contains("/Library/") || $0.path.contains(".app/") } && space.large.count == 4, "large files leave out app data")
let area = CGRect(x: 0, y: 0, width: 600, height: 400)
let r = treemap([50, 20, 10, 10, 5, 3, 1, 1], in: area)
check(r.count == 8 && abs(r.reduce(0.0) { $0 + Double($1.width * $1.height) } - 240000) < 1 && r.allSatisfy { area.insetBy(dx: -0.01, dy: -0.01).contains($0) }, "treemap fills its area")
check(zip(r, [50.0, 20, 10, 10, 5, 3, 1, 1]).allSatisfy { abs(Double($0.width * $0.height) - $1 * 2400) < 0.5 }, "treemap areas are in proportion")
check(!(0..<8).contains { i in (0..<i).contains { r[i].insetBy(dx: 0.01, dy: 0.01).intersects(r[$0].insetBy(dx: 0.01, dy: 0.01)) } }, "treemap tiles do not overlap")
check(treemap([], in: area).isEmpty && treemap([0, 0], in: area).count == 2, "treemap edge cases")
// Startup
check(disabledLabels("disabled services = {\n\t\"a.b\" => disabled\n\t\"c\" => enabled\n\t\"d\" => true\n\t\"e\" => false\n}") == ["a.b", "d"], "launchctl output")
plist("Library/LaunchAgents/z.plist", ["Label": "a.b", "ProgramArguments": ["/bin/z", "-x"]])
let st = startupItems(agents: [home + "/Library/LaunchAgents"], daemons: [], disabled: ["a.b"])
check(st.count == 1 && !st[0].on && st[0].program == "/bin/z", "startup items")
check(topProcesses("  1   100 /sbin/launchd\n 22 90000 /Applications/A B.app/Contents/MacOS/A B\n").first?.name == "A B", "ps output")
// Moving to a drive
let utc = TimeZone(identifier: "UTC")!
let march = Date(timeIntervalSince1970: 1773446400) // 14 March 2026
func named(_ n: String) -> String { let r = offloadName(n, date: march, zone: utc); return r.folder + "/" + r.name }
check(named("Holiday.mov") == "Videos/2026/2026-03-14 Video - Holiday.mov", "names a video: \(named("Holiday.mov"))")
check(named("2026-03-14 Holiday.MOV") == "Videos/2026/2026-03-14 Video - Holiday.MOV", "does not repeat a date")
check(named("a:b?.zip") == "Archives/2026/2026-03-14 Archive - a-b.zip", "drops characters a drive may refuse: \(named("a:b?.zip"))")
check(named("noending") == "Other/2026/2026-03-14 File - noending" && named(".mov").hasSuffix("File - mov"), "odd names: \(named(".mov"))")
check(named(String(repeating: "\u{e9}", count: 300) + ".mp4").utf8.count < 255 && named(String(repeating: "x", count: 250) + ".mp4").hasSuffix("x.mp4"), "long names fit")
let drivePath = (ProcessInfo.processInfo.environment["RINSE_TEST_DRIVE"] ?? CommandLine.arguments[1]) + "/drive"
try! fm.createDirectory(atPath: drivePath, withIntermediateDirectories: true)
let drive = Drive(path: drivePath, name: "T", uuid: "u", device: key(linkStat(drivePath)!).device, free: 0)
func item(_ p: String) -> OffloadItem { let r = offloadName(lastPart(p), date: march, zone: utc); return OffloadItem(path: home + "/" + p, bytes: 1, folder: r.folder, name: r.name, inCloud: false) }
func inDrive() -> [String] { (fm.enumerator(atPath: drivePath)?.compactMap { $0 as? String } ?? []).filter { !isRealFolder(drivePath + "/" + $0) }.sorted() }
var bytes = Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
func fresh(_ p: String) { put(p, 0); try! bytes.write(to: URL(fileURLWithPath: home + "/" + p)); try! fm.setAttributes([.modificationDate: march], ofItemAtPath: home + "/" + p) }
fresh("Movies/trip.mov")
let r1 = offload(item("Movies/trip.mov"), to: drive, home: home)
let at = drivePath + "/Rinse/Videos/2026/2026-03-14 Video - trip.mov"
check(r1 == .moved(at) && !exists(home + "/Movies/trip.mov") && fm.contents(atPath: at) == bytes, "moves a file whole: \(r1)")
check((try! fm.attributesOfItem(atPath: at)[.modificationDate] as! Date) == march, "keeps the date")
check(String(decoding: fm.contents(atPath: drivePath + "/Rinse/Moved files.csv")!, as: UTF8.self).contains(home + "/Movies/trip.mov"), "records where it came from")
fresh("Movies/trip.mov")
check(offload(item("Movies/trip.mov"), to: drive, home: home) == .moved(at) && inDrive().count == 2, "reuses an identical copy already there")
fresh("Movies/trip.mov"); bytes[5_000_000] ^= 1; fresh("Movies/trip.mov")
check(offload(item("Movies/trip.mov"), to: drive, home: home) == .moved(at.replacingOccurrences(of: "trip.mov", with: "trip 2.mov")), "never overwrites a different file")
let settled = inDrive()
func stays(_ what: String, _ r: OffloadResult) { check({ if case .kept = r { return true }; return false }() && fm.contents(atPath: home + "/Movies/b.mov")?.count == bytes.count && inDrive() == settled, "\(what): original stays, no leftovers: \(r)") }
fresh("Movies/b.mov"); let b = item("Movies/b.mov"), full = home + "/Movies/b.mov"
stays("stopped while copying", offload(b, to: drive, home: home, step: { _ in false }))
var seenBytes: Int64 = 0
stays("stopped while checking", offload(b, to: drive, home: home, step: { seenBytes += $0; return seenBytes <= Int64(bytes.count) }))
seenBytes = 0
stays("changed while checking", offload(b, to: drive, home: home, step: { seenBytes += $0; if seenBytes == Int64(bytes.count) * 2 { try! fm.setAttributes([.modificationDate: Date()], ofItemAtPath: full) }; return true }))
seenBytes = 0
stays("copy damaged on the drive", offload(b, to: drive, home: home, step: { seenBytes += $0
    if seenBytes == Int64(bytes.count), let p = fm.enumerator(atPath: drivePath)?.compactMap({ $0 as? String }).first(where: { $0.hasSuffix(".part") }) {
        let f = FileHandle(forWritingAtPath: drivePath + "/" + p)!; try! f.seek(toOffset: 8_500_000); f.write(Data([bytes[8_500_000] ^ 4])); try! f.close() }
    return true }))
_ = fm.createFile(atPath: drivePath + "/Rinse/Videos/2026/.rinse-x.part", contents: Data([1]))
stays("partial copy from a crash is cleared", offload(b, to: drive, home: home, step: { _ in false }))
stays("in use", offload(b, to: drive, home: home, isOpen: { _ in true }))
stays("a different disk at that path", offload(b, to: Drive(path: drivePath, name: "", uuid: "", device: drive.device &+ 1, free: 0), home: home))
stays("drive missing", offload(b, to: Drive(path: drivePath + "/gone", name: "", uuid: "", device: drive.device, free: 0), home: home))
if let tiny = ProcessInfo.processInfo.environment["RINSE_TINY_DRIVE"] {
    stays("drive too full", offload(b, to: Drive(path: tiny, name: "", uuid: "", device: key(linkStat(tiny)!).device, free: 0), home: home))
}
check(looksUnfinished(FoundFile(path: "/a/b.crdownload", bytes: 1, modified: march)) && !looksUnfinished(FoundFile(path: "/a/b.mov", bytes: 1, modified: Date())), "leaves unfinished downloads out")
put("Documents/site/package.json", 5); put("Documents/site/img/hero.png", 50); put("Documents/trip/hero.png", 50); put("Documents/Gemfile", 5)
var finder = ProjectFinder()
check(finder.contains(home + "/Documents/site/img/hero.png", under: home + "/Documents"), "notices a file inside a project")
check(!finder.contains(home + "/Documents/trip/hero.png", under: home + "/Documents"), "an ordinary folder is not a project")
check(isToolFile(home + "/Documents/site/node_modules/a/b.png", home: home) && isToolFile(home + "/Documents/x/.git/p.zip", home: home) && !isToolFile(home + "/Documents/trip/hero.png", home: home), "leaves out tool files")
let small = scanSpace(root: home, largerThan: 1_500_000, listing: 40)
check(small.listed.contains { $0.path.hasSuffix("trip/hero.png") } && !small.large.contains { $0.path.hasSuffix("trip/hero.png") }, "small files are listed for moving but are not large files")
check(changedLately(FoundFile(path: "/a/b.mov", bytes: 1, modified: Date())) && !changedLately(FoundFile(path: "/a/b.mov", bytes: 1, modified: march)), "marks files changed in the last day")
// Never touch
put("Documents/Tax-Papers 2026/scan.pdf", 2_000_000, 7); put("Downloads/taxpapers.dmg", 10); put("Movies/keep/a.mov", 2_000_000, 8); put("Movies/copy.mov", 2_000_000, 8)
put("Library/Caches/Outer/deep/TAX PAPERS/x", 10); put("Library/Caches/Plain/x", 10); put("Documents/other.pdf", 2_000_000, 9)
neverTouch.set(["tax papers", home + "/Movies/keep", "ab"], home: home)
check(neverTouch.covers(home + "/Documents/Tax-Papers 2026/scan.pdf") && neverTouch.covers(home + "/Movies/keep/a.mov") && neverTouch.covers(home + "/Movies/keep"), "never touch: covers names and folders")
check(!neverTouch.covers(home + "/Documents/other.pdf") && !neverTouch.covers(home + "/Movies/keeper.mov") && !neverTouch.covers(home + "/Documents/cabin.pdf"), "never touch: leaves the rest alone, and ignores very short names")
let guarded = scanSpace(root: home, listing: 1_000_000).listed.map { $0.path }
check(guarded.contains(home + "/Documents/other.pdf") && !guarded.contains { neverTouch.covers($0) }, "never touch: not listed for moving")
check(!scanJunk(home: home, running: []).flatMap { $0.items }.contains { neverTouch.covers($0.path) }, "never touch: not listed as junk")
check(!findDuplicates(in: [home + "/Movies"]).flatMap { $0.files }.contains { $0.path.hasPrefix(home + "/Movies/keep/") }, "never touch: not listed as a duplicate")
deleteJunk([home + "/Library/Caches/Outer", home + "/Library/Caches/Plain"], home: home)
check(exists(home + "/Library/Caches/Outer/deep/TAX PAPERS/x") && !exists(home + "/Library/Caches/Plain"), "never touch: a folder that holds a listed item is not deleted")
check(!canRemove(home + "/Movies/keep/a.mov", home: home) && !canRemove(home + "/Downloads/taxpapers.dmg", home: home), "never touch: nothing can remove a listed item")
let refused = offload(OffloadItem(path: home + "/Movies/keep/a.mov", bytes: 1, folder: "Videos/2026", name: "a.mov", inCloud: false), to: Drive(path: home, name: "d", uuid: "d", device: 0, free: 0), home: home)
check(refused == .kept("it is on your Never touch list") && exists(home + "/Movies/keep/a.mov"), "never touch: refuses to move a listed item")
neverTouch.set([], home: home)
checkReleases()
// Size and speed against du
if CommandLine.arguments.count > 2 {
    let big = CommandLine.arguments[2]
    _ = sizes(of: [big])
    let t = Date(); let s = scanSpace(root: big); let mine = Date().timeIntervalSince(t)
    print("walked \(s.files) files in \(String(format: "%.2f", mine)) s, \(s.folders[big]! / 1024) KB")
}
print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
