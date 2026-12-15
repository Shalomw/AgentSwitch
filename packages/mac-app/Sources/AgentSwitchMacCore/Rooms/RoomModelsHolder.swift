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
    /// Off the profile's models as they are then, not as they were clicked: review #2719). `write` sends them, `read`
    /// reads the list. A profile no longer in the list is not written (the service would make it again with these
    /// models alone): the list as it is is shown, and it is said (review #2627).
    public func set(on node: String, agent: String, profile: String, off: @escaping @MainActor (RoomModels.Agent, RoomModels.Profile) -> [String],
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
                guard let entry = from.agents[agent], let now = entry.profiles.first(where: { $0.id == profile }) else {
                    if here() { self.list = from; failed(Gone()) }
                    return from
                }
                try await write(off(entry, now))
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
