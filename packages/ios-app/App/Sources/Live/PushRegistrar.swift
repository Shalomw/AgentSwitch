import AgentSwitchKit
import AgentSwitchLive
import Foundation
import os

/// What the phone last told each paired Mac of how to push to it (push-v2-plan.md §2.7), and how each answered: a
/// pass tells a Mac only what changed since — or everything again once a day — one pass at a time.
@MainActor
final class PushRegistrar {
    nonisolated static let log = Logger(subsystem: "com.agentswitch.ios", category: "push")

    /// What one Mac is told, but for the key's bytes and the handles (made anew each time).
    struct Told: Equatable, Sendable {
        let kid: String
        let look: PushRegister.Look
        let alerts: PushRegister.Alerts
        let tokens: PushRegister.Tokens
        let current: Bool
        /// The card may show (current Mac only): its handles are given, else cleared.
        let card: Bool
    }

    private var told: [String: (what: Told, at: Date)] = [:]
    /// Each Mac's answer, by its fingerprint: how it pushes, and whether to this phone now — as confirmed since it was
    /// last to be asked again (review #1629: none while it is).
    private(set) var answers: [String: PushRegister.Answer] = [:]
    /// Whether each Mac's answer came to a registration with a device token.
    private var withDevice: [String: Bool] = [:]
    /// Each Mac's asking, counted up as it is to be asked again or is removed: an answer to an asking before is not
    /// taken (review #1628, #1629).
    private var asking: [String: Int] = [:]
    /// Macs removed, their relays' permits to be put aside at the next pass — after any telling still on its way.
    private var forgetting: [String: Set<String>] = [:]
    /// The Live Activity's look as last drawn (`syncLive`): its classic or pixel marks, the avatars drawn as pictures.
    var look = PushRegister.Look(classic: true, pictures: [])
    private var running = false
    private var again = false

    func needs(_ mac: String, _ what: Told, now: Date) -> Bool {
        guard let last = told[mac] else { return true }
        return last.what != what || now.timeIntervalSince(last.at) >= 86_400
    }

    /// Where Mac `mac` is in its asking now: handed back to `record`.
    func ask(_ mac: String) -> Int { asking[mac, default: 0] }

    /// `answer` nil: a Mac from before pushes (404), asked again with the next change, the next day or the next
    /// connection to it. Not taken where the Mac was to be asked again, or removed, since `asked`: false.
    @discardableResult
    func record(_ mac: String, asked: Int, _ what: Told, answer: PushRegister.Answer?, at: Date) -> Bool {
        guard asking[mac, default: 0] == asked, forgetting[mac] == nil else { return false }
        told[mac] = (what, at)
        answers[mac] = answer
        withDevice[mac] = what.tokens.device != nil
        // Every relay it was given handles for, past this launch: one removed while it can not be reached still has
        // them revoked — and a Mac gone over to pushing itself still holds those it had (review #1628).
        if let relay = answer?.throughRelay { Self.keepRelay(relay, of: mac) }
        return true
    }

    /// The Mac pushes this phone's notifications: it said so, to a registration with a device token — a card's tokens
    /// alone are not notifications (review #1613).
    func pushes(_ mac: String) -> Bool {
        answers[mac]?.pushing == true && withDevice[mac] == true
    }

    /// The relays each paired Mac was given handles for, by its fingerprint: not secret (addresses).
    private static let relaysKey = "pushRelays"
    static var relays: [String: [String]] {
        get {
            let kept = UserDefaults.standard.dictionary(forKey: relaysKey) ?? [:]
            return kept.compactMapValues { ($0 as? [String]) ?? ($0 as? String).map { [$0] } }
        }
        set { UserDefaults.standard.set(newValue, forKey: relaysKey) }
    }

    private static func keepRelay(_ relay: String, of mac: String) {
        var all = relays
        guard all[mac]?.contains(relay) != true else { return }
        all[mac, default: []].append(relay)
        relays = all
    }

    /// Told all again at the next pass (a new connection to it, a new key, a new permit): what it answered before not
    /// counted on meanwhile.
    func again(_ mac: String? = nil) {
        let macs = mac.map { [$0] } ?? Array(Set(told.keys).union(answers.keys))
        for m in macs {
            told[m] = nil
            answers[m] = nil
            withDevice[m] = nil
            asking[m, default: 0] += 1
        }
    }

    /// Mac `mac` removed: nothing more told to it or taken from it; the permits of the relays it was given handles for
    /// put aside to be revoked at the next pass.
    func forget(_ mac: String) {
        let relays = Set((answers[mac]?.throughRelay).map { [$0] } ?? []).union(Self.relays[mac] ?? [])
        told[mac] = nil
        answers[mac] = nil
        withDevice[mac] = nil
        asking[mac, default: 0] += 1
        forgetting[mac, default: []].formUnion(relays)
        var all = Self.relays
        all[mac] = nil
        Self.relays = all
    }

    /// The Macs removed since the last pass: their relays' permits put aside, to be revoked; the relays.
    func putAside(now: Date = Date()) -> Set<String> {
        let relays = forgetting.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        forgetting = [:]
        for relay in relays {
            guard let permit = PushPermitStore.load(relay) else { continue }
            if PushRevokeStore.add(.init(relay: relay, permit: permit, since: now)) {
                PushPermitStore.remove(relay)
            } else {
                Self.log.error("a relay permit could not be put aside to revoke")
            }
        }
        return relays
    }

    /// The permit with `relay` made anew (the Mac said the relay no longer takes it): every other Mac given handles
    /// for it told again, in another pass.
    func renewed(_ relay: String, by mac: String) {
        for (other, relays) in Self.relays where other != mac && relays.contains(relay) { again(other) }
        if running { again = true }
    }

    /// The permits put aside tried with their relays again: gone once revoked (or never to be).
    nonisolated static func revokePending(now: Date = Date()) async {
        for pending in PushRevokeStore.all() {
            var failure: Error?
            do { try await PushRelay.revoke(pending.relay, permit: pending.permit) } catch { failure = error }
            if PushRevokeStore.done(after: failure, since: pending.since, now: now) {
                PushRevokeStore.remove(pending.permit.phone)
                log.notice("relay permit revoked\(failure == nil ? "" : " (given up)", privacy: .public)")
            } else {
                log.error("revoking a relay permit failed; tried again later")
            }
        }
    }

    /// A pass may start: none is running. Asked while one runs, another follows it.
    func begin() -> Bool {
        if running { again = true; return false }
        running = true
        return true
    }

    /// The pass ended: true when another is to follow.
    func finish() -> Bool {
        if again { again = false; return true }
        running = false
        return false
    }

    /// One Mac told; and the relay whose permit was made anew for it, if one was.
    nonisolated static func tell(_ api: AgentSwitchAPI, key: Data, what: Told, env: String) async throws -> (answer: PushRegister.Answer?, renewed: String?) {
        let renewal = Renewal()
        let answer = try await PushRegister.tell(api, key: key, look: what.look, alerts: what.alerts, tokens: what.tokens, current: what.current,
                                                 card: what.card, env: env) { relay, renew in
            if renew { renewal.relay = relay }
            return try await permit(relay, renew: renew)
        }
        return (answer, renewal.relay)
    }

    private final class Renewal: @unchecked Sendable { var relay: String? }

    /// The phone's permit with `relay`: the one kept, or a new one asked for and kept — anew where `renew` (the relay
    /// changed its keys: the kept one's handles are refused, review #1615).
    nonisolated static func permit(_ relay: String, renew: Bool = false) async throws -> PushPermit {
        if !renew, let kept = PushPermitStore.load(relay) { return kept }
        let permit = try await PushRelay.permit(relay)
        PushPermitStore.save(permit, for: relay)
        log.notice("relay permit received\(renew ? " (anew)" : "", privacy: .public)")
        return permit
    }
}

extension AppModel {
    /// Tells every paired Mac how to push to this phone (push-v2-plan.md §2.7) — what changed since it was last told,
    /// all of it once a day: launched, back in front, a token changed, the current Mac changed, the card's look
    /// changed. Nothing where the build may not receive pushes. `again`: this Mac is told all anew.
    func registerPush(again mac: String? = nil) {
        guard let env = PushTokens.environment else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "uiDemo") { return }
        #endif
        if let mac { pushRegistrar.again(mac) }
        guard pushRegistrar.begin() else { return }
        Task {
            repeat { await pushPass(env: env) } while pushRegistrar.finish()
        }
    }

    private func pushPass(env: String) async {
        guard let keys = PushKeyStore.ensure() else { PushRegistrar.log.error("no push key"); return }
        // Macs removed since the last pass — after any telling to them still on its way then — have their relays'
        // permits put aside; those are revoked now or with a later pass (review #1628).
        if !pushRegistrar.putAside().isEmpty { pushRegistrar.again() }
        await PushRegistrar.revokePending()
        let now = Date()
        // The card's tokens only while the card may show: turned off here or in iOS settings, the Mac starts none
        // (review #1613).
        let cards = live.enabled && live.allowed
        for mac in macs.servers {
            // Removed since the pass began: not told.
            guard macs.servers.contains(where: { $0.fingerprint == mac.fingerprint }) else { continue }
            let current = mac.fingerprint == profile?.fingerprint
            // The card follows the current Mac alone: the others are told to drop its handles.
            let card = current && cards
            let tokens = PushRegister.Tokens(device: push.device, start: card ? push.start : nil,
                                             activity: card ? push.activity.map { (id: $0.id, token: $0.token) } : nil)
            let what = PushRegistrar.Told(kid: keys.kid, look: pushRegistrar.look, alerts: PushRegister.Alerts(), tokens: tokens, current: current, card: card)
            guard pushRegistrar.needs(mac.fingerprint, what, now: now) else { continue }
            let asked = pushRegistrar.ask(mac.fingerprint)
            let key = keys.current
            do {
                let told: (answer: PushRegister.Answer?, renewed: String?)
                if current {
                    // Not connected yet: told once it is (connectionChanged).
                    guard let api, connection.endpoint != nil else { continue }
                    told = try await PushRegistrar.tell(api, key: key, what: what, env: env)
                } else {
                    told = try await onOtherMac(mac.fingerprint) { try await PushRegistrar.tell($0, key: key, what: what, env: env) }
                }
                if let relay = told.renewed { pushRegistrar.renewed(relay, by: mac.fingerprint) }
                let taken = pushRegistrar.record(mac.fingerprint, asked: asked, what, answer: told.answer, at: now)
                PushRegistrar.log.notice("registered with a Mac: \(told.answer.map { "\($0.mode), pushing \($0.pushing)" } ?? "not supported", privacy: .public)\(taken ? "" : " (not taken: asked again since)", privacy: .public)")
            } catch {
                PushRegistrar.log.error("registering with a Mac failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// A Mac removed: the key it knew is put aside (kept seven days, for what is still on its way), and at the next
    /// pass — once a telling on its way has come back — the permits with its relays put aside and revoked (the handles
    /// it holds stop working), the Macs left told the new key and new handles.
    func pushForgot(_ mac: String) {
        guard PushTokens.enabled else { return }
        pushRegistrar.forget(mac)
        if var keys = PushKeyStore.ensure() {
            keys.rotate()
            PushKeyStore.save(keys)
        }
        registerPush()
    }
}
