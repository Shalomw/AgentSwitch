import Foundation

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
    /// The rooms' settings; nil from a Mac before them (404: it has none).
    public func roomSettings() async throws -> RoomSettings? {
        do {
            return try await get(["rooms", "settings"]) as RoomSettings
        } catch APIError.http(let status, _) where status == 404 {
            return nil
        }
    }

    /// When a member Claude's safeguard flagged goes back, set; the settings as the Mac now has them.
    public func setSafeguardRewind(_ rewind: RoomSettings.SafeguardRewind) async throws -> RoomSettings {
        try await send("PUT", ["rooms", "settings"], body: RoomSettings(safeguardRewind: rewind))
    }
}
