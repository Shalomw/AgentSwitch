import Foundation

/// The Files column goes along with the window (user #1015; review #1070): the channel shown on the Chat Room page, the
/// pane in focus on Terminals. The column follows while it still shows the place before; once the user took it
/// elsewhere it stays. A place is one node's: another node's pages start afresh.
public struct FilesFollowing: Sendable, Equatable {
    /// The last place the window was (never nil once there was one) and the node it was on.
    public private(set) var followed: String?
    public private(set) var node: String?

    public init() {}

    /// The window's pages made again on `node` (closed and opened, another node): a place of another node is forgotten.
    public mutating func pages(on node: String?) {
        guard node != self.node else { return }
        followed = nil
        self.node = node
    }

    /// The window is at `here` (nil: a page with no place of its own, or the place not read yet) on `node`; the column is
    /// `open` at `root` (nil: its start still being asked). `awaiting`: it was opened on a page whose place was not read
    /// yet, and nothing was gone to since — the place goes in when it comes, whatever start came first (review #1083).
    /// Where it goes now, or nil to stay.
    public mutating func at(_ here: String?, node: String?, open: Bool, root: String?, awaiting: Bool = false) -> String? {
        guard let here, node == self.node else { return nil }
        defer { followed = here }
        guard open, here != root, root == nil || root == followed || awaiting else { return nil }
        return here
    }
}
