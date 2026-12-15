import Foundation
import Observation

/// The rooms' own settings on the Mac, one for all its rooms (`GET`/`PUT /rooms/settings`, lead #2291).
public struct RoomSettings: Codable, Equatable, Sendable {
    /// When a member Claude's safeguard flagged goes back to before the room's message it was answering (user #2286):
    /// once the safeguard has stopped its reply (`stop`, the Mac's default), or as soon as Claude Code falls back to
    /// another model on the flag (`fallback`), going on with the model it had.
    public enum SafeguardRewind: String, Codable, Equatable, Sendable, CaseIterable { case stop, fallback }

    public var safeguardRewind: SafeguardRewind

    public init(safeguardRewind: SafeguardRewind = .stop) { self.safeguardRewind = safeguardRewind }

    private enum CodingKeys: String, CodingKey { case safeguardRewind }

    /// A word this app does not know is the Mac's default, as the Mac's app takes it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        safeguardRewind = (try? c.decodeIfPresent(SafeguardRewind.self, forKey: .safeguardRewind)) ?? .stop
    }
}

extension AgentSwitchAPI {
    /// The rooms' settings; nil from a Mac before them (404: it has none). Read by itself (review #2333): one shared
    /// with a reading begun before a change would answer with what was there before it.
    public func roomSettings() async throws -> RoomSettings? {
        let (data, response) = try await exchange("GET", ["rooms", "settings"], query: [], body: nil, alone: true)
        if response.statusCode == 404 { return nil }
        return try Self.decode(data, response)
    }

    /// When a member Claude's safeguard flagged goes back, set; the settings as the Mac now has them.
    public func setSafeguardRewind(_ rewind: RoomSettings.SafeguardRewind) async throws -> RoomSettings {
        try await send("PUT", ["rooms", "settings"], body: RoomSettings(safeguardRewind: rewind))
    }
}

/// The rooms' settings on the current Mac as the phone shows and sets them (lead #2291), kept past the views that show
/// them (review #2331: a page made anew — another look — still knows a change on its way). What comes back is taken
/// only while the Mac's turn is the one it was asked in (`MacTurn`, review #2329: to another Mac and back is another
/// turn) and nothing was asked of that Mac since; one change at a time on a Mac, waited for by its next reading
/// whatever turn it is (lead #2326). A Mac before them (404) has none: the section goes; any other failure is said.
@MainActor @Observable
public final class RoomSettingsHolder {
    /// As last read or set in this turn; nil: not yet, or not to be.
    public private(set) var settings: RoomSettings?
    /// The Mac has none (404).
    public private(set) var unsupported = false
    /// What went wrong reading or setting them; gone once either works.
    public private(set) var problem: String?
    /// Each Mac's change on its way, by its fingerprint, and the way it goes.
    private var changing: [String: (to: RoomSettings.SafeguardRewind, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private let turn: MacTurn
    /// The turn and the Mac shown.
    @ObservationIgnored private var shown: (ticket: Int, mac: String)?
    /// Each Mac's asking, counted up as it is read or set: an answer to one before is not taken.
    @ObservationIgnored private var asked: [String: Int] = [:]

    public init(turn: MacTurn) { self.turn = turn }

    /// The way being set on the Mac shown, till it answers — one asked in a turn before included.
    public var setting: RoomSettings.SafeguardRewind? { shown.flatMap { changing[$0.mac]?.to } }

    /// What is shown is of Mac `mac` in the turn now: nothing of another turn's.
    public func show(_ mac: String) {
        guard shown?.ticket != turn.ticket || shown?.mac != mac else { return }
        shown = (turn.ticket, mac)
        settings = nil
        unsupported = false
        problem = nil
    }

    /// Read from Mac `mac` with `read` (nil: it has none).
    public func load(_ mac: String, read: @escaping @MainActor () async throws -> RoomSettings?) async {
        let ticket = turn.ticket
        show(mac)
        // A change on its way to it first, from whatever turn: what it answers then is what is there.
        await changing[mac]?.task.value
        guard turn.isNow(ticket), changing[mac] == nil else { return }
        let mine = next(mac)
        do {
            let read = try await read()
            guard turn.isNow(ticket), asked[mac] == mine else { return }
            settings = read
            unsupported = read == nil
            problem = nil
        } catch {
            guard turn.isNow(ticket), asked[mac] == mine else { return }
            unsupported = false
            problem = error.localizedDescription
        }
    }

    /// `rewind` set on Mac `mac` with `write`, as it is when picked; `failed` only while that is still the turn.
    public func set(_ rewind: RoomSettings.SafeguardRewind, on mac: String, write: @escaping @MainActor () async throws -> RoomSettings,
                    failed: @escaping @MainActor (Error) -> Void = { _ in }) {
        let ticket = turn.ticket
        guard shown?.ticket == ticket, shown?.mac == mac, changing[mac] == nil, let now = settings, now.safeguardRewind != rewind else { return }
        problem = nil
        let mine = next(mac)
        let task = Task { [weak self] in
            let answer: Result<RoomSettings, Error>
            do { answer = .success(try await write()) } catch { answer = .failure(error) }
            guard let self else { return }
            self.changing[mac] = nil
            guard self.turn.isNow(ticket), self.asked[mac] == mine else { return }
            switch answer {
            case .success(let now):
                self.settings = now
                self.problem = nil
            case .failure(let error):
                self.problem = error.localizedDescription
                failed(error)
            }
        }
        changing[mac] = (rewind, task)
    }

    /// The demo, with no Mac.
    public func demo(_ settings: RoomSettings) {
        self.settings = settings
        unsupported = false
        problem = nil
    }

    private func next(_ mac: String) -> Int {
        asked[mac, default: 0] += 1
        return asked[mac]!
    }
}
