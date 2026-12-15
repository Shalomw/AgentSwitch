import Foundation
import Observation

/// Which models admins may use, per profile (Models for Admins, docs/chatroom-v0.md §6.2), as the rooms page reads and
/// sets them on a node ("" this Mac). Review #2538: a read of node A answering after node B's was shown put A's list
/// back, and Turn All Off then sent A's model ids to B's profile. Now an answer is taken only for the node shown, only
/// while nothing was cleared since (another node, the window opened again), and a read only if nothing was asked after
/// it — all of it settled when it is asked, not when its task gets to run (review #2569). The changes on a node go one
/// after another, each worked out from the node's list as it stands then — what the change before left, or read
/// afresh — never from what is shown, which may be gone or old by then (review #2568); its next read waits for them.
@MainActor @Observable
public final class RoomModelsHolder {
    /// The node shown's, as last read; nil: not yet (cleared, or being read).
    public private(set) var list: RoomModels?
    @ObservationIgnored public private(set) var shown: String?
    /// Counted up as it is cleared: what was asked before is not taken.
    @ObservationIgnored private var era = 0
    /// Counted up as it is read or changed: a read answering after a later asking is not taken.
    @ObservationIgnored private var asked = 0
    /// Each node's changes, one after another: each gives the node's list as it left it, nil when that is not known
    /// (it or the read after it failed).
    @ObservationIgnored private var writing: [String: Task<RoomModels?, Never>] = [:]

    public init() {}

    /// Nothing shown; what is on its way is not taken. A change on its way still goes on, and the node's next read
    /// waits for it.
    public func clear() {
        list = nil
        shown = nil
        era += 1
    }

    /// The design preview's.
    public func demo(_ list: RoomModels) { self.list = list }

    /// Read from node `node` with `read` (the node's client, taken by the caller as it asks), after the changes on their
    /// way to it.
    @discardableResult
    public func load(_ node: String, read: @escaping @MainActor () async throws -> RoomModels,
                     failed: @escaping @MainActor (Error) -> Void = { _ in }) -> Task<Void, Never> {
        shown = node
        asked += 1
        let mine = asked, when = era, before = writing[node]
        return Task { [weak self] in
            _ = await before?.value
            guard let self else { return }
            let here = { self.shown == node && self.era == when && self.asked == mine }
            do {
                let got = try await read()
                if here() { list = got }
            } catch {
                if here() { failed(error) }
            }
        }
    }

    /// Change profile `profile` of agent `agent` on node `node`: `off` works out the models to have off from the agent
    /// and the profile as they stand on the node — as the change before this one left them, else read first (Turn All
    /// Off the profile's models as they are then, not as they were clicked: review #2719) — or throws why it is not to
    /// be written (`RoomModels.Profile.off(_:on:of:)`, `offAll(on:of:)`). `write` sends them, `read` reads the list. A
    /// profile no longer in the list is not written (the service would make it again with these models alone): the list
    /// as it is is shown, and it is said (review #2627); nor what `off` refuses, the same.
    public func set(on node: String, agent: String, profile: String, off: @escaping @MainActor (RoomModels.Agent, RoomModels.Profile) throws -> [String],
                    write: @escaping @MainActor ([String]) async throws -> Void, read: @escaping @MainActor () async throws -> RoomModels,
                    failed: @escaping @MainActor (Error) -> Void = { _ in }) {
        guard shown == node else { return }
        asked += 1
        let when = era, before = writing[node]
        let task = Task { [weak self] () -> RoomModels? in
            let left = await before?.value
            guard let self else { return nil }
            let here = { self.shown == node && self.era == when }
            do {
                // What the change before left; none, or it failed somewhere (not known): read before going on.
                var from = left
                if from == nil { from = try await read() }
                guard let from else { return nil }
                let models: [String]
                do {
                    guard let entry = from.agents[agent], let now = entry.profiles.first(where: { $0.id == profile }) else { throw Gone() }
                    models = try off(entry, now)
                } catch {
                    // Nothing written: the list as it stands, and why.
                    if here() { self.list = from; failed(error) }
                    return from
                }
                try await write(models)
                let got = try await read()
                // What the change left: taken while it is the node shown; a later change's or read's comes after it.
                if here() { self.list = got }
                return got
            } catch {
                if here() { failed(error) }
                return nil
            }
        }
        writing[node] = task
        Task { [weak self] in
            _ = await task.value
            if self?.writing[node] == task { self?.writing[node] = nil }
        }
    }

    /// The profile a change was for is no longer on the node.
    public struct Gone: LocalizedError, Equatable {
        public var errorDescription: String? { "这个配置在节点上已经没有了，没有改动，列表已刷新" }
    }
}

/// The models a change leaves off, worked out from a profile as it stands on the node (review #2768). The service keeps
/// a profile's `off` whole as sent, so a change keeps what it does not name: Turn All On and Off change the models
/// listed now and nothing else — a list cut short (the address could not be asked, `source` "profile": only the model
/// the profile was given) must not turn on what it no longer lists. A model no longer listed is not written either way
/// (its id would be kept though it is gone); nor more than the service keeps.
extension RoomModels.Profile {
    /// The most models a profile has off: the service keeps no more (rooms/policy.ts).
    public static let mostOff = 200

    /// Why a change is not written; the list as it stands is shown with it.
    public enum Unchanged: LocalizedError, Equatable {
        /// The model clicked is not in the profile's list now.
        case modelGone
        /// Turn All with no model listed now.
        case noneListed
        /// More than the service keeps.
        case tooMany

        public var errorDescription: String? {
            switch self {
            case .modelGone: "这个模型在节点上已经没有了，没有改动，列表已刷新"
            case .noneListed: "节点现在列不出这个配置的模型，没有改动，列表已刷新"
            case .tooMany: "要关的模型超过 \(RoomModels.Profile.mostOff) 个，节点存不下，没有改动"
            }
        }
    }

    /// Off with `model` turned on (`on`) or off.
    public func off(_ model: String, on: Bool, of agent: RoomModels.Agent) throws -> [String] {
        guard models(agent).contains(where: { $0.id == model }) else { throw Unchanged.modelGone }
        let kept = Self.once(off).filter { $0 != model }
        return try Self.kept(on ? kept : kept + [model])
    }

    /// Off with every model listed now turned on (`on`) or off; what is not listed now stays as it was.
    public func offAll(on: Bool, of agent: RoomModels.Agent) throws -> [String] {
        let listed = models(agent).map(\.id)
        guard !listed.isEmpty else { throw Unchanged.noneListed }
        return try Self.kept(on ? Self.once(off).filter { !listed.contains($0) } : Self.once(off + listed))
    }

    private static func kept(_ off: [String]) throws -> [String] {
        guard off.count <= mostOff else { throw Unchanged.tooMany }
        return off
    }

    private static func once(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
