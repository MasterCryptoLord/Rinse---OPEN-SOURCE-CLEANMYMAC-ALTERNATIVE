import SwiftUI
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    // Stay in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main struct Main {
    @MainActor static func main() {
        let a = CommandLine.arguments
        if a.count == 4, a[1] == "--icon", let pixels = Int(a[3]) {
            writeIcon(to: a[2], pixels: pixels)
        } else if a.count == 3, a[1] == "--access" {
            let access = diskAccess(home: NSHomeDirectory())
            try? "\(access.granted ? "granted" : "denied") blocked: \(access.blocked.joined(separator: ", "))\n".write(toFile: a[2], atomically: true, encoding: .utf8)
        } else if a.count == 2, a[1] == "--update" {
            Task { @MainActor in
                if let next = await fetchUpdate() { print(installUpdate(next.app) ? "updating to \(next.version)" : "failed") } else { print("no update") }
                exit(0)
            }
            RunLoop.main.run()
        } else {
            RinseApp.main()
        }
    }
}

struct RinseApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window("Rinse", id: "main") {
            RootView(model: model).preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 700)
        MenuBarExtra {
            MenuPanel(model: model).preferredColorScheme(.dark)
        } label: {
            Image(systemName: "drop.fill")
            Text("\(Int(model.health.memoryShare * 100))%")
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Look

func hex(_ v: Int) -> Color {
    Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
}
let foam = hex(0xB6FFF0), lagoon = hex(0x2FB7C4), ink = hex(0x063A4A), apricot = hex(0xFFB867), bark = hex(0x3A1F00)
let soft = Color.white.opacity(0.8)

extension Page {
    /// The water gets deeper as you go down the menu.
    var water: LinearGradient {
        let (top, bottom): (Int, Int)
        switch self {
        case .overview: (top, bottom) = (0x0E7680, 0x053444)
        case .junk: (top, bottom) = (0x0A7465, 0x05343A)
        case .apps: (top, bottom) = (0x186696, 0x0A2C52)
        case .startup: (top, bottom) = (0x2C5FAA, 0x10204F)
        case .duplicates: (top, bottom) = (0x4A54B8, 0x17174A)
        case .large: (top, bottom) = (0x5F4DAE, 0x211547)
        case .offload: (top, bottom) = (0x68489F, 0x231342)
        case .map: (top, bottom) = (0x6E459C, 0x24113F)
        case .health: (top, bottom) = (0x7A3F84, 0x260F33)
        case .never: (top, bottom) = (0x7D3A70, 0x290D2A)
        }
        return LinearGradient(colors: [hex(top), hex(bottom)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct DropShape: Shape {
    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var p = Path()
        p.move(to: at(0.5, 0))
        p.addCurve(to: at(1, 0.64), control1: at(0.62, 0.24), control2: at(1, 0.4))
        p.addCurve(to: at(0.5, 1), control1: at(1, 0.86), control2: at(0.78, 1))
        p.addCurve(to: at(0, 0.64), control1: at(0.22, 1), control2: at(0, 0.86))
        p.addCurve(to: at(0.5, 0), control1: at(0, 0.4), control2: at(0.38, 0.24))
        p.closeSubpath()
        return p
    }
}

struct Wave: Shape {
    var level: Double
    var height: Double
    let phase: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(level, height) }
        set { level = newValue.first; height = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        let w = Double(r.width), h = Double(r.height), y = h * (1 - level)
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        for step in 0...48 {
            let x = Double(step) / 48
            p.addLine(to: CGPoint(x: x * w, y: y + sin(x * 7.5 + phase) * height * w))
        }
        p.addLine(to: CGPoint(x: w, y: h))
        p.closeSubpath()
        return p
    }
}

struct Shine: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.width * 0.13, y: r.height * 0.67))
        p.addCurve(to: CGPoint(x: r.width * 0.28, y: r.height * 0.38),
                   control1: CGPoint(x: r.width * 0.12, y: r.height * 0.56), control2: CGPoint(x: r.width * 0.2, y: r.height * 0.47))
        return p
    }
}

/// A glass drop holding moving water. Its caption is pale above the water and dark in it.
struct Vessel<Caption: View>: View {
    let level: Double
    let width: CGFloat
    let busy: Bool
    @ViewBuilder let caption: Caption
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var window

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || window == .inactive)) { time in
            let t = still ? 0 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6283)
            let height = busy && !still ? 0.06 : 0.022
            let front = Wave(level: min(1, max(0.04, level)), height: height, phase: t * 1.6)
            ZStack {
                DropShape().fill(Color.white.opacity(0.11))
                ZStack {
                    Wave(level: min(1, max(0.04, level)), height: height * 1.3, phase: 2 - t * 1.1).fill(foam.opacity(0.35))
                    front.fill(LinearGradient(colors: [foam, lagoon], startPoint: .top, endPoint: .bottom)).opacity(0.92)
                }
                .clipShape(DropShape())
                text(.white)
                text(ink).mask(front)
                DropShape().stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                Shine().stroke(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: width * 0.02, lineCap: .round))
            }
            .animation(.easeInOut(duration: 0.9), value: level)
            .animation(.easeInOut(duration: 0.9), value: busy)
        }
        .frame(width: width, height: width * 1.22)
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.25), radius: width * 0.1, y: width * 0.07)
        .accessibilityElement(children: .combine)
    }

    func text(_ color: Color) -> some View {
        caption.foregroundColor(color).offset(y: width * 0.13).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct PillStyle: ButtonStyle {
    let main: Bool
    func makeBody(configuration: Configuration) -> some View { Pill(main: main, label: configuration.label, pressed: configuration.isPressed) }

    struct Pill<L: View>: View {
        let main: Bool
        let label: L
        let pressed: Bool
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            label.font(.system(size: main ? 15 : 14, weight: main ? .bold : .semibold))
                .lineLimit(1)
                .foregroundColor(main ? bark : .white)
                .padding(.horizontal, main ? 26 : 20)
                .frame(height: 44)
                .background(main ? apricot : Color.white.opacity(0.14))
                .clipShape(Capsule())
                .opacity(enabled ? (pressed ? 0.8 : 1) : 0.4)
                .contentShape(Capsule())
        }
    }
}

struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 16).padding(.vertical, 11)
            .background(Color.white.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
extension View { func card() -> some View { modifier(Card()) } }

/// A round checkbox.
struct Check: View {
    let name: String
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            ZStack {
                Circle().fill(on ? foam : Color.clear)
                Circle().stroke(on ? foam : Color.white.opacity(0.55), lineWidth: 1.5)
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundColor(ink) }
            }
            .frame(width: 20, height: 20)
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityValue(on ? "Selected" : "Not selected")
    }
}

/// A checkbox tied to membership in a set.
func ticked(_ set: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
    Binding(get: { set.wrappedValue.contains(id) },
            set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } })
}
/// A checkbox that is ticked unless the item is in the set.
func unless(_ set: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
    Binding(get: { !set.wrappedValue.contains(id) },
            set: { if $0 { set.wrappedValue.remove(id) } else { set.wrappedValue.insert(id) } })
}

struct Bar: View {
    let share: Double
    var warns = true
    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(warns && share > 0.9 ? apricot : foam).frame(width: area.size.width * min(1, max(0.02, share)))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View { Text(text).font(.title3).foregroundColor(soft).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

// MARK: - Window

struct RootView: View {
    @ObservedObject var model: Model
    var page: Page { model.page ?? .overview }

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(model: model)
            VStack(spacing: 0) {
                if !model.fullAccess && !model.hideAccessBanner { AccessBanner(model: model) }
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundColor(.white)
        .frame(minWidth: 900, minHeight: 620)
        .background(page.water.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.35), value: page)
        .alert(model.question?.title ?? "", isPresented: $model.asking) {
            Button(model.question?.button ?? "OK", role: .destructive) { model.question?.action() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.question?.detail ?? "")
        }
    }

    @ViewBuilder var detail: some View {
        switch page {
        case .overview: OverviewPage(model: model)
        case .junk: JunkPage(model: model)
        case .apps: AppsPage(model: model)
        case .startup: StartupPage(model: model)
        case .duplicates: DuplicatesPage(model: model)
        case .large: LargePage(model: model)
        case .offload: OffloadPage(model: model)
        case .map: MapPage(model: model)
        case .health: HealthPage(model: model)
        case .never: NeverPage(model: model)
        }
    }
}

struct Sidebar: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Page.allCases) { page in
                let here = (model.page ?? .overview) == page
                Button { model.page = page } label: {
                    HStack(spacing: 11) {
                        Image(systemName: page.symbol).frame(width: 20)
                        Text(page.rawValue).fontWeight(here ? .semibold : .regular)
                        Spacer()
                    }
                    .foregroundColor(here ? .white : soft)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(Color.white.opacity(here ? 0.16 : 0))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(here ? .isSelected : [])
            }
            Spacer()
            if let update = model.update {
                Button { model.applyUpdate() } label: {
                    Label("Update to \(update.version)", systemImage: "arrow.down.circle.fill").foregroundColor(bark)
                        .frame(maxWidth: .infinity).frame(height: 36).background(apricot).clipShape(Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).disabled(model.working != nil).padding(.bottom, 16)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .frame(width: 206)
        .background(Color.black.opacity(0.18).ignoresSafeArea())
    }
}

struct AccessBanner: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").foregroundColor(apricot)
            VStack(alignment: .leading, spacing: 2) {
                Text("Turn on Full Disk Access for Rinse, then click Reopen.")
                Text("macOS is blocking: \(model.blockedPlaces).").font(.system(size: 12)).foregroundColor(soft)
            }
            Spacer()
            Button("Open Settings") { model.openSettings("com.apple.preference.security?Privacy_AllFiles") }
            Button("Reopen") { model.reopen() }.disabled(model.working != nil)
            Button("Hide") { model.hideAccessBanner = true }
        }
        .card()
        .padding(.horizontal, 40)
        .padding(.top, 14)
    }
}

/// Progress or the last result, shown beside a page's buttons.
struct Status: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 10) {
            if let working = model.working {
                ProgressView().controlSize(.small)
                Text(working)
            } else {
                Text(model.message).lineLimit(2).textSelection(.enabled)
            }
        }
        .foregroundColor(soft)
    }
}

/// Before the first scan, a drop and one button. After it, a heading, the results and an action bar.
struct PageFrame<Buttons: View, Content: View>: View {
    @ObservedObject var model: Model
    let page: Page
    let about: String
    let verb: String
    let scan: () -> Void
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let content: Content

    var body: some View {
        if model.scanned.contains(page) {
            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue).font(.system(size: 30, weight: .bold))
                Text(about).font(.system(size: 14)).foregroundColor(soft).padding(.top, 4).padding(.bottom, 18)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 12) {
                    Status(model: model)
                    Spacer()
                    Button("Scan again", action: scan).buttonStyle(PillStyle(main: false))
                    buttons
                }
                .disabled(model.working != nil)
                .padding(.top, 14)
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)
            .padding(.bottom, 20)
        } else {
            VStack(spacing: 0) {
                Vessel(level: 0.52, width: 150, busy: model.working != nil) {
                    Image(systemName: page.symbol).font(.system(size: 38, weight: .semibold))
                }
                Text(page.rawValue).font(.system(size: 34, weight: .bold)).padding(.top, 30)
                Text(about).font(.system(size: 15)).foregroundColor(soft).padding(.top, 8).padding(.bottom, 24)
                Button(verb, action: scan).buttonStyle(PillStyle(main: true)).disabled(model.working != nil)
                Status(model: model).frame(height: 44)
            }
        }
    }
}

// MARK: - Pages

struct Tile: View {
    let name: String
    let value: String
    var share: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).foregroundColor(soft)
            Spacer()
            Text(value).font(.system(size: 24, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            if let share = share { Bar(share: share) }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 98)
        .background(Color.white.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
    }
}

struct HealthTiles: View {
    let health: Health
    var body: some View {
        HStack(spacing: 14) {
            Tile(name: "Memory in use", value: pretty(health.memoryUsed), share: health.memoryShare)
            Tile(name: "Processor", value: "\(Int(health.cpu * 100))%", share: health.cpu)
            if let charge = health.charge {
                Tile(name: health.charging ? "Battery, charging" : "Battery", value: "\(charge)%", share: min(0.9, Double(charge) / 100))
            }
        }
    }
}

struct OverviewPage: View {
    @ObservedObject var model: Model
    var done: Bool { model.scanned.contains(.junk) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(done ? "\(pretty(model.junkTotal)) to clean" : "\(pretty(model.health.diskFree)) free")
                        .font(.system(size: 56, weight: .bold)).tracking(-1.5).lineLimit(2).minimumScaleFactor(0.6)
                    Text(done ? "\(pretty(model.health.diskFree)) free out of \(pretty(model.health.diskTotal)). Pick a result below to look closer."
                              : "Out of \(pretty(model.health.diskTotal)). A scan shows what you can clear. Nothing goes until you confirm it.")
                        .font(.system(size: 16)).foregroundColor(soft).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 14).padding(.bottom, 26)
                    HStack(spacing: 10) {
                        if done && model.junkTotal > 0 {
                            Button("Clean") { model.cleanJunk() }.buttonStyle(PillStyle(main: true))
                            Button("Scan again") { model.scanAll() }.buttonStyle(PillStyle(main: false))
                        } else {
                            Button(done ? "Scan again" : "Scan my Mac") { model.scanAll() }.buttonStyle(PillStyle(main: true))
                        }
                    }
                    .disabled(model.working != nil)
                    Status(model: model).frame(height: 44)
                }
                .frame(maxWidth: 420, alignment: .leading)
                Spacer()
                Vessel(level: model.health.diskShare, width: 260, busy: model.working != nil) {
                    VStack(spacing: 0) {
                        Text("\(Int(model.health.diskShare * 100))%").font(.system(size: 52, weight: .bold)).monospacedDigit()
                        Text("full").font(.system(size: 15, weight: .semibold))
                    }
                }
                .padding(.trailing, 20)
            }
            .frame(maxHeight: .infinity)
            if done {
                HStack(spacing: 14) {
                    result(.junk, model.junk.reduce(0) { $0 + $1.bytes })
                    result(.large, model.space?.large.reduce(0) { $0 + $1.bytes })
                    result(.map, model.space.map { $0.folders[model.home] ?? 0 })
                }
            } else {
                HealthTiles(health: model.health)
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 10)
        .padding(.bottom, 28)
    }

    func result(_ page: Page, _ bytes: Int64?) -> some View {
        Button { model.page = page } label: { Tile(name: page.rawValue, value: bytes.map(pretty) ?? "Measuring...") }.buttonStyle(.plain)
    }
}

struct FileRow: View {
    @ObservedObject var model: Model
    let path: String
    let detail: String
    let bytes: Int64
    var tag = ""
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(lastPart(path)).lineLimit(1).truncationMode(.middle)
                    if !tag.isEmpty {
                        Text(tag).font(.system(size: 11, weight: .bold)).foregroundColor(bark).lineLimit(1).layoutPriority(1)
                            .padding(.horizontal, 8).padding(.vertical, 2).background(apricot).clipShape(Capsule())
                    }
                }
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundColor(soft).lineLimit(1).truncationMode(.middle) }
            }
            .help(path)
            Spacer()
            Text(pretty(bytes)).fontWeight(.semibold).monospacedDigit()
            Button { model.show(path) } label: { Image(systemName: "folder").foregroundColor(soft).padding(4).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Show in Finder").accessibilityLabel("Show in Finder")
        }
    }
}

struct JunkPage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .junk, about: "Files that apps and tools can make again.", verb: "Find junk", scan: { model.scanJunkOnly() }) {
            Button("Clean \(pretty(model.junkTotal))") { model.cleanJunk() }
                .buttonStyle(PillStyle(main: true)).disabled(model.junkTotal == 0)
        } content: {
            if model.junk.allSatisfy({ $0.bytes == 0 }) {
                EmptyNote(text: "All clear. No junk found.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach($model.junk) { $group in
                            if group.bytes > 0 { JunkCard(model: model, group: $group) }
                        }
                    }
                }
                .disabled(model.working != nil)
            }
        }
    }
}

struct JunkCard: View {
    @ObservedObject var model: Model
    @Binding var group: JunkGroup
    var body: some View {
        let open = ticked($model.openGroups, group.id)
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Check(name: group.name, on: $group.on)
                Button { open.wrappedValue.toggle() } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).font(.system(size: 14, weight: .semibold))
                            Text(group.note).font(.system(size: 12)).foregroundColor(soft)
                        }
                        Spacer()
                        Text(pretty(group.bytes)).font(.system(size: 15, weight: .bold)).monospacedDigit()
                        Image(systemName: open.wrappedValue ? "chevron.up" : "chevron.down").foregroundColor(soft).frame(width: 14)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if open.wrappedValue {
                ForEach(group.items.prefix(50)) { item in
                    FileRow(model: model, path: item.path, detail: "", bytes: item.bytes).padding(.leading, 40)
                }
                if group.items.count > 50 {
                    Text("And \(group.items.count - 50) smaller items.").font(.system(size: 12)).foregroundColor(soft)
                }
            }
        }
        .card()
    }
}

struct AppsPage: View {
    @ObservedObject var model: Model
    var app: InstalledApp? { model.apps.first { $0.path == model.selectedApp } }

    var body: some View {
        PageFrame(model: model, page: .apps, about: "Removes an app together with the files it left in your Library.", verb: "Measure my apps", scan: { model.scanAppList() }) {
            if let app = app { Button("Uninstall") { model.uninstall(app) }.buttonStyle(PillStyle(main: true)) }
        } content: {
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundColor(soft)
                        TextField("Find an app", text: $model.appSearch).textFieldStyle(.plain)
                    }
                    .card()
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(model.visibleApps) { app in row(app) }
                        }
                    }
                }
                .frame(width: 310)
                if let app = app {
                    AppDetail(model: model, app: app)
                } else {
                    EmptyNote(text: "Pick an app to see what it uses.")
                }
            }
        }
    }

    func row(_ app: InstalledApp) -> some View {
        let here = model.selectedApp == app.path
        return Button { model.selectedApp = app.path } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 32, height: 32)
                Text(app.name).lineLimit(1)
                Spacer()
                Text(pretty(app.bytes)).foregroundColor(soft).monospacedDigit()
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(Color.white.opacity(here ? 0.18 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(here ? .isSelected : [])
    }
}

struct AppDetail: View {
    @ObservedObject var model: Model
    let app: InstalledApp
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.system(size: 20, weight: .bold)).lineLimit(2)
                    Text(pretty(app.bytes)).foregroundColor(soft)
                }
            }
            Text(app.leftovers.isEmpty ? "No related files found." : "Related files. Untick any you want to keep.").foregroundColor(soft)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(app.leftovers, id: \.self) { path in
                        HStack(spacing: 10) {
                            Check(name: lastPart(path), on: unless($model.keptLeftovers, path))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lastPart(path)).lineLimit(1).truncationMode(.middle)
                                Text(lastPart(parentPath(path))).font(.system(size: 12)).foregroundColor(soft)
                            }
                            Spacer()
                        }
                        .card()
                        .help(path)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(model.working != nil)
    }
}

struct StartupPage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .startup, about: "Background helpers that start with your Mac.", verb: "Show startup items", scan: { model.scanStartup() }) {
            Button("Login items") { model.openSettings("com.apple.LoginItems-Settings.extension") }.buttonStyle(PillStyle(main: false))
        } content: {
            if model.startup.isEmpty {
                EmptyNote(text: "No background helpers found.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.startup) { item in row(item) }
                    }
                }
            }
        }
    }

    func row(_ item: StartupItem) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(item.program).font(.system(size: 12)).foregroundColor(soft).lineLimit(1).truncationMode(.middle)
            }
            .help(item.path)
            Spacer()
            if item.canChange {
                Toggle("Start \(item.label)", isOn: Binding(get: { item.on }, set: { on in Task { @MainActor in model.setStartup(item, on: on) } }))
                    .labelsHidden().toggleStyle(.switch).tint(lagoon).disabled(model.working != nil)
            } else {
                Text("Needs an administrator").font(.system(size: 12)).foregroundColor(soft)
            }
        }
        .card()
    }
}

struct DuplicatesPage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .duplicates, about: "Files over 1 MB that match byte for byte.", verb: "Find duplicates", scan: { model.scanDuplicates() }) {
            Button("Select newer copies") { model.chooseNewerCopies() }.buttonStyle(PillStyle(main: false)).disabled(model.duplicates.isEmpty)
            Button("Move \(model.chosenCopies.count) to Trash") { model.trashCopies() }
                .buttonStyle(PillStyle(main: true)).disabled(model.chosenCopies.isEmpty)
        } content: {
            if model.duplicates.isEmpty {
                EmptyNote(text: "No duplicates in your personal folders.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.duplicates) { set in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(lastPart(set.files[0].path)).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text("\(set.files.count) copies, \(pretty(set.wasted)) extra").foregroundColor(soft)
                                }
                                ForEach(set.files) { file in
                                    HStack(spacing: 10) {
                                        Check(name: file.path, on: ticked($model.chosenCopies, file.path))
                                        FileRow(model: model, path: file.path, detail: parentPath(file.path), bytes: file.bytes)
                                    }
                                }
                            }
                            .card()
                        }
                    }
                }
                .disabled(model.working != nil)
            }
        }
    }
}

struct LargePage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .large, about: "Your files over 100 MB, largest first.", verb: "Find large files", scan: { model.scanSpaceOnly() }) {
            Button("Move \(model.chosenLarge.count) to Trash") { model.trashLarge() }
                .buttonStyle(PillStyle(main: true)).disabled(model.chosenLarge.isEmpty)
        } content: {
            if model.space?.large.isEmpty ?? true {
                EmptyNote(text: "No files over 100 MB.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(model.space?.large ?? []) { file in
                            HStack(spacing: 10) {
                                Check(name: file.path, on: ticked($model.chosenLarge, file.path))
                                FileRow(model: model, path: file.path,
                                        detail: "Changed \(file.modified.formatted(date: .abbreviated, time: .omitted)) in \(parentPath(file.path))",
                                        bytes: file.bytes)
                            }
                            .card()
                        }
                    }
                }
                .disabled(model.working != nil)
            }
        }
    }
}

struct OffloadPage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .offload, about: "Copies big files to your drive, checks every byte, then deletes them from this Mac.", verb: "Find big files", scan: { model.scanOffload() }) {
            Button("Move \(pretty(model.offloadBytes))") { model.startOffload() }
                .buttonStyle(PillStyle(main: true)).disabled(model.drive == nil || model.chosenOffload.isEmpty)
        } content: {
            VStack(spacing: 10) {
                if model.progress == nil { options.disabled(model.working != nil) } else { MoveProgress(model: model).card() }
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if !model.stayed.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Not moved").font(.system(size: 14, weight: .semibold)).foregroundColor(apricot)
                                ForEach(model.stayed, id: \.self) { line in Text(line).foregroundColor(soft) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .card()
                        }
                        if model.offloadPlan.isEmpty { Text("No files this big to move.").foregroundColor(soft).padding(.top, 60) }
                        if !model.offloadPlan.isEmpty {
                            HStack(spacing: 10) {
                                Button("Select all") { model.selectOffload(recent: false) }.help("Leaves recently changed files unticked")
                                Button("Select all including recent changes") { model.selectOffload(recent: true) }
                                Button("Select none") { model.chosenOffload = [] }
                                Spacer()
                                Text("\(model.chosenOffload.count) of \(model.offloadPlan.count) selected").foregroundColor(soft).monospacedDigit()
                            }
                            .card()
                        }
                        let recent = model.offloadPlan.filter { !$0.recent.isEmpty }.count
                        if recent > 0 {
                            HStack(spacing: 12) {
                                Image(systemName: "clock").foregroundColor(apricot)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recent == 1 ? "1 file changed in the last day" : "\(recent) files changed in the last day").font(.system(size: 14, weight: .semibold))
                                    Text("You may still be using \(recent == 1 ? "it, so it starts" : "them, so they start") unticked. Look for the orange tag, and tick what you want to move.").foregroundColor(soft)
                                }
                                Spacer()
                            }
                            .card()
                        }
                        ForEach(model.offloadPlan) { item in
                            HStack(spacing: 10) {
                                Check(name: item.name, on: ticked($model.chosenOffload, item.path))
                                FileRow(model: model, path: item.path,
                                        detail: "\(item.inCloud ? "In iCloud. " : "")Becomes \(item.folder)/\(item.name)", bytes: item.bytes, tag: [item.recent, item.inProject ? "In a project" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
                            }
                            .card()
                        }
                    }
                }
                .disabled(model.working != nil)
                Text("Looks in Desktop, Documents, Downloads, Movies, Music and Pictures. Files in iCloud or a project start unticked. Unfinished downloads are left out.")
                    .font(.system(size: 12)).foregroundColor(soft)
            }
        }
    }

    var options: some View {
        HStack(spacing: 18) {
            if let drive = model.drive {
                Picker("Drive", selection: $model.driveID) {
                    ForEach(model.drives) { d in Text("\(d.name), \(pretty(d.free)) free").tag(d.id) }
                }
                .frame(maxWidth: 280)
                Toggle("Do this whenever it is plugged in", isOn: Binding(get: { model.autoDrives.contains(drive.id) },
                                                                         set: { on in Task { @MainActor in model.setAuto(drive, on: on) } }))
                    .toggleStyle(.switch).tint(lagoon)
            } else {
                Image(systemName: "externaldrive").foregroundColor(apricot)
                Text("Plug in your drive to move files.")
            }
            Spacer()
            Picker("Over", selection: Binding(get: { model.offloadLimit }, set: { limit in Task { @MainActor in model.setOffloadLimit(limit) } })) {
                ForEach([1_000_000, 10_000_000, 50_000_000, 100_000_000, 250_000_000, 500_000_000, 1_000_000_000, 5_000_000_000], id: \.self) { size in Text(pretty(Int64(size))).tag(size) }
            }
            .frame(width: 140)
        }
        .card()
    }
}

struct MoveProgress: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(model.working ?? "").lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(Int((model.progress ?? 0) * 100))%").fontWeight(.semibold).monospacedDigit()
                Button("Stop") { model.stopOffload() }
            }
            Bar(share: model.progress ?? 0, warns: false)
        }
    }
}

struct MapPage: View {
    @ObservedObject var model: Model
    var body: some View {
        PageFrame(model: model, page: .map, about: "Click a folder to look inside, or a file to show it in Finder.", verb: "Map my files", scan: { model.scanSpaceOnly() }) {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    if model.mapFolder != model.home {
                        Button { model.openMap(parentPath(model.mapFolder)) } label: {
                            Image(systemName: "chevron.left").frame(width: 30, height: 30).background(Color.white.opacity(0.14)).clipShape(Circle()).contentShape(Circle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Back")
                    }
                    Text(model.mapFolder == model.home ? "Home" : String(model.mapFolder.dropFirst(model.home.count + 1)))
                        .font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Text(pretty(model.mapItems.reduce(0) { $0 + $1.bytes })).font(.system(size: 16, weight: .bold)).monospacedDigit()
                }
                .frame(height: 30)
                GeometryReader { area in
                    TreeMap(model: model, items: Array(model.mapItems.prefix(40)), size: area.size)
                }
                if model.mapItems.count > 40 {
                    Text("Showing the 40 largest of \(model.mapItems.count) items.").font(.system(size: 12)).foregroundColor(soft)
                }
            }
        }
    }
}

struct TreeMap: View {
    @ObservedObject var model: Model
    let items: [SpaceItem]
    let size: CGSize
    var body: some View {
        let tiles = treemap(items.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: size))
        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                let tile = tiles[i]
                Button { if item.isFolder { model.openMap(item.path) } else { model.show(item.path) } } label: {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8).fill(item.isFolder ? lagoon.opacity(max(0.2, 0.6 - Double(i) * 0.05)) : Color.white.opacity(0.13))
                        if tile.width > 84 && tile.height > 56 {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(lastPart(item.path)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(pretty(item.bytes)).font(.system(size: 12)).lineLimit(1)
                            }
                            .padding(9)
                        }
                    }
                    .frame(width: max(0, tile.width - 4), height: max(0, tile.height - 4))
                    .clipped()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(lastPart(item.path)), \(pretty(item.bytes))")
                .accessibilityLabel("\(lastPart(item.path)), \(pretty(item.bytes))")
                .offset(x: tile.minX, y: tile.minY)
            }
        }
    }
}

struct NeverPage: View {
    @ObservedObject var model: Model
    @State private var entry = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Page.never.rawValue).font(.system(size: 30, weight: .bold))
            Text("Rinse will not clean, trash or move anything on this list, even in automatic moves. The list stays on this Mac.")
                .font(.system(size: 14)).foregroundColor(soft).padding(.bottom, 8)
            HStack(spacing: 10) {
                TextField("A name, such as Tax papers", text: $entry).textFieldStyle(.plain).onSubmit(add)
                Button("Add name", action: add)
                Button("Choose folder or file") { model.chooseUntouched() }
            }
            .card()
            Text("A name covers every file and folder with those words in its name, and everything inside. Spaces, dashes and capitals do not matter. Text inside files is not read.")
                .font(.system(size: 12)).foregroundColor(soft)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.untouched, id: \.self) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.hasPrefix("/") ? "folder" : "lock").foregroundColor(apricot)
                            Text(item).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { model.allowAgain(item) }
                        }
                        .card()
                    }
                    if model.untouched.isEmpty { Text("Nothing here yet.").foregroundColor(soft).padding(.top, 60) }
                }
            }
            Status(model: model)
        }
        .padding(.horizontal, 40)
        .padding(.top, 24)
        .padding(.bottom, 20)
    }

    private func add() {
        let before = model.untouched.count
        model.keepAway(from: entry)
        if model.untouched.count > before { entry = "" }
    }
}

struct HealthPage: View {
    @ObservedObject var model: Model
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(Page.health.rawValue).font(.system(size: 30, weight: .bold))
                HealthTiles(health: model.health)
                HStack(spacing: 14) {
                    Tile(name: "Disk space free", value: pretty(model.health.diskFree), share: model.health.diskShare)
                    if let life = model.health.batteryHealth {
                        Tile(name: "Battery holds, compared with new", value: "\(life)%", share: min(0.9, Double(life) / 100))
                    }
                    if let cycles = model.health.cycles { Tile(name: "Battery charge cycles", value: "\(cycles)") }
                }
                Text("Using the most memory").font(.system(size: 16, weight: .semibold)).padding(.top, 6)
                VStack(spacing: 11) {
                    ForEach(model.processes) { p in
                        HStack { Text(p.name).lineLimit(1); Spacer(); Text(pretty(p.bytes)).monospacedDigit().foregroundColor(soft) }
                    }
                }
                .card()
                Button("Open Activity Monitor") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                }
                .buttonStyle(PillStyle(main: false))
            }
            .padding(.horizontal, 40)
            .padding(.top, 24)
            .padding(.bottom, 28)
        }
        .onAppear { model.refreshHealth() }
    }
}

struct MenuPanel: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Disk", "\(pretty(model.health.diskFree)) free", model.health.diskShare)
            row("Memory", "\(Int(model.health.memoryShare * 100))%", model.health.memoryShare)
            row("Processor", "\(Int(model.health.cpu * 100))%", model.health.cpu)
            if let charge = model.health.charge { row("Battery", "\(charge)%", min(0.9, Double(charge) / 100)) }
            if model.progress != nil { MoveProgress(model: model) } else if !model.drives.isEmpty { Text(model.message).font(.system(size: 12)).foregroundColor(soft) }
            HStack {
                Button("Open Rinse") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(PillStyle(main: true))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(PillStyle(main: false))
            }
            .padding(.top, 4)
        }
        .foregroundColor(.white)
        .padding(18)
        .frame(width: 290)
        .background(Page.overview.water)
    }

    func row(_ name: String, _ value: String, _ share: Double) -> some View {
        VStack(spacing: 7) {
            HStack { Text(name).foregroundColor(soft); Spacer(); Text(value).fontWeight(.semibold).monospacedDigit() }
            Bar(share: share)
        }
    }
}
