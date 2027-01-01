import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Moves large files to an external drive. The order never changes: copy, flush, read the copy back
// and compare every byte, and only then delete the original. Any doubt leaves the original alone.

struct Drive: Identifiable, Equatable {
    let path: String
    let name: String
    let uuid: String
    let device: UInt64
    var free: Int64
    var id: String { uuid }
}

struct OffloadItem: Identifiable {
    let path: String
    let bytes: Int64
    let folder: String   // inside "Rinse" on the drive, such as "Videos/2026"
    let name: String
    let inCloud: Bool
    var recent = ""      // "Changed today" or "Changed yesterday" if changed in the last day, so perhaps still in use
    var inProject = false
    var id: String { path }
}

enum OffloadResult: Equatable {
    case moved(String)        // where it is now
    case copiedOnly(String)   // safely copied, but the original could not be deleted
    case kept(String)         // why nothing was moved
}

private let kinds: [(word: String, folder: String, endings: Set<String>)] = [
    ("Video", "Videos", ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mts", "m2ts", "mpg", "mpeg", "wmv", "mxf", "braw", "r3d", "insv"]),
    ("Photo", "Photos", ["jpg", "jpeg", "png", "heic", "tif", "tiff", "gif", "raw", "dng", "cr2", "cr3", "nef", "arw", "raf"]),
    ("Audio", "Audio", ["mp3", "wav", "aif", "aiff", "m4a", "flac", "caf", "ogg"]),
    ("Archive", "Archives", ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"]),
    ("Installer", "Installers", ["dmg", "pkg", "iso", "ipsw", "xip", "exe", "msi"]),
    ("Document", "Documents", ["pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "csv", "txt", "epub", "pages", "key", "numbers"]),
    ("Design", "Designs", ["psd", "psb", "ai", "indd", "sketch", "fig", "blend", "stl", "obj", "step"])
]

func splitName(_ name: String) -> (stem: String, ending: String) {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.distance(from: dot, to: name.endIndex) <= 11 else { return (name, "") }
    return (String(name[..<dot]), String(name[dot...]))
}

/// "Holiday.mov" from 14 March 2026 becomes "2026-03-14 Video - Holiday.mov" in "Videos/2026".
func offloadName(_ original: String, date: Date, zone: TimeZone = .current) -> (folder: String, name: String) {
    let (stem, ending) = splitName(original)
    let kind = kinds.first { $0.endings.contains(ending.dropFirst().lowercased()) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let d = calendar.dateComponents([.year, .month, .day], from: date)
    let year = String(format: "%04d", d.year ?? 0)
    let day = year + String(format: "-%02d-%02d", d.month ?? 0, d.day ?? 0)
    // Characters that drives formatted for Windows refuse.
    var clean = String((stem + ending).map { "/\\:*?\"<>|".contains($0) || $0.isNewline || $0.asciiValue.map { $0 < 32 } == true ? "-" : $0 })
    var tail = splitName(clean).ending
    clean = splitName(clean).stem
    while let last = tail.last, last == "." || last == " " { tail.removeLast() }
    if clean.hasPrefix(day) { clean = String(clean.dropFirst(day.count)) }
    clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: " .-_"))
    if clean.isEmpty { clean = "Untitled" }
    while clean.utf8.count > 180 { clean.removeLast() }
    return ((kind?.folder ?? "Other") + "/" + year, "\(day) \(kind?.word ?? "File") - \(clean)\(tail)")
}

/// Downloads and other files that are still being written.
func looksUnfinished(_ file: FoundFile) -> Bool {
    let ending = splitName(lastPart(file.path)).ending.lowercased()
    return [".download", ".crdownload", ".part", ".partial", ".tmp", ".aria2"].contains(ending)
}

/// Finds files that belong to a code or editing project. Moving one of those can break the project.
struct ProjectFinder {
    private var known: [String: Bool] = [:]
    private static let names: Set<String> = [".git", "package.json", "node_modules", "cargo.toml", "package.swift", "pyproject.toml", "pyvenv.cfg",
                                             "go.mod", "pom.xml", "build.gradle", "build.gradle.kts", "gemfile", "composer.json", "pubspec.yaml", "cmakelists.txt"]
    private static let endings = [".xcodeproj", ".uproject", ".prproj", ".aep", ".drp", ".als", ".flp", ".ptx", ".rpp", ".indd", ".blend"]

    private mutating func isProject(_ folder: String) -> Bool {
        if let answer = known[folder] { return answer }
        let answer = listFolder(folder).contains { path in
            let name = lastPart(path).lowercased()
            return Self.names.contains(name) || Self.endings.contains(where: name.hasSuffix)
        }
        known[folder] = answer
        return answer
    }

    /// Checks each folder between the file and `top`, such as Documents. `top` itself does not count.
    mutating func contains(_ path: String, under top: String) -> Bool {
        var folder = parentPath(path)
        while folder != top && folder.hasPrefix(top + "/") {
            if isProject(folder) { return true }
            folder = parentPath(folder)
        }
        return false
    }
}

/// Hidden files, and the packages that code projects download, are not the user's own files.
func isToolFile(_ path: String, home: String) -> Bool {
    path.dropFirst(home.count).split(separator: "/").contains { $0.hasPrefix(".") || $0 == "node_modules" }
}

func changedLately(_ file: FoundFile, now: Date = Date()) -> Bool { now.timeIntervalSince(file.modified) < 86400 }

private func sameFile(_ a: stat, _ b: stat) -> Bool {
    #if canImport(Darwin)
    let same = a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
    #else
    let same = a.st_mtim.tv_sec == b.st_mtim.tv_sec && a.st_mtim.tv_nsec == b.st_mtim.tv_nsec
    #endif
    return same && key(a) == key(b) && a.st_size == b.st_size
}

/// Bypasses the memory cache, so that checking a copy reads the drive itself.
private func uncached(_ fd: Int32) {
    #if canImport(Darwin)
    _ = fcntl(fd, F_NOCACHE, 1)
    #endif
}

private func flush(_ fd: Int32) -> Bool {
    #if canImport(Darwin)
    if fcntl(fd, F_FULLFSYNC) == 0 { return true } // not every drive supports it
    #endif
    return fsync(fd) == 0
}

private func resourceFork(_ path: String) -> Int {
    #if canImport(Darwin)
    return max(0, getxattr(path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW))
    #else
    return 0
    #endif
}

/// Streams both files and compares them. Returns nil if stopped.
private func matches(_ a: String, _ b: String, step: (Int64) -> Bool) -> Bool? {
    let fa = open(a, O_RDONLY | O_NOFOLLOW), fb = open(b, O_RDONLY | O_NOFOLLOW)
    defer { if fa >= 0 { close(fa) }; if fb >= 0 { close(fb) } }
    guard fa >= 0, fb >= 0 else { return false }
    uncached(fa); uncached(fb)
    let size = 4 << 20
    let x = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
    let y = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
    defer { x.deallocate(); y.deallocate() }
    while true {
        let n = readChunk(fa, x, size), m = readChunk(fb, y, size)
        if n < 0 || n != m || memcmp(x, y, n) != 0 { return false }
        if n == 0 { return true }
        if !step(Int64(n)) { return nil }
    }
}

/// `step` hears about each chunk copied or checked, and returns false to stop.
/// `isOpen` says whether another program is using the original.
func offload(_ item: OffloadItem, to drive: Drive, home: String,
             isOpen: (String) -> Bool = { _ in false },
             step: (Int64) -> Bool = { _ in true }) -> OffloadResult {
    let fm = FileManager.default
    if neverTouch.covers(item.path) { return .kept("it is on your Never touch list") }
    guard canRemove(item.path, home: home), let before = linkStat(item.path), before.st_mode & S_IFMT == S_IFREG else { return .kept("it is no longer there") }
    guard before.st_nlink == 1 else { return .kept("another folder shares it") }
    if isOpen(item.path) { return .kept("an app is using it") }

    // If the drive is gone, its folder could be an ordinary one on the Mac. Check it is the same disk.
    func onDrive(_ path: String) -> Bool { linkStat(path).map { key($0).device == drive.device && $0.st_mode & S_IFMT == S_IFDIR } ?? false }
    guard onDrive(drive.path) else { return .kept("the drive is not connected") }
    if let space = try? fm.attributesOfFileSystem(forPath: drive.path)[.systemFreeSize] as? NSNumber,
       space.int64Value < Int64(before.st_size) + 50_000_000 { return .kept("the drive is too full") }
    var folder = drive.path
    for part in ["Rinse"] + item.folder.split(separator: "/").map(String.init) {
        folder = join(folder, part)
        _ = mkdir(folder, 0o755)
        guard onDrive(folder) else { return .kept("the drive would not accept it") }
    }

    // Clear partial copies left by a run that was cut off.
    for path in listFolder(folder) where lastPart(path).hasPrefix(".rinse-") && path.hasSuffix(".part") { unlink(path) }

    // Pick a free name, or reuse a finished copy from a run that was cut short.
    let (stem, ending) = splitName(item.name)
    var final = join(folder, item.name), number = 2
    var alreadyThere = false
    while let there = linkStat(final) {
        if there.st_mode & S_IFMT == S_IFREG && there.st_size == before.st_size {
            guard let same = matches(item.path, final, step: { _ in step(0) }) else { return .kept("you stopped it") }
            if same && resourceFork(item.path) == resourceFork(final) { alreadyThere = true; break }
        }
        final = join(folder, "\(stem) \(number)\(ending)")
        number += 1
    }

    if !alreadyThere {
        let part = join(folder, ".rinse-\(UUID().uuidString).part")
        var finished = false
        defer { if !finished { unlink(part) } }
        let input = open(item.path, O_RDONLY | O_NOFOLLOW)
        guard input >= 0 else { return .kept("macOS would not let Rinse read it") }
        let output = open(part, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard output >= 0 else { close(input); return .kept("the drive would not accept it") }
        uncached(input); uncached(output)

        var problem: String?
        let size = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4096)
        copying: while true {
            let n = readChunk(input, buffer, size)
            if n < 0 { problem = "reading it failed"; break }
            if n == 0 { break }
            var done = 0
            while done < n {
                let w = write(output, buffer + done, n - done)
                if w <= 0 { problem = errno == EFBIG ? "it is too big for this drive's format" : "writing to the drive failed"; break copying }
                done += w
            }
            if !step(Int64(n)) { problem = "you stopped it"; break }
        }
        buffer.deallocate()
        #if canImport(Darwin)
        // Finder tags and similar extras. Only a resource fork is real content, checked below.
        if problem == nil { _ = fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_XATTR)) }
        #endif
        if problem == nil && !flush(output) { problem = "writing to the drive failed" }
        close(input)
        if close(output) != 0 && problem == nil { problem = "writing to the drive failed" }
        if let problem = problem { return .kept(problem) }

        guard let same = matches(item.path, part, step: step) else { return .kept("you stopped it") }
        guard same, resourceFork(item.path) == resourceFork(part) else { return .kept("the copy did not match") }

        // Keep the original dates.
        if let dates = try? fm.attributesOfItem(atPath: item.path) {
            var keep: [FileAttributeKey: Any] = [:]
            keep[.modificationDate] = dates[.modificationDate]
            #if canImport(Darwin)
            keep[.creationDate] = dates[.creationDate]
            #endif
            try? fm.setAttributes(keep, ofItemAtPath: part)
        }
        guard !exists(final), rename(part, final) == 0 else { return .kept("the drive would not accept it") }
        finished = true
        let fd = open(folder, O_RDONLY)
        if fd >= 0 { _ = flush(fd); close(fd) }
    }

    // Last look before deleting: the copy is in place, and the original is what was compared.
    guard onDrive(folder), let copy = linkStat(final), copy.st_size == before.st_size, key(copy).device == drive.device else { return .kept("the drive was disconnected") }
    guard let after = linkStat(item.path), sameFile(before, after) else {
        if !alreadyThere { unlink(final) } // out of date, and the original is still here
        return .kept("it changed while being copied")
    }
    if isOpen(item.path) { return .copiedOnly(final) }
    writeRecord(item, at: final, on: drive)
    return unlink(item.path) == 0 ? .moved(final) : .copiedOnly(final)
}

/// A list on the drive of what came from where, so anything can be put back.
private func writeRecord(_ item: OffloadItem, at final: String, on drive: Drive) {
    let list = join(drive.path, "Rinse/Moved files.csv")
    func cell(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    var line = [ISO8601DateFormatter().string(from: Date()), String(final.dropFirst(drive.path.count + 1)), item.path, String(item.bytes)].map(cell).joined(separator: ",") + "\n"
    if !exists(list) { line = "Moved on,Now at,Was at,Bytes\n" + line }
    let fd = open(list, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
    guard fd >= 0 else { return }
    line.withCString { _ = write(fd, $0, strlen($0)) }
    _ = flush(fd)
    close(fd)
}
