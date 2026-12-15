import AgentSwitchMacCore
import SwiftUI

// The room's work (docs/chatroom-v0.md §9): the task list — who does what, and how far it is — and the shared folder,
// where members hand each other what is longer than a message. Members write both with their tools; the user here.

// MARK: - the task list

/// The topics with a status as a board (user #633; #837: no tasks, only topics): a column for each state, a card for
/// each — a card opens it at the side; dragged to another column, its state changes; its menu, whose it is.
struct RoomTasksSheet: View {
    /// What the user is called on this page's node (audit #1069).
    @Environment(\.youWord) var youWord
    @Bindable var model: RoomsModel
    @State private var title = ""
    @State private var owner: String?
    @State private var over: RoomTask.State?
    @Environment(\.interfaceLook) private var look

    private var room: Room? { model.room }
    private static let columns: [RoomTask.State] = [.todo, .doing, .blocked, .done]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Board").mono(look.isClassic ? 14 : 12.5, weight: .semibold).foregroundStyle(Look.ink)
                Text("带状态的话题，按状态排").font(.system(size: 12)).foregroundStyle(Look.faint)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(look.isClassic ? Color.clear : Look.raised)
            HairRule(color: Look.line)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    RoomField(prompt: "新话题：要做的事", text: $title, submit: add)
                    ownerMenu(owner) { owner = $0 }
                    Button(action: add) { BracketLabel(word: "Add", key: "↩") }.buttonStyle(BracketButtonStyle(role: .primary))
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let room {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(Self.columns, id: \.self) { state in column(state, in: room) }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            HairRule(color: Look.line)
            HStack(spacing: 10) {
                if let problem = model.problem { Text(problem).font(.system(size: 12)).foregroundStyle(Color.failed).lineLimit(2) }
                Spacer()
                Button { model.sheet = nil } label: { BracketLabel(word: "Close", key: "esc") }.buttonStyle(BracketButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 860)
        .roomFloat()
    }

    private func add() {
        let text = title.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        model.addTask(text, detail: "", owner: owner)
        title = ""
    }

    private func column(_ state: RoomTask.State, in room: Room) -> some View {
        let mine = room.tasks(state)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RoomTaskStateChip(state: state.rawValue)
                Text("\(mine.count)").font(.system(size: 11.5)).foregroundStyle(Look.faint)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(mine) { task in card(task, in: room) }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: 400, alignment: .top)
        .background(RoundedRectangle(cornerRadius: look.isClassic ? 10 : 0, style: .continuous).fill(Look.raised.opacity(over == state ? 1 : 0.6)))
        .overlay(RoundedRectangle(cornerRadius: look.isClassic ? 10 : 0, style: .continuous).strokeBorder(over == state ? Color.signal.opacity(0.6) : .clear, lineWidth: 1))
        .dropDestination(for: String.self) { items, _ in
            for item in items { if let n = Int(item), room.tasks.first(where: { $0.n == n })?.state != state { model.setTask(n, state: state) } }
            return true
        } isTargeted: { over = $0 ? state : (over == state ? nil : over) }
    }

    private func card(_ task: RoomTask, in room: Room) -> some View {
        let info = task.topic.flatMap { room.topics[$0] }
        let waits = room.waits(task)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(task.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(task.state == .done ? Look.faint : Look.ink)
                    .strikethrough(task.state == .done, color: Look.faint).lineLimit(3)
            }
            if let note = task.note {
                Text(note).font(.system(size: 11)).foregroundStyle(task.state == .blocked ? Color.waiting : Look.ink2).lineLimit(3)
            }
            HStack(spacing: 5) {
                if let owner = task.owner {
                    RoomFaceView(seat: room.seat(owner), side: 16, cell: 2.4)
                    Text(owner == Room.you ? youWord : "@" + owner).font(.system(size: 11)).foregroundStyle(Look.ink2).lineLimit(1)
                } else {
                    Text("没人负责").font(.system(size: 11)).foregroundStyle(Look.faint)
                }
                Spacer(minLength: 2)
                if let info {
                    Image(systemName: "bubble.left").font(.system(size: 9.5)).foregroundStyle(Look.faint)
                    Text("\(info.replies)").font(.system(size: 11)).foregroundStyle(Look.faint)
                    if info.unseen { Circle().fill(Color.signal).frame(width: 6, height: 6) }
                }
            }
            if task.updatedAt > 0 {
                Text(TimeText.moment(Date(timeIntervalSince1970: Double(task.updatedAt) / 1000))).font(.system(size: 10.5)).foregroundStyle(Look.faint)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).fill(Look.panel))
        .overlay(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { open(task) }
        .help(task.topic == nil ? task.title : "打开这个话题")
        .draggable(String(task.n))
        .contextMenu {
            if task.topic != nil { Button("Open Topic") { open(task) } }
            Menu("State") {
                ForEach(Self.columns, id: \.self) { state in
                    Button(RoomTaskStateChip.word(state.rawValue)) { model.setTask(task.n, state: state) }.disabled(task.state == state)
                }
            }
            Menu("Owner") {
                Button("Nobody") { model.setTask(task.n, owner: nil) }
                Divider()
                Button(youWord) { model.setTask(task.n, owner: Room.you) }
                ForEach(room.sessions, id: \.handle) { seat in Button("@\(seat.handle)") { model.setTask(task.n, owner: seat.handle) } }
            }
            Divider()
            Button("Remove Status") { model.deleteTask(task.n) }
        }
    }

    /// Its talk, at the side of the room: the board goes.
    private func open(_ task: RoomTask) {
        guard let topic = task.topic else { return }
        model.sheet = nil
        model.openTopic = topic
    }

    /// Whose a task is: a member of the room, or nobody.
    private func ownerMenu(_ owner: String?, set: @escaping (String?) -> Void) -> some View {
        Menu {
            Button("Nobody") { set(nil) }
            Divider()
            Button(youWord) { set(Room.you) }
            ForEach(room?.sessions ?? [], id: \.handle) { seat in
                Button("@\(seat.handle)") { set(seat.handle) }
            }
        } label: {
            Text(owner.map { $0 == Room.you ? youWord : "@\($0)" } ?? "Nobody").mono(12).foregroundStyle(owner == nil ? Look.faint : Look.ink).lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

// MARK: - the shared folder

struct RoomFilesSheet: View {
    @Bindable var model: RoomsModel
    let home = NSHomeDirectory()
    @Environment(\.interfaceLook) private var look

    private var folder: String? { model.shared?.folder ?? model.room?.folder }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Files").mono(look.isClassic ? 14 : 12.5, weight: .semibold).foregroundStyle(Look.ink)
                if let folder {
                    Text(DisplayPath.short(folder, home: home)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Look.faint)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(folder)
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(look.isClassic ? Color.clear : Look.raised)
            HairRule(color: Look.line)
            VStack(alignment: .leading, spacing: 10) {
                Text("这个房间的共享文件夹。成员把报告、方案、接口说明这类长内容写成文件放在这里，消息里只放路径和一句结论。你也可以直接往里放文件。").font(.system(size: 12)).foregroundStyle(Look.faint).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let shared = model.shared {
                            if shared.files.isEmpty {
                                Text("文件夹是空的。").font(.system(size: 12.5)).foregroundStyle(Look.faint).padding(.vertical, 24).frame(maxWidth: .infinity)
                            }
                            ForEach(shared.files) { file in
                                Button { if let folder { model.onThisMac ? model.preview(file: folder + "/" + file.path) : model.fetch(file: folder + "/" + file.path, as: .open) } } label: {
                                    HStack(spacing: 10) {
                                        Text(file.path).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Look.ink).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 8)
                                        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).mono(11.5).foregroundStyle(Look.faint)
                                        Text(TimeText.moment(file.date)).mono(11.5).foregroundStyle(Look.faint).frame(width: 110, alignment: .trailing)
                                    }
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .contextMenu { Button("Put on Stage") { model.sheet = nil; model.stagePut(.file, path: file.path) } }
                                .buttonStyle(.plain)
                                .help("预览")
                                HairRule(color: Look.line)
                            }
                            if shared.more { Text("还有更多文件没有列出。").font(.system(size: 12)).foregroundStyle(Look.faint).padding(.top, 8) }
                        } else {
                            BrailleSpinner().padding(.vertical, 24).frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: 300)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            HairRule(color: Look.line)
            HStack(spacing: 10) {
                if model.onThisMac { Button { model.revealShared() } label: { BracketLabel(word: "Open Folder") }.buttonStyle(BracketButtonStyle()).disabled(folder == nil) }
                Button { model.loadShared() } label: { BracketLabel(word: "Refresh") }.buttonStyle(BracketButtonStyle())
                Spacer()
                Button { model.sheet = nil } label: { BracketLabel(word: "Close", key: "esc") }.buttonStyle(BracketButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 640)
        .roomFloat()
    }
}

// MARK: - which models admins may use

/// Per profile, the models a session may start a session on (docs/chatroom-v0.md §6.2): the user turns one off, and
/// an admin that asks for it is refused and told the ones it may use. What the user starts is not bound by it.
struct RoomModelsSheet: View {
    @Bindable var model: RoomsModel
    @Environment(\.interfaceLook) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Models for Admins").mono(look.isClassic ? 14 : 12.5, weight: .semibold).foregroundStyle(Look.ink)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(look.isClassic ? Color.clear : Look.raised)
            HairRule(color: Look.line)
            // Beside the models (lead #2291): when a member the safeguard flagged goes back; left out by a service
            // from before it.
            if model.roomSettings != nil || model.settingsProblem != nil {
                RoomSafeguardRewind(model: model)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                HairRule(color: Look.line)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("管理员会话拉起新会话时，每个配置下哪些模型能用。关掉的模型，管理员指定它会被拒绝，并被告知这个配置下能用哪些。只管由会话拉起来的会话；你自己开的不受影响。").font(.system(size: 12)).foregroundStyle(Look.faint).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let all = model.adminModels {
                            ForEach(all.agents.keys.sorted(), id: \.self) { agent in
                                if let of = all.agents[agent], of.profiles.contains(where: { !$0.models(of).isEmpty }) {
                                    Text(HarnessName.display(agent)).mono(12, weight: .semibold).foregroundStyle(Look.ink).padding(.top, 12).padding(.bottom, 4)
                                    ForEach(of.profiles) { profile in
                                        RoomModelsRow(model: model, agent: agent, of: of, profile: profile)
                                        HairRule(color: Look.line)
                                    }
                                }
                            }
                        } else {
                            BrailleSpinner().padding(.vertical, 24).frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: 340)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            HairRule(color: Look.line)
            HStack(spacing: 10) {
                if let problem = model.problem { Text(problem).font(.system(size: 12)).foregroundStyle(Color.failed).lineLimit(2) }
                Spacer()
                Button { model.sheet = nil } label: { BracketLabel(word: "Close", key: "esc") }.buttonStyle(BracketButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 720)
        .roomFloat()
    }
}

/// When a member Claude's safeguard flagged goes back to before the room's message it was answering (user #2286): once
/// the safeguard has stopped its reply, or as soon as Claude Code falls back to another model on the flag. One picked
/// (`<x>` in the pixel look, ui-v0 §7.2), what it does said under them.
private struct RoomSafeguardRewind: View {
    @Bindable var model: RoomsModel
    @Environment(\.interfaceLook) private var look

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("Safeguard Rewind").mono(12, weight: .semibold).foregroundStyle(Look.ink).padding(.top, 3)
                .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                // Not read (the problem said under it): nothing to pick. A set on its way: the choices wait.
                if let picked = model.roomSettings?.safeguardRewind {
                    HStack(spacing: 6) { ForEach(RoomSettings.SafeguardRewind.allCases, id: \.self) { one in choice(one, picked: picked) } }
                        .disabled(model.settingsSaving)
                    Text(Self.says(picked)).font(.system(size: 12)).foregroundStyle(Look.faint).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = model.settingsProblem {
                    Text(problem).font(.system(size: 12)).foregroundStyle(Color.failed).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static func word(_ one: RoomSettings.SafeguardRewind) -> String {
        switch one {
        case .stop: "After Stop"
        case .fallback: "On Fallback"
        }
    }

    static func says(_ one: RoomSettings.SafeguardRewind) -> String {
        switch one {
        case .stop: "群成员的 Claude Code 被 safeguard 拦下这一轮之后，退回到它在回的那条群消息之前，那条消息不再送给它（默认）"
        case .fallback: "群成员的 Claude Code 一因 safeguard 自动换模型，就停下并退回到它在回的那条群消息之前，用换之前的模型接着做；换不了模型的照旧在拦下之后退回"
        }
    }

    private func choice(_ one: RoomSettings.SafeguardRewind, picked: RoomSettings.SafeguardRewind) -> some View {
        let on = picked == one
        return Button { model.setSafeguardRewind(one) } label: {
            HStack(spacing: 0) {
                if !look.isClassic { Text(on ? "<x> " : "< > ").mono(11.5) }
                Text(Self.word(one)).mono(11.5)
            }
            .foregroundStyle(on ? Look.ink : Look.faint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .grounded(on && look.isClassic ? Look.raised : Color.clear, radius: 6)
            .framed(Look.line, radius: look.isClassic ? 6 : 0)
        }
        .buttonStyle(.plain)
        .help(Self.says(one))
    }
}

/// One profile's models: on or off one by one or all at once; the ones a newer version supersedes folded away; a
/// profile at another vendor's address lists that address's models and says so.
private struct RoomModelsRow: View {
    @Bindable var model: RoomsModel
    let agent: String
    let of: RoomModels.Agent
    let profile: RoomModels.Profile
    @Environment(\.interfaceLook) private var look
    @State private var earlier = false

    var body: some View {
        let all = profile.models(of)
        let current = all.filter { !$0.isOlder }
        let older = all.filter(\.isOlder)
        let offCount = all.filter { profile.off.contains($0.id) }.count
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name + (profile.id == of.current ? " · Current" : "")).mono(12).foregroundStyle(Look.ink2).lineLimit(1).truncationMode(.middle).help(profile.name)
                if let host = profile.host, profile.elsewhere {
                    Text(host).mono(10.5).foregroundStyle(Look.faint).lineLimit(1).truncationMode(.middle)
                        .help(profile.source == "vendor" ? "这个配置连的是 \(host)，列的是那边自己的模型。" : "这个配置连的是 \(host)，那边没有列出模型，只列配置里填的这一个。")
                }
                HStack(spacing: 8) {
                    Button { model.setAllAdminModels(on: true, agent: agent, profile: profile, models: all) } label: { Text("All on").mono(10.5) }
                        .buttonStyle(.plain).foregroundStyle(offCount == 0 ? Look.faint : Look.ink).disabled(offCount == 0)
                    Button { model.setAllAdminModels(on: false, agent: agent, profile: profile, models: all) } label: { Text("All off").mono(10.5) }
                        .buttonStyle(.plain).foregroundStyle(offCount == all.count ? Look.faint : Color.failed).disabled(offCount == all.count || all.isEmpty)
                }
                .help("这个配置下的模型一次全部打开或关掉。")
            }
            .frame(width: 190, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                if all.isEmpty {
                    Text("这个配置没有可列的模型。").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                }
                FlowLayout(spacing: 6) {
                    ForEach(current) { one in chip(one) }
                    if !older.isEmpty {
                        Button { earlier.toggle() } label: {
                            Text((earlier ? "▾ " : "▸ ") + "Earlier \(older.count)").mono(11).foregroundStyle(Look.faint).padding(.horizontal, 4).padding(.vertical, 3)
                        }
                        .buttonStyle(.plain).help("被同系列新版本取代的旧版本")
                    }
                }
                if earlier, !older.isEmpty {
                    FlowLayout(spacing: 6) { ForEach(older) { one in chip(one) } }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func chip(_ one: RoomModels.Model) -> some View {
        let on = !profile.off.contains(one.id)
        let isDefault = profile.model == one.id
        let tip = [one.description, one.id == one.name ? nil : one.id, isDefault ? "这个配置不指定模型时用它" : nil].compactMap { $0 }.joined(separator: "\n")
        return Button { model.setAdminModel(one.id, on: !on, agent: agent, profile: profile) } label: {
            // The line through a model that is off goes through its name only: through `[ ]` it read as a broken box.
            HStack(spacing: 0) {
                if !look.isClassic { Text(on ? "[x] " : "[ ] ").mono(11.5) }
                Text(one.name + (isDefault ? " · default" : "")).mono(11.5).strikethrough(!on, color: Look.faint)
            }
            .foregroundStyle(on ? Look.ink : Look.faint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .grounded(on && look.isClassic ? Look.raised : Color.clear, radius: 6)
            .framed(Look.line, radius: look.isClassic ? 6 : 0)
        }
        .buttonStyle(.plain)
        .help((tip.isEmpty ? "" : tip + "\n\n") + (on ? "管理员可以用。点一下关掉。" : "已关掉，管理员不能用。点一下打开。"))
    }
}
