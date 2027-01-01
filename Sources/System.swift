import AppKit
import IOKit
import IOKit.ps
import CoreServices
import ServiceManagement

struct Health {
    var memoryUsed: Int64 = 0
    var memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
    var cpu = 0.0
    var diskFree: Int64 = 0
    var diskTotal: Int64 = 1
    var charge: Int?
    var charging = false
    var cycles: Int?
    var batteryHealth: Int?
    var memoryShare: Double { Double(memoryUsed) / Double(memoryTotal) }
    var diskShare: Double { 1 - Double(diskFree) / Double(diskTotal) }
}

/// Memory as Activity Monitor counts it: app memory, wired and compressed.
func memoryInUse() -> Int64 {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &stats) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return 0 }
    let app = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
    return (app + Int64(stats.wire_count) + Int64(stats.compressor_page_count)) * Int64(getpagesize())
}

/// Processor ticks since startup: (busy, all).
func processorTicks() -> (Double, Double) {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { return (0, 0) }
    let t = info.cpu_ticks // user, system, idle, nice
    let busy = Double(t.0) + Double(t.1) + Double(t.3)
    return (busy, busy + Double(t.2))
}

func readBattery(into health: inout Health) {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard service != 0 else { return }
    defer { IOObjectRelease(service) }
    var raw: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(service, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let info = raw?.takeRetainedValue() as? [String: Any] else { return }
    if let now = info["CurrentCapacity"] as? Int, let most = info["MaxCapacity"] as? Int, most > 0 { health.charge = now * 100 / most }
    health.charging = info["IsCharging"] as? Bool ?? false
    health.cycles = info["CycleCount"] as? Int
    if let design = info["DesignCapacity"] as? Int, design > 0,
       let most = (info["NominalChargeCapacity"] ?? info["AppleRawMaxCapacity"]) as? Int {
        health.batteryHealth = min(100, most * 100 / design)
    }
}

func readHealth(home: String) -> Health {
    var health = Health()
    health.memoryUsed = memoryInUse()
    let url = URL(fileURLWithPath: home)
    if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
        health.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        health.diskTotal = Int64(max(1, v.volumeTotalCapacity ?? 1))
    }
    readBattery(into: &health)
    return health
}

@discardableResult func run(_ tool: String, _ arguments: [String]) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Whether macOS gives Rinse Full Disk Access. There is no official way to ask, and no single file is a sure sign
/// on every macOS version, so this tries to open several protected places. It reads nothing from them.
func diskAccess(home: String) -> (granted: Bool, blocked: [String]) {
    let places = [("privacy settings", home + "/Library/Application Support/com.apple.TCC/TCC.db"),
                  ("system privacy settings", "/Library/Application Support/com.apple.TCC/TCC.db"),
                  ("Time Machine settings", "/Library/Preferences/com.apple.TimeMachine.plist"),
                  ("Trash", home + "/.Trash"), ("Safari", home + "/Library/Safari"), ("Mail", home + "/Library/Mail")]
    var blocked: [String] = [], opened = false
    for (name, path) in places {
        if isRealFolder(path) {
            if let folder = opendir(path) { closedir(folder); opened = true } else if errno == EPERM || errno == EACCES { blocked.append(name) }
        } else {
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); opened = true } else if errno == EPERM || errno == EACCES { blocked.append(name) }
        }
    }
    return (opened || blocked.isEmpty, blocked)
}

/// External drives that can be written to.
func connectedDrives() -> [Drive] {
    let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey,
                                     .volumeAvailableCapacityKey, .volumeTotalCapacityKey]
    let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
    return urls.compactMap { url in
        guard url.path.hasPrefix("/Volumes/"), let v = try? url.resourceValues(forKeys: keys), let s = linkStat(url.path),
              v.volumeIsInternal != true, v.volumeIsLocal == true, v.volumeIsReadOnly == false,
              !exists(url.path + "/Backups.backupdb") else { return nil }
        let name = v.volumeName ?? url.lastPathComponent
        return Drive(path: url.path, name: name, uuid: v.volumeUUIDString ?? "\(name)-\(v.volumeTotalCapacity ?? 0)",
                     device: key(s).device, free: Int64(v.volumeAvailableCapacity ?? 0))
    }
}

/// When a photo or video was taken, if the Mac knows; otherwise when the file was made.
func contentDate(_ file: FoundFile) -> Date {
    if let item = MDItemCreate(kCFAllocatorDefault, file.path as CFString),
       let taken = MDItemCopyAttribute(item, kMDItemContentCreationDate) as? Date { return taken }
    let made = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.creationDate] as? Date
    return min(made ?? file.modified, file.modified)
}

func isInCloud(_ path: String) -> Bool { FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: path)) }
func isOpenElsewhere(_ path: String) -> Bool { !run("/usr/sbin/lsof", ["-t", "--", path]).isEmpty }

/// Returns whether the change was accepted.
func openAtLogin(_ on: Bool) -> Bool {
    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; return true } catch { return false }
}

/// Draws the app icon: a water drop on a deep teal tile.
func writeIcon(to path: String, pixels: Int) {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let s = CGFloat(pixels)
    let tile = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSColor(srgbRed: 0.04, green: 0.33, blue: 0.36, alpha: 1).setFill()
    tile.fill()
    let drop = NSBezierPath()
    drop.move(to: NSPoint(x: s * 0.5, y: s * 0.76))
    drop.curve(to: NSPoint(x: s * 0.5, y: s * 0.24), controlPoint1: NSPoint(x: s * 0.62, y: s * 0.58), controlPoint2: NSPoint(x: s * 0.84, y: s * 0.24))
    drop.curve(to: NSPoint(x: s * 0.5, y: s * 0.76), controlPoint1: NSPoint(x: s * 0.16, y: s * 0.24), controlPoint2: NSPoint(x: s * 0.38, y: s * 0.58))
    NSColor(srgbRed: 0.74, green: 0.95, blue: 0.91, alpha: 1).setFill()
    drop.fill()
    NSGraphicsContext.restoreGraphicsState()
    try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
