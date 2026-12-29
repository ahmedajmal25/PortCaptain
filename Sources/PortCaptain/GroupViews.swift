import PortCore
import SwiftUI

/// The saved groups, in their own tab
struct GroupsView: View {
    @ObservedObject var model: AppModel
    let maxHeight: CGFloat
    var body: some View {
        if model.serverGroups.isEmpty {
            Notice(icon: "square.stack.3d.up", title: "No groups yet", text: "Save projects that belong together, then start, stop or switch them with one click.") {
                Button("New group") { model.newGroup() }.buttonStyle(SoftButton(tone: .accent)).disabled(model.busy)
            }
            .padding(.top, model.card == nil ? 65 : 0)
        } else {
            SlimScrollView {
                VStack(spacing: 6) { ForEach(model.serverGroups) { SavedGroupRow(group: $0, model: model) } }.padding(.horizontal, 10).padding(.bottom, 10)
            }
            .frame(maxHeight: maxHeight).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SavedGroupRow: View {
    let group: ServerGroup
    @ObservedObject var model: AppModel
    var body: some View {
        let open = !model.collapsed.contains(group.id)
        VStack(alignment: .leading, spacing: 8) {
            title(open)
            if open {
                VStack(spacing: 4) { ForEach(group.servers) { line($0) } }
                    .padding(.leading, 19)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
    }

    /// One server: running or not, port, name and branch
    private func line(_ s: GroupServer) -> some View {
        let up = model.running(s) != nil
        return HStack(spacing: 8) {
            Text(String(s.port)).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(up ? AnyShapeStyle(Tone.accent.color) : AnyShapeStyle(.secondary)).frame(width: 40, alignment: .leading)
            Text(Format.clean(s.name)).font(.callout).lineLimit(1).truncationMode(.middle).help(Format.path(s.folder)).layoutPriority(1)
            if up { Circle().fill(Tone.good.color).frame(width: 6, height: 6).help("Running") }
            Spacer(minLength: 6)
            switch model.checkouts[s.folder] {
            case .branch(let b): BranchLabel(branch: b).foregroundStyle(.secondary)
            case .unknown: Text("Branch unknown").font(.caption).foregroundStyle(.tertiary).fixedSize().help("This folder isn't in Git, or its branch can't be read")
            case .folderMissing: Text("Folder not found").font(.caption).foregroundStyle(Tone.caution.color).fixedSize()
            case nil: EmptyView()
            }
        }
        .accessibilityElement(children: .combine).accessibilityValue(up ? "Running" : "Not running")
    }

    private func title(_ open: Bool) -> some View {
        let state = model.state(group)
        return HStack(spacing: 8) {
            dot(state).frame(width: 9, height: 9).padding(.trailing, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(Format.clean(group.name)).font(.headline).lineLimit(1)
                let detail = Text(Format.clean(model.detail(group))), branch = open ? nil : model.branches(group)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { detail; if let branch { BranchLabel(branch: branch) } }
                    VStack(alignment: .leading, spacing: 1) { detail.help(Format.clean(model.detail(group))); if let branch { BranchLabel(branch: branch) } }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Group {
                let switchable = model.others(group).contains(where: model.isActive)
                switch state {
                case .running: stop
                case .partly:
                    Button("Start missing") { model.start(group) }.buttonStyle(SoftButton(tone: .good)).help("Starts the servers of this group that aren't running")
                    stop
                case .stopped:
                    Button("Start") { model.start(group) }.buttonStyle(SoftButton(tone: .good, quiet: switchable)).help(switchable ? "Starts this group and leaves the others running" : "Starts this group")
                    if switchable { Button("Switch") { model.askSwitch(to: group) }.buttonStyle(SoftButton(tone: .accent)).help("Stops the other groups, then starts this one") }
                case .busy: EmptyView()
                }
            }
            .disabled(model.busy).fixedSize()
            Button("Env") { model.showEnv(group) }.buttonStyle(SoftButton(tone: .neutral, quiet: true)).fixedSize().help("Open an env file of this group in your editor. Nothing is started or stopped.")
            Button { model.edit(group) } label: { Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)).frame(width: 12, height: 16) }
                .buttonStyle(SoftButton(tone: .neutral, quiet: true)).fixedSize().disabled(model.busy).help("Edit group").accessibilityLabel("Edit \(group.name)")
            Button { if open { model.collapsed.insert(group.id) } else { model.collapsed.remove(group.id) } } label: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 14, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(open ? "Hide servers" : "Show servers").accessibilityLabel("Servers of \(group.name)")
        }
    }
    private var stop: some View { Button("Stop") { model.askStop(group) }.buttonStyle(SoftButton(tone: .danger, quiet: true)) }
    @ViewBuilder private func dot(_ s: GroupState) -> some View {
        switch s {
        case .running: Circle().fill(Tone.good.color)
        case .partly: Circle().fill(Tone.caution.color)
        case .stopped: Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.5)
        case .busy: ProgressView().controlSize(.mini)
        }
    }
}

/// Port and name of one server, with a mark for how far it is
struct ServerLine: View {
    let server: GroupServer
    var step: GroupProgress.Step?
    var stopping = false
    var body: some View {
        HStack(spacing: 8) {
            if let step { mark(step).frame(width: 14) }
            Text(String(server.port)).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Tone.accent.color).frame(width: 40, alignment: .leading)
            Text(Format.clean(server.name)).lineLimit(1).truncationMode(.middle).help(Format.path(server.folder))
            Spacer(minLength: 4)
            if let step { Text(word(step)).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private func mark(_ s: GroupProgress.Step) -> some View {
        switch s {
        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
        case .busy: ProgressView().controlSize(.mini)
        case .ready: Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.good.color)
        case .kept: Image(systemName: "equal.circle.fill").foregroundStyle(Tone.accent.color)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.caution.color)
        }
    }
    private func word(_ s: GroupProgress.Step) -> String {
        switch s {
        case .waiting: return "waiting"
        case .busy: return stopping ? "stopping" : "starting"
        case .ready: return stopping ? "stopped" : "ready"
        case .kept: return "already running"
        case .failed: return "problem"
        }
    }
}

struct GroupChangeView: View {
    let change: GroupChange
    @ObservedObject var model: AppModel
    var body: some View {
        let stops = change.stops.map(\.server) + change.unopened, froms = Set(change.stops.map(\.from)).sorted()
        let blocked = change.blocked.map(\.server.id), starts = (change.starts ?? []).filter { !blocked.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            Text(Format.clean(change.starts == nil ? "Stop \(change.group.name)?" : froms.count == 1 ? "Switch from \(froms[0]) to \(change.group.name)?" : "Switch to \(change.group.name)?"))
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            SlimScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    // First, so they are seen without scrolling
                    ForEach(change.blocked, id: \.server.id) { b in
                        Label(Format.clean("\(b.server.name) can't start: port \(b.server.port) is used by \(b.owner), which stays on."), systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(TightLabel()).foregroundStyle(Tone.caution.color).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        column("Stops", stops, .danger, from: froms.count > 1 ? change.stops : [])
                        if change.starts != nil { Divider(); column("Starts", starts, .good, from: []) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxHeight: WindowSize.inside(340, around: 180)).fixedSize(horizontal: false, vertical: true)
            Text(Format.clean(stays)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.card = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral))
                Button(change.starts == nil ? "Stop \(stops.count) server\(stops.count == 1 ? "" : "s")" : "Switch to \(Format.clean(change.group.name))") { model.run(change) }
                    .keyboardShortcut(.defaultAction).buttonStyle(SoftButton(tone: change.starts == nil ? .danger : .accent, filled: true))
            }
        }
    }
    private var stays: String {
        let kept = change.kept.map { "\($0.name) (\($0.port))" }
        let text = kept.isEmpty ? "" : "Keeps running: \(kept.joined(separator: ", ")), because \(change.starts == nil ? "another running group has it too" : "\(change.group.name) has it too"). "
        return text + "Databases and servers outside \(change.starts == nil ? "this group" : "these groups") keep running."
    }
    private func column(_ title: String, _ list: [GroupServer], _ tone: Tone, from: [(from: String, server: GroupServer, plan: StopPlan)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(title) \(list.count)").font(.caption.weight(.semibold)).foregroundStyle(tone.color)
            ForEach(list) { s in
                VStack(alignment: .leading, spacing: 0) {
                    ServerLine(server: s)
                    if let f = from.first(where: { $0.server.id == s.id })?.from { Text(Format.clean(f)).font(.caption).foregroundStyle(.secondary).padding(.leading, 48) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GroupProgressView: View {
    let progress: GroupProgress
    var body: some View {
        let stopping = progress.title.hasPrefix("Stopping") || progress.text.hasPrefix("Stopping")
        let done = progress.lines.filter { $0.step == .ready || $0.step == .kept }.count
        VStack(alignment: .leading, spacing: 8) {
            Text(Format.clean(progress.title)).font(.headline)
            Text(progress.text.isEmpty ? "\(done) of \(progress.lines.count) ready. The first start can take a minute." : progress.text).foregroundStyle(.secondary)
            SlimScrollView { VStack(spacing: 5) { ForEach(progress.lines, id: \.server.id) { ServerLine(server: $0.server, step: $0.step, stopping: stopping) } } }
                .frame(maxHeight: WindowSize.inside(300, around: 140)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct GroupProblemView: View {
    let group: ServerGroup, failures: [GroupFailure]
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tone.caution.color)
                Text(Format.clean("\(model.running(group).count) of \(group.servers.count) \(group.name) servers are running")).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            SlimScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(failures, id: \.server.id) { f in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(Format.clean("\(f.server.name) (\(f.server.port))")).fontWeight(.medium)
                                Spacer()
                                if !f.output.isEmpty { Button("Open log") { model.openLog(f.server) }.buttonStyle(SoftButton(tone: .neutral)) }
                            }
                            Text(Format.clean(f.text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if !f.output.isEmpty {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(Array(f.output.split(separator: "\n").enumerated()), id: \.offset) { Text(Format.clean(String($1))).fixedSize(horizontal: false, vertical: true) }
                                }
                                .font(.caption.monospaced()).textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: WindowSize.inside(300, around: 140)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Close") { model.card = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral))
                Button("Try again") { model.start(group) }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(tone: .accent, filled: true))
            }
        }
    }
}

/// Making or changing a group. Takes the place of the list.
struct GroupEditor: View {
    @ObservedObject var model: AppModel
    @Binding var draft: GroupDraft
    let room: CGFloat
    /// An error or the delete question takes some of the space.
    private var extra: CGFloat { (draft.error == nil ? 0 : 50) + (draft.confirmDelete ? 10 : 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(draft.original == nil ? "New group" : "Edit group").font(.headline)
                Spacer()
                TextField("Name, such as Shop", text: $draft.name).textFieldStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4).frame(width: 170)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6)).accessibilityLabel("Group name")
            }
            if draft.picking { picker } else { details }
            if let e = draft.error {
                Label(Format.clean(e), systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabel()).foregroundStyle(Tone.caution.color).fixedSize(horizontal: false, vertical: true)
            }
            if draft.confirmDelete {
                HStack {
                    Text("Delete this group? Its servers and folders stay.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Keep") { draft.confirmDelete = false }.buttonStyle(SoftButton(tone: .neutral))
                    Button("Delete") { model.deleteDraft() }.buttonStyle(SoftButton(tone: .danger, filled: true))
                }
            } else {
                HStack {
                    if draft.picking { Text("\(draft.servers.count) selected").font(.caption).foregroundStyle(.secondary) }
                    else {
                        Button("Add projects…") { model.pickMore() }.buttonStyle(SoftButton(tone: .neutral))
                        if draft.original != nil { Button("Delete group") { draft.confirmDelete = true }.buttonStyle(SoftButton(tone: .danger, quiet: true)) }
                    }
                    Spacer()
                    Button("Cancel") { model.draft = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral))
                    if draft.picking { Button("Next") { draft.picking = false }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(tone: .accent, filled: true)).disabled(draft.servers.isEmpty) }
                    else { Button("Save group") { model.saveDraft() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(tone: .accent, filled: true)) }
                }
            }
        }
        .font(.callout).padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    @ViewBuilder private var picker: some View {
        HStack(spacing: 6) {
            let n = model.devServers.count
            if n > 0 { Button("Use the \(n) running server\(n == 1 ? "" : "s")") { model.useRunning() }.buttonStyle(SoftButton(tone: .neutral)) }
            Button(draft.root == nil ? "Choose a folder…" : "Other folder…") { model.chooseFolder() }.buttonStyle(SoftButton(tone: .neutral))
        }
        if let root = draft.root {
            Text("Projects in \(Format.path(root))").font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if draft.projects.isEmpty { Text("No projects with a start script found here.").foregroundStyle(.secondary) }
            SlimScrollView {
                VStack(spacing: 6) { ForEach(draft.projects) { p in PickRow(project: p, chosen: draft.servers.first { $0.folder == p.folder }) { model.toggle(p) } } }.padding(.trailing, 12)
            }
            .frame(maxHeight: max(60, min(380, room - 190 - extra - (elsewhere.isEmpty ? 0 : 90)))).fixedSize(horizontal: false, vertical: true)
        }
        // Chosen from somewhere else
        if !elsewhere.isEmpty {
            SlimScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(elsewhere) { s in
                        Label(Format.clean("Also: \(Format.path(s.folder))"), systemImage: "checkmark").labelStyle(TightLabel()).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
            }
            .frame(maxHeight: 80).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var elsewhere: [GroupDraft.Server] { draft.servers.filter { s in !draft.projects.contains { $0.folder == s.folder } } }

    private var details: some View {
        SlimScrollView {
            VStack(spacing: 4) { ForEach($draft.servers) { $s in EditRow(server: $s, open: draft.open == s.id, toggle: { draft.open = draft.open == s.id ? nil : s.id }, remove: { let id = s.id; draft.servers.removeAll { $0.id == id } }) } }
                .padding(.trailing, 10)
        }
        .frame(maxHeight: max(60, min(460, room - 130 - extra))).fixedSize(horizontal: false, vertical: true)
    }
}

private struct PickRow: View {
    let project: ProjectSuggestion, chosen: GroupDraft.Server?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: chosen == nil ? "square" : "checkmark.square.fill").foregroundStyle(chosen == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Tone.accent.color))
                Text(Format.clean(project.folderName)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let n = chosen?.note { Text(Format.clean(n)).font(.caption).foregroundStyle(Tone.caution.color).fixedSize() }
                Text(chosen?.port ?? project.port.map(String.init) ?? "–").font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(chosen == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Tone.accent.color)).frame(width: 44, alignment: .trailing)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(chosen == nil ? [] : .isSelected)
        .help("\(Format.path(project.folder))\n\(project.command)" + (project.source.map { "\nPort from \($0)" } ?? "\nNo port found, enter it in the next step"))
    }
}

private struct EditRow: View {
    @Binding var server: GroupDraft.Server
    let open: Bool
    let toggle: () -> Void, remove: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                field("Port", $server.port).font(.callout.weight(.medium).monospacedDigit()).multilineTextAlignment(.center).frame(width: 52)
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(Format.clean(server.name)).fontWeight(.medium).lineLimit(1)
                            Text(Format.clean((server.folder as NSString).lastPathComponent)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        }
                        Spacer(minLength: 4)
                        if !open { Text(Format.clean(server.command)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 130, alignment: .trailing) }
                        Image(systemName: "chevron.right").rotationEffect(.degrees(open ? 90 : 0)).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(open ? "Hides details" : "Shows details")
            }
            if let n = server.note { Text(Format.clean(n)).font(.caption).foregroundStyle(Tone.caution.color) }
            if open {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow { label("Name"); field("Name", $server.name) }
                    GridRow { label("Command"); field("npm run dev", $server.command).font(.caption.monospaced()) }
                    GridRow { label("Settings"); field("NAME=value, if it needs any", $server.settings).font(.caption.monospaced()) }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text("Runs in \(Format.path(server.folder)). The port is passed on as PORT.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Remove", action: remove).buttonStyle(SoftButton(tone: .danger, quiet: true))
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6).background(Color.primary.opacity(open ? 0.05 : 0.025), in: RoundedRectangle(cornerRadius: 8))
    }
    private func label(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary) }
    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text).textFieldStyle(.plain).padding(.horizontal, 6).padding(.vertical, 3).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
    }
}
