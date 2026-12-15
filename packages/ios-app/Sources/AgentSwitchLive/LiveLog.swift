import Foundation
import os

/// What the card leaves in the device's log (lead #2361: a pushed state on a real phone that never showed): when the
/// widget extension starts, when a state the Mac sealed is opened (how many keys, whether it opened, each step) and
/// when the card is drawn. Only counts, outcomes and the phase: never a key, a key's id, nor anything the state says.
/// Each line goes to the app group's file too (`LiveTrail`).
public enum LiveLog {
    static let stateLog = Logger(subsystem: "com.agentswitch.ios", category: "live-state")
    static let drawLog = Logger(subsystem: "com.agentswitch.ios", category: "live-draw")

    /// A step in opening a sealed state.
    public static func state(_ line: String) {
        stateLog.notice("\(line, privacy: .public)")
        LiveTrail.add("state " + line)
    }

    /// A sealed state that could not be opened.
    public static func stateFailed(_ line: String) {
        stateLog.error("\(line, privacy: .public)")
        LiveTrail.add("state FAILED " + line)
    }

    /// The extension, its card or island, drawn or started.
    public static func draw(_ line: String) {
        drawLog.notice("\(line, privacy: .public)")
        LiveTrail.add("draw " + line)
    }

    /// What the card is drawn with: its phase and counts.
    public static func drawing(_ part: String, _ state: LiveState, stale: Bool) {
        draw("\(part): \(summary(state)), stale \(stale)")
    }

    /// The phase and the counts, nothing the state says.
    public static func summary(_ state: LiveState) -> String {
        "phase \(state.phase), rows \(state.rows.count), running \(state.running), waiting \(state.waiting), "
            + "rooms \(state.roomList.count), ended \(state.endedList.count)"
    }

    /// An error's kind and nothing it carries: a decoding error's path is the state's own field names.
    public static func kind(_ error: Error) -> String {
        if let failure = error as? PushSeal.Failure { return "seal.\(failure)" }
        if let decoding = error as? DecodingError {
            switch decoding {
            case .typeMismatch(_, let c): return "decode.typeMismatch at \(path(c))"
            case .valueNotFound(_, let c): return "decode.valueNotFound at \(path(c))"
            case .keyNotFound(let key, let c): return "decode.keyNotFound \(key.stringValue) at \(path(c))"
            case .dataCorrupted(let c): return "decode.dataCorrupted at \(path(c))"
            @unknown default: return "decode"
            }
        }
        let ns = error as NSError
        return "\(type(of: error)) \(ns.domain) \(ns.code)"
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let keys = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }
        return keys.isEmpty ? "top" : keys.joined(separator: ".")
    }
}

/// `LiveLog`'s lines kept in the app group's folder as well (lead #2363): the extension is suspended moments after it
/// starts, and what it logs may be gone before anyone reads it. The app relays them into its own log when it comes to
/// the front, and empties the file. Appended a line at a time; past `cap` nothing more is kept until it is relayed.
public enum LiveTrail {
    public static let file = "live-trail.log"
    public static let cap = 256 * 1024

    /// Not tried again in a process where it could not be opened (lead #2407: the process drawing the card on a real
    /// phone may not write in the group's folder, and each try is a line of the sandbox's refusal).
    private static let refused = OSAllocatedUnfairLock(initialState: false)

    /// One line, with the time and the process that wrote it. Nothing where the build has no group.
    public static func add(_ line: String, in folder: URL? = ChannelsShelf.folder, now: Date = Date()) {
        guard let path = folder?.appendingPathComponent(file).path, !refused.withLock({ $0 }) else { return }
        let stamp = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
        let text = "\(stamp) \(ProcessInfo.processInfo.processName) \(line)\n"
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else {
            refused.withLock { $0 = true }
            return
        }
        defer { close(fd) }
        guard lseek(fd, 0, SEEK_END) < cap else { return }
        _ = text.utf8CString.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count - 1) }
    }

    /// The lines kept so far, oldest first; the file emptied.
    public static func take(in folder: URL? = ChannelsShelf.folder) -> [String] {
        guard let url = folder?.appendingPathComponent(file) else { return [] }
        let taking = url.appendingPathExtension("taking")
        try? FileManager.default.removeItem(at: taking)
        guard (try? FileManager.default.moveItem(at: url, to: taking)) != nil else { return [] }
        defer { try? FileManager.default.removeItem(at: taking) }
        guard let data = try? Data(contentsOf: taking) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// The lines kept so far, written into this process's log (the app's, as it comes to the front).
    public static func relay(from folder: URL? = ChannelsShelf.folder) {
        let lines = take(in: folder)
        guard !lines.isEmpty else { return }
        let log = Logger(subsystem: "com.agentswitch.ios", category: "live-trail")
        log.notice("relaying \(lines.count, privacy: .public) line(s) the card left")
        for line in lines { log.notice("\(line, privacy: .public)") }
    }
}
