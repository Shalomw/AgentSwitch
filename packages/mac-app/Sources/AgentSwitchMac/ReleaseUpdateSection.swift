import AgentSwitchMacCore
import SwiftUI

/// Settings › General › App Updates (user #638: 在设置里加上安装更新的功能): a newer local build waiting in `build/next`,
/// installed as the menu bar does; and the newest GitHub release, checked, downloaded and verified by this Mac's
/// service (the flow a remote node's update sheet uses), installed only after the user confirms.
struct ReleaseUpdateSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.interfaceLook) private var look
    @State private var state: NodeReleaseUpdate?
    @State private var busy = false
    @State private var problem: String?
    @State private var checkedAt: Date?
    @State private var confirm = false

    private var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? model.runtimeVersions["daemon"] ?? "Unknown"
    }

    private var downloading: Bool { state?.phase == "downloading" }
    private var installing: Bool { state?.phase == "installing" || model.updating }

    var body: some View {
        Section {
            LabeledContent("AgentSwitch", value: current)
            if let built = model.stagedUpdate {
                LabeledContent("New Build") {
                    HStack(spacing: 8) {
                        Text(TimeText.build(built)).foregroundStyle(.secondary)
                        Button("Install…") { model.askToInstallUpdate(built) }.disabled(installing)
                    }
                }
            }
            if let available = state?.available { LabeledContent("Available", value: available) }
            HStack {
                Button(busy && state?.phase != "ready" ? "Checking…" : "Check for Updates") { run("check") }
                    .disabled(busy || downloading || installing)
                if let version = state?.available, state?.supported == true, !["ready", "installing"].contains(state?.phase ?? "") {
                    Button(downloading ? "Downloading…" : "Download") { run("prepare", version: version) }
                        .disabled(busy || downloading || installing)
                }
                if state?.phase == "ready", state?.staged != nil {
                    if look.isClassic {
                        Button("Install \(state?.staged ?? "")…") { confirm = true }.disabled(busy || installing)
                    } else {
                        Button("Install \(state?.staged ?? "")…") { confirm = true }
                            .buttonStyle(PixelSettingsButtonStyle(prominent: true))
                            .disabled(busy || installing)
                    }
                }
                PixelSettingsLink(title: "View Releases…", destination: ReleaseCheck.releasesURL)
            }
            if let line { Text(line.text).foregroundStyle(line.bad ? Color.red : Color.secondary) }
            if let checkedAt, problem == nil { Text("检查于 " + checkedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
        } header: {
            SectionLabel("App Updates")
        }
        .confirmationDialog("安装 AgentSwitch \(state?.staged ?? "")？", isPresented: $confirm) {
            Button("Install & Restart") { run("install", version: state?.staged) }
        } message: {
            Text("AgentSwitch 将退出并换成新版本，正在运行的任务会中断，新版本 \(AppUpdate.healthWait) 秒内未启动时，自动恢复当前版本，macOS 请求文件夹访问权限时，请选择允许")
        }
        .task {
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                if downloading { await refresh() }
            }
        }
    }

    /// One line under the buttons: what the service is doing, what it found, or what went wrong.
    private var line: (text: String, bad: Bool)? {
        if let problem { return (problem, true) }
        guard let state else { return nil }
        if let error = state.error { return (error, true) }
        if state.phase == "checked", !state.supported, let reason = state.reason { return (reason, true) }
        switch state.phase {
        case "downloading": return ("正在下载并校验安装包…", false)
        case "ready": return ("安装包 \(state.staged ?? "") 已校验，等待确认安装", false)
        case "installing": return ("正在安装，AgentSwitch 稍后会重新启动…", false)
        case "checked": return (state.available.map { "有新版本 \($0)" } ?? "当前已是最新版本", false)
        default: break
        }
        if let last = state.last, !last.ok { return (last.reverted ? "上次更新到 \(last.version) 失败，已恢复原版本" : "上次更新到 \(last.version) 失败", true) }
        return nil
    }

    private func refresh() async {
        do { state = try await model.client.nodeReleaseUpdate() } catch { /* the service is not up yet: the buttons say what they can */ }
    }

    private func run(_ action: String, version: String? = nil) {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                state = try await model.client.nodeReleaseUpdate(action, version: version)
                if action == "check" { checkedAt = Date() }
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
