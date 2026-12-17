import AgentSwitchMacCore
import Foundation

/// Publishes `_agentswitch._tcp` for the daemon's remote port (the daemon owns the socket, so this is a plain
/// registration, not a listener). Re-registers only when name, port or TXT change, or when it stays blocked
/// (`BonjourFollowUp`).
@MainActor
final class BonjourAdvertiser: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    private var service: NetService?
    private var current: BonjourRecord.Advertisement?
    private var published = false
    private var watchdog: Task<Void, Never>?
    /// After `Blocked`: the looks for this Mac's own service, and what they found to resolve.
    private var followUp: Task<Void, Never>?
    private var browser: NetServiceBrowser?
    private var resolving: [NetService] = []
    var onStatus: (@MainActor (StatusLine) -> Void)?

    func update(_ next: BonjourRecord.Advertisement?) {
        guard next != current else { return }
        stopLooking()
        service?.stop()
        service = nil
        current = next
        guard let next else {
            published = false
            onStatus?(StatusLine("Off", .off))
            return
        }
        register(next)
        onStatus?(StatusLine("Publishing", .busy))
        // A registration that neither succeeds nor fails this long is almost always macOS's Local Network privacy
        // holding it (a pending prompt or a denied switch for this app).
        let s = service
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BonjourFollowUp.publishTimeout))
            guard let self, !Task.isCancelled, !self.published, self.service === s else { return }
            self.onStatus?(BonjourFollowUp.blocked)
            self.follow()
        }
    }

    private func register(_ advertisement: BonjourRecord.Advertisement) {
        published = false
        let s = NetService(domain: BonjourRecord.domain, type: BonjourRecord.serviceType, name: advertisement.name, port: Int32(advertisement.port))
        s.delegate = self
        s.setTXTRecord(NetService.data(fromTXTRecord: advertisement.txt))
        s.publish()
        service = s
    }

    /// Allowed later, macOS publishes without telling the registration (user #3599): the app looks for its own
    /// service, and registers anew only when a minute went by without it (lead #3602, #3603).
    private func follow() {
        followUp?.cancel()
        followUp = Task { [weak self] in
            var plan = BonjourFollowUp()
            var wait = plan.firstWait
            while !Task.isCancelled {
                self?.look()
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled, !self.published, let current = self.current else { return }
                let next = plan.missed()
                if next.registerAnew {
                    self.service?.stop()
                    self.register(current)
                }
                wait = next.wait
            }
        }
    }

    /// A browse from scratch: one that macOS refused before the user allowed it does not start by itself.
    private func look() {
        browser?.stop()
        resolving.forEach { $0.stop() }
        resolving = []
        let b = NetServiceBrowser()
        b.delegate = self
        b.searchForServices(ofType: BonjourRecord.serviceType, inDomain: BonjourRecord.domain)
        browser = b
    }

    private func stopLooking() {
        watchdog?.cancel()
        watchdog = nil
        followUp?.cancel()
        followUp = nil
        browser?.stop()
        browser = nil
        resolving.forEach { $0.stop() }
        resolving = []
    }

    private func found(name: String, port: Int, txt: [String: Data]?) {
        guard !published, let current, BonjourFollowUp.isOurs(name: name, port: port, txt: txt, of: current) else { return }
        published = true
        stopLooking()
        onStatus?(BonjourFollowUp.published(port: port))
    }

    nonisolated func netServiceDidPublish(_ sender: NetService) {
        let port = sender.port
        let id = ObjectIdentifier(sender)
        MainActor.assumeIsolated {
            guard id == service.map(ObjectIdentifier.init) else { return }
            published = true
            stopLooking()
            onStatus?(BonjourFollowUp.published(port: port))
        }
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        let id = ObjectIdentifier(sender)
        MainActor.assumeIsolated {
            guard id == service.map(ObjectIdentifier.init) else { return }
            stopLooking()
            onStatus?(StatusLine("发布失败（NetService 错误 \(code)）", .warning))
        }
    }

    // MARK: looking for its own

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind found: NetService, moreComing: Bool) {
        let name = found.name
        let id = ObjectIdentifier(browser)
        // Delivered on the main run loop the browser was scheduled in (the callbacks above assume it too).
        nonisolated(unsafe) let service = found
        MainActor.assumeIsolated {
            guard id == self.browser.map(ObjectIdentifier.init), let current, name == current.name else { return }
            service.delegate = self
            resolving.append(service)
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let name = sender.name
        let port = sender.port
        let txt = sender.txtRecordData().map(NetService.dictionary(fromTXTRecord:))
        let id = ObjectIdentifier(sender)
        MainActor.assumeIsolated {
            guard resolving.contains(where: { ObjectIdentifier($0) == id }) else { return }
            found(name: name, port: port, txt: txt)
        }
    }
}
