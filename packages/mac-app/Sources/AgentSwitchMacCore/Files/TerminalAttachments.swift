import Foundation

/// The folder a terminal's attachments go to (user #1015): the pictures and files of its replies, from this Mac or the
/// phone, which the service moves to `$TMPDIR/agentswitch-attach/<id>` (daemon api/terminals.ts `attachDir`) — the
/// service runs with the app's TMPDIR, so the app names the same folder. This Mac's own terminals only: another node's
/// is under that node's temporary folder.
public enum TerminalAttachments {
    /// The folder of terminal `id` under `temporary` (the system's temporary folder by default).
    public static func folder(of id: String, temporary: URL = FileManager.default.temporaryDirectory) -> String {
        temporary.appendingPathComponent("agentswitch-attach", isDirectory: true).appendingPathComponent(id, isDirectory: true).path
    }

    /// The folder when something was attached to the terminal (it is made with the first attachment): nil before.
    public static func existing(of id: String, temporary: URL = FileManager.default.temporaryDirectory) -> String? {
        let path = folder(of: id, temporary: temporary)
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue ? path : nil
    }
}
