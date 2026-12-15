import AgentSwitchKit
import AgentSwitchLive
import Foundation
import os
import UIKit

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
        guard still(mac, asked) else { return false }
        told[mac] = (what, at)
        answers[mac] = answer
        withDevice[mac] = what.tokens.device != nil
        // Every relay it was given handles for, past this launch: one removed while it can not be reached still has
        // them revoked — and a Mac gone over to pushing itself still holds those it had (review #1628).
        if let relay = answer?.throughRelay { Self.keepRelay(relay, of: mac) }
        return true
    }

    /// Mac `mac` is where it was in its asking (`ask`): not to be asked again since, not removed.
    func still(_ mac: String, _ asked: Int) -> Bool { asking[mac, default: 0] == asked }

    /// Handles for `relay` about to go to Mac `mac`: the relay kept as one it was given handles for first, so a Mac
    /// removed with the answer lost still has them revoked (review #1663). False where it is not to be told now.
    func giving(_ relay: String, to mac: String, _ asked: Int) -> Bool {
        guard still(mac, asked) else { return false }
        Self.keepRelay(relay, of: mac)
        return true
    }

    /// The answer not confirmed (review #1665): not counted on, the Mac asked again with the next pass.
    func unconfirmed(_ mac: String, _ asked: Int) {
        guard still(mac, asked) else { return }
        told[mac] = nil
        answers[mac] = nil
        withDevice[mac] = nil
    }

    /// The Mac pushes this phone's notifications: it said so, to a registration with a device token — a card's tokens
    /// alone are not notifications (review #1613).
    func pushes(_ mac: String) -> Bool {
        answers[mac]?.pushing == true && withDevice[mac] == true
    }

    /// Mac `mac` pushes this phone the ends of the user's own turns itself (lead #2267): the phone tells none of its own.
    func tellsResults(_ mac: String) -> Bool { pushes(mac) && answers[mac]?.results == true }

    /// The card (Live Activity) Mac `mac` said it keeps, by its id: that one it ends itself (review #2023, #2036).
    func keepsCard(_ mac: String) -> String? { answers[mac]?.card }

    /// Mac `mac` may come to keep the card: it pushes through a relay and says which card it keeps, or it has not
    /// answered yet. A Mac that answered it pushes no other way, one that says nothing of a card (1.5.17, review #2149),
    /// or one before pushes (no answer), never will.
    func mayKeepCard(_ mac: String) -> Bool {
        guard told[mac] != nil else { return true }
        return answers[mac].map { $0.throughRelay != nil && $0.saysCard } ?? false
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

    /// Mac `mac` removed: nothing more told to it or taken from it; the relays it was given handles for written down
    /// as to be put aside — kept past launches, before they are let go of as its own (review #1664) — and put aside at
    /// the next pass.
    func forget(_ mac: String) {
        let relays = Set((answers[mac]?.throughRelay).map { [$0] } ?? []).union(Self.relays[mac] ?? [])
        var pending = Self.forgetting
        pending[mac] = Array(Set(pending[mac] ?? []).union(relays)).sorted()
        Self.forgetting = pending
        told[mac] = nil
        answers[mac] = nil
        withDevice[mac] = nil
        asking[mac, default: 0] += 1
        var all = Self.relays
        all[mac] = nil
        Self.relays = all
    }

    /// The relays of Macs removed whose permits are still to be put aside, by Mac: not secret (addresses).
    private nonisolated static let forgettingKey = "pushForgetting"
    nonisolated static var forgetting: [String: [String]] {
        get { UserDefaults.standard.dictionary(forKey: forgettingKey) as? [String: [String]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: forgettingKey) }
    }

    /// The permits with removed Macs' relays put aside, to be revoked; what could not be kept to be tried at the next
    /// pass. The relays put aside.
    func putAside(now: Date = Date()) -> Set<String> {
        var pending = Self.forgetting, done = Set<String>()
        for (mac, relays) in pending {
            var left: [String] = []
            for relay in relays {
                let permit: PushPermit
                switch PushPermitStore.find(relay) {
                case .kept(let kept): permit = kept
                case .none: continue   // none had: nothing to revoke
                case .unreadable:
                    Self.log.error("a relay permit to put aside could not be read; tried again")
                    left.append(relay)
                    continue
                }
                if PushRevokeStore.add(.init(relay: relay, permit: permit, since: now)) {
                    // Not let go of until it is gone from the kept ones: else given to another Mac, put aside.
                    if PushPermitStore.remove(relay) {
                        done.insert(relay)
                    } else {
                        Self.log.error("a relay permit put aside could not be removed; tried again")
                        left.append(relay)
                    }
                } else {
                    Self.log.error("a relay permit could not be put aside to revoke; tried again")
                    left.append(relay)
                }
            }
            pending[mac] = left.isEmpty ? nil : left
        }
        Self.forgetting = pending
        return done
    }

    /// The permit with `relay` made anew (the Mac said the relay no longer takes it): every other Mac given handles
    /// for it told again: in another pass where its own telling was confirmed — not otherwise, so two Macs whose
    /// answers are not do not ask each other again and again (review #1668); then with the next pass begun anyway.
    func renewed(_ relay: String, by mac: String, confirmed: Bool) {
        for (other, relays) in Self.relays where other != mac && relays.contains(relay) { again(other) }
        if running && confirmed { again = true }
    }

    /// The permits put aside tried with their relays again: gone once revoked (or never to be).
    nonisolated static func revokePending(now: Date = Date()) async {
        for pending in PushRevokeStore.all() {
            var failure: Error?
            do { try await PushRelay.revoke(pending.relay, permit: pending.permit) } catch { failure = error }   // with its pin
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
    nonisolated static func tell(_ api: AgentSwitchAPI, key: Data, what: Told, env: String, still: @escaping @Sendable () async -> Bool,
                                 giving: @escaping @Sendable (String) async -> Bool) async throws -> (reply: PushRegister.Reply, renewed: String?) {
        let renewal = Renewal()
        let reply = try await PushRegister.tell(api, key: key, look: what.look, alerts: what.alerts, tokens: what.tokens, current: what.current,
                                                card: what.card, env: env, still: still, giving: { _ = await giving($0) }) { relay, trust, renew in
            let (given, anew) = try await permit(relay, trust: trust, renew: renew)
            if anew { renewal.relay = relay }
            return given
        }
        return (reply, renewal.relay)
    }

    private final class Renewal: @unchecked Sendable { var relay: String? }

    /// The phone's permit with `relay`: the one kept, or a new one asked for and kept — anew where `renew` (the relay
    /// changed its keys: the kept one's handles are refused, review #1615), unless the kept one was made anew within
    /// the last minute: the refusal a Mac still says was of the one before, and its handles made with this one end it
    /// (review #1668: one new permit shared by the Macs of a relay, not one each, asking each other again). Whether it
    /// was made anew for `renew`.
    /// `trust`: the relay's certificate as the Mac said it (lead #1720) — a new permit had only from a relay showing
    /// it; the kept one's taken as its own, to be revoked with: not where the Mac did not say (a Mac before), and only
    /// once written — not kept, the telling fails and is tried again (review #1736).
    nonisolated static func permit(_ relay: String, trust: PushRegister.RelayTrust, renew: Bool = false, now: Date = Date()) async throws -> (PushPermit, anew: Bool) {
        // Still to be put aside for a removed Mac: neither used again nor written over (review #1664).
        if forgetting.values.contains(where: { $0.contains(relay) }) { throw PushRegister.Stopped() }
        switch PushPermitStore.find(relay) {
        case .kept(var kept) where !renew || made.recently(relay, now: now):
            let pin = trust.pin(kept: kept.pin)
            if kept.pin != pin {
                kept.pin = pin
                guard PushPermitStore.save(kept, for: relay) else {
                    log.error("a relay permit's pin could not be kept; tried again")
                    throw PushRelay.Failure.answer
                }
            }
            return (kept, false)
        // Not read now (the keychain locked): not written over with another, tried again later (review #1679).
        case .unreadable: throw PushRelay.Failure.answer
        default: break
        }
        let permit = try await PushRelay.permit(relay, pin: trust.pin)
        // Not kept: no handles made with it — the next would be made with another — and put aside to be revoked.
        guard PushPermitStore.save(permit, for: relay) else {
            PushRevokeStore.add(.init(relay: relay, permit: permit, since: now))
            log.error("a relay permit could not be kept")
            throw PushRelay.Failure.answer
        }
        made.mark(relay, now: now)
        log.notice("relay permit received\(renew ? " (anew)" : "", privacy: .public)")
        return (permit, renew)
    }

    /// When each relay's permit was last made, this launch.
    private nonisolated static let made = Made()
    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var at: [String: Date] = [:]
        func mark(_ relay: String, now: Date) { lock.withLock { at[relay] = now } }
        func recently(_ relay: String, now: Date) -> Bool {
            lock.withLock { at[relay].map { now.timeIntervalSince($0) < 60 } ?? false }
        }
    }
}

/// Time asked of the system to finish something behind: given back once, by `end` or as the system takes it back.
@MainActor
final class BackgroundHold {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in MainActor.assumeIsolated { self?.end() } }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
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
            // The card follows the current Mac alone: the others are told to drop its handles. The start token is
            // given to none (lead #2145, A): a card the Mac starts gets no token the phone can hand on to it (seen in
            // the simulator), so it could not be updated after — the app starts the card, the Mac updates and ends it.
            let card = current && cards
            let tokens = PushRegister.Tokens(device: push.device, start: nil,
                                             activity: card ? push.activity.map { (id: $0.id, token: $0.token) } : nil)
            // The silent sound said to have only to a Mac that said `quiet` in its last answer (lead #2160).
            let quiet = pushRegistrar.answers[mac.fingerprint]?.quiet == true
            let what = PushRegistrar.Told(kid: keys.kid, look: pushRegistrar.look, alerts: PushRegister.Alerts(quiet: quiet), tokens: tokens, current: current, card: card)
            guard pushRegistrar.needs(mac.fingerprint, what, now: now) else { continue }
            let asked = pushRegistrar.ask(mac.fingerprint)
            let key = keys.current, fp = mac.fingerprint
            // Asked between its steps (review #1663): removed or to be asked again meanwhile, it is told no more.
            let still: @Sendable () async -> Bool = { await MainActor.run { self.pushRegistrar.still(fp, asked) } }
            let giving: @Sendable (String) async -> Bool = { relay in await MainActor.run { self.pushRegistrar.giving(relay, to: fp, asked) } }
            do {
                let told: (reply: PushRegister.Reply, renewed: String?)
                if current {
                    // Not connected yet: told once it is (connectionChanged).
                    guard let api, connection.endpoint != nil else { continue }
                    told = try await PushRegistrar.tell(api, key: key, what: what, env: env, still: still, giving: giving)
                } else {
                    told = try await onOtherMac(fp) { try await PushRegistrar.tell($0, key: key, what: what, env: env, still: still, giving: giving) }
                }
                if let relay = told.renewed { pushRegistrar.renewed(relay, by: fp, confirmed: told.reply.confirmed) }
                let answer = told.reply.answer
                guard told.reply.confirmed else {
                    pushRegistrar.unconfirmed(fp, asked)
                    PushRegistrar.log.notice("a Mac's answer not confirmed; asked again later")
                    continue
                }
                let taken = pushRegistrar.record(fp, asked: asked, what, answer: answer, at: now)
                // A Mac that says `quiet` and was not yet told of the silent sound: told once more, in the next pass.
                if taken, answer?.quiet == true, !what.alerts.quiet { registerPush() }
                PushRegistrar.log.notice("registered with a Mac: \(answer.map { "\($0.mode), pushing \($0.pushing)" } ?? "not supported", privacy: .public)\(taken ? "" : " (not taken: asked again since)", privacy: .public)")
            } catch is PushRegister.Stopped {
                // Asked again or removed: nothing to undo; a relay still to be put aside: not counted on meanwhile.
                pushRegistrar.unconfirmed(fp, asked)
                PushRegistrar.log.notice("registering with a Mac stopped: removed or asked again meanwhile")
            } catch {
                // What it held is not known now (review #1680): not counted on, asked again with the next pass.
                pushRegistrar.unconfirmed(fp, asked)
                PushRegistrar.log.error("registering with a Mac failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// Gone behind with a card the current Mac does not keep yet (lead #2145, A): the app kept awake till it does — the
    /// card's token come and told — `cardHoldFor` at most, so the Mac can update and end the card the app started just
    /// before. Not where the Mac will not keep it (it pushes no other way than a relay's, or it is from before).
    func holdForCard() {
        cardHold?.cancel()
        guard PushTokens.enabled, let mac = profile?.fingerprint, pushRegistrar.mayKeepCard(mac) else { return }
        guard let id = LiveCardKeeping.pick(live.cardIDs, keptByMac: pushRegistrar.keepsCard(mac)), pushRegistrar.keepsCard(mac) != id else { return }
        let hold = BackgroundHold(name: "card token")
        PushRegistrar.log.notice("kept awake behind till the Mac keeps the card")
        // Its token here already but not taken (a telling that failed, review #2150): told again now, and once more
        // halfway — a pass at a time, only what the Mac does not hold (`begin`, `needs`).
        let tellAgain = { [weak self] in if let self, self.push.activity?.id == id, self.pushRegistrar.keepsCard(mac) != id { self.registerPush() } }
        tellAgain()
        cardHold = Task { [weak self] in
            let until = Date().addingTimeInterval(Self.cardHoldFor)
            var toldAgain = false
            // Asked again each time (review #2149): still the current Mac, still one that may keep the card, the card
            // still there, the app still behind.
            while Date() < until, !Task.isCancelled, let self, !self.inFront, self.profile?.fingerprint == mac,
                  self.pushRegistrar.mayKeepCard(mac), self.live.cardIDs.contains(id), self.pushRegistrar.keepsCard(mac) != id {
                if !toldAgain, until.timeIntervalSinceNow < Self.cardHoldFor / 2 { toldAgain = true; tellAgain() }
                try? await Task.sleep(for: .milliseconds(250))
            }
            PushRegistrar.log.notice("awake behind no more: \(self?.pushRegistrar.keepsCard(mac) == id ? "the Mac keeps the card" : "not kept", privacy: .public)")
            hold.end()
        }
    }

    /// How long the app is kept awake behind for the Mac to keep its card.
    static let cardHoldFor: TimeInterval = 20

    /// Tells the current Mac whether the app is in front (lead #2238, `PushFront`): `true` as it comes to the front or
    /// connects, and again once `PushFront.every` has gone since — not each time it is back from a moment inactive
    /// (Notification Center, Face ID: in front still); `false` once as it goes to the background, to the Mac told `true`
    /// (another one since: that one's ends by itself within the minute). One telling at a time: asked while one is on
    /// its way, what is told next is worked out once it is back, as things are then (review #2249) — never a `true` gone
    /// stale before a `false`. Not to a Mac from before (404), this launch.
    func tellFront() {
        guard PushTokens.enabled else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "uiDemo") { return }
        #endif
        // Time asked at once to say `false` behind, before a telling on its way is back.
        if frontBehind, frontTold != nil, frontHold == nil { frontHold = BackgroundHold(name: "front") }
        guard !frontTelling else { frontAsked = true; return }
        frontTelling = true
        Task { [weak self] in await self?.frontPass() }
    }

    /// Behind as the scene last said, or as the app was launched (for a push or a task, no scene change yet).
    private var frontBehind: Bool { sceneBehind || UIApplication.shared.applicationState == .background }

    private func frontPass() async {
        frontAgain?.cancel()
        frontAgain = nil
        repeat {
            frontAsked = false
            let mac = profile?.fingerprint
            if let told = frontTold, frontBehind || told.mac != mac {
                frontTold = nil
                if told.mac == mac, let api { _ = try? await api.pushFront(false) }
                frontAsked = true   // looked at again: another Mac may be told `true` now
                continue
            }
            guard !frontBehind, let mac, let api, connection.endpoint != nil, !frontUnknown.contains(mac) else { continue }
            if let told = frontTold, Date() < told.again { continue }
            // Counted as told as it goes: behind meanwhile, `false` follows it.
            frontTold = (mac, Date().addingTimeInterval(PushFront.every))
            do {
                if try await api.pushFront(true) == .unknown {
                    frontUnknown.insert(mac)
                    frontTold = nil
                }
            } catch let error as APIError where error.isNetworkFailure {
                // Not there, perhaps: soon again. A Mac that refused it (pushes off) is not asked again soon.
                frontTold = (mac, Date().addingTimeInterval(PushFront.retry))
            } catch {}
        } while frontAsked
        frontTelling = false
        frontHold?.end()
        frontHold = nil
        // Said again when it is due.
        if let told = frontTold, !frontBehind {
            frontAgain = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0.1, told.again.timeIntervalSinceNow)))
                if !Task.isCancelled { self?.tellFront() }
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
