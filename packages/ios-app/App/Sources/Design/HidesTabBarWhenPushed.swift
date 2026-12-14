import SwiftUI
import UIKit

extension View {
    /// The tab bar goes with the page under this one, as the system's does (user #588, #590): pushed, this page comes
    /// in over the bar and the bar slides away to the left with the page it belongs to; on the way back it slides in
    /// with that page, a swipe back half done bringing it half in, and a swipe given up putting it back.
    /// `.toolbar(.hidden, for: .tabBar)` took it away at once and put it back at once.
    ///
    /// UIKit's own `hidesBottomBarWhenPushed` is not heard here: SwiftUI's navigation controller is not the tab bar
    /// controller's child but sits inside one of its own. So the bar is taken out of the layout at once — this page is
    /// laid out without it from its first frame and keeps that to its last (hidden only once the page was in, the bar's
    /// room went with it then and the whole page jumped down, user #602) — while the bar itself is still drawn and goes
    /// along with the navigation's transition (`animate(alongsideTransition:)`, which a swipe drives). A picture of it
    /// will not do: the glass bar's items are not in one. `on` false (a page that is a tab's own first page) leaves the
    /// bar. Before iOS 18 (no `setTabBarHidden`) it is hidden as before.
    @ViewBuilder func hidesTabBarWhenPushed(_ on: Bool = true) -> some View {
        if #available(iOS 18.0, *) {
            background { TabBarHider(on: on).frame(width: 0, height: 0).accessibilityHidden(true) }
        } else {
            toolbar(on ? .hidden : .automatic, for: .tabBar)
        }
    }
}

@available(iOS 18.0, *)
private struct TabBarHider: UIViewControllerRepresentable {
    let on: Bool

    func makeUIViewController(context: Context) -> Probe { Probe(on: on) }
    func updateUIViewController(_ probe: Probe, context: Context) { probe.on = on }

    /// A controller of no size inside the page: it hears the page come and go.
    final class Probe: UIViewController {
        var on: Bool
        /// The tab bar controller, kept for when the page has left it.
        private weak var tabs: UITabBarController?
        /// Been on screen once: its tab is built.
        private var seen = false

        init(on: Bool) {
            self.on = on
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        /// The page as the navigation controller holds it; nil once it is out of the stack.
        private var page: UIViewController? {
            var vc: UIViewController? = self
            while let v = vc {
                if v.parent is UINavigationController { return v }
                vc = v.parent
            }
            return nil
        }

        /// Out of sight to the left, edge to edge with the page coming in or going out on the right.
        private func away(_ bar: UITabBar) -> CGAffineTransform {
            CGAffineTransform(translationX: -bar.frame.maxX, y: 0)
        }

        /// The bar drawn though out of the layout (`setTabBarHidden(true)` hides it and makes it clear), or not.
        private func draw(_ bar: UITabBar, _ shown: Bool) {
            bar.isHidden = !shown
            bar.alpha = shown ? 1 : 0
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            OpenClock.mark("push begins")
            transitionCoordinator?.animate(alongsideTransition: nil) { _ in OpenClock.mark("push done") }
            if let found = tabBarController { tabs = found }
            guard on, let tabs, !tabs.isTabBarHidden else { return }
            // Not pushed but coming in with its tab, never seen before (a room opened from a notification or a link
            // while the Rooms tab was never shown): the bar is not hidden here. Hiding it lays the tab out at once,
            // while SwiftUI is still putting the tab in, and its views, not given the app's model yet, stop the app.
            // Just after, it is. A page seen before (its tab chosen again) has it hidden at once, as before: a block run
            // later could come after the frame and show the bar for it.
            guard let transition = transitionCoordinator else {
                guard !seen else {
                    tabs.setTabBarHidden(true, animated: false)
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.on, let tabs = self.tabs, !tabs.isTabBarHidden, self.view.window != nil else { return }
                    tabs.setTabBarHidden(true, animated: false)
                    self.draw(tabs.tabBar, false)
                }
                return
            }
            let bar = tabs.tabBar
            // Out of the layout before this page is laid out: it comes in at the height it keeps.
            tabs.setTabBarHidden(true, animated: false)
            // SwiftUI tells the page's own controllers `animated` false even in a push: the transition says.
            guard transition.isAnimated else { return }
            draw(bar, true)
            transition.animate(alongsideTransition: { _ in bar.transform = self.away(bar) }, completion: { context in
                bar.transform = .identity
                // The swipe given up: the page under is back, with its bar.
                if context.isCancelled { tabs.setTabBarHidden(false, animated: false); self.draw(bar, true) } else { self.draw(bar, false) }
            })
        }

        /// Opened from outside (a Live Activity, a notification: user #966) the page can come in with the tab: the bar
        /// is not the tab bar controller's to hide yet in `viewWillAppear`, or the page left on the other tab puts it
        /// back as it goes. Once this page is in and on top, it is away.
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            seen = true
            if let found = tabBarController { tabs = found }
            guard on, let tabs, !tabs.isTabBarHidden, let page, (page.parent as? UINavigationController)?.topViewController === page else { return }
            tabs.tabBar.transform = .identity
            tabs.setTabBarHidden(true, animated: false)
            draw(tabs.tabBar, false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // Only on the way back: a page pushed over this one keeps the bar away.
            // (SwiftUI pops without `isMovingFromParent`: the page is out of the stack already.)
            guard on, let page, let nav = page.parent as? UINavigationController, !nav.viewControllers.contains(page), let tabs, tabs.isTabBarHidden else { return }
            let bar = tabs.tabBar
            guard let transition = transitionCoordinator, transition.isAnimated else {
                tabs.setTabBarHidden(false, animated: false)
                return
            }
            // This page keeps its height to the end; the bar comes in drawn, with the page under, and back in the
            // layout once that page is in.
            bar.transform = away(bar)
            draw(bar, true)
            transition.animate(alongsideTransition: { _ in bar.transform = .identity }, completion: { context in
                bar.transform = .identity
                // The swipe given up: this page stays, and so does the bar's being away.
                if context.isCancelled { self.draw(bar, false) } else { tabs.setTabBarHidden(false, animated: false); self.draw(bar, true) }
            })
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // Gone some other way — the stack set anew, the tab's stack cleared, or another tab chosen while this page is
            // on top of its own (the bar is the tab bar controller's, not this tab's): the bar is not left away. Back
            // on this tab, `viewWillAppear` takes it away again.
            let covered = page.flatMap { page in (page.parent as? UINavigationController).map { $0.topViewController !== page } } ?? false
            guard on, !covered, let tabs, tabs.isTabBarHidden else { return }
            tabs.tabBar.transform = .identity
            tabs.setTabBarHidden(false, animated: false)
        }
    }
}
