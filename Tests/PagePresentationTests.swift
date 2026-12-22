import Foundation
import SwiftUI

@main
struct PagePresentationTests {
    @MainActor
    static func drainToolbarQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Keep a live SwiftUI observer while tearing down the cached page's
    /// hosting view, matching the production GraphHost.invalidate stack.
    @MainActor
    static func exerciseHostingViewTeardown() async {
        _ = NSApplication.shared
        let store = FluidPageToolbarStore()
        let toolbar = NSHostingView(rootView: FluidPageToolbarActions(store: store, page: .stats))
        toolbar.frame = NSRect(x: 0, y: 0, width: 180, height: 48)
        _ = toolbar.fittingSize
        for i in 1 ... 100 {
            var host: NSHostingView<AnyView>? = autoreleasepool {
                let page = Text("Page \(i)").fluidPageActions { Button("Action") {} }
                    .environment(\.fluidPageToolbarPage, .stats)
                    .environment(\.fluidPageToolbarStore, store)
                let host = NSHostingView(rootView: AnyView(page))
                host.frame = NSRect(x: 0, y: 0, width: 450, height: 300)
                _ = host.fittingSize
                host.layoutSubtreeIfNeeded()
                return host
            }
            await drainToolbarQueue()
            precondition(store.actions[.stats] != nil, "not installed")
            _ = toolbar.fittingSize
            weak let weakHost = host
            autoreleasepool { host = nil }
            for _ in 0 ..< 5 where weakHost != nil || store.actions[.stats] != nil {
                await drainToolbarQueue()
            }
            precondition(weakHost == nil, "not released")
            precondition(store.actions[.stats] == nil, "not removed")
        }
    }

    @MainActor
    static func main() async {
        await exerciseHostingViewTeardown()
        let destinations = SidebarItem.allCases
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            precondition(value, message)
            checks += 1
        }

        var settings = SettingsNavigationState()
        check(Set(destinations.map(\.title)).count == destinations.count, "Each page needs a distinct title")
        for destination in destinations {
            for section in SettingsSection.allCases {
                // Settings open over the page, so opening and switching sections must keep the page to return to.
                settings.present(section, returningTo: destination)
                check(settings.isPresented && settings.selectedSection == section, "Settings must show the requested section")
                settings.present(.general, returningTo: .welcome)
                check(settings.dismiss() == destination, "Closing must return to the original page")
                check(!settings.isPresented, "Closing must hide Settings")
            }
        }

        // The settings popup keeps a fixed minimum, grows with the window up to a cap,
        // and fits inside any window at or above the size the app enforces while it is open.
        let popupMinimum = FluidPopupLayout.minimumSize
        let popupMaximum = FluidPopupLayout.maximumSize
        let openWindowMinimum = FluidPopupLayout.minimumWindowContentSize
        for width in stride(from: 300, through: 3000, by: 7) {
            for height in stride(from: 200, through: 2000, by: 11) {
                let popup = FluidPopupLayout(windowContentSize: CGSize(width: width, height: height))
                check(popup.width >= popupMinimum.width && popup.height >= popupMinimum.height, "Popup must never shrink below its minimum")
                check(popup.width <= popupMaximum.width && popup.height <= popupMaximum.height, "Popup must stop growing at its cap")
                if CGFloat(width) >= openWindowMinimum.width, CGFloat(height) >= openWindowMinimum.height {
                    check(popup.width <= CGFloat(width) && popup.height <= CGFloat(height), "Popup must stay inside the window")
                }
            }
        }
        check(FluidPopupLayout(windowContentSize: openWindowMinimum).width == popupMinimum.width, "Smallest allowed window shows the minimum popup")
        let openWindow = FluidPopupLayout.minimumWindowSize
        check(openWindow.width <= 1280 && openWindow.height <= 700, "The window size needed for a pop-up must fit the smallest supported screen")
        check(FluidPopupLayout(windowContentSize: CGSize(width: 1400, height: 900)).width > popupMinimum.width, "Bigger windows get a bigger popup")
        check(FluidPopupLayout(windowContentSize: CGSize(width: 4000, height: 3000)).width == popupMaximum.width, "Huge windows stop at the cap")

        // Clicking the page behind the popup closes it; the title bar and window edges do not.
        let behindPopup = CGRect(x: 0, y: 0, width: 980, height: 600)
        check(FluidPopupLayout.isDismissingClick(at: CGPoint(x: 20, y: 300), windowContent: behindPopup), "A click on the page behind the popup closes it")
        check(!FluidPopupLayout.isDismissingClick(at: CGPoint(x: 400, y: 630), windowContent: behindPopup), "A title bar click must still move the window")
        for edge in [CGPoint(x: 2, y: 300), CGPoint(x: 978, y: 300), CGPoint(x: 400, y: 3), CGPoint(x: 977, y: 4)] {
            check(!FluidPopupLayout.isDismissingClick(at: edge, windowContent: behindPopup), "An edge click must still resize the window")
        }

        // The top bar counts as outside the popup, except the window buttons and the resize edge.
        let frame = CGRect(x: 0, y: 0, width: 980, height: 652)
        let content = CGRect(x: 0, y: 0, width: 980, height: 600)
        check(FluidPopupLayout.isTopBarPress(at: CGPoint(x: 500, y: 626), windowFrame: frame, windowContent: content), "A press on the top bar is recognised")
        check(!FluidPopupLayout.isTopBarPress(at: CGPoint(x: 30, y: 626), windowFrame: frame, windowContent: content), "The window buttons are left alone")
        check(!FluidPopupLayout.isTopBarPress(at: CGPoint(x: 500, y: 650), windowFrame: frame, windowContent: content), "The top resize edge is left alone")
        check(!FluidPopupLayout.isTopBarPress(at: CGPoint(x: 500, y: 300), windowFrame: frame, windowContent: content), "The page area is not the top bar")

        // Geometry checks use production layout code, including the capped width.
        for width in stride(from: 320, through: 2000, by: 1) {
            let layout = DashboardLayout(width: CGFloat(width))
            check(layout.contentWidth == CGFloat(width) - 2 * FluidPageLayout.inset, "Dashboard should fill the panel inside the shared inset")
            if layout.hasActionColumn {
                check(layout.mainWidth >= 640, "Action column must not squeeze main content")
            }
            for count in 1...3 {
                let columns = layout.setupColumns(count: count)
                check(count % columns == 0, "Setup rows must remain complete")
                if columns > 1 {
                    check((layout.contentWidth - CGFloat(count - 1) * 10) / CGFloat(count) >= 280, "Setup cards must remain readable")
                }
            }
        }
        var environment = EnvironmentValues()
        check(environment.fluidPageToolbarVisible, "Standalone page actions should default to visible")
        environment.fluidPageToolbarVisible = false
        check(!environment.fluidPageToolbarVisible, "Mounted hidden pages must suppress toolbar contribution")
        check(EnvironmentValues().fluidPageToolbarVisible, "Toolbar visibility must not leak into another view environment")
        let sidebarTitles = SidebarItem.allCases.map(\.title)
        check(sidebarTitles.contains("Speech & AI"), "Speech & AI is available in the sidebar")
        check(!sidebarTitles.contains("Modes") && !sidebarTitles.contains("Cleanup Styles"), "Cleanup Styles belongs inside Models")
        var modelSettings = SettingsNavigationState()
        modelSettings.present(.shortcuts, returningTo: .models)
        check(modelSettings.dismiss() == .models, "Settings opened from a Models detail returns to Models")
        let store = FluidPageToolbarStore()
        let stats = FluidPageToolbarAnchorView()
        stats.store = store
        stats.page = .stats
        stats.actions = AnyView(EmptyView())
        stats.scheduleSync()
        store.publish(AnyView(EmptyView()), for: .changelog, owner: UUID())
        await drainToolbarQueue()
        check(store.actions[.stats] != nil, "Toolbar actions appear after sync")
        var publications = 0
        let observation = store.objectWillChange.sink { publications += 1 }
        defer { observation.cancel() }
        stats.scheduleSync()
        stats.detach()
        check(publications == 0, "Teardown must not notify SwiftUI during graph invalidation")
        await drainToolbarQueue()
        check(publications == 1, "A pending sync must not publish after teardown")
        check(store.actions[.stats] == nil, "A page must be able to clear its own actions")
        check(store.actions[.changelog] != nil, "Clearing one page must keep another page's actions")
        let previous = FluidPageToolbarAnchorView()
        previous.store = store
        previous.page = .stats
        previous.actions = AnyView(EmptyView())
        previous.scheduleSync()
        await drainToolbarQueue()
        let reopened = FluidPageToolbarAnchorView()
        reopened.store = store
        reopened.page = .stats
        reopened.actions = AnyView(EmptyView())
        reopened.scheduleSync()
        previous.detach()
        await drainToolbarQueue()
        check(store.actions[.stats] != nil, "Late removal cannot clear the replacement toolbar")
        reopened.detach()
        await drainToolbarQueue()
        check(store.actions[.stats] == nil, "The replacement can remove its own actions")
        let cancelled = FluidPageToolbarAnchorView()
        cancelled.store = store
        cancelled.page = .stats
        cancelled.actions = AnyView(EmptyView())
        cancelled.scheduleSync()
        cancelled.detach()
        await drainToolbarQueue()
        check(store.actions[.stats] == nil, "Dismantling before the first sync must not leave orphan actions")
        var presentations = 0
        let prewarm = FluidPagePrewarmState()
        prewarm.whenPresented { presentations += 1 }
        check(presentations == 1, "A page outside a prewarm runs its presentation work at once")
        prewarm.begin()
        prewarm.whenPresented { presentations += 1 }
        check(presentations == 1, "A prewarm must not start presentation work")
        prewarm.end(presented: true)
        check(presentations == 2 && !prewarm.isPrewarming, "A page shown mid-prewarm must still be presented")
        prewarm.end(presented: true)
        check(presentations == 2, "Presentation work must run once")
        prewarm.begin()
        prewarm.whenPresented { presentations += 1 }
        prewarm.end(presented: false)
        check(presentations == 2 && !prewarm.isPrewarming, "A finished prewarm must drop its presentation work")
        print("Page presentation: \(checks) checks passed (navigation non-effects, Settings open and close, adaptive layout, prewarm hand-off)")
    }
}
