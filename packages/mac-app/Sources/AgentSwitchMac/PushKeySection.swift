import AgentSwitchMacCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › General › Push Notifications (user #1416 #1421): the Apple push key this Mac's service signs the iPhone's
/// pushes with. The service keeps it in its vault (`/push/key`, this Mac's own service only); the app reads the `.p8`
/// only when Import is pressed, hands it over and keeps nothing. Imported, the page shows the IDs, never the key.
struct PushKeySection: View {
    @Environment(AppModel.self) private var model
    @State private var state: PushKeyState?
    @State private var unsupported = false
    @State private var keyId = ""
    @State private var teamId = ""
    /// Only where the file is: it is read when Import is pressed.
    @State private var file: URL?
    @State private var busy = false
    @State private var problem: String?
    @State private var confirmRemove = false
    /// Each look at the service; an answer of an older one is dropped.
    @State private var round = 0
    /// Made-up state for the design preview; the service is not asked then.
    private let staged: Bool

    init() { staged = false }

    /// The design preview's: a key imported, or the form filled in part.
    init(staged state: PushKeyState, keyId: String = "", file: String? = nil, problem: String? = nil) {
        staged = true
        _state = State(initialValue: state)
        _keyId = State(initialValue: keyId)
        _file = State(initialValue: file.map { URL(fileURLWithPath: "/Users/you/Downloads/\($0)") })
        _problem = State(initialValue: problem)
    }

    var body: some View {
        Section {
            if unsupported {
                Text("内置服务版本较旧，不支持此设置。").foregroundStyle(.secondary)
            } else if let state, state.imported {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        StatusDot(level: .ok)
                        Text("Imported").foregroundStyle(.secondary)
                    }
                }
                if let id = state.keyId { LabeledContent("Key ID") { Text(id).monospaced().foregroundStyle(.secondary).textSelection(.enabled) } }
                if let id = state.teamId { LabeledContent("Team ID") { Text(id).monospaced().foregroundStyle(.secondary).textSelection(.enabled) } }
                if let at = state.importedAt { LabeledContent("Import Date", value: at.formatted(date: .abbreviated, time: .shortened)) }
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Remove…") { confirmRemove = true }.disabled(busy)
                }
            } else if state != nil {
                LabeledContent("Key File") {
                    HStack(spacing: 8) {
                        Text(file?.lastPathComponent ?? "None").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { choose() }.disabled(busy)
                    }
                }
                TextField("Key ID", text: $keyId, prompt: Text("10 位字母或数字"))
                TextField("Team ID", text: $teamId, prompt: Text("10 位字母或数字"))
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Import") { importKey() }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || PushKeyForm.problem(keyId: keyId, teamId: teamId, file: file) != nil)
                }
            } else {
                Text(model.daemonReady ? "Loading" : "Service Not Ready").foregroundStyle(.secondary)
            }
            if let problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            SectionLabel("Push Notifications")
        } footer: {
            Footer("用于在 iPhone 锁屏的实时活动上更新进度，由这台 Mac 的服务直接推送。密钥在开发者网站 Certificates, IDs & Profiles › Keys 中创建，勾选 Apple Push Notifications service (APNs)，下载 .p8 文件。导入后密钥加密保存在服务中，本页只显示 Key ID 和 Team ID，应用不保留文件副本。")
        }
        .confirmationDialog("移除推送密钥？", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { remove() }
        } message: {
            Text("移除后 iPhone 的实时活动将无法在后台更新，需要时可重新导入。")
        }
        .task(id: model.daemonReady) { await refresh() }
    }

    private func refresh() async {
        guard !staged, model.daemonReady else { return }
        round += 1
        let mine = round
        do {
            let answer = try await model.client.pushKey()
            guard mine == round else { return }
            state = answer
            unsupported = false
            problem = nil
        } catch DaemonError.notSupported {
            guard mine == round else { return }
            unsupported = true
        } catch {
            guard mine == round else { return }
            problem = Self.said(error)
        }
    }

    /// A refusal in the service's own words (a 400 says why the key was not taken).
    private static func said(_ error: Error) -> String { (error as? DaemonError)?.reason ?? error.localizedDescription }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "p8") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        panel.message = "选择从开发者网站下载的 .p8 推送密钥"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        problem = nil
        if keyId.isEmpty, let id = PushKeyForm.keyID(fromFileName: url.lastPathComponent) { keyId = id }
    }

    private func importKey() {
        guard let file, PushKeyForm.problem(keyId: keyId, teamId: teamId, file: file) == nil else { return }
        busy = true
        problem = nil
        let keyId = PushKeyForm.normalized(keyId), teamId = PushKeyForm.normalized(teamId)
        let client = model.client
        Task {
            defer { busy = false }
            do {
                // Read now and handed over; nothing of it stays in the form.
                let key = try PushKeyForm.read(file)
                try await client.importPushKey(PushKeyImport(keyId: keyId, teamId: teamId, key: key))
                self.file = nil
                self.keyId = ""
                self.teamId = ""
                await refresh()
            } catch {
                problem = Self.said(error)
            }
        }
    }

    private func remove() {
        busy = true
        problem = nil
        let client = model.client
        Task {
            defer { busy = false }
            do {
                try await client.removePushKey()
                await refresh()
            } catch {
                problem = Self.said(error)
            }
        }
    }
}

@MainActor enum PushKeyPreview {
    static func render(model: AppModel, into directory: URL) async throws {
        let imported = PushKeyState(imported: true, keyId: "ABC123DEFG", teamId: "TEAM123456", importedAt: Date(timeIntervalSince1970: 1_797_236_000))
        let scenes: [(String, PushKeySection)] = [
            ("push-empty", PushKeySection(staged: PushKeyState(imported: false))),
            ("push-chosen", PushKeySection(staged: PushKeyState(imported: false), keyId: "ABC123DEFG", file: "AuthKey_ABC123DEFG.p8")),
            ("push-refused", PushKeySection(staged: PushKeyState(imported: false), keyId: "ABC123DEFG", file: "AuthKey_ABC123DEFG.p8", problem: "所选文件不是 .p8 密钥。")),
            ("push-imported", PushKeySection(staged: imported)),
        ]
        for (name, section) in scenes {
            for (suffix, appearance) in [("", NSAppearance(named: .darkAqua)), ("-light", NSAppearance(named: .aqua))] {
                try await DesignPreview.renderSheet(Form { section }.formStyle(.grouped).frame(width: 640), model: model, appearance: appearance,
                                                    to: directory.appendingPathComponent("\(name)\(suffix).png"))
            }
        }
    }
}
