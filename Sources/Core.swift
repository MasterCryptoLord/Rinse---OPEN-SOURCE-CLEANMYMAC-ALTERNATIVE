import Foundation
#if canImport(Darwin)
import Darwin
import CoreGraphics
#else
import Glibc
#endif

// MARK: - Fast parallel file walk

/// One non-folder entry. `name` is only valid during the visit; `path` builds a String on demand.
struct Entry {
    let dir: String
    let name: UnsafePointer<CChar>
    let info: stat
    let tag: Int
    var path: String { join(dir, String(cString: name)) }
    var allocated: Int64 { Int64(info.st_blocks) * 512 }
    var length: Int64 { Int64(info.st_size) }
    var isRegular: Bool { info.st_mode & S_IFMT == S_IFREG }
    var modified: Date {
        #if canImport(Darwin)
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        #else
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtim.tv_sec))
        #endif
    }
    /// True for iCloud files whose contents are not on this Mac. Reading one would download it.
    var isCloudOnly: Bool {
        #if canImport(Darwin)
        return info.st_flags & 0x4000_0000 != 0
        #else
        return false
        #endif
    }
}

func join(_ dir: String, _ name: String) -> String { dir == "/" ? "/" + name : dir + "/" + name }
func lastPart(_ path: String) -> String { String(path[path.index(after: path.lastIndex(of: "/")!)...]) }
func parentPath(_ path: String) -> String {
    let i = path.lastIndex(of: "/")!
    return i == path.startIndex ? "/" : String(path[..<i])
}

func linkStat(_ path: String) -> stat? {
    var s = stat()
    return lstat(path, &s) == 0 ? s : nil
}
func isRealFolder(_ path: String) -> Bool { linkStat(path).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }
func exists(_ path: String) -> Bool { linkStat(path) != nil }

struct FileKey: Hashable { let device: UInt64; let inode: UInt64 }
func key(_ s: stat) -> FileKey {
    FileKey(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(truncatingIfNeeded: s.st_ino))
}

private struct Job { let path: String; let tag: Int; let device: UInt64 }
private let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!

/// Visits everything under `roots` with several threads. Never follows symlinks, never leaves the
/// root's disk, and counts a hard-linked file once. Each thread fills its own accumulator.
/// An entry's `tag` is the index of the root it came from.
func walk<A>(_ roots: [String], into make: () -> A,
             skip: @escaping (String) -> Bool = { _ in false },
             visit: @escaping (inout A, Entry) -> Void) -> [A] {
    let workers = max(4, min(16, ProcessInfo.processInfo.activeProcessorCount * 2))
    var results = (0..<workers).map { _ in make() }
    var jobs: [Job] = []
    var active = 0
    let gate = NSCondition()
    var seen = Set<FileKey>()
    let seenLock = NSLock()

    func firstSighting(_ s: stat) -> Bool {
        if s.st_nlink < 2 { return true }
        seenLock.lock(); defer { seenLock.unlock() }
        return seen.insert(key(s)).inserted
    }

    for (tag, root) in roots.enumerated() {
        guard let s = linkStat(root) else { continue }
        if s.st_mode & S_IFMT == S_IFDIR {
            jobs.append(Job(path: root, tag: tag, device: UInt64(truncatingIfNeeded: s.st_dev)))
        } else if firstSighting(s) {
            lastPart(root).withCString {
                visit(&results[0], Entry(dir: parentPath(root), name: $0, info: s, tag: tag))
            }
        }
    }

    results.withUnsafeMutableBufferPointer { buffer in
        let out = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var found: [Job] = []
            while true {
                gate.lock()
                while jobs.isEmpty && active > 0 { gate.wait() }
                guard let job = jobs.popLast() else { gate.unlock(); return }
                active += 1
                gate.unlock()

                found.removeAll(keepingCapacity: true)
                if let handle = opendir(job.path) {
                    let fd = dirfd(handle)
                    while let item = readdir(handle) {
                        let name = UnsafeRawPointer(item).advanced(by: nameOffset).assumingMemoryBound(to: CChar.self)
                        if name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0)) { continue }
                        var s = stat()
                        guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                        if s.st_mode & S_IFMT == S_IFDIR {
                            let path = join(job.path, String(cString: name))
                            if UInt64(truncatingIfNeeded: s.st_dev) == job.device && !skip(path) {
                                found.append(Job(path: path, tag: job.tag, device: job.device))
                            }
                        } else if firstSighting(s) {
                            visit(&out[worker], Entry(dir: job.path, name: name, info: s, tag: job.tag))
                        }
                    }
                    closedir(handle)
                }

                gate.lock()
                active -= 1
                jobs.append(contentsOf: found)
                if !found.isEmpty || active == 0 { gate.broadcast() }
                gate.unlock()
            }
        }
    }
    return results
}

/// Space used by each path, in the same order.
func sizes(of paths: [String]) -> [Int64] {
    let parts = walk(paths, into: { [Int64](repeating: 0, count: paths.count) }) { $0[$1.tag] += $1.allocated }
    var total = [Int64](repeating: 0, count: paths.count)
    for part in parts { for i in total.indices { total[i] += part[i] } }
    return total
}

func listFolder(_ path: String) -> [String] {
    guard isRealFolder(path) else { return [] }
    return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted().map { join(path, $0) }
}

// MARK: - Safety

/// Names and folders the person told Rinse to leave alone. The list is theirs: it stays in this Mac's settings.
/// An entry that starts with "/" is one folder or file. Any other entry is a name, compared without spaces, dashes or capitals.
final class NeverTouch: @unchecked Sendable {
    private let lock = NSLock()
    private var words: [String] = [], places: [String] = [], home = ""

    static func plain(_ name: String) -> String {
        String(name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber })
    }
    /// A very short name would match half the disk.
    static func isUsable(_ entry: String) -> Bool { entry.hasPrefix("/") ? entry.count > 1 : plain(entry).count >= 3 }

    func set(_ entries: [String], home: String) {
        let usable = entries.filter(Self.isUsable)
        lock.lock(); defer { lock.unlock() }
        words = usable.filter { !$0.hasPrefix("/") }.map(Self.plain)
        places = usable.filter { $0.hasPrefix("/") }.map { $0.lowercased() }
        self.home = home
    }
    private var rules: (words: [String], places: [String], home: String) { lock.lock(); defer { lock.unlock() }; return (words, places, home) }

    /// The item itself, or a folder it is in, is on the list.
    func covers(_ path: String) -> Bool {
        let (words, places, home) = rules
        let low = path.lowercased()
        if places.contains(where: { low == $0 || low.hasPrefix($0 + "/") }) { return true }
        if words.isEmpty { return false }
        let inside = path.hasPrefix(home + "/") ? path.dropFirst(home.count) : path[...]
        return inside.split(separator: "/").contains { part in
            let name = Self.plain(String(part))
            return words.contains { name.contains($0) }
        }
    }

    /// Something on the list is somewhere inside this folder. Reads the whole folder, so only for just before a removal.
    func isInside(_ folder: String) -> Bool {
        let (words, places, _) = rules
        let low = folder.lowercased()
        if places.contains(where: { $0.hasPrefix(low + "/") && exists($0) }) { return true }
        guard !words.isEmpty, isRealFolder(folder), let all = FileManager.default.enumerator(atPath: folder) else { return false }
        while let item = all.nextObject() as? String {
            let name = Self.plain(String(item.split(separator: "/").last ?? ""))
            if words.contains(where: { name.contains($0) }) { return true }
        }
        return false
    }
}
let neverTouch = NeverTouch()

/// Folders that must never be removed themselves, whatever a scan says.
func canRemove(_ path: String, home: String) -> Bool {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard path.hasPrefix("/"), !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
    if neverTouch.covers(path) || neverTouch.isInside(path) { return false }
    if parentPath(path) == "/Applications" { return path.hasSuffix(".app") }
    guard path.hasPrefix(home + "/") else { return false }
    let inside = String(path.dropFirst(home.count + 1))
    let keep: Set<String> = ["Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures",
                             "Public", "Applications", ".Trash", ".ssh", ".gnupg", ".config"]
    if keep.contains(inside) || inside.hasPrefix("Library/Keychains") { return false }
    // Nothing directly inside Library, such as Library/Preferences itself.
    if inside.hasPrefix("Library/") && inside.split(separator: "/").count < 3 { return false }
    return true
}

// MARK: - Junk

struct JunkItem: Identifiable { let path: String; let bytes: Int64; var id: String { path } }

struct JunkGroup: Identifiable {
    let id: String
    let name: String
    let note: String
    let folder: String
    var on = true
    var toTrash = false
    var items: [JunkItem] = []
    var bytes: Int64 { items.reduce(0) { $0 + $1.bytes } }
}

let junkGroups: [JunkGroup] = [
    JunkGroup(id: "caches", name: "App caches", note: "Apps rebuild these. Open apps are left alone.", folder: "Library/Caches"),
    JunkGroup(id: "logs", name: "Logs and crash reports", note: "Only useful for troubleshooting.", folder: "Library/Logs"),
    JunkGroup(id: "xcode", name: "Xcode build data", note: "Xcode rebuilds it. Your next build is slower.", folder: "Library/Developer/Xcode/DerivedData"),
    JunkGroup(id: "sim", name: "Simulator caches", note: "Recreated when you run a simulator.", folder: "Library/Developer/CoreSimulator/Caches"),
    JunkGroup(id: "brew", name: "Homebrew downloads", note: "Downloaded again if needed.", folder: "Library/Caches/Homebrew"),
    JunkGroup(id: "npm", name: "npm cache", note: "Downloaded again if needed.", folder: ".npm/_cacache"),
    JunkGroup(id: "pip", name: "pip cache", note: "Downloaded again if needed.", folder: "Library/Caches/pip"),
    JunkGroup(id: "yarn", name: "Yarn cache", note: "Downloaded again if needed.", folder: "Library/Caches/Yarn"),
    JunkGroup(id: "playwright", name: "Playwright browsers", note: "You would need to run its install again.", folder: "Library/Caches/ms-playwright", on: false),
    JunkGroup(id: "gradle", name: "Gradle caches", note: "Your next Android or Java build is slower.", folder: ".gradle/caches", on: false),
    JunkGroup(id: "device", name: "Xcode device files", note: "Fetched again when you plug the device in.", folder: "Library/Developer/Xcode/iOS DeviceSupport", on: false),
    JunkGroup(id: "dmg", name: "DMG files", note: "Every disk image in Downloads and Desktop. Goes to the Trash.", folder: "Downloads", on: false, toTrash: true),
    JunkGroup(id: "installers", name: "Old installers", note: "Installer packages in Downloads, over 30 days old. Goes to the Trash.", folder: "Downloads", on: false, toTrash: true),
    JunkGroup(id: "trash", name: "Trash", note: "Look through it first.", folder: ".Trash", on: false)
]

/// Words that identify a running app's cache folder: bundle ID, app name, and maker.
func runningNames(_ apps: [(id: String, name: String)]) -> Set<String> {
    var names = Set<String>()
    for app in apps {
        names.insert(app.id.lowercased())
        names.insert(app.name.lowercased())
        let parts = app.id.split(separator: ".")
        if parts.count > 2 { names.insert(parts[1].lowercased()) }
    }
    names.remove("")
    return names
}

/// Disk image files in a folder and its subfolders. Skips hidden items, symlinks, and the insides of apps and other bundles.
func diskImages(in folder: String, depth: Int = 6) -> [String] {
    listFolder(folder).flatMap { path -> [String] in
        let name = lastPart(path)
        guard !name.hasPrefix("."), let s = linkStat(path) else { return [] }
        switch s.st_mode & S_IFMT {
        case S_IFREG: return name.lowercased().hasSuffix(".dmg") ? [path] : []
        case S_IFDIR: return depth > 0 && !bundleTypes.contains(where: name.lowercased().hasSuffix) ? diskImages(in: path, depth: depth - 1) : []
        default: return []
        }
    }
}
private let bundleTypes = [".app", ".photoslibrary", ".bundle", ".framework", ".xcodeproj", ".xcarchive", ".fcpbundle", ".logicx", ".sparsebundle"]

func junkPaths(_ group: JunkGroup, home: String, running: Set<String>, now: Date = Date()) -> [String] {
    let all = listFolder(join(home, group.folder))
    switch group.id {
    case "caches":
        let listedApart = Set(junkGroups.filter { $0.folder.hasPrefix("Library/Caches/") }.map { lastPart($0.folder) })
        return all.filter { path in
            let name = lastPart(path), low = name.lowercased()
            if low.hasPrefix("com.apple.") || name == "CloudKit" || listedApart.contains(name) { return false }
            return !running.contains { low == $0 || low.hasPrefix($0 + ".") }
        }
    case "dmg":
        return ["Downloads", "Desktop"].flatMap { diskImages(in: join(home, $0)) }
    case "installers":
        return all.filter { path in
            let low = path.lowercased()
            guard low.hasSuffix(".pkg"), let s = linkStat(path) else { return false }
            #if canImport(Darwin)
            let changed = s.st_mtimespec.tv_sec
            #else
            let changed = s.st_mtim.tv_sec
            #endif
            return now.timeIntervalSince1970 - TimeInterval(changed) > 30 * 86400
        }
    default:
        return all
    }
}

func scanJunk(home: String, running: Set<String>) -> [JunkGroup] {
    var groups = junkGroups
    let paths = groups.map { junkPaths($0, home: home, running: running).filter { !neverTouch.covers($0) } }
    let measured = sizes(of: paths.flatMap { $0 })
    var next = 0
    for i in groups.indices {
        groups[i].items = paths[i].enumerated().map { JunkItem(path: $1, bytes: measured[next + $0]) }.sorted { $0.bytes > $1.bytes }
        next += paths[i].count
    }
    return groups
}

/// Deletes for good. Only accepts items directly inside a known junk folder.
func deleteJunk(_ paths: [String], home: String) {
    let folders = Set(junkGroups.filter { !$0.toTrash }.map { join(home, $0.folder) })
    for path in paths where folders.contains(parentPath(path)) && isRealFolder(parentPath(path)) && canRemove(path, home: home) {
        try? FileManager.default.removeItem(atPath: path)
    }
}

// MARK: - Apps and their leftovers

struct InstalledApp: Identifiable {
    let path: String
    let name: String
    let bundleID: String
    var leftovers: [String] = []
    var bytes: Int64 = 0
    var id: String { path }
}

func installedApps(in folders: [String]) -> [InstalledApp] {
    var apps: [InstalledApp] = []
    func add(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return }
        apps.append(InstalledApp(path: path, name: String(lastPart(path).dropLast(4)), bundleID: id))
    }
    for folder in folders {
        for path in listFolder(folder) where isRealFolder(path) {
            if path.hasSuffix(".app") { add(path) }
        }
    }
    return apps.sorted { $0.name.lowercased() < $1.name.lowercased() }
}

private let leftoverFolders = ["Application Support", "Caches", "Preferences", "Containers", "Group Containers", "Logs",
                               "Saved Application State", "HTTPStorages", "WebKit", "LaunchAgents", "Application Scripts"]

/// How strongly a Library entry belongs to a bundle ID: the length matched, or 0 for no match.
func idMatch(_ entry: String, _ bundleID: String) -> Int {
    let name = entry.lowercased(), id = bundleID.lowercased()
    guard id.contains(".") else { return 0 }
    func fits(_ s: Substring) -> Bool { s == id[...] || s.hasPrefix(id + ".") }
    if fits(name[...]) { return id.count }
    // Group containers look like "group.com.maker.app" or "TEAMID.com.maker.app".
    if let dot = name.firstIndex(of: "."), fits(name[name.index(after: dot)...]) { return id.count }
    return 0
}

func leftovers(of app: InstalledApp, among apps: [InstalledApp], home: String) -> [String] {
    let others = apps.filter { $0.path != app.path }
    // Two copies of the same app share their data, so removing one must not touch it.
    if others.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) { return [] }
    let nameIsUnique = app.name.count > 2 && !others.contains { $0.name.lowercased() == app.name.lowercased() }
    var found: [String] = []
    for folder in leftoverFolders {
        for path in listFolder(join(home, "Library/" + folder)) {
            if neverTouch.covers(path) { continue }
            let entry = lastPart(path)
            let mine = idMatch(entry, app.bundleID)
            if mine > 0 {
                // "com.maker.app.beta" belongs to the beta if that is installed too.
                if !others.contains(where: { idMatch(entry, $0.bundleID) > mine }) { found.append(path) }
            } else if nameIsUnique && ["Application Support", "Caches", "Logs"].contains(folder)
                        && entry.lowercased() == app.name.lowercased() {
                found.append(path)
            }
        }
    }
    return found
}

func scanApps(folders: [String], home: String, ownID: String) -> [InstalledApp] {
    let all = installedApps(in: folders)
    var apps = all.filter { !$0.bundleID.lowercased().hasPrefix("com.apple.") && $0.bundleID != ownID }
    var roots: [String] = [], owner: [Int] = []
    for i in apps.indices {
        apps[i].leftovers = leftovers(of: apps[i], among: all, home: home)
        for path in [apps[i].path] + apps[i].leftovers { roots.append(path); owner.append(i) }
    }
    for (i, bytes) in sizes(of: roots).enumerated() { apps[owner[i]].bytes += bytes }
    return apps.sorted { $0.bytes > $1.bytes }
}

// MARK: - Duplicates

struct FoundFile: Identifiable, Hashable {
    let path: String
    let bytes: Int64
    let modified: Date
    var id: String { path }
}
struct DuplicateSet: Identifiable {
    let files: [FoundFile] // oldest first
    var id: String { files[0].path }
    var wasted: Int64 { files.dropFirst().reduce(0) { $0 + $1.bytes } }
}

private let packages: Set<String> = ["app", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "bundle",
                                     "framework", "logicx", "band", "aplibrary", "xcodeproj", "rtfd", "pages", "numbers", "key", "sparsebundle",
                                     "pvm", "vmwarevm", "utm", "backupbundle"]
/// Folders whose insides belong to an app or a project, not to the person browsing files.
func isPrivateFolder(_ path: String) -> Bool {
    let name = lastPart(path)
    if name.hasPrefix(".") || name == "node_modules" { return true }
    guard let dot = name.lastIndex(of: ".") else { return false }
    return packages.contains(name[name.index(after: dot)...].lowercased())
}

func readChunk(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int {
    var got = 0
    while got < size {
        let n = read(fd, buffer + got, size - got)
        if n < 0 { return -1 }
        if n == 0 { break }
        got += n
    }
    return got
}

/// Compares every byte, so a match is certain.
func identical(_ a: String, _ b: String) -> Bool {
    let fa = open(a, O_RDONLY | O_NOFOLLOW), fb = open(b, O_RDONLY | O_NOFOLLOW)
    defer { if fa >= 0 { close(fa) }; if fb >= 0 { close(fb) } }
    guard fa >= 0, fb >= 0 else { return false }
    let size = 1 << 20
    let x = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
    let y = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
    defer { x.deallocate(); y.deallocate() }
    while true {
        let n = readChunk(fa, x, size), m = readChunk(fb, y, size)
        if n < 0 || n != m { return false }
        if n == 0 { return true }
        if memcmp(x, y, n) != 0 { return false }
    }
}

/// The first and last 16 KB, to rule out most files without reading them whole.
private func sample(_ path: String, _ length: Int64) -> Data? {
    guard let f = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? f.close() }
    guard let head = try? f.read(upToCount: 16384) else { return nil }
    try? f.seek(toOffset: UInt64(max(0, length - 16384)))
    return head + ((try? f.read(upToCount: 16384)) ?? Data())
}

func findDuplicates(in folders: [String], atLeast minimum: Int64 = 1_000_000) -> [DuplicateSet] {
    let parts = walk(folders.filter(isRealFolder), into: { [Int64: [FoundFile]]() }, skip: isPrivateFolder) { found, e in
        if e.isRegular && e.length >= minimum && !e.isCloudOnly && !neverTouch.covers(e.path) {
            found[e.length, default: []].append(FoundFile(path: e.path, bytes: e.allocated, modified: e.modified))
        }
    }
    var bySize: [Int64: [FoundFile]] = [:]
    for part in parts { bySize.merge(part) { $0 + $1 } }
    let candidates = bySize.filter { $0.value.count > 1 }.map { ($0.key, $0.value) }

    var results: [DuplicateSet] = []
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
        let (length, files) = candidates[i]
        var bySample: [Data: [FoundFile]] = [:]
        for file in files { if let s = sample(file.path, length) { bySample[s, default: []].append(file) } }
        for group in bySample.values where group.count > 1 {
            var sets: [[FoundFile]] = []
            for file in group {
                if let n = sets.firstIndex(where: { identical($0[0].path, file.path) }) { sets[n].append(file) } else { sets.append([file]) }
            }
            let done = sets.filter { $0.count > 1 }.map { DuplicateSet(files: $0.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }) }
            lock.lock(); results += done; lock.unlock()
        }
    }
    return results.sorted { ($0.wasted, $1.id) > ($1.wasted, $0.id) }
}

/// The chosen copies that are safe to remove: an unchosen, still identical copy must remain.
func removableCopies(_ sets: [DuplicateSet], chosen: Set<String>) -> [String] {
    sets.flatMap { set -> [String] in
        let picked = set.files.filter { chosen.contains($0.path) }
        guard !picked.isEmpty, let keeper = set.files.first(where: { !chosen.contains($0.path) && exists($0.path) }) else { return [] }
        return picked.map { $0.path }.filter { identical(keeper.path, $0) }
    }
}

// MARK: - Space map and large files

struct SpaceScan {
    var folders: [String: Int64] = [:]
    var listed: [FoundFile] = []   // the user's own files that are big enough to move to a drive
    var large: [FoundFile] = []
    var files = 0
}
struct SpaceItem: Identifiable { let path: String; let bytes: Int64; let isFolder: Bool; var id: String { path } }

func scanSpace(root: String, largerThan limit: Int64 = 100_000_000, listing least: Int64 = 1_000_000) -> SpaceScan {
    // Listing cloud folders can trigger downloads, so leave them out.
    let cloud: Set<String> = [join(root, "Library/CloudStorage"), join(root, "Library/Mobile Documents")]
    let library = join(root, "Library")
    let trash = join(root, ".Trash")
    let parts = walk([root], into: { SpaceScan() }, skip: { cloud.contains($0) }) { scan, e in
        scan.files += 1
        scan.folders[e.dir, default: 0] += e.allocated
        if e.isRegular && e.allocated >= min(least, limit) {
            scan.listed.append(FoundFile(path: e.path, bytes: e.allocated, modified: e.modified))
        }
    }
    var result = SpaceScan()
    for part in parts {
        result.files += part.files
        result.listed += part.listed
        for (folder, bytes) in part.folders {
            var path = folder
            while true {
                result.folders[path, default: 0] += bytes
                if path == root { break }
                path = parentPath(path)
            }
        }
    }
    // Files inside app data are not the user's to pick through one by one.
    result.listed = result.listed.filter { file in
        if neverTouch.covers(file.path) { return false }
        var path = parentPath(file.path)
        while path != root {
            if path == library || path == trash || isPrivateFolder(path) { return false }
            path = parentPath(path)
        }
        return true
    }.sorted { $0.bytes > $1.bytes }
    result.large = result.listed.filter { $0.bytes >= limit }
    return result
}

func contents(of folder: String, in scan: SpaceScan) -> [SpaceItem] {
    listFolder(folder).compactMap { path in
        guard let s = linkStat(path) else { return nil }
        let isFolder = s.st_mode & S_IFMT == S_IFDIR
        let bytes = isFolder ? (scan.folders[path] ?? 0) : Int64(s.st_blocks) * 512
        return bytes > 0 ? SpaceItem(path: path, bytes: bytes, isFolder: isFolder) : nil
    }.sorted { $0.bytes > $1.bytes }
}

/// Squarified treemap: one rectangle per value, areas in proportion. Values must be sorted, largest first.
func treemap(_ values: [Double], in area: CGRect) -> [CGRect] {
    let total = values.reduce(0, +)
    guard total > 0, area.width > 0, area.height > 0 else { return values.map { _ in .zero } }
    let scale = Double(area.width * area.height) / total
    let sized = values.map { $0 * scale }
    var out: [CGRect] = []
    var free = area
    var i = 0
    while i < sized.count {
        let side = Double(min(free.width, free.height))
        var sum = sized[i], end = i + 1
        func worst(_ sum: Double, _ smallest: Double) -> Double {
            let s2 = side * side, t2 = sum * sum
            return max(s2 * sized[i] / t2, t2 / (s2 * max(smallest, 1e-9)))
        }
        while end < sized.count && worst(sum + sized[end], sized[end]) <= worst(sum, sized[end - 1]) {
            sum += sized[end]; end += 1
        }
        let thick = side > 0 ? sum / side : 0
        var offset = 0.0
        for n in i..<end {
            let run = thick > 0 ? sized[n] / thick : 0
            out.append(free.width >= free.height
                ? CGRect(x: Double(free.minX), y: Double(free.minY) + offset, width: thick, height: run)
                : CGRect(x: Double(free.minX) + offset, y: Double(free.minY), width: run, height: thick))
            offset += run
        }
        if free.width >= free.height {
            free = CGRect(x: Double(free.minX) + thick, y: Double(free.minY), width: max(0, Double(free.width) - thick), height: Double(free.height))
        } else {
            free = CGRect(x: Double(free.minX), y: Double(free.minY) + thick, width: Double(free.width), height: max(0, Double(free.height) - thick))
        }
        i = end
    }
    return out
}

// MARK: - Startup items

struct StartupItem: Identifiable {
    let path: String
    let label: String
    let program: String
    let canChange: Bool
    var on: Bool
    var id: String { path }
}

/// Reads the output of `launchctl print-disabled`, on both old and new macOS versions.
func disabledLabels(_ output: String) -> Set<String> {
    var labels = Set<String>()
    for line in output.split(separator: "\n") {
        let parts = line.components(separatedBy: "\" => ")
        guard parts.count == 2, let quote = parts[0].firstIndex(of: "\"") else { continue }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        if value == "disabled" || value == "true" { labels.insert(String(parts[0][parts[0].index(after: quote)...])) }
    }
    return labels
}

func startupItems(agents: [String], daemons: [String], disabled: Set<String>) -> [StartupItem] {
    func read(_ folder: String, _ canChange: Bool) -> [StartupItem] {
        listFolder(folder).filter { $0.hasSuffix(".plist") }.compactMap { path in
            guard let data = FileManager.default.contents(atPath: path),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let label = info["Label"] as? String else { return nil }
            let program = info["Program"] as? String ?? (info["ProgramArguments"] as? [String])?.first ?? ""
            let off = disabled.contains(label) || (info["Disabled"] as? Bool ?? false)
            return StartupItem(path: path, label: label, program: program, canChange: canChange, on: canChange ? !off : true)
        }
    }
    return agents.flatMap { read($0, true) } + daemons.flatMap { read($0, false) }
}

// MARK: - Processes

struct ProcessUse: Identifiable { let id: Int; let name: String; let bytes: Int64 }

/// Reads `ps -axo pid=,rss=,comm=`.
func topProcesses(_ output: String, limit: Int = 8) -> [ProcessUse] {
    output.split(separator: "\n").compactMap { line -> ProcessUse? in
        let p = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard p.count == 3, let pid = Int(p[0]), let kb = Int64(p[1]) else { return nil }
        let command = p[2].trimmingCharacters(in: .whitespaces)
        return ProcessUse(id: pid, name: command.split(separator: "/").last.map(String.init) ?? command, bytes: kb * 1024)
    }.sorted { $0.bytes > $1.bytes }.prefix(limit).map { $0 }
}
