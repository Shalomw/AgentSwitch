import Foundation
import Observation

/// Which models admins may use, per profile (Models for Admins, docs/chatroom-v0.md §6.2), as the rooms page reads and
/// sets them on a node ("" this Mac). Review #2538: a read of node A answering after node B's was shown put A's list
/// back, and Turn All Off then sent A's model ids to B's profile. Now an answer is taken only for the node shown, only
/// while nothing was cleared since (another node, the window opened again), and a read only if nothing was asked after
/// it. The changes on a node go one after another, each worked out from what the one before left, and its next read
/// waits for them.
@MainActor @Observable
public final class RoomModelsHolder {
    /// The node shown's, as last read; nil: not yet (cleared, or being read).
    public private(set) var list: RoomModels?
    @ObservationIgnored public private(set) var shown: String?
    /// Counted up as it is cleared: what was asked before is not taken.
    @ObservationIgnored private var era = 0
    /// Counted up as it is read or changed: a read answering after a later asking is not taken.
    @ObservationIgnored private var asked = 0
    /// Each node's changes, one after another.
    @ObservationIgnored private var writing: [String: Task<Void, Never>] = [:]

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

    /// Read from node `node` with `read`, after the changes on their way to it.
    public func load(_ node: String, read: @escaping @MainActor () async throws -> RoomModels,
                     failed: @escaping @MainActor (Error) -> Void = { _ in }) async {
        shown = node
        asked += 1
        let mine = asked, when = era, before = writing[node]
        await before?.value
        let here = { self.shown == node && self.era == when && self.asked == mine }
        do {
            let got = try await read()
            if here() { list = got }
        } catch {
            if here() { failed(error) }
        }
    }

    /// Change profile `profile` of agent `agent` on node `node`: `off` works out the models to have off from the list as
    /// the changes before this one left it (nil: the list as it is not known); `write` sends them, `read` reads the list
    /// after.
    public func set(on node: String, agent: String, profile: String, off: @escaping @MainActor (RoomModels.Profile?) -> [String],
                    write: @escaping @MainActor ([String]) async throws -> Void, read: @escaping @MainActor () async throws -> RoomModels,
                    failed: @escaping @MainActor (Error) -> Void = { _ in }) {
        guard shown == node else { return }
        asked += 1
        let when = era, before = writing[node]
        let task = Task { [weak self] in
            await before?.value
            guard let self else { return }
            let here = { self.shown == node && self.era == when }
            let now = here() ? self.list?.agents[agent]?.profiles.first { $0.id == profile } : nil
            do {
                try await write(off(now))
                let got = try await read()
                // What the change left: taken while it is the node shown; a later change's or read's comes after it.
                if here() { self.list = got }
            } catch {
                if here() { failed(error) }
            }
        }
        writing[node] = task
        Task { [weak self] in
            await task.value
            if self?.writing[node] == task { self?.writing[node] = nil }
        }
    }
}
