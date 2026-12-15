import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

/// What the Live Activity and the Dynamic Island show (assistant-v0 §4): one summary for all terminals, not one
/// activity each — at most three at work or waiting for you (terminal-v0 §1), the one that needs you first, how many
/// run and wait in all. Its own module with no dependencies, so the widget extension stays small; the app builds it
/// from the terminals (AgentSwitchKit's LiveSummary). ActivityKit keeps a state under 4 KB: every text is short.
public struct LiveState: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        /// The terminal's name.
        public let title: String
        /// What it is using, or what it asks to run when it waits for you.
        public let step: String
        /// The terminal's agent.
        public let model: String?
        /// For the running clock (`Text(timerInterval:)` keeps counting while the app is suspended): since this turn
        /// began, or since it asked.
        public let startedAt: Date
        public let needsYou: Bool
        /// What it is doing now in one short word, for the compact island (`Run`, `Edit`, `Read`, `Search`, `Web`,
        /// `Agents`…; `Allow?` or `Answer` while it waits for you). Nil from an activity saved before 2026-10-01.
        public let doing: String?
        /// The room it sits in as a member, and its face there (user #418): the chat list shows it as `@handle`.
        public let seat: Seat?

        public init(id: String, title: String, step: String, model: String?, startedAt: Date, needsYou: Bool, doing: String? = nil, seat: Seat? = nil) {
            self.seat = seat
            self.id = id
            self.title = title
            self.step = step
            self.model = model
            self.startedAt = startedAt
            self.needsYou = needsYou
            self.doing = doing
        }

        /// Where a tap on it goes: the terminal.
        public var link: URL { LiveLink.terminal(id) }
    }

    /// A terminal as a room's member: the room, and the member's face.
    public struct Seat: Codable, Hashable, Sendable {
        public let room: String
        public let roomName: String
        public let face: Avatar
        public init(room: String, roomName: String, face: Avatar) { self.room = room; self.roomName = roomName; self.face = face }
    }

    /// A member's face small enough to ride in the state (no picture: ActivityKit keeps a state under 4 KB): the rooms'
    /// 5 × 5 face as 25 bits, row by row from the top left, and one of its ten colours; nil bits draw the handle's
    /// first letter on the colour.
    public struct Avatar: Codable, Hashable, Sendable {
        public let handle: String
        public let bits: Int?
        public let color: Int
        /// The member's chosen avatar as the app drew it (a 16 × 16 character, an emoji): a picture's name in the app
        /// group's `LivePictures` folder, drawn instead of the face when it is there (user #432).
        public let pic: String?
        public init(handle: String, bits: Int?, color: Int, pic: String? = nil) { self.handle = handle; self.bits = bits; self.color = color; self.pic = pic }

        // Short keys: up to eighteen of them ride in a state of 4 KB at most. The long ones are read too (a state saved by
        // 1.5.5).
        private enum CodingKeys: String, CodingKey { case handle = "h", bits = "b", color = "c", pic = "p" }
        private enum Long: String, CodingKey { case handle, bits, color }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if c.contains(.handle) {
                handle = try c.decode(String.self, forKey: .handle)
                bits = try c.decodeIfPresent(Int.self, forKey: .bits)
                color = try c.decodeIfPresent(Int.self, forKey: .color) ?? 0
                pic = try c.decodeIfPresent(String.self, forKey: .pic)
            } else {
                let l = try decoder.container(keyedBy: Long.self)
                handle = try l.decode(String.self, forKey: .handle)
                bits = try l.decodeIfPresent(Int.self, forKey: .bits)
                color = try l.decodeIfPresent(Int.self, forKey: .color) ?? 0
                pic = nil
            }
        }

        /// Whether the cell at column `x`, row `y` is lit.
        public func lit(_ x: Int, _ y: Int) -> Bool { (bits ?? 0) >> (y * 5 + x) & 1 == 1 }

        /// The letter drawn where there is no face.
        public var initial: String { handle.first.map { String($0).uppercased() } ?? "?" }
    }

    /// A room with something going on (user #418: 聊天风格的群聊列表和群消息弹窗): what was said last and by whom, what is
    /// unread, who is at work, the questions waiting for the user's answer; its first faces for its picture.
    public struct Room: Codable, Hashable, Sendable, Identifiable {
        public struct Said: Codable, Hashable, Sendable {
            /// The handle; `you` for the user.
            public let from: String
            public let text: String
            public let at: Date
            public let face: Avatar?
            public init(from: String, text: String, at: Date, face: Avatar?) { self.from = from; self.text = text; self.at = at; self.face = face }

            public var byYou: Bool { from == "you" }
        }

        public let id: String
        public let name: String
        public let unread: Int
        /// An unread message names the user, or answers them.
        public let forYou: Bool
        public let questions: Int
        public let working: Int
        public let last: Said?
        public let faces: [Avatar]

        public init(id: String, name: String, unread: Int = 0, forYou: Bool = false, questions: Int = 0, working: Int = 0, last: Said? = nil, faces: [Avatar] = []) {
            self.id = id; self.name = name; self.unread = unread; self.forYou = forYou; self.questions = questions; self.working = working
            self.last = last; self.faces = faces
        }

        /// Where a tap on it goes: the room.
        public var link: URL { LiveLink.room(id) }
    }

    /// A terminal's turn that ended in the last minute (user #2012: as the Mac's capsule): its name, the agent's last
    /// answer or what went wrong, and when.
    public struct End: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let line: String
        public let ok: Bool
        public let at: Date
        public init(id: String, title: String, line: String, ok: Bool, at: Date) {
            self.id = id; self.title = title; self.line = line; self.ok = ok; self.at = at
        }

        /// Where a tap on it goes: the terminal.
        public var link: URL { LiveLink.terminal(id) }
    }

    /// `message`: a room's new message for you on show by itself; `result`: a turn's end on show by itself; `ended`:
    /// nothing at work, the turns that ended in the last minute; `chat`: rooms only, nothing at work.
    public enum Phase: String, Sendable { case running, needsYou, chat, message, result, ended }

    public let rows: [Row]
    /// Terminals at work.
    public let running: Int
    /// Terminals waiting for you.
    public let waiting: Int
    /// The look the app is kept in (docs/ui-v0.md §8): true draws the activity as a standard app's. It rides with the
    /// state because the widget extension reads none of the app's settings; nil (the pixel look) from an activity
    /// saved before 2026-10-04.
    public let classic: Bool?
    /// Rooms with something going on, the ones waiting on the user first, at most three (`roomList`); nil from an
    /// activity saved before 2026-12-11 and where there are none.
    public let rooms: [Room]?
    /// A room's new message for the user, shown by itself for a few seconds (user #340, #418): the island is asked to
    /// expand for it. Never while a terminal waits for you.
    public let message: Room?
    /// The turns that ended in the last minute, the latest first, at most three (lead #2019): only where nothing is at
    /// work nor waits — the card stays a minute after the last one ends, saying how each ended. Nil where there are none.
    public let ended: [End]?
    /// A turn's end shown by itself for a few seconds as a message is (lead #2017: a turn the user began in a terminal,
    /// or any that went wrong). Never while a terminal waits for you.
    public let result: End?

    private enum CodingKeys: String, CodingKey { case rows, running, waiting, classic, rooms, message, ended, result }
    private enum Sealed: String, CodingKey { case v }

    /// The keys a sealed state is opened with (tests); the keychain's where none are given.
    public static let keysKey = CodingUserInfoKey(rawValue: "agentswitch.push.keys")!

    /// The state as the app sets it, or as the Mac pushed it sealed (push-v2-plan.md §2.3: an envelope, `"v"` among its
    /// keys) — opened with the phone's keys. One that cannot be opened (its key gone, the phone not yet unlocked since
    /// it started) fails, and the card keeps the state before it.
    public init(from decoder: Decoder) throws {
        if try decoder.container(keyedBy: Sealed.self).contains(.v) {
            self = try Self.opening(decoder)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decode([Row].self, forKey: .rows)
        running = try c.decode(Int.self, forKey: .running)
        waiting = try c.decode(Int.self, forKey: .waiting)
        classic = try c.decodeIfPresent(Bool.self, forKey: .classic)
        rooms = try c.decodeIfPresent([Room].self, forKey: .rooms)
        message = try c.decodeIfPresent(Room.self, forKey: .message)
        ended = try c.decodeIfPresent([End].self, forKey: .ended)
        result = try c.decodeIfPresent(End.self, forKey: .result)
    }

    /// The keys a sealed state whose key is `kid` is opened with, and what the log says of them: the app group's copy
    /// first (lead #2407: on a real phone the process that draws the card is kept from the keychain), the keychain's
    /// only where the copy has not its key.
    static func keys(for kid: String, copy: PushKeys?, keychain: () -> PushKeyStore.Lookup) -> (keys: [Data], said: String) {
        let copied = copy?.all() ?? []
        if copied.contains(where: { PushSeal.kid($0) == kid }) { return (copied, "\(copied.count) key(s) in the app group's copy") }
        let lookup = keychain()
        let said = copy == nil ? "no copy in the app group" : "\(copied.count) key(s) in the app group's copy, not its"
        return ((lookup.keys?.all() ?? []) + copied, "\(said); \(lookup.summary)")
    }

    /// A sealed state opened, each step in the log (`LiveLog`, lead #2361).
    private static func opening(_ decoder: Decoder) throws -> LiveState {
        let started = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        LiveLog.state("sealed: decoding")
        var step = "envelope"
        do {
            let envelope = try PushSeal.Envelope(from: decoder)
            step = "keys"
            let keys: [Data]
            if let given = decoder.userInfo[keysKey] as? [Data] {
                keys = given
                LiveLog.state("sealed: \(keys.count) key(s) given")
            } else {
                let found = Self.keys(for: envelope.k, copy: PushKeyCopy.read(), keychain: { PushKeyStore.lookup() })
                keys = found.keys
                LiveLog.state("sealed: \(found.said)")
            }
            let named = keys.contains { PushSeal.kid($0) == envelope.k }
            LiveLog.state(named ? "sealed: its key is among them" : "sealed: its key is not among them")
            step = "open"
            let plain = try PushSeal.open(envelope, keys: keys, purpose: .live)
            LiveLog.state("sealed: opened, \(plain.count) bytes")
            step = "state"
            let state = try JSONDecoder().decode(LiveState.self, from: plain)
            LiveLog.state("sealed: decoded in \(ms()) ms, \(LiveLog.summary(state))")
            return state
        } catch {
            LiveLog.stateFailed("sealed: at \(step) after \(ms()) ms: \(LiveLog.kind(error))")
            throw error
        }
    }

    public init(rows: [Row], running: Int, waiting: Int, classic: Bool? = nil, rooms: [Room] = [], message: Room? = nil,
                ended: [End] = [], result: End? = nil) {
        self.rows = rows
        self.running = running
        self.waiting = waiting
        self.classic = classic
        self.rooms = rooms.isEmpty ? nil : rooms
        self.message = message
        self.ended = ended.isEmpty ? nil : ended
        self.result = result
    }

    /// The same state, drawn in the classic look or the pixel one.
    public func looking(classic: Bool) -> LiveState {
        LiveState(rows: rows, running: running, waiting: waiting, classic: classic ? true : nil, rooms: roomList, message: message,
                  ended: endedList, result: result)
    }

    public var roomList: [Room] { rooms ?? [] }
    public var endedList: [End] { ended ?? [] }
    /// Questions in the rooms waiting for the user's answer.
    public var questions: Int { roomList.reduce(0) { $0 + $1.questions } }
    public var unread: Int { roomList.reduce(0) { $0 + $1.unread } }
    /// The rooms are on it: the lists are drawn as a chat app's.
    public var chat: Bool { message != nil || !roomList.isEmpty }

    /// Whether it is drawn in the classic look.
    public var isClassic: Bool { classic == true }

    /// Which one the island speaks of (lead #2019): a message, a turn's end on show, what waits, what is at work, what
    /// ended, the rooms.
    public var phase: Phase {
        if message != nil { return .message }
        if result != nil { return .result }
        if waiting > 0 || questions > 0 { return .needsYou }
        if !rows.isEmpty { return .running }
        if !endedList.isEmpty { return .ended }
        return roomList.isEmpty ? .running : .chat
    }
    /// The row the island expands to: the one waiting for you, else the newest.
    public var lead: Row? { rows.first }

    /// Who the compact island shows (user #418): the one with a message for you, else the member waiting or at work,
    /// else who spoke last in a room; nil draws the app's mark.
    public var face: Avatar? {
        if let said = message?.last, let face = said.face { return face }
        if let seat = lead?.seat { return seat.face }
        guard lead == nil else { return nil }
        return roomList.compactMap(\.last).filter { !$0.byYou }.max { $0.at < $1.at }?.face
    }

    /// Where a tap on the whole activity goes: the message's room, the lead terminal, else the first room.
    public var link: URL? { message?.link ?? result?.link ?? lead?.link ?? endedList.first?.link ?? roomList.first?.link }
}

/// The members' chosen avatars as pictures, for the activity (user #432: 灵动岛上的头像要和群里的一样): ActivityKit's 4 KB
/// carries no picture, so the app draws each into the app group's folder and the state names it; the widget reads it
/// from there. Names are made from what is drawn, so a picture once drawn is never drawn again.
public enum LivePictures {
    public static let folderName = "live-avatars"

    /// The folder; nil where the build has no app group.
    public static var folder: URL? { ChannelsShelf.folder?.appendingPathComponent(folderName, isDirectory: true) }

    public static func url(_ name: String, in folder: URL? = folder) -> URL? {
        guard name.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return folder?.appendingPathComponent(name + ".png")
    }

    /// A short name for what is drawn: FNV-1a of its description, 12 hex digits.
    public static func name(for description: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in description.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(String(hash, radix: 16).leftPadded(16).prefix(12))
    }
}

private extension String {
    func leftPadded(_ n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}

/// The links the activity opens: a terminal in the app.
public enum LiveLink {
    public static let scheme = "agentswitch"

    public static func terminal(_ id: String) -> URL { link("terminal", id) }

    /// The terminal id of an `agentswitch://terminal/<id>` link, or nil for any other link (a pairing link, say).
    public static func terminalId(from url: URL) -> String? { id(in: url, host: "terminal") }

    private static func link(_ host: String, _ id: String) -> URL {
        URL(string: "\(scheme)://\(host)/\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)")!
    }

    private static func id(in url: URL, host: String) -> String? {
        guard url.scheme == scheme, url.host == host else { return nil }
        let id = url.pathComponents.dropFirst().first.map { $0.removingPercentEncoding ?? $0 } ?? ""
        return id.isEmpty || id.count > 64 ? nil : id
    }
}

#if canImport(ActivityKit) && os(iOS)
/// The activity's fixed part: which Mac. The rest changes with every update (`LiveState`).
public struct AgentActivityAttributes: ActivityAttributes {
    public typealias ContentState = LiveState
    public let macName: String

    public init(macName: String) {
        self.macName = macName
    }
}
#endif
