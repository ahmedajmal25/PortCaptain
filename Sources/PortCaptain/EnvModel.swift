import AppKit
import PortCore
import SwiftUI

/// The env files of a group or of one project, to pick from
struct EnvPanel {
    struct Project: Identifiable {
        let id: String
        let port: Int, name: String, root: String, files: [EnvFile]
        var real: [EnvFile] { files.filter { !$0.isExample } }
    }
    let title: String
    let projects: [Project]
    var showExamples = false
}

/// Opens a project with one of its files. The paths go straight to the editor's own command, without a shell.
struct Editor {
    let name: String, tool: String
    private static let known = [("com.microsoft.VSCode", "VS Code", "code"), ("com.microsoft.VSCodeInsiders", "VS Code Insiders", "code"), ("com.todesktop.230313mzl4w4u92", "Cursor", "cursor")]

    static func find() -> Editor? {
        for (id, name, command) in known {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let tool = app.path + "/Contents/Resources/app/bin/" + command
            if FileManager.default.isExecutableFile(atPath: tool) { return Editor(name: name, tool: tool) }
        }
        return nil
    }
    /// The folder first: its window is used again if it is open already.
    static func arguments(folder: String, file: String) -> [String] { [folder, file] }

    /// - Returns: the name of the program that opened it
    static func open(folder: String, file: String) throws -> String {
        guard let e = find() else {
            let r = try Exec.run("/usr/bin/open", ["-t", file])
            guard r.status == 0 else { throw StopError.failed("No editor could open the file.") }
            return "your text editor"
        }
        let r = try Exec.run(e.tool, arguments(folder: folder, file: file), timeout: 20)
        guard r.status == 0 || r.timedOut else { throw StopError.failed("\(e.name) could not open the file.") }
        return e.name
    }
}

extension AppModel {
    func showEnv(_ g: ServerGroup) {
        loadEnv(g.name, g.servers.map { ($0.port, $0.name, $0.folder) }, direct: false)
    }
    /// One file opens at once; with several there is a choice.
    func showEnv(_ l: Listener) {
        guard let folder = l.project?.folder ?? l.folder else { return }
        loadEnv(l.shortTitle, [(l.port, l.shortTitle, folder)], direct: true)
    }

    private func loadEnv(_ title: String, _ list: [(port: Int, name: String, folder: String)], direct: Bool) {
        Task {
            let found = await background(workQueue) { () -> [EnvPanel.Project] in
                list.map { s in
                    let root = ProjectDetector().detect(folder: s.folder)?.root ?? s.folder
                    return EnvPanel.Project(id: "\(s.port) \(s.folder)", port: s.port, name: s.name, root: root, files: EnvFile.list(s.folder, root: root))
                }
            }
            guard case .success(let projects) = found else { return }
            if direct, let p = projects.first, p.real.count == 1 { openEnv(p.real[0], of: p); return }
            card = nil
            envPanel = EnvPanel(title: title, projects: projects)
        }
    }

    func openEnv(_ f: EnvFile, of p: EnvPanel.Project) {
        guard FileManager.default.fileExists(atPath: f.path) else { card = .problem("\(f.name) no longer exists."); return }
        let open = openInEditor
        show(toast: "Opening \(f.name)", ok: true)
        Task {
            switch await background(workQueue, { try open(p.root, f.path) }) {
            case .success(let editor): show(toast: editor == "VS Code" || editor == "Cursor" ? "In \(editor)" : "Opened", ok: true)
            case .failure(let e): card = .problem(e.localizedDescription)
            }
        }
    }
}

/// Takes the place of the list, like the group editor.
struct EnvPanelView: View {
    @ObservedObject var model: AppModel
    let panel: EnvPanel
    let room: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Format.clean("Env files of \(panel.title)")).font(.headline).lineLimit(1)
            SlimScrollView {
                VStack(spacing: 4) { ForEach(panel.projects) { row($0) } }.padding(.trailing, panel.projects.count > 8 ? 12 : 0)
            }
            .frame(maxHeight: max(60, room - 140)).fixedSize(horizontal: false, vertical: true)
            Text("Most servers read these files only when they start. Restart a server after a change.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if panel.projects.contains(where: { $0.files.contains(where: \.isExample) }) {
                    Toggle("Show examples", isOn: Binding(get: { panel.showExamples }, set: { model.envPanel?.showExamples = $0 })).toggleStyle(.checkbox)
                }
                Spacer()
                Button("Close") { model.envPanel = nil }.keyboardShortcut(.cancelAction).buttonStyle(SoftButton(tone: .neutral))
            }
        }
        .font(.callout).padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    private func row(_ p: EnvPanel.Project) -> some View {
        let files = panel.showExamples ? p.files : p.real
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(String(p.port)).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(Tone.accent.color).frame(width: 44, alignment: .leading)
            Text(Format.clean(p.name)).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(Format.path(p.root))
            Spacer(minLength: 6)
            if files.isEmpty { Text("No env file").font(.caption).foregroundStyle(.secondary).padding(.vertical, 4) }
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(files) { f in
                    // A repository's own file, next to that of the package in it
                    let twice = files.contains { $0.name == f.name && $0.path != f.path } && (f.path as NSString).deletingLastPathComponent == p.root
                    Button { model.openEnv(f, of: p) } label: {
                        Label(Format.clean(twice ? "\(f.name) (repository)" : f.name), systemImage: "doc.text").labelStyle(TightLabel()).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(SoftButton(tone: f.isExample ? .neutral : .accent)).help("Open \(Format.path(f.path))\nChanged \(Format.start(f.modified))")
                }
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 6).background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
    }
}
