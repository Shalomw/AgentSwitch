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
    /// Each Mac's answer, by its fingerprint: how it pushes, and whether to this phone now.
    private(set) var answers: [String: PushRegister.Answer] = [:]
    /// The Live Activity's look as last drawn (`syncLive`): its classic or pixel marks, the avatars drawn as pictures.
    var look = PushRegister.Look(classic: true, pictures: [])
    private var running = false
    private var again = false

    func needs(_ mac: String, _ what: Told, now: Date) -> Bool {
        guard let last = told[mac] else { return true }
        return last.what != what || now.timeIntervalSince(last.at) >= 86_400
    }

    /// `answer` nil: a Mac from before pushes (404), asked again with the next change, the next day or the next
    /// connection to it.
    func record(_ mac: String, _ what: Told, answer: PushRegister.Answer?, at: Date) {
        told[mac] = (what, at)
        answers[mac] = answer
        withDevice[mac] = what.tokens.device != nil
        // Its relay kept past this launch: a Mac removed while it can not be reached still has its permit revoked.
        var relays = Self.relays
        relays[mac] = answer?.throughRelay
        Self.relays = relays
    }

    /// The Mac pushes this phone's notifications: it said so, and it was told where to send them (a device token) —
    /// a card's tokens alone are not notifications (review #1613).
    func pushes(_ mac: String) -> Bool {
        answers[mac]?.pushing == true && withDevice[mac] == true
    }

    /// Whether each Mac's answer came to a registration with a device token (kept while it is asked again).
    private var withDevice: [String: Bool] = [:]

    /// The relay each paired Mac pushes through, by its fingerprint, as it last said: not secret (an address).
    private static let relaysKey = "pushRelays"
    static var relays: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: relaysKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: relaysKey) }
    }

    /// Mac `mac`'s relay: as it answered this launch, or as it last did.
    func relay(of mac: String) -> String? { answers[mac]?.throughRelay ?? Self.relays[mac] }

    /// Told all again at the next pass (a new connection to it, a new key).
    func again(_ mac: String? = nil) {
        if let mac { told[mac] = nil } else { told = [:] }
    }

    func forget(_ mac: String) {
        told[mac] = nil
        answers[mac] = nil
        withDevice[mac] = nil
        var relays = Self.relays
        relays[mac] = nil
        Self.relays = relays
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

    nonisolated static func tell(_ api: AgentSwitchAPI, key: Data, what: Told, env: String) async throws -> PushRegister.Answer? {
        try await PushRegister.tell(api, key: key, look: what.look, alerts: what.alerts, tokens: what.tokens, current: what.current, card: what.card, env: env,
                                    permit: permit)
    }

    /// The phone's permit with `relay`: the one kept, or a new one asked for and kept.
    nonisolated static func permit(_ relay: String) async throws -> PushPermit {
        if let kept = PushPermitStore.load(relay) { return kept }
        let permit = try await PushRelay.permit(relay)
        PushPermitStore.save(permit, for: relay)
        log.notice("relay permit received")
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
        await PushRegistrar.revokePending()
        let now = Date()
        // The card's tokens only while the card may show: turned off here or in iOS settings, the Mac starts none
        // (review #1613).
        let cards = live.enabled && live.allowed
        for mac in macs.servers {
            let current = mac.fingerprint == profile?.fingerprint
            // The card follows the current Mac alone: the others are told to drop its handles.
            let card = current && cards
            let tokens = PushRegister.Tokens(device: push.device, start: card ? push.start : nil,
                                             activity: card ? push.activity.map { (id: $0.id, token: $0.token) } : nil)
            let what = PushRegistrar.Told(kid: keys.kid, look: pushRegistrar.look, alerts: PushRegister.Alerts(), tokens: tokens, current: current, card: card)
            guard pushRegistrar.needs(mac.fingerprint, what, now: now) else { continue }
            let key = keys.current
            do {
                let answer: PushRegister.Answer?
                if current {
                    // Not connected yet: told once it is (connectionChanged).
                    guard let api, connection.endpoint != nil else { continue }
                    answer = try await PushRegistrar.tell(api, key: key, what: what, env: env)
                } else {
                    answer = try await onOtherMac(mac.fingerprint) { try await PushRegistrar.tell($0, key: key, what: what, env: env) }
                }
                pushRegistrar.record(mac.fingerprint, what, answer: answer, at: now)
                PushRegistrar.log.notice("registered with a Mac: \(answer.map { "\($0.mode), pushing \($0.pushing)" } ?? "not supported", privacy: .public)")
            } catch {
                PushRegistrar.log.error("registering with a Mac failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// A Mac removed: the key it knew is put aside (kept seven days, for what is still on its way), the permit with
    /// its relay revoked — the handles it holds stop working — and the Macs left told the new key and new handles.
    func pushForgot(_ mac: String) {
        guard PushTokens.enabled else { return }
        // As it answered, or as it last did (kept past launches): offline now, the Mac's relay is still known.
        let relay = pushRegistrar.relay(of: mac)
        pushRegistrar.forget(mac)
        if var keys = PushKeyStore.ensure() {
            keys.rotate()
            PushKeyStore.save(keys)
        }
        // Put aside before it is let go, revoked when the relay can be reached — now, or with a later registration.
        if let relay, let permit = PushPermitStore.load(relay) {
            if PushRevokeStore.add(.init(relay: relay, permit: permit, since: Date())) {
                PushPermitStore.remove(relay)
            } else {
                PushRegistrar.log.error("a relay permit could not be put aside to revoke")
            }
        }
        pushRegistrar.again()
        registerPush()
    }
}
