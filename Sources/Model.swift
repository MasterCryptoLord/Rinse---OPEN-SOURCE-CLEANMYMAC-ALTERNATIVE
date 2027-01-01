import SwiftUI
import AppKit

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", junk = "Junk", apps = "Uninstaller", startup = "Startup items"
    case duplicates = "Duplicates", large = "Large files", offload = "Move to SSD", map = "Space map", health = "Health", never = "Never touch"
    var id: Page { self }
    var symbol: String {
        switch self {
        case .overview: return "drop.fill"
        case .junk: return "sparkles"
        case .apps: return "square.stack.3d.up"
        case .startup: return "power"
        case .duplicates: return "doc.on.doc"
        case .large: return "archivebox"
        case .offload: return "externaldrive"
        case .map: return "square.grid.2x2"
        case .health: return "waveform.path.ecg"
        case .never: return "lock"
        }
    }
}

struct Question {
    let title: String
    let detail: String
    let button: String
    let action: () -> Void
}

func pretty(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file) }

/// Lets the Stop button reach work running on another thread.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func set() { lock.lock(); stopped = true; lock.unlock() }
}

/// Runs slow work off the main thread.
func background<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
    }
}

@MainActor final class Model: ObservableObject {
    let home = NSHomeDirectory()
    @Published var page: Page? = .overview
    @Published var working: String?
    @Published var message = ""
    @Published var question: Question?
    @Published var asking = false

    @Published var junk: [JunkGroup] = []
    @Published var openGroups: Set<String> = []
    @Published var apps: [InstalledApp] = []
    @Published var appSearch = ""
    @Published var selectedApp: String?
    @Published var keptLeftovers: Set<String> = []
    @Published var startup: [StartupItem] = []
    @Published var duplicates: [DuplicateSet] = []
    @Published var chosenCopies: Set<String> = []
    @Published var space: SpaceScan?
    @Published var chosenLarge: Set<String> = []
    @Published var mapFolder = NSHomeDirectory()
    @Published var mapItems: [SpaceItem] = []
    @Published var health = Health()
    @Published var processes: [ProcessUse] = []
    @Published var fullAccess = true
    @Published var blockedPlaces = ""
    @Published var hideAccessBanner = false
    @Published var scanned: Set<Page> = []

    @Published var untouched = UserDefaults.standard.stringArray(forKey: "neverTouch") ?? []
    @Published var drives: [Drive] = []
    @Published var driveID = ""
    @Published var offloadLimit = UserDefaults.standard.object(forKey: "offloadLimit") as? Int ?? 500_000_000
    @Published var offloadPlan: [OffloadItem] = []
    @Published var chosenOffload: Set<String> = []
    @Published var autoDrives = Set(UserDefaults.standard.stringArray(forKey: "autoDrives") ?? [])
    @Published var progress: Double?
    @Published var stayed: [String] = []
    @Published var update: (app: URL, version: String)?
    private var stop = StopFlag()
    private var waitingDrive: String?

    private var ticks = (0.0, 0.0)
    private var timer: Timer?

    init() {
        neverTouch.set(untouched, home: home)   // before anything can scan, clean or move
        checkAccess()
        refreshHealth()
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.refreshHealth() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        watchDrives()
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkAccess() }
        }
        // "--show Junk" opens a page and scans it. Used to take pictures of each page.
        let a = CommandLine.arguments
        if a.count == 3, a[1] == "--show", let start = Page(rawValue: a[2]) { page = start; scan(start) }
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkForUpdate()
                try? await Task.sleep(nanoseconds: 4 * 3600 * 1_000_000_000)
            }
        }
    }

    private func scan(_ page: Page) {
        switch page {
        case .overview: scanAll()
        case .junk: scanJunkOnly()
        case .apps: scanAppList()
        case .startup: scanStartup()
        case .duplicates: scanDuplicates()
        case .large, .map: scanSpaceOnly()
        case .offload: scanOffload()
        case .health, .never: break
        }
    }

    // MARK: Updates

    private func checkForUpdate() async {
        if update == nil { update = await fetchUpdate() }
    }

    /// Installs by itself only while no Rinse window is open and nothing is running.
    private func updateIfUnseen() {
        if update != nil && working == nil && !asking && !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { applyUpdate() }
    }

    func applyUpdate() {
        guard working == nil, let next = update else { return }
        update = nil
        if !installUpdate(next.app) { message = "The update could not be installed. Rinse will try again later." }
    }

    // MARK: Access and health

    func checkAccess() {
        let access = diskAccess(home: home)
        if fullAccess != access.granted { fullAccess = access.granted }
        blockedPlaces = access.blocked.joined(separator: ", ")
    }

    func reopen() {
        if !relaunch() { message = "Rinse could not reopen. Choose Quit in its menu bar panel, then open it again." }
    }

    func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }

    func refreshHealth() {
        var next = readHealth(home: home)
        let now = processorTicks()
        let all = now.1 - ticks.1
        next.cpu = all > 0 ? (now.0 - ticks.0) / all : 0
        ticks = now
        health = next
        updateIfUnseen()
        if page == .health {
            Task { processes = topProcesses(await background { run("/bin/ps", ["-axo", "pid=,rss=,comm="]) }) }
        }
    }

    // MARK: Helpers

    func ask(_ title: String, _ detail: String, _ button: String, _ action: @escaping () -> Void) {
        question = Question(title: title, detail: detail, button: button, action: action)
        asking = true
    }

    /// One job at a time, with its name shown while it runs.
    private func job(_ name: String, _ work: @escaping () async -> String) {
        guard working == nil else { return }
        working = name
        message = ""
        Task {
            message = await work()
            working = nil
            refreshHealth()
            if let id = waitingDrive { waitingDrive = nil; autoOffload(id) }
        }
    }

    /// Moves items to the Trash and returns the ones still in place.
    private func trash(_ paths: [String]) async -> [String] {
        let home = self.home
        let safe = await background { paths.filter { canRemove($0, home: home) } }
        if !safe.isEmpty { _ = try? await NSWorkspace.shared.recycle(safe.map { URL(fileURLWithPath: $0) }) }
        return paths.filter { exists($0) }
    }

    private func trashReport(_ total: Int, _ left: [String]) -> String {
        if left.isEmpty { return "Moved to the Trash. Empty it to get the space back." }
        return "Moved \(total - left.count) of \(total) to the Trash. Left in place: " + left.prefix(3).map(lastPart).joined(separator: ", ")
    }

    private func running() -> Set<String> {
        runningNames(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy != .prohibited }
            .map { (id: $0.bundleIdentifier ?? "", name: $0.localizedName ?? "") })
    }

    func show(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    // MARK: Junk

    private func loadJunk() async {
        let names = running(), home = self.home
        let choices = Dictionary(uniqueKeysWithValues: junk.map { ($0.id, $0.on) })
        var fresh = await background { scanJunk(home: home, running: names) }
        for i in fresh.indices { if let on = choices[fresh[i].id] { fresh[i].on = on } }
        junk = fresh
        scanned.insert(.junk)
    }

    private func loadSpace() async {
        let home = self.home
        let scan = await background { scanSpace(root: home) }
        space = scan
        chosenLarge.formIntersection(scan.large.map { $0.path })
        if !isRealFolder(mapFolder) { mapFolder = home }
        mapItems = contents(of: mapFolder, in: scan)
        scanned.formUnion([.large, .map])
    }

    func scanAll() {
        job("Scanning your Mac") { [self] in
            checkAccess()
            let start = Date()
            await loadJunk()
            await loadSpace()
            return "Checked \((space?.files ?? 0).formatted()) files in \(String(format: "%.1f", Date().timeIntervalSince(start))) seconds."
        }
    }

    func scanJunkOnly() {
        job("Looking for junk") { [self] in checkAccess(); await loadJunk(); return "" }
    }

    var junkTotal: Int64 { junk.filter { $0.on }.reduce(0) { $0 + $1.bytes } }

    func cleanJunk() {
        let chosen = junk.filter { $0.on && !$0.items.isEmpty }
        let names = chosen.map { $0.name }.joined(separator: ", ")
        let toTrash = chosen.contains { $0.toTrash }
        ask("Delete \(pretty(junkTotal)) of junk?",
            names + "." + (chosen.contains { !$0.toTrash } ? " This is permanent." : "")
                + (toTrash ? " \(chosen.filter { $0.toTrash }.map { $0.name }.joined(separator: " and ")) go to the Trash, so you can put them back." : ""),
            chosen.contains { !$0.toTrash } ? "Delete" : "Move to Trash") { [self] in
            job("Cleaning") { [self] in
                let before = junkTotal, home = self.home
                // Check again which apps are open: one may have started since the scan.
                let open = running()
                let forGood = chosen.filter { !$0.toTrash }.flatMap { group -> [String] in
                    let allowed = Set(junkPaths(group, home: home, running: open))
                    return group.items.map { $0.path }.filter { allowed.contains($0) }
                }
                await background { deleteJunk(forGood, home: home) }
                let moved = chosen.filter { $0.toTrash }.flatMap { $0.items }
                _ = await trash(moved.map { $0.path })
                let movedBytes = moved.filter { !exists($0.path) }.reduce(Int64(0)) { $0 + $1.bytes }
                await loadJunk()
                let ids = Set(chosen.map { $0.id })
                let after = junk.filter { ids.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
                // Installers moved into a Trash that was also cleaned are already counted in `after`.
                let freed = before - after - (ids.contains("trash") ? 0 : movedBytes)
                return "Freed \(pretty(freed))." + (movedBytes > 0 ? " Moved \(pretty(movedBytes)) to the Trash." : "")
            }
        }
    }

    // MARK: Uninstaller

    var visibleApps: [InstalledApp] {
        appSearch.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(appSearch) }
    }

    private func loadApps() async {
        let home = self.home, own = Bundle.main.bundleIdentifier ?? ""
        apps = await background { scanApps(folders: ["/Applications", "/Applications/Utilities", home + "/Applications"], home: home, ownID: own) }
        scanned.insert(.apps)
    }

    func scanAppList() { job("Measuring your apps") { [self] in await loadApps(); return "" } }

    func uninstall(_ app: InstalledApp) {
        if neverTouch.covers(app.path) { message = "\(app.name) is on your Never touch list."; return }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == app.bundleID }) {
            message = "Quit \(app.name) first, then uninstall it."
            return
        }
        let extras = app.leftovers.filter { !keptLeftovers.contains($0) }
        ask("Uninstall \(app.name)?", "The app and \(extras.count) related items go to the Trash. macOS may ask for your password.", "Uninstall") { [self] in
            job("Uninstalling \(app.name)") { [self] in
                let stuck = await trash([app.path])
                // Keep the app's data if the app itself could not be removed.
                if !stuck.isEmpty { return "macOS would not let Rinse remove \(app.name). Its data was not touched." }
                let left = await trash(extras)
                await loadApps()
                return trashReport(extras.count + 1, left)
            }
        }
    }

    // MARK: Startup items

    private func loadStartup() async {
        let home = self.home
        startup = await background {
            let off = disabledLabels(run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]))
            return startupItems(agents: [home + "/Library/LaunchAgents", "/Library/LaunchAgents"], daemons: ["/Library/LaunchDaemons"], disabled: off)
        }
        scanned.insert(.startup)
    }

    func scanStartup() { job("Reading startup items") { [self] in await loadStartup(); return "" } }

    func setStartup(_ item: StartupItem, on: Bool) {
        job(on ? "Turning on" : "Turning off") { [self] in
            await background {
                let domain = "gui/\(getuid())"
                if on {
                    run("/bin/launchctl", ["enable", domain + "/" + item.label])
                    run("/bin/launchctl", ["bootstrap", domain, item.path])
                } else {
                    run("/bin/launchctl", ["disable", domain + "/" + item.label])
                    run("/bin/launchctl", ["bootout", domain + "/" + item.label])
                }
            }
            await loadStartup()
            let worked = startup.first { $0.path == item.path }?.on == on
            return worked ? "\(item.label) is \(on ? "on" : "off")." : "macOS did not accept the change to \(item.label)."
        }
    }

    // MARK: Never touch

    func keepAway(from entry: String) {
        let entry = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NeverTouch.isUsable(entry) else { message = "Use at least 3 letters or numbers, or choose a folder."; return }
        if !untouched.contains(entry) { saveUntouched(untouched + [entry]) }
        message = ""
    }

    func allowAgain(_ entry: String) { saveUntouched(untouched.filter { $0 != entry }) }

    func chooseUntouched() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Never touch"
        if panel.runModal() == .OK { for url in panel.urls { keepAway(from: url.path) } }
    }

    private func saveUntouched(_ entries: [String]) {
        untouched = entries
        UserDefaults.standard.set(entries, forKey: "neverTouch")
        neverTouch.set(entries, home: home)
        // Take newly listed items out of everything already on screen.
        for i in junk.indices { junk[i].items.removeAll { neverTouch.covers($0.path) } }
        duplicates.removeAll { $0.files.contains { neverTouch.covers($0.path) } }
        space?.large.removeAll { neverTouch.covers($0.path) }
        space?.listed.removeAll { neverTouch.covers($0.path) }
        offloadPlan.removeAll { neverTouch.covers($0.path) }
        chosenOffload = chosenOffload.filter { !neverTouch.covers($0) }
        chosenLarge = chosenLarge.filter { !neverTouch.covers($0) }
        chosenCopies.formIntersection(duplicates.flatMap { $0.files.map { $0.path } })
    }

    // MARK: Duplicates

    private func loadDuplicates() async {
        let home = self.home
        duplicates = await background {
            findDuplicates(in: ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].map { home + "/" + $0 })
        }
        chosenCopies.formIntersection(duplicates.flatMap { $0.files.map { $0.path } })
        scanned.insert(.duplicates)
    }

    func scanDuplicates() { job("Comparing files") { [self] in await loadDuplicates(); return "" } }
    func chooseNewerCopies() { chosenCopies = Set(duplicates.flatMap { $0.files.dropFirst().map { $0.path } }) }

    func trashCopies() {
        ask("Move \(chosenCopies.count) copies to the Trash?", "At least one copy of every file is always kept.", "Move to Trash") { [self] in
            job("Moving copies") { [self] in
                let sets = duplicates, chosen = chosenCopies
                let safe = await background { removableCopies(sets, chosen: chosen) }
                let left = await trash(safe)
                await loadDuplicates()
                let kept = chosen.count - safe.count
                return trashReport(safe.count, left) + (kept > 0 ? " Kept \(kept) that had no other matching copy." : "")
            }
        }
    }

    // MARK: Move to SSD

    var drive: Drive? { drives.first { $0.id == driveID } }
    var offloadBytes: Int64 { offloadPlan.filter { chosenOffload.contains($0.path) }.reduce(0) { $0 + $1.bytes } }

    private func watchDrives() {
        refreshDrives()
        let center = NSWorkspace.shared.notificationCenter
        _ = center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                let before = Set(self.drives.map { $0.id })
                try? await Task.sleep(nanoseconds: 3_000_000_000) // let the drive settle
                self.refreshDrives()
                for drive in self.drives where !before.contains(drive.id) && self.autoDrives.contains(drive.id) { self.autoOffload(drive.id) }
            }
        }
        _ = center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshDrives() }
        }
    }

    func refreshDrives() {
        drives = connectedDrives()
        if drive == nil { driveID = drives.first?.id ?? "" }
    }

    /// Big files in the personal folders, with the name each will get.
    private func planOffload() async {
        let home = self.home, limit = Int64(offloadLimit)
        let folders = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].map { home + "/" + $0 + "/" }
        let listed = space?.listed ?? []
        let plan = await background { () -> [OffloadItem] in
            var projects = ProjectFinder()
            return listed.compactMap { file -> OffloadItem? in
                guard file.bytes >= limit, !looksUnfinished(file), !isToolFile(file.path, home: home),
                      let top = folders.first(where: { file.path.hasPrefix($0) }) else { return nil }
                let new = offloadName(lastPart(file.path), date: contentDate(file))
                return OffloadItem(path: file.path, bytes: file.bytes, folder: new.folder, name: new.name, inCloud: isInCloud(file.path),
                                   recent: !changedLately(file) ? "" : Calendar.current.isDateInYesterday(file.modified) ? "Changed yesterday" : "Changed today",
                                   inProject: projects.contains(file.path, under: String(top.dropLast())))
            }
        }
        offloadPlan = plan
        // Unknown types may belong to an app, iCloud files would vanish from other devices, recent files may be in use, and projects may need theirs. Those need a deliberate tick.
        chosenOffload = Set(plan.filter { !$0.inCloud && $0.recent.isEmpty && !$0.inProject && !$0.folder.hasPrefix("Other/") }.map { $0.path })
        scanned.insert(.offload)
    }

    /// iCloud and project files always need their own tick.
    func selectOffload(recent: Bool) {
        chosenOffload = Set(offloadPlan.filter { !$0.inCloud && !$0.inProject && (recent || $0.recent.isEmpty) }.map { $0.path })
    }

    func scanOffload() {
        job("Looking for big files") { [self] in checkAccess(); refreshDrives(); await loadSpace(); await planOffload(); return "" }
    }

    func setOffloadLimit(_ limit: Int) {
        if limit < offloadLimit && !autoDrives.isEmpty {
            ask("Use \(pretty(Int64(limit))) for automatic moves too?",
                "You turned on automatic moves. The next time that drive is plugged in, Rinse will move every file over \(pretty(Int64(limit))) without asking.",
                "Use \(pretty(Int64(limit)))") { [self] in useOffloadLimit(limit) }
        } else { useOffloadLimit(limit) }
    }

    private func useOffloadLimit(_ limit: Int) {
        offloadLimit = limit
        UserDefaults.standard.set(limit, forKey: "offloadLimit")
        job("Updating the list") { [self] in await planOffload(); return "" }
    }

    func startOffload() {
        guard let drive = drive else { return }
        let items = offloadPlan.filter { chosenOffload.contains($0.path) }
        let cloud = items.filter { $0.inCloud }.count, recent = items.filter { !$0.recent.isEmpty }.count
        let project = items.filter { $0.inProject }.count
        ask("Move \(items.count) files to \(drive.name)?",
            "\(pretty(offloadBytes)) will be copied and checked. Each original is then deleted from your Mac, not put in the Trash, so the drive will hold the only copy."
                + (recent > 0 ? " \(recent) of them changed in the last day, so check that you are finished with them." : "")
                + (project > 0 ? " \(project) of them are in a project, which may stop working without them." : "")
                + (cloud > 0 ? " \(cloud) of them are in iCloud and will also disappear from your other devices." : ""), "Move") { [self] in
            job("Getting ready") { [self] in await move(items, to: drive) }
        }
    }

    private func autoOffload(_ id: String) {
        guard working == nil else { waitingDrive = id; return }
        guard autoDrives.contains(id), let drive = drives.first(where: { $0.id == id }) else { return }
        job("Looking for big files for \(drive.name)") { [self] in
            await loadSpace()
            await planOffload()
            let items = offloadPlan.filter { chosenOffload.contains($0.path) }
            return items.isEmpty ? "\(drive.name) is connected. No big files to move." : await move(items, to: drive)
        }
    }

    func setAuto(_ drive: Drive, on: Bool) {
        if !on {
            autoDrives.remove(drive.id)
            UserDefaults.standard.set(Array(autoDrives), forKey: "autoDrives")
            if autoDrives.isEmpty { _ = openAtLogin(false) }
            return
        }
        ask("Move big files whenever \(drive.name) is plugged in?",
            "Rinse will not ask each time. Files over \(pretty(Int64(offloadLimit))) are copied, checked, then deleted from your Mac. iCloud files, files changed in the last day, files in projects and types Rinse does not recognise are left alone. Rinse will also open when you log in.", "Turn on") { [self] in
            autoDrives.insert(drive.id)
            UserDefaults.standard.set(Array(autoDrives), forKey: "autoDrives")
            message = openAtLogin(true) ? "Rinse will do this the next time you plug in \(drive.name)."
                                        : "Turned on, but macOS did not let Rinse open at login. Keep Rinse open for this to work."
        }
    }

    func stopOffload() { stop.set() }

    private func move(_ items: [OffloadItem], to drive: Drive) async -> String {
        let flag = StopFlag(), home = self.home
        stop = flag
        stayed = []
        progress = 0
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Moving files to a drive")
        defer { ProcessInfo.processInfo.endActivity(awake); progress = nil }
        // Every byte is handled twice: once to copy, once to check.
        let total = Double(max(1, items.reduce(Int64(0)) { $0 + $1.bytes } * 2))
        var before: Int64 = 0, moved = 0, movedBytes: Int64 = 0
        for (n, item) in items.enumerated() {
            if flag.isSet { stayed.append("The remaining \(items.count - n) files: you stopped it"); break }
            working = "Moving \(n + 1) of \(items.count) to \(drive.name): \(lastPart(item.path))"
            let base = before
            let result = await background { () -> OffloadResult in
                var done: Int64 = 0, shown = Date()
                return offload(item, to: drive, home: home, isOpen: isOpenElsewhere) { bytes in
                    done += bytes
                    if Date().timeIntervalSince(shown) > 0.25 {
                        shown = Date()
                        let share = min(1, Double(base + min(done, item.bytes * 2)) / total)
                        Task { @MainActor in if self.progress != nil { self.progress = share } }
                    }
                    return !flag.isSet
                }
            }
            before += item.bytes * 2
            progress = Double(before) / total
            switch result {
            case .moved: moved += 1; movedBytes += item.bytes
            case .copiedOnly: stayed.append("\(lastPart(item.path)): copied, but still on your Mac because it is in use or locked")
            case .kept(let why): stayed.append("\(lastPart(item.path)): \(why)")
            }
        }
        working = "Updating the list"
        refreshDrives()
        await loadSpace()
        await planOffload()
        return "Moved \(moved) files, \(pretty(movedBytes)), to \(drive.name)." + (stayed.isEmpty ? " All checked." : " Some stayed on your Mac.")
    }

    // MARK: Large files and map

    func scanSpaceOnly() { job("Measuring your files") { [self] in checkAccess(); await loadSpace(); return "" } }

    func trashLarge() {
        let paths = Array(chosenLarge)
        ask("Move \(paths.count) files to the Trash?", "You can put them back from the Trash until you empty it.", "Move to Trash") { [self] in
            job("Moving files") { [self] in
                let left = await trash(paths)
                await loadSpace()
                return trashReport(paths.count, left)
            }
        }
    }

    func openMap(_ folder: String) {
        guard let space = space else { return }
        mapFolder = folder
        mapItems = contents(of: folder, in: space)
    }
}
