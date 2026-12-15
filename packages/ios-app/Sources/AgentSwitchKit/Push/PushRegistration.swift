import AgentSwitchLive
import Foundation
import Security

/// The phone telling a Mac how to push to it through a relay (push-v2-plan.md §2.5, §2.7): its end-to-end key, the
/// look and the alerts it wants, and the handles it made with its permit from the Mac's relay. Two steps: the key and
/// the rest first, then — where the Mac pushes through a relay — the handles for that relay.
public enum PushRegister {
    /// A field of the request: left out (the Mac keeps what it has), null (cleared), or a value.
    public enum Field<T: Encodable & Equatable & Sendable>: Equatable, Sendable {
        case keep, clear, set(T)
    }

    public struct Key: Encodable, Equatable, Sendable {
        public let id: String
        /// The key, standard base64.
        public let secret: String
        public init(_ key: Data) { id = PushSeal.kid(key); secret = key.base64EncodedString() }
    }

    public struct Activity: Encodable, Equatable, Sendable {
        public let id: String
        public let handle: String
        public init(id: String, handle: String) { self.id = id; self.handle = handle }
    }

    public struct Look: Encodable, Equatable, Sendable {
        public let classic: Bool
        public let pictures: [String]
        public init(classic: Bool, pictures: [String]) { self.classic = classic; self.pictures = pictures }
    }

    public struct Alerts: Encodable, Equatable, Sendable {
        public let needsYou: Bool
        public let mentions: Bool
        /// The app has a silent sound (`silence.caf`) the Mac may name for a card lit with no ring (lead #2160). Said only
        /// to a Mac that said `quiet` itself: one before takes the alerts strictly, and a field it does not know is a 400.
        public let quiet: Bool
        public init(needsYou: Bool = true, mentions: Bool = true, quiet: Bool = false) {
            self.needsYou = needsYou; self.mentions = mentions; self.quiet = quiet
        }
        private enum Keys: String, CodingKey { case needsYou, mentions, quiet }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(mentions, forKey: .mentions)
            try c.encode(needsYou, forKey: .needsYou)
            if quiet { try c.encode(true, forKey: .quiet) }
        }
    }

    public struct Body: Encodable, Equatable, Sendable {
        public var key: Field<Key> = .keep
        public var relay: Field<String> = .keep
        public var alert: Field<String> = .keep
        public var start: Field<String> = .keep
        public var activity: Field<Activity> = .keep
        public var look: Field<Look> = .keep
        public var alerts: Field<Alerts> = .keep

        public init() {}

        private enum Keys: String, CodingKey { case key, relay, alert, start, activity, look, alerts }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: Keys.self)
            func put<T>(_ field: Field<T>, _ k: Keys) throws {
                switch field {
                case .keep: break
                case .clear: try c.encodeNil(forKey: k)
                case .set(let v): try c.encode(v, forKey: k)
                }
            }
            try put(key, .key); try put(relay, .relay); try put(alert, .alert); try put(start, .start)
            try put(activity, .activity); try put(look, .look); try put(alerts, .alerts)
        }
    }

    /// The Mac's answer: how it pushes, through which relay, whether it pushes to this phone now.
    public struct Answer: Decodable, Equatable, Sendable {
        public let mode: String
        public let relay: String?
        public let pushing: Bool
        /// The relay did not take a handle the phone made (400 `bad-handle`: it changed its keys): a new permit is to be
        /// had before the handles are made again (docs/push-v0.md §2.7, lead #1648). Said until they are; never by a
        /// Mac before it.
        public let newPermit: Bool
        /// How the relay is trusted (lead #1720): its own certificate's pin, the system's trust, or not said.
        public let relayTrust: RelayTrust
        public var relayPin: String? { relayTrust.pin }
        /// The card (Live Activity) this Mac keeps, by its id: it ends that one itself, the phone does not (lead
        /// #2017, review #2023, #2036). Nil: none — or a Mac before.
        public let card: String?
        /// The Mac says `card` at all (null or an id): one before (1.5.17) does not, and never keeps a card (review #2149).
        public let saysCard: Bool
        /// The Mac lights the card with no ring for a phone that has the silent sound (lead #2160): the phone then says
        /// it has (`Alerts.quiet`).
        public let quiet: Bool
        /// The Mac pushes the ends of the user's own turns itself (lead #2267): on its card, or as a notification where no
        /// card of its shows — the phone tells none of its own then. False: a Mac before.
        public let results: Bool

        /// `saysCard` not given: as `card` is there or not.
        public init(mode: String, relay: String?, pushing: Bool, newPermit: Bool = false, relayTrust: RelayTrust = .unsaid, card: String? = nil,
                    saysCard: Bool? = nil, quiet: Bool = false, results: Bool = false) {
            self.mode = mode; self.relay = relay; self.pushing = pushing; self.newPermit = newPermit; self.relayTrust = relayTrust
            self.card = card; self.saysCard = saysCard ?? (card != nil); self.quiet = quiet; self.results = results
        }

        private enum Keys: String, CodingKey { case mode, relay, pushing, newPermit, relayPin, card, quiet, results }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            mode = try c.decode(String.self, forKey: .mode)
            relay = try c.decodeIfPresent(String.self, forKey: .relay)
            pushing = try c.decode(Bool.self, forKey: .pushing)
            newPermit = (try? c.decodeIfPresent(Bool.self, forKey: .newPermit)) ?? false
            relayTrust = RelayTrust(c, .relayPin)
            card = (try? c.decodeIfPresent(String.self, forKey: .card)) ?? nil
            saysCard = c.contains(.card)
            quiet = (try? c.decodeIfPresent(Bool.self, forKey: .quiet)) == true
            results = (try? c.decodeIfPresent(Bool.self, forKey: .results)) == true
        }

        public var throughRelay: String? { mode == "relay" ? relay : nil }
    }

    /// How a relay is to be trusted, as a Mac says it (lead #1720, review #1736): by its own certificate (self-signed:
    /// its SHA-256, as a Mac's at pairing); by the system's trust (`relayPin` null — a domain's certificate, or a pin
    /// that is not one); or not said (no `relayPin`: a Mac before) — the one kept with the permit then stays.
    public enum RelayTrust: Equatable, Sendable {
        case unsaid, system, pinned(String)

        public var pin: String? { if case .pinned(let pin) = self { return pin } else { return nil } }

        init<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) {
            guard c.contains(key) else { self = .unsaid; return }
            self = PushRelay.pin((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil).map(RelayTrust.pinned) ?? .system
        }

        /// The pin to talk to the relay with, `kept` the one had with the permit before.
        public func pin(kept: String?) -> String? { self == .unsaid ? kept : pin }
    }

    public enum Outcome: Equatable, Sendable {
        case answered(Answer)
        /// The handles were for another relay than the Mac's now (409): this one, and its certificate's pin where given.
        case otherRelay(String?, trust: RelayTrust = .unsaid)
        /// A Mac before pushes (404): asked again next time.
        case unsupported
    }

    /// What the phone's tokens grant, for one Mac: the alerts' to every Mac, the card's and the start one's to the
    /// current Mac only (null to the others: the card follows one Mac).
    public struct Tokens: Equatable, Sendable {
        public var device: String?
        public var start: String?
        public var activity: (id: String, token: String)?
        public init(device: String? = nil, start: String? = nil, activity: (id: String, token: String)? = nil) {
            self.device = device; self.start = start; self.activity = activity
        }
        public static func == (a: Tokens, b: Tokens) -> Bool {
            a.device == b.device && a.start == b.start && a.activity?.id == b.activity?.id && a.activity?.token == b.activity?.token
        }
    }

    /// The first step: the key, the look and the alerts; on a Mac not the current one, or where the card may not show
    /// (`card` false: turned off on the phone), the card's handles cleared — here already, since a Mac that does not
    /// push through a relay, or a permit not had, leaves no second step to clear them in (review #1619). `start`: a
    /// start token to be given; none (the phone gives it to no Mac, lead #2145), its handle cleared here already too
    /// (review #2149) — the card's own handle left to the second step.
    public static func first(key: Data, look: Look, alerts: Alerts, current: Bool, card: Bool = true, start: Bool = true) -> Body {
        var body = Body()
        body.key = .set(Key(key))
        body.look = .set(look)
        body.alerts = .set(alerts)
        if !current || !card { body.start = .clear; body.activity = .clear }
        if !start { body.start = .clear }
        return body
    }

    /// Whether the second step has a handle to make: a token to the Mac. None (no device token yet, the card off),
    /// it only clears the handles, with no permit — none had or made anew for it (review #1668).
    public static func makes(_ tokens: Tokens, current: Bool, card: Bool = true) -> Bool {
        tokens.device != nil || (current && card && (tokens.start != nil || tokens.activity != nil))
    }

    public struct NoPermit: Error, Equatable {}

    /// The second step: the handles for `relay`, made with its permit, good for 30 days from `now` (no permit: only
    /// where none is made, `makes` false).
    public static func second(relay: String, permit: PushPermit?, tokens: Tokens, env: String, current: Bool, card: Bool = true, now: Date = Date()) throws -> Body {
        let until = Int(now.timeIntervalSince1970) + 30 * 86_400
        func handle(_ kind: PushHandle.Kind, _ token: String) throws -> String {
            guard let permit else { throw NoPermit() }
            return try PushHandle.make(PushHandle.Grant(kind: kind, token: token, env: env, until: until), phone: permit.phone, secret: permit.secret)
        }
        var body = Body()
        body.relay = .set(relay)
        body.alert = try tokens.device.map { .set(try handle(.alert, $0)) } ?? .clear
        if current && card {
            body.start = try tokens.start.map { .set(try handle(.start, $0)) } ?? .clear
            body.activity = try tokens.activity.map { .set(Activity(id: $0.id, handle: try handle(.activity, $0.token))) } ?? .clear
        } else {
            body.start = .clear
            body.activity = .clear
        }
        return body
    }

    /// What came of telling one Mac: its answer (nil: a Mac from before pushes), and whether that answer is what it
    /// holds now — not where the handles were not taken (a relay moved twice, a Mac that stopped knowing pushes between
    /// the steps, a new permit still asked for after one was had: review #1665). One not confirmed is not counted on.
    public struct Reply: Equatable, Sendable {
        public let answer: Answer?
        public let confirmed: Bool
        public init(answer: Answer?, confirmed: Bool) { self.answer = answer; self.confirmed = confirmed }
    }

    /// The telling stopped: the Mac was removed, or is to be asked again, while it went on (review #1663).
    public struct Stopped: Error, Equatable { public init() {} }

    /// One Mac told, in its two steps: the key, the look and the alerts; then, where it pushes through a relay, the
    /// handles made with the phone's permit from that relay (`permit`: the one kept, or a new one — a new one where
    /// `renew`, the Mac having said the relay no longer takes the kept one's handles). A Mac whose relay changed in
    /// between (409) is told again with its new one, once. `still`: asked after each answer and before each request —
    /// false stops it (`Stopped`); `giving`: told of a relay before handles for it are sent, so it is known even if
    /// the answer is lost. With no token to make a handle for, no permit is asked for: the handles are cleared.
    public static func tell(_ api: AgentSwitchAPI, key: Data, look: Look, alerts: Alerts, tokens: Tokens, current: Bool, card: Bool = true, env: String,
                            now: Date = Date(), still: () async -> Bool = { true }, giving: (String) async -> Void = { _ in },
                            permit: (_ relay: String, _ trust: RelayTrust, _ renew: Bool) async throws -> PushPermit) async throws -> Reply {
        func check() async throws { if !(await still()) { throw Stopped() } }
        try await check()
        guard case .answered(let first) = try await api.pushRegister(first(key: key, look: look, alerts: alerts, current: current, card: card, start: tokens.start != nil)) else {
            return Reply(answer: nil, confirmed: true)
        }
        try await check()
        guard var relay = first.throughRelay else { return Reply(answer: first, confirmed: true) }
        var trust = first.relayTrust
        // Nothing to make: the handles cleared, no permit asked for — a new one waits for a token (review #1668).
        let makes = makes(tokens, current: current, card: card)
        var renew = makes && first.newPermit, renewed = false, moved = false
        while true {
            let given = makes ? try await permit(relay, trust, renew) : nil
            if makes { try await check() }
            let body = try second(relay: relay, permit: given, tokens: tokens, env: env, current: current, card: card, now: now)
            renewed = renewed || renew
            renew = false
            await giving(relay)
            try await check()
            let outcome = try await api.pushRegister(body)
            try await check()
            switch outcome {
            case .answered(let answer):
                // Refused between the two steps (review #1653): the handles made again once with a new permit.
                guard answer.newPermit, makes else { return Reply(answer: answer, confirmed: true) }
                guard !renewed else { return Reply(answer: answer, confirmed: false) }
                renew = true
            case .unsupported: return Reply(answer: first, confirmed: false)
            case .otherRelay(let now, let nowTrust):
                guard !moved, let now, now != relay else { return Reply(answer: first, confirmed: false) }
                moved = true
                relay = now
                trust = nowTrust
            }
        }
    }
}

extension AgentSwitchAPI {
    /// `POST /push/register`.
    public func pushRegister(_ body: PushRegister.Body) async throws -> PushRegister.Outcome {
        let data: Data
        do { data = try JSONEncoder().encode(body) } catch { throw APIError.decoding("request body: \(error)") }
        let (reply, response) = try await exchange("POST", ["push", "register"], query: [], body: data)
        switch response.statusCode {
        case 404: return .unsupported
        case 409:
            struct Current: Decodable {
                let relay: String?
                let trust: PushRegister.RelayTrust
                enum Keys: String, CodingKey { case relay, relayPin }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: Keys.self)
                    relay = try c.decodeIfPresent(String.self, forKey: .relay)
                    trust = PushRegister.RelayTrust(c, .relayPin)
                }
            }
            let current = try? JSONDecoder().decode(Current.self, from: reply)
            return .otherRelay(current?.relay, trust: current?.trust ?? .unsaid)
        default:
            return .answered(try Self.decode(reply, response))
        }
    }
}

/// The phone's permit with one relay (§2.5): its id there and the secret its handles are sealed with.
public struct PushPermit: Codable, Equatable, Sendable {
    public let phone: String
    public let secret: Data
    /// The relay's certificate pin it was had with, or as a Mac said it since (lead #1720): revoked with that one.
    public var pin: String?
    public init(phone: String, secret: Data, pin: String? = nil) { self.phone = phone; self.secret = secret; self.pin = pin }
}

/// A relay, as the phone talks to it.
public enum PushRelay {
    public enum Failure: Error, Equatable { case address, refused(Int), answer }

    /// A relay's address as the Mac gives it: `https://`, or `http://` on this machine only (for trying things out).
    public static func url(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), url.user == nil else { return nil }
        if scheme == "https" { return url }
        return scheme == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) ? url : nil
    }

    static func endpoint(_ relay: String, _ path: String) throws -> URL {
        guard let base = url(relay) else { throw Failure.address }
        return base.appendingPathComponent(path)
    }

    /// A pin as a Mac gives it, made the one compared (64 hex digits, lower case); nil where there is none, or it is
    /// not one.
    public static func pin(_ text: String?) -> String? { text.flatMap(CertificatePin.normalize) }

    /// The session a relay is talked to with: where `pin`, one that takes only the certificate with it (lead #1720).
    static func session(pin: String?) -> URLSession {
        guard let pin else { return .shared }
        return URLSession(configuration: PinnedSessionTransport.defaultConfiguration(), delegate: PinnedTrustDelegate(fingerprint: pin), delegateQueue: nil)
    }

    /// A new permit: `POST <relay>/v1/phones` — where `pin`, from a relay showing that certificate only.
    public static func permit(_ relay: String, pin: String?) async throws -> PushPermit {
        let session = session(pin: pin)
        defer { if pin != nil { session.finishTasksAndInvalidate() } }
        var got = try await permit(relay, session: session)
        got.pin = pin
        return got
    }

    /// `POST <relay>/v1/phones/revoke` with the pin `permit` was had with (or last given).
    public static func revoke(_ relay: String, permit: PushPermit) async throws {
        let session = session(pin: permit.pin)
        defer { if permit.pin != nil { session.finishTasksAndInvalidate() } }
        try await revoke(relay, permit: permit, session: session)
    }

    /// A new permit: `POST <relay>/v1/phones`.
    public static func permit(_ relay: String, session: URLSession) async throws -> PushPermit {
        var req = URLRequest(url: try endpoint(relay, "v1/phones"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.refused(status) }
        struct Given: Decodable { let phone: String; let secret: String }
        guard let given = try? JSONDecoder().decode(Given.self, from: data), let secret = Base64URL.decode(given.secret), secret.count == 32,
              !given.phone.isEmpty, !given.phone.contains(".") else { throw Failure.answer }
        return PushPermit(phone: given.phone, secret: secret)
    }

    /// `POST <relay>/v1/phones/revoke`: the handles made with `permit` stop working.
    public static func revoke(_ relay: String, permit: PushPermit, session: URLSession) async throws {
        var req = URLRequest(url: try endpoint(relay, "v1/phones/revoke"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["phone": permit.phone, "proof": PushHandle.revokeProof(phone: permit.phone, secret: permit.secret)])
        let (_, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 204 || status == 200 else { throw Failure.refused(status) }
    }
}

/// The permits, one per relay, in the app's own keychain: this device only, readable after the first unlock.
public enum PushPermitStore {
    static let service = "com.agentswitch.push-relay"

    private static func query(_ relay: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let relay { q[kSecAttrAccount as String] = relay }
        return q
    }

    public static func load(_ relay: String) -> PushPermit? {
        if case .kept(let permit) = find(relay) { return permit }
        return nil
    }

    /// What the keychain has for `relay`: a permit, none, or what could not be read now (locked, failed) — to be
    /// tried again, not taken for none (review #1664).
    public enum Found: Equatable { case kept(PushPermit), none, unreadable }

    public static func find(_ relay: String) -> Found {
        var q = query(relay)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return .none }
        guard status == errSecSuccess, let data = out as? Data else { return .unreadable }
        guard let permit = try? JSONDecoder().decode(PushPermit.self, from: data) else { return .none }   // not one: nothing to revoke
        return .kept(permit)
    }

    @discardableResult
    public static func save(_ permit: PushPermit, for relay: String) -> Bool {
        guard let data = try? JSONEncoder().encode(permit) else { return false }
        let update: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(relay) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(relay)
        add.merge(update) { _, new in new }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Gone, or never there: true.
    @discardableResult
    public static func remove(_ relay: String) -> Bool {
        let status = SecItemDelete(query(relay) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Every relay the phone has a permit with.
    public static func relays() -> [String] {
        var q = query(nil)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// Permits put aside to be revoked (a Mac removed, review #1613): kept in the keychain until the relay has the
/// revocation, then gone — a phone offline when the Mac went, or a relay that did not answer, tries again with the next
/// registration. One per permit; this device only, readable after the first unlock.
public enum PushRevokeStore {
    static let service = "com.agentswitch.push-revoke"

    public struct Pending: Codable, Equatable, Sendable {
        public let relay: String
        public let permit: PushPermit
        /// When it was put aside: one never taken is let go after `keep`.
        public let since: Date

        public init(relay: String, permit: PushPermit, since: Date) {
            self.relay = relay
            self.permit = permit
            self.since = since
        }
    }

    /// How long one is tried for.
    public static let keep: TimeInterval = 30 * 86_400

    private static func query(_ phone: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let phone { q[kSecAttrAccount as String] = phone }
        return q
    }

    @discardableResult
    public static func add(_ pending: Pending) -> Bool {
        guard let data = try? JSONEncoder().encode(pending) else { return false }
        let update: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query(pending.permit.phone) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = query(pending.permit.phone)
        add.merge(update) { _, new in new }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    public static func all() -> [Pending] {
        var q = query(nil)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [Data] else { return [] }
        return items.compactMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }

    public static func remove(_ phone: String) { SecItemDelete(query(phone) as CFDictionary) }

    /// What became of one tried: done (the relay has it, or will never take it: a proof it does not know), or tried
    /// again later — but not past `keep`.
    public static func done(after error: Error?, since: Date, now: Date) -> Bool {
        guard let error else { return true }
        if case PushRelay.Failure.refused(400) = error { return true }
        if case PushRelay.Failure.address = error { return true }
        return now.timeIntervalSince(since) >= keep
    }
}
