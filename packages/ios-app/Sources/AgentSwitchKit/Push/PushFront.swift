import Foundation

/// Telling the current Mac whether the app is in front (lead #2238): while it is, the Mac pushes the card without an
/// alert (iOS shows no card of the app in front on the island, yet the alert would still ring or buzz). A `true` holds
/// for 60 s on the Mac, so it is said again every `every` while in front; a `false` ends it at once, said once as the app
/// goes behind — lost, it ends by itself.
public enum PushFront {
    /// How often a phone in front says so again: well within the Mac's 60 s.
    public static let every: TimeInterval = 30
    /// How soon after a telling that failed it is tried again.
    public static let retry: TimeInterval = 5

    public enum Outcome: Equatable, Sendable {
        /// The Mac took it (204).
        case taken
        /// A Mac from before (404): not told again.
        case unknown
    }
}

extension AgentSwitchAPI {
    /// `POST /push/front` `{"front": …}`.
    public func pushFront(_ front: Bool) async throws -> PushFront.Outcome {
        let body = Data(#"{"front":\#(front)}"#.utf8)
        let (reply, response) = try await exchange("POST", ["push", "front"], query: [], body: body)
        if response.statusCode == 404 { return .unknown }
        try Self.check(reply, response)
        return .taken
    }
}
