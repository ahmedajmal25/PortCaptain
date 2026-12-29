import PortCore
import SwiftUI

/// Height of the part between the search field and the footer
@MainActor enum WindowSize {
    /// Stands in for the real screen in pictures and tests
    static var screen: CGFloat?
    /// Leaves space for the search field, the footer, and the gap above the shortcut's window
    static var most: CGFloat { max(300, min(640, (screen ?? NSScreen.main?.visibleFrame.height ?? 800) - 200)) }
    static var least: CGFloat { min(360, most) }
    /// The scrolling part of a question, with its title, text and buttons around it
    static func inside(_ wanted: CGFloat, around: CGFloat) -> CGFloat { max(60, min(wanted, most - around)) }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    var place = "menu"
    @State private var cardHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
            VStack(spacing: 0) { content }
                // The same size with one server or six, and on both tabs. A longer list makes it grow, but never past the screen.
                .frame(minHeight: WindowSize.least, maxHeight: WindowSize.most, alignment: .top).fixedSize(horizontal: false, vertical: true).clipped()
            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 440)
        // The default menu material lets a bright page shine through and weakens the grey text.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.95).ignoresSafeArea())
        .background(WindowVisibility { [place] in model.setVisible($0, place: place) })
    }

    @ViewBuilder private var content: some View {
        if let c = model.card { CardView(card: c, model: model).padding([.horizontal, .bottom], 10).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 } }
        if model.draft != nil {
            GroupEditor(model: model, draft: Binding(get: { model.draft ?? GroupDraft() }, set: { if model.draft != nil { model.draft = $0 } }), room: room)
        } else if let p = model.envPanel {
            EnvPanelView(model: model, panel: p, room: room)
        } else {
            // A search looks through the running servers.
            if model.search.isEmpty { TabBar(model: model) }
            if model.search.isEmpty, model.tab == .groups { GroupsView(model: model, maxHeight: maxHeight) } else { list }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Logo().fill(.white).frame(width: 21, height: 21)
                    .frame(width: 30, height: 30)
                    .background(LinearGradient(colors: [Logo.top, Logo.bottom].map { Color(red: $0.red, green: $0.green, blue: $0.blue) },
                                               startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("PortCaptain").font(.headline)
                    Text(model.summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.askKillAll() } label: { Label("Kill all", systemImage: "stop.fill").labelStyle(TightLabel()).fixedSize() }
                    .buttonStyle(SoftButton(tone: .danger)).disabled(model.busy || model.devServers.isEmpty)
                    .help("Stop all dev servers, after showing the list").padding(.trailing, 4)
                Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).disabled(model.scanning).help("Refresh").accessibilityLabel("Refresh")
                Menu {
                    Toggle("Show all", isOn: $model.showAll)
                    Toggle("Open with \(HotKey.label)", isOn: Binding(get: { model.hotKeyOn }, set: { model.setHotKey($0) }))
                    Toggle("Launch at login", isOn: Binding(get: { model.loginStatus == .enabled }, set: { model.setLaunchAtLogin($0) }))
                    Divider()
                    Button("Quit PortCaptain") { NSApplication.shared.terminate(nil) }
                } label: { Image(systemName: "gearshape") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options")
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Port or project", text: $model.search).textFieldStyle(.plain)
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// What the question or message on top leaves for the rest
    private var room: CGFloat { WindowSize.most - (model.card == nil ? 0 : cardHeight) }
    private var maxHeight: CGFloat { max(60, room - (model.search.isEmpty ? 36 : 0)) }

    @ViewBuilder private var list: some View {
        let groups = model.listed, stopped = model.recentlyStopped
        VStack(spacing: 0) {
            if let e = model.error {
                Notice(icon: "exclamationmark.triangle.fill", title: "Can't read the ports", text: e, tone: .caution) {
                    Button("Try again") { Task { await model.refresh() } }
                }
            }
            switch model.answer {
            case .free(let p):
                Notice(icon: "checkmark.circle.fill", title: "\(String(p)) is free", text: nil, tone: .good) { Button("Copy \(String(p))") { model.copy(String(p)) } }
            case .message(let m): Notice(icon: "questionmark.circle.fill", title: "Port \(model.search)", text: m, tone: .caution) { EmptyView() }
            case nil: EmptyView()
            }
            if !model.loaded {
                ProgressView().controlSize(.small).padding(30)
            } else if groups.isEmpty, stopped.isEmpty || model.search.isEmpty, model.error == nil, model.answer == nil {
                Notice(icon: model.search.isEmpty ? Logo.name : "magnifyingglass", title: model.search.isEmpty ? "No dev servers running" : "Nothing found",
                       text: model.search.isEmpty ? "Servers appear here as soon as they start." : nil) {
                    if model.search.isEmpty, !model.serverGroups.isEmpty { Button("Show groups") { model.tab = .groups }.buttonStyle(SoftButton(tone: .accent)) }
                }
                // In the middle of the empty window
                .padding(.top, model.card == nil && stopped.isEmpty ? 65 : 0)
            }
            if !groups.isEmpty || !stopped.isEmpty {
                SlimScrollView {
                    VStack(spacing: 5) {
                        ForEach(groups) { GroupView(group: $0, model: model) }
                        if !stopped.isEmpty { StoppedView(list: stopped, model: model) }
                    }
                        .padding(.horizontal, 10).padding(.bottom, 10)
                }
                .frame(maxHeight: maxHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("Free port from").foregroundStyle(.secondary)
            TextField("3000", text: $model.freeStart).textFieldStyle(.plain).font(.callout.weight(.medium).monospacedDigit())
                .multilineTextAlignment(.center).frame(width: 46)
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .onSubmit { model.copyNextFree() }.accessibilityLabel("Start port")
            Spacer(minLength: 4)
            if let t = model.toast {
                HStack(spacing: 4) {
                    Image(systemName: t.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill").foregroundStyle((t.ok ? Tone.good : .caution).color)
                    Text(t.text).fontWeight(.medium).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
            Button { model.copyNextFree() } label: { Label("Find and copy", systemImage: "doc.on.doc").labelStyle(TightLabel()).fixedSize() }
                .buttonStyle(SoftButton(tone: .neutral)).help("Finds the next free port at or above this number and copies it")
        }
        .font(.callout)
    }
}

struct TabBar: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                tab(.running, "Running", model.visibleRows.count)
                tab(.groups, "Groups", model.serverGroups.count)
            }
            .padding(2).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            Spacer(minLength: 0)
            if model.tab == .groups, !model.serverGroups.isEmpty {
                Button { model.newGroup() } label: { Label("New group", systemImage: "plus").labelStyle(TightLabel()) }
                    .buttonStyle(SoftButton(tone: .neutral)).disabled(model.busy).help("Save projects that belong together, to start and stop them at once")
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
    private func tab(_ t: Tab, _ title: String, _ count: Int) -> some View {
        let on = model.tab == t
        return Button { model.tab = t } label: {
            HStack(spacing: 5) {
                Text(title).fontWeight(on ? .semibold : .medium)
                Text(String(count)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(on ? AnyShapeStyle(Tone.accent.color) : AnyShapeStyle(.secondary))
            }
            .font(.callout).foregroundStyle(on ? .primary : .secondary)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Color.primary.opacity(on ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("\(title), \(count)").accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A tinted button, or a filled one for the main action of a question.
struct SoftButton: ButtonStyle {
    let tone: Tone
    var filled = false
    /// Grey until the pointer is on it
    var quiet = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration c: Configuration) -> some View {
        let tone = quiet && !hovering ? Tone.neutral : tone
        return c.label.font(.callout.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(filled ? (scheme == .dark ? Color.black : .white) : tone.color)
            .background(tone.color.opacity(filled ? (c.isPressed ? 0.75 : 1) : (c.isPressed ? 0.28 : 0.13)), in: RoundedRectangle(cornerRadius: 6))
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovering = $0 }
            .contentShape(Rectangle())
    }
}

struct Notice<Actions: View>: View {
    let icon: String, title: String, text: String?
    var tone = Tone.accent
    @ViewBuilder let actions: Actions
    var body: some View {
        VStack(spacing: 6) {
            Symbol(icon, logoSize: 28, relativeTo: .title).font(.title).foregroundStyle(tone.color)
            Text(title).font(.headline)
            if let text { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            actions
        }
        .padding(18).frame(maxWidth: .infinity)
    }
}

struct GroupView: View {
    let group: ListenerGroup
    @ObservedObject var model: AppModel
    private var grouped: Bool { group.listeners.count > 1 }
    var body: some View {
        let tone: Tone = group.listeners[0].kind.isMine ? .accent : .neutral
        VStack(alignment: .leading, spacing: 0) {
            if grouped {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.clean(group.name)).font(.headline)
                        PlaceLine(branch: group.branch, folder: group.root, short: group.root.map(model.shortFolder))
                    }
                    Spacer()
                    if group.listeners.contains(where: { $0.kind == .dev }) {
                        Button("Stop project") { model.askStop(group) }.buttonStyle(SoftButton(tone: .danger, quiet: true)).disabled(model.busy)
                    }
                }
                .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
            }
            ForEach(group.listeners) { RowView(l: $0, grouped: grouped, tone: tone, model: model) }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// Servers stopped from this window, ready to start again
struct StoppedView: View {
    let list: [Stopped]
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Recently stopped").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if list.count > 1 { Button("Start all") { model.startAgain(list) }.buttonStyle(SoftButton(tone: .good, quiet: true)).disabled(model.busy) }
            }
            .padding(.top, 6).padding(.horizontal, 4)
            ForEach(list) { s in
                HStack(spacing: 10) {
                    Text(String(s.listener.port)).font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.secondary).frame(width: 64)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Format.clean(s.listener.title)).font(.callout.weight(.medium)).lineLimit(1)
                        Text(Format.clean(s.launch.command)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(Format.clean(s.launch.command))
                    }
                    Spacer(minLength: 0)
                    Button { model.startAgain([s]) } label: { Image(systemName: "play.fill").font(.system(size: 10)).frame(width: 14, height: 16) }
                        .buttonStyle(SoftButton(tone: .good, quiet: true)).disabled(model.busy)
                        .help("Start again").accessibilityLabel("Start \(s.listener.title) again")
                    Button { model.stopped.removeAll { $0.id == s.id } } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove from this list").accessibilityLabel("Remove \(s.listener.title) from this list")
                }
                .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 5)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct PlaceLine: View {
    let branch: String?, folder: String?, short: String?
    /// The folder tells more than the package name, so make it stand out
    var emphasized = false
    var body: some View {
        // Two lines if one is too short: a long branch or folder name often differs only at the end.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { parts }
            VStack(alignment: .leading, spacing: 1) { parts }
        }
        .labelStyle(TightLabel()).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
    @ViewBuilder private var parts: some View {
        if let branch { BranchLabel(branch: branch) }
        if let folder {
            // The end of a folder name usually tells projects apart, so cut the start.
            Label(Format.clean(short ?? folder), systemImage: "folder").truncationMode(.head).help(Format.path(folder))
                .fontWeight(emphasized ? .semibold : nil).foregroundStyle(emphasized ? .primary : .secondary)
        }
    }
}

struct BranchLabel: View {
    let branch: String
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch").imageScale(.small).foregroundStyle(Tone.accent.color)
            Text(Format.clean(branch)).fontWeight(.medium).truncationMode(.middle)
        }
        .font(.caption).lineLimit(1).help("Branch \(Format.clean(branch))").accessibilityElement(children: .ignore).accessibilityLabel("Branch \(Format.clean(branch))")
    }
}

struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { HStack(spacing: 3) { configuration.icon.imageScale(.small); configuration.title } }
}

struct Badge: View {
    let text: String?, tone: Tone, icon: String
    init(_ text: String?, _ tone: Tone, icon: String) { self.text = text; self.tone = tone; self.icon = icon }
    var body: some View {
        HStack(spacing: 3) { Symbol(icon, logoSize: 11, relativeTo: .caption).font(.system(size: 8, weight: .bold)).foregroundStyle(tone.color); if let text { Text(text) } }
            .font(.caption2.weight(.semibold)).lineLimit(1).frame(minHeight: 13)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(.secondary).background(Color.primary.opacity(0.07), in: Capsule())
    }
}

struct RowView: View {
    let l: Listener
    let grouped: Bool
    let tone: Tone
    @ObservedObject var model: AppModel
    @State private var hovering = false
    private var open: Bool { model.expanded.contains(l.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: toggle) { summary.contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityHint(open ? "Hides details" : "Shows details")
                if l.canStop {
                    Button { model.askStop(l) } label: {
                        Image(systemName: "stop.fill").font(.system(size: 10)).frame(width: 14, height: 16)
                    }
                    .buttonStyle(SoftButton(tone: .danger, quiet: true)).disabled(model.busy)
                    .help(l.kind == .docker ? "Stop container" : "Kill").accessibilityLabel("Kill \(l.title) on port \(String(l.port))")
                }
                Button(action: toggle) { Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Details")
            }
            if let names = model.envChanged[l.id] {
                HStack(spacing: 8) {
                    warning("\(names.joined(separator: " and ")) changed after this server started")
                    Spacer(minLength: 0)
                    Button("Restart") { model.askRestart(l) }.buttonStyle(SoftButton(tone: .caution)).disabled(model.busy).help("The server reads the file when it starts")
                }
                .padding(.leading, 74)
            }
            if open { details }
        }
        .padding(.leading, 6).padding(.trailing, 10).padding(.vertical, 5)
        .background(Color.primary.opacity(hovering ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
        .contextMenu {
            if l.kind == .dev || l.kind == .docker { Button("Open in browser") { model.openBrowser(l) }; Button("Copy address") { model.copy(model.address(l)) } }
            Button("Copy port") { model.copy(String(l.port)) }
            if l.kind == .dev || l.kind == .database { Button("Show folder") { model.openFolder(l) } }
            if l.kind == .dev { Button("Open env file") { model.showEnv(l) } }
            if l.canStop {
                Divider()
                if l.kind == .dev { Button("Restart…") { model.askRestart(l) }.disabled(model.busy) }
                Button(l.kind == .docker ? "Stop container…" : "Kill…") { model.askStop(l) }.disabled(model.busy)
            }
        }
    }

    private func toggle() { if open { model.expanded.remove(l.id) } else { model.expanded.insert(l.id) } }

    private var portTile: some View {
        VStack(spacing: 0) {
            Text(String(l.port)).font(.system(size: 19, weight: .bold, design: .rounded).monospacedDigit()).minimumScaleFactor(0.8).lineLimit(1)
            Text(Format.uptime(since: l.startDate)).font(.caption2.weight(.medium).monospacedDigit()).opacity(0.8).lineLimit(1)
        }
        .foregroundStyle(tone.color)
        .frame(width: 64).frame(minHeight: 40, maxHeight: .infinity)
        .help("Started \(Format.start(l.startDate)), up \(Format.uptime(since: l.startDate))")
        .background(tone.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
    }

    private var summary: some View {
        HStack(spacing: 10) {
            portTile
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.clean(l.shortTitle)).font(.body.weight(.semibold)).lineLimit(1)
                if l.kind == .dev, !grouped || l.project?.differingFolderName != nil {
                    let f = l.project?.folder ?? l.folder
                    let short = f.map(model.shortFolder)
                    // A folder named like the project says nothing new.
                    PlaceLine(branch: grouped ? nil : l.project?.branch, folder: short == l.shortTitle && l.project?.branch != nil ? nil : f, short: short, emphasized: l.project?.differingFolderName != nil)
                }
                // Full badges if they fit, otherwise icons for the extras. A row must never be wider than the window.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { badges(compact: false).fixedSize(); Spacer(minLength: 0); usage }
                    HStack(spacing: 6) { badges(compact: true); Spacer(minLength: 0); usage }
                }
                if let n = l.note { warning(n) }
                if l.conflict { warning("Another process also uses port \(l.port). IPv4 and IPv6 may reach different servers.") }
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Turns amber when a server uses a lot, so it stands out in a long list.
    private var usage: some View {
        let heavyMemory = (l.memory ?? 0) >= 1 << 30, heavyCPU = (l.cpuPercent ?? 0) >= 50
        return HStack(spacing: 3) {
            Text(Format.memory(l.memory)).foregroundStyle(heavyMemory ? Tone.caution.color : Color.secondary).fontWeight(heavyMemory ? .semibold : nil)
            Text("·").foregroundStyle(.secondary)
            Text(Format.cpu(l.cpuPercent)).foregroundStyle(heavyCPU ? Tone.caution.color : Color.secondary).fontWeight(heavyCPU ? .semibold : nil)
        }
        .font(.caption.monospacedDigit()).lineLimit(1).fixedSize().help("Memory and CPU")
    }

    private func warning(_ t: String) -> some View {
        Label(t, systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabel()).font(.caption).foregroundStyle(Tone.caution.color).fixedSize(horizontal: false, vertical: true)
    }

    private func badges(compact: Bool) -> some View {
        HStack(spacing: 4) {
            switch l.kind {
            case .dev, .database:
                if let t = l.origin.tool { Badge(l.origin.label, t.tone, icon: t.icon).help("Started by: \(l.origin.label)") }
                else { Badge("Unknown", .neutral, icon: "questionmark").help("Started by: Unknown") }
            case .docker: Badge("Docker", Tone.accent, icon: "shippingbox.fill")
            case .system, .airplay: Badge("System", .neutral, icon: "gearshape.fill")
            case .session: Badge("Session", .neutral, icon: "person.fill")
            case .app: Badge("App", .neutral, icon: "app.fill")
            }
            if l.kind == .database { Badge("Database", tone, icon: "cylinder.fill") }
            if l.networkReachable { Badge(compact ? nil : "On network", .caution, icon: "wifi").help("Other devices on your network may reach this port") }
            if l.isLongRunning { Badge(compact ? nil : "Over 12 h", .caution, icon: "clock.fill").help("Running for more than 12 hours") }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Format.clean("\(l.process.name) · PID \(l.pid) · started \(Format.start(l.startDate)), up \(Format.uptime(since: l.startDate))"))
            Text("Listens on \(l.addresses.joined(separator: ", "))")
            if let b = l.project?.branch { Text(Format.clean("Branch \(b)")) }
            if let f = l.project?.folder ?? l.folder { Text(Format.clean(Format.path(f))) }
            if let c = l.container { Text(Format.clean("Container image \(c.image)")) }
            Text(Format.clean(l.process.command)).font(.caption.monospaced()).lineLimit(8)
                .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            if !l.canStop, let why = l.whyNotStoppable { Text(why) }
            HStack {
                if l.kind == .dev || l.kind == .docker { Button("Open") { model.openBrowser(l) }.help("Open in browser") }
                if l.kind == .dev || l.kind == .database { Button("Folder") { model.openFolder(l) }.help("Show folder") }
                if l.kind == .dev { Button("Env") { model.showEnv(l) }.help("Open the env file in your editor") }
                Button("Copy port") { model.copy(String(l.port)) }
                if l.kind == .dev { Button("Restart") { model.askRestart(l) }.disabled(model.busy) }
            }
            .buttonStyle(SoftButton(tone: .neutral))
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled).padding(.leading, 74)
    }
}

struct CardView: View {
    let card: Card
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .font(.callout).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tone.color.opacity(0.35)))
    }

    private var tone: Tone {
        switch card {
        case .confirm, .confirmDatabase, .confirmGroup, .force: return .danger
        case .watcher, .leftovers, .problem: return .caution
        case .success: return .good
        case .group(let c): return c.starts == nil ? .danger : .accent
        case .groupProblem: return .caution
        case .working, .progress, .confirmRestart: return Tone.accent
        }
    }
    private var main: SoftButton { SoftButton(tone: .danger, filled: true) }

    private func title(_ s: String) -> some View { Text(Format.clean(s)).font(.headline).fixedSize(horizontal: false, vertical: true) }
    private func text(_ s: String) -> some View { Text(s).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    /// The watcher and everything else that stops with it, apart from the server itself
    private func extras(_ p: StopPlan) -> [String] {
        guard let w = p.watcher else { return [] }
        return w.willStop.filter { $0.identity != p.listener.process.identity }
            .map { "      + \($0.identity == w.process.identity ? w.name : $0.name), PID \($0.pid)" }
    }
    private var cancel: some View { Button("Cancel") { model.card = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral)) }
    private func processes(_ lines: [String]) -> some View {
        SlimScrollView {
            VStack(alignment: .leading, spacing: 3) { ForEach(Array(lines.enumerated()), id: \.offset) { Text(Format.clean($1)).fixedSize(horizontal: false, vertical: true) } }
                .font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: WindowSize.inside(220, around: 240)).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch card {
        case .confirm(let p):
            let l = p.listener
            title(l.kind == .docker ? "Stop container \(l.title)?" : "Kill \(l.title) on port \(l.port)?")
            text(Format.clean([l.process.name + ", PID \(l.pid)", "started \(Format.start(l.startDate))", l.project?.branch.map { "branch \($0)" },
                               (l.project?.folder ?? l.folder).map(Format.path)].compactMap { $0 }.joined(separator: " · ")))
            if !p.otherPorts.isEmpty { text("Also closes " + p.otherPorts.map(String.init).joined(separator: ", ") + ", used by the same process.") }
            if l.kind == .dev, let w = p.watcher {
                Toggle("Also stop \(Format.clean(w.name)), so it can't start again", isOn: $model.includeWatchers)
                if model.includeWatchers {
                    processes(w.willStop.filter { $0.identity != l.process.identity }.map { "PID \($0.pid)  \($0.command)" })
                }
            }
            HStack {
                Spacer(); cancel
                switch l.kind {
                case .docker: Button("Stop container") { model.stop(p, .container) }.buttonStyle(main)
                case .database: Button("Continue") { model.card = .confirmDatabase(p) }.buttonStyle(main)
                default: Button("Kill", role: .destructive) { model.stop(p, p.watcher != nil && model.includeWatchers ? .withWatcher : .term) }.keyboardShortcut(.defaultAction).buttonStyle(main)
                }
            }
        case .confirmDatabase(let p):
            title("\(p.listener.label ?? "This") is a database")
            text("Other projects may be using it and will lose their connection.")
            if let s = p.listener.brewService {
                text("Homebrew runs it as a service and would restart it after a kill. Stopping the service also turns off its start at login. To start it again: brew services start \(s)")
            }
            HStack {
                Spacer(); cancel
                if p.listener.brewService != nil { Button("Stop Homebrew service") { model.stop(p, .brew) }.buttonStyle(main) }
                else { Button("Stop database", role: .destructive) { model.stop(p, .term) }.buttonStyle(main) }
            }
        case .confirmRestart(let p):
            title("Restart \(p.listener.title) on port \(p.listener.port)?")
            text("This stops the server and runs the same command again:")
            processes([p.launch?.command ?? "", "in \(Format.path(p.launch?.folder ?? ""))"])
            HStack { Spacer(); cancel; Button("Restart") { model.restart(p) }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(tone: .accent, filled: true)) }
        case .confirmGroup(let heading, let name, let plans):
            title(heading)
            processes(plans.flatMap { p in
                ["\(([p.listener.port] + p.otherPorts).map(String.init).joined(separator: ", "))  \(p.listener.title)  (\(p.listener.process.name), PID \(p.listener.pid))"]
                    + (model.includeWatchers ? extras(p) : [])
            })
            if plans.contains(where: { $0.watcher != nil }) {
                Toggle("Also stop their watchers, so they can't start again", isOn: $model.includeWatchers)
            }
            if model.rows.contains(where: { $0.kind == .database || $0.kind == .docker }) { text("Databases and Docker containers keep running.") }
            HStack { Spacer(); cancel; Button(plans.count == 1 ? "Stop 1 server" : "Stop \(plans.count) servers", role: .destructive) { model.stopAll(plans, name: name) }.buttonStyle(main) }
        case .group(let c): GroupChangeView(change: c, model: model)
        case .progress(let p): GroupProgressView(progress: p)
        case .groupProblem(let g, let f): GroupProblemView(group: g, failures: f, model: model)
        case .working(let s):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(Format.clean(s)) }
        case .force(let plans):
            title(plans.count == 1 ? "\(plans[0].listener.title) is still running" : "\(plans.count) servers are still running")
            text("No response after 3 seconds. Force Kill ends it at once, and unsaved work in it is lost."
                 + (plans.contains { $0.listener.kind == .database } ? " This is a database, so recent data can be lost." : ""))
            HStack {
                Spacer(); cancel
                Button("Force Kill", role: .destructive) { plans.count == 1 ? model.stop(plans[0], .force) : model.stopAll(plans, name: "remaining servers", force: true) }.buttonStyle(main)
            }
        case .watcher(let message, let w, let port):
            title("Stop \(w.name) too?")
            text(Format.clean(message))
            text("This will stop exactly:")
            processes(w.willStop.map { "PID \($0.pid)  \($0.command)" })
            HStack { Spacer(); Button("Leave it") { model.card = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral)); Button("Stop \(Format.clean(w.name))", role: .destructive) { model.stopWatcher(w, port: port) }.buttonStyle(main) }
        case .leftovers(let list, let other):
            let one = list.count == 1
            title(one ? "Stop the old \(list[0].server.listener.title) first?" : "Stop what is left of \(list.count) servers first?")
            text("Not started yet: part of the old command is still running, and two copies would get in each other's way. This will stop exactly:")
            processes(list.flatMap { $0.process.willStop }.map { "PID \($0.pid)  \($0.command)" })
            if !other.isEmpty { text(Format.clean(other)) }
            HStack { Spacer(); cancel; Button("Stop and start again") { model.startAgain(stopping: list) }.keyboardShortcut(.defaultAction).buttonStyle(main) }
        case .success(let s):
            let lines = s.split(separator: "\n", maxSplits: 1).map(String.init)
            message(lines.first ?? "", "checkmark.circle.fill", details: lines.count > 1 ? lines[1] : nil)
        case .problem(let s):
            if s.count < 600 { message(s, "exclamationmark.triangle.fill") }
            else { SlimScrollView { message(s, "exclamationmark.triangle.fill").padding(.trailing, 12) }.frame(maxHeight: WindowSize.inside(300, around: 60)).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func message(_ first: String, _ icon: String, details rest: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tone.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.clean(first)).fixedSize(horizontal: false, vertical: true)
                if let rest { Text(Format.clean(rest)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
            Button { model.card = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel("Dismiss")
        }
    }
}

/// A scroll view with a thin position marker drawn over its edge. The system's wide scroll bar, which some
/// Macs always show, would take space away from the rows.
struct SlimScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var frame = CGRect.zero

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("slim")) } action: { frame = $0 }
        }
        .scrollIndicators(.never)
        .coordinateSpace(name: "slim")
        .overlay {
            GeometryReader { view in
                let visible = view.size.height, total = frame.height
                if total > visible + 1 {
                    let height = max(28, visible * visible / total)
                    let progress = min(1, max(0, -frame.minY / (total - visible)))
                    Capsule().fill(Color.primary.opacity(0.28)).frame(width: 4, height: height)
                        .offset(x: view.size.width - 7, y: progress * (visible - height))
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Reports whether the menu bar window is on screen, so full scans run only while someone can see them.
struct WindowVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void
    final class Probe: NSView {
        var changed: ((Bool) -> Void)?
        private var token: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            if let token { NotificationCenter.default.removeObserver(token) }
            guard let window else { changed?(false); return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }
        private func report() {
            let on = window?.occlusionState.contains(.visible) == true
            DispatchQueue.main.async { [weak self] in self?.changed?(on) }
        }
    }
    func makeNSView(context: Context) -> Probe { let v = Probe(); v.changed = changed; return v }
    func updateNSView(_ v: Probe, context: Context) { v.changed = changed }
}
