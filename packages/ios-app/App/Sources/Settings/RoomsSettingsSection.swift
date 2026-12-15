import AgentSwitchKit
import SwiftUI

/// The rooms' own settings on the current Mac (lead #2291), as 设置 reads and sets them. Each answer is taken only
/// for the Mac it was asked of, and only if nothing was asked of it since (lead #2326, as the Mac's review #2303,
/// #2304, #2317 found): one change at a time on a Mac; a reading waits for a change on its way to that Mac to land; a
/// Mac before them (404) has none, any other failure is said.
@MainActor @Observable
final class RoomSettingsHolder {
    /// The current Mac's, as last read or set; nil: not read yet, or not to be (a Mac before, or it failed).
    private(set) var settings: RoomSettings?
    /// The Mac has none (404).
    private(set) var unsupported = false
    /// What went wrong reading or setting them; gone once either works.
    private(set) var problem: String?
    /// Whose these are.
    private var mac: String?
    /// Each Mac's change on its way, and the way it goes.
    private var changing: [String: (to: RoomSettings.SafeguardRewind, task: Task<Void, Never>)] = [:]
    /// Each Mac's asking, counted up as it is read or set: an answer to one before is not taken.
    private var asked: [String: Int] = [:]

    /// The way being set on the current Mac, till it answers.
    var setting: RoomSettings.SafeguardRewind? { mac.flatMap { changing[$0]?.to } }

    /// Another Mac: nothing of the one before shown (its change on its way still lands there).
    func show(_ mac: String?) {
        guard mac != self.mac else { return }
        self.mac = mac
        settings = nil
        unsupported = false
        problem = nil
    }

    func load(_ api: AgentSwitchAPI, mac: String) async {
        show(mac)
        // A change on its way to it first: what it answers is what is there.
        await changing[mac]?.task.value
        guard self.mac == mac, changing[mac] == nil else { return }
        let mine = next(mac)
        do {
            let read = try await api.roomSettings()
            guard self.mac == mac, asked[mac] == mine else { return }
            settings = read
            unsupported = read == nil
            problem = nil
        } catch {
            guard self.mac == mac, asked[mac] == mine else { return }
            problem = error.localizedDescription
        }
    }

    /// `rewind` set on Mac `mac`, through `api` — both as they were when it was picked.
    func set(_ rewind: RoomSettings.SafeguardRewind, api: AgentSwitchAPI, mac: String, failed: @escaping @MainActor (Error) -> Void) {
        guard self.mac == mac, changing[mac] == nil, settings?.safeguardRewind != rewind else { return }
        problem = nil
        let mine = next(mac)
        let task = Task { [weak self] in
            var answer: Result<RoomSettings, Error>
            do { answer = .success(try await api.setSafeguardRewind(rewind)) } catch { answer = .failure(error) }
            guard let self else { return }
            self.changing[mac] = nil
            guard self.mac == mac, self.asked[mac] == mine else { return }
            switch answer {
            case .success(let now): self.settings = now; self.problem = nil
            case .failure(let error): self.problem = error.localizedDescription; failed(error)
            }
        }
        changing[mac] = (rewind, task)
    }

    /// The demo, with no Mac.
    func demo(_ settings: RoomSettings) {
        self.settings = settings
        unsupported = false
        problem = nil
    }

    private func next(_ mac: String) -> Int {
        asked[mac, default: 0] += 1
        return asked[mac]!
    }
}

/// 设置 › Rooms: when a member Claude's safeguard flagged goes back (user #2286), as the Mac's room page sets it — kept on
/// the Mac for all its rooms. Shown once read, or with what went wrong reading it; not for a Mac before them.
struct RoomsSettingsSection: View {
    let holder: RoomSettingsHolder

    var body: some View {
        if !holder.unsupported, holder.settings != nil || holder.problem != nil {
            Section {
                NavigationLink(value: SettingsRoute.safeguardRewind) {
                    LabeledContent("Safeguard Rewind") {
                        if let picked = holder.settings?.safeguardRewind { Text(SafeguardRewindPage.word(picked)) }
                    }
                }
                .disabled(holder.settings == nil)
            } header: {
                SectionLabel("Rooms")
            } footer: {
                if let problem = holder.problem { Text(problem).foregroundStyle(Theme.failed) }
            }
        }
    }
}

/// The two ways a member Claude's safeguard flagged goes back to before the room's message it was answering, each with
/// what it does (the Mac's words); picking one sets it on the Mac.
struct SafeguardRewindPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.interfaceLook) private var look
    let holder: RoomSettingsHolder

    var body: some View {
        LookForm {
            Section {
                ForEach(RoomSettings.SafeguardRewind.allCases, id: \.self) { one in row(one) }
            } footer: {
                if let problem = holder.problem { Text(problem).foregroundStyle(Theme.failed) }
            }
        }
        .navigationTitle("Safeguard Rewind")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ one: RoomSettings.SafeguardRewind) -> some View {
        let on = (holder.setting ?? holder.settings?.safeguardRewind) == one
        return Button { pick(one) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                if !look.isClassic { Text(on ? "<x>" : "< >").mono(14) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.word(one)).foregroundStyle(.primary)
                    Text(Self.says(one)).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if holder.setting == one {
                    ProgressView()
                } else if on, look.isClassic {
                    Image(systemName: "checkmark").foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // One change at a time; nothing to pick before it is read.
        .disabled(holder.setting != nil || holder.settings == nil)
    }

    private func pick(_ one: RoomSettings.SafeguardRewind) {
        guard let api = model.api, let mac = model.profile?.fingerprint else {
            #if DEBUG
            holder.demo(RoomSettings(safeguardRewind: one))
            #endif
            return
        }
        holder.set(one, api: api, mac: mac) { [model] error in model.handle(error) }
    }

    static func word(_ one: RoomSettings.SafeguardRewind) -> String {
        switch one {
        case .stop: "After Stop"
        case .fallback: "On Fallback"
        }
    }

    /// As the Mac's room page says it.
    static func says(_ one: RoomSettings.SafeguardRewind) -> String {
        switch one {
        case .stop: "群成员的 Claude Code 被 safeguard 拦下这一轮之后，退回到它在回的那条群消息之前，那条消息不再送给它（默认）"
        case .fallback: "群成员的 Claude Code 一因 safeguard 自动换模型，就停下并退回到它在回的那条群消息之前，用换之前的模型接着做；换不了模型的照旧在拦下之后退回"
        }
    }
}
