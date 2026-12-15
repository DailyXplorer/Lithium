import SwiftUI
import WebKit

enum Layout {
    static let headerHeight: CGFloat = 40
    static let margin: CGFloat = 8
    static let trafficLightsWidth: CGFloat = 78
    static let sidebarWidth: CGFloat = 240
}

struct BrowserView: View {
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(Preference.sidebarStyle) private var style = SidebarStyle.solid
    @AppStorage(Preference.sidebarColor) private var settingsColorHex: String?
    @State private var tabHover = TabHover()
    @State private var showsSidebarPeek = false

    private var colorHex: String {
        Theme.sidebarHex(space: window.currentSpace.color, custom: settingsColorHex, scheme: colorScheme)
    }

    var body: some View {
        let palette = SidebarPalette(style: style, colorHex: colorHex, scheme: colorScheme)
        HStack(spacing: 0) {
            if window.isSidebarVisible {
                SidebarView()
                    .frame(width: Layout.sidebarWidth)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            ContentCard()
                .padding(.leading, window.isSidebarVisible ? 0 : Layout.margin)
                .padding([.top, .trailing, .bottom], Layout.margin)
        }
        .overlay(alignment: .leading) {
            if !window.isSidebarVisible, window.capture.isIdle {
                SidebarPeek(style: style, colorHex: colorHex, isShown: $showsSidebarPeek)
            }
        }
        // The frame around the page moves the window when the sidebar is hidden.
        .background { WindowDragArea() }
        .overlayPreferenceValue(AddressBarBounds.self) { anchor in
            GeometryReader { proxy in
                if let anchor, !window.suggestions.items.isEmpty {
                    let bar = proxy[anchor]
                    SuggestionList()
                        .frame(width: max(bar.width, 420))
                        .offset(x: bar.minX, y: bar.maxY + 6)
                }
            }
        }
        .overlayPreferenceValue(TabHoverAnchors.self) { TabHoverLayer(anchors: $0) }
        .overlay { TabCycleLayer() }
        .foregroundStyle(palette.ink)
        .environment(\.sidebarPalette, palette)
        .environment(tabHover)
        .font(Theme.font(13))
        .background { SidebarBackground(style: style, color: Color(hex: colorHex)) }
        .background(WindowConfigurator(hidesLights: !window.isSidebarVisible && !showsSidebarPeek))
        .background { TranslationHost(translator: browser.translator, id: window.id) }
        .ignoresSafeArea()
        .overlay {
            if window.capture.isSelecting {
                CaptureSelectionOverlay().ignoresSafeArea()
            }
        }
        .sheet(item: Binding(get: { window.capture.shot }, set: { if $0 == nil { window.capture.finish() } })) { shot in
            CapturePreview(shot: shot).environment(browser).environment(window)
        }
        .onAppear { window.didAppear() }
    }
}

struct ContentCard: View {
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window

    var body: some View {
        let tab = window.selectedTab
        VStack(spacing: 0) {
            if let request = window.shownPermissionRequest {
                PermissionPrompt(request: request)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let request = window.shownAppLinkRequest {
                AppLinkPrompt(request: request)
                    .id(request.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let request = window.shownPasswordSave {
                PasswordSaveBar(request: request) { browser.passwords.answer(request, $0) }
                    .id(request.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Group {
                if let tab, let split = browser.split(of: tab) {
                    SplitPages(split: split)
                } else if let tab, window.videoPopout.tab === tab {
                    PoppedOutPlaceholder(popout: window.videoPopout)
                } else if let tab {
                    PageContainer(view: tab.webView)
                        .overlay {
                            if let pdf = tab.pdf {
                                PDFReaderView(reader: pdf).id(ObjectIdentifier(pdf))
                            }
                        }
                        .overlay { BlockedPageLayer(tab: tab) }
                        .overlay { PasswordDropdownLayer(tab: tab) }
                        .overlay {
                            if let acting = browser.agent?.tabs[tab.id]?.acting {
                                AgentActingOverlay(acting: acting)
                            }
                        }
                } else {
                    StartPageView()
                }
            }
            // Only the player animates: a page fading out would hold on to its web view, which
            // the player (or the page, on the way back) has just taken.
            .overlay {
                VideoPopoutLayer()
                    .animation(.snappy(duration: 0.25), value: window.videoPopout.tab?.id)
            }
            .overlay(alignment: .topTrailing) {
                // In split view, `SplitPane` shows it over the focused page.
                if let tab, window.showsFindBar(over: tab), browser.split(of: tab) == nil {
                    FindBar(find: window.find, tab: tab)
                        .padding(.top, tab.pdf == nil ? 10 : 50)
                        .padding(.horizontal, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay { SplitDropLayer() }
        }
        // The outgoing page leaves with the keyboard, which falls back on the window: keys beep and
        // the first click only focuses the page. The next run-loop turn has the new page in place.
        .onChange(of: tab?.id) {
            browser.passwords.hideDropdown()
            DispatchQueue.main.async {
                guard let tab = window.selectedTab, window.videoPopout.tab !== tab else { return }
                focusPage(tab.contentView)
            }
        }
        .animation(.snappy(duration: 0.2), value: browser.permissions.pending)
        .animation(.snappy(duration: 0.2), value: browser.appLinks.pending)
        .animation(.snappy(duration: 0.2), value: browser.passwords.pending)
        .animation(.snappy(duration: 0.2), value: window.find.isVisible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(card)
        // Cast by a shape behind the page, not by the page. On the web view's own layers the
        // shadow has no path, and a playing video flashed black whenever the pointer moved.
        .background { card.fill(Color(nsColor: .textBackgroundColor)).shadow(color: .black.opacity(0.14), radius: 1.5, y: 0.5) }
    }

    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: Theme.containerRadius, style: .continuous) }
}

/// Hosts the tab's WKWebView or PDF viewer. Swapping the subview (instead of rebuilding) keeps
/// every tab's page alive, and detached web views get throttled by WebKit.
struct PageContainer: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> WebContainerView {
        WebContainerView()
    }

    func updateNSView(_ container: WebContainerView, context: Context) {
        container.page = view
    }
}

/// Keys a page reacts to without calling preventDefault (YouTube's ← and → seek) come back
/// from WebKit as unhandled; past this view they would reach the window, which beeps.
final class WebContainerView: NSView {
    /// Taken only once in a window. Exiting a split, SwiftUI makes the lone page's container,
    /// then still updates the outgoing pane's: taken earlier, the page went back to that pane and
    /// left the window with it.
    var page: NSView? {
        didSet { adoptPage() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        adoptPage()
    }

    private func adoptPage() {
        guard let page, window != nil, page.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        page.frame = bounds
        page.autoresizingMask = [.width, .height]
        addSubview(page)
    }

    override func keyDown(with event: NSEvent) {}
}

/// With the sidebar hidden, resting the pointer on the left edge slides it out over the page;
/// ⌘L, ⌘T and ⇧⌘S bring it at once and hold it while their field or popover stays open.
private struct SidebarPeek: View {
    let style: SidebarStyle
    let colorHex: String
    @Binding var isShown: Bool
    @Environment(Browser.self) private var browser
    @Environment(BrowserWindow.self) private var window
    @AppStorage(Preference.sidebarReveal) private var reveal = SidebarReveal.normal
    @State private var zone = PeekZone.outside
    /// ⌘L or ⌘T came while the sidebar was away: its field takes the keyboard once it is there.
    @State private var focusOnAppear = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        // Flush to the window's left and top edges so the traffic lights stay aligned with row 1.
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0, bottomLeadingRadius: 0,
            bottomTrailingRadius: 10, topTrailingRadius: 10,
            style: .continuous
        )
        ZStack(alignment: .leading) {
            PeekTracker(locate: PeekZone.left(of:), checkExit: isShown && zone != .outside) { zone = $0 }
                .frame(width: Layout.sidebarWidth + reveal.margin)
                .allowsHitTesting(false)
            if isShown {
                SidebarView()
                    .frame(width: Layout.sidebarWidth)
                    .frame(maxHeight: .infinity)
                    // The tab hover card stands beside the panel, wider than the sidebar it holds.
                    .transformAnchorPreference(key: TabHoverAnchors.self, value: .bounds) { $0.sidebar = $1 }
                    .background { SidebarBackground(style: style, color: Color(hex: colorHex), blending: .withinWindow) }
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.22), radius: 12, x: 2)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .onChange(of: isShown) { _, shown in
            guard shown, focusOnAppear else { return }
            // On the next turn the field is in the window and sees the request.
            DispatchQueue.main.async {
                focusOnAppear = false
                if !window.isEditingAddress { window.requestAddressFocus() }
            }
        }
        .onChange(of: zone) { update() }
        .onChange(of: window.isRenaming) { update() }
        .onChange(of: window.addressFocusToken) {
            guard !isShown else { return }
            focusOnAppear = true
            update()
        }
        .onChange(of: window.isEditingAddress) { _, editing in
            // Return or Escape leaves the keyboard on the window, where keys beep; the sidebar is going.
            if !editing { window.returnKeyboardToPage(fieldHadKeyboard: false) }
            update()
        }
        .onChange(of: window.isSummaryPresented) { update() }
        .onChange(of: window.suggestions.items.isEmpty) { update() }
        .onChange(of: window.tabPickToken) {
            guard window.selectedTabID != nil, !window.isRenaming, !focusOnAppear else { return }
            pending?.cancel()
            setShown(false)
        }
        .onDisappear {
            pending?.cancel()
            focusOnAppear = false
            isShown = false
        }
    }

    /// Opening waits for the pointer to rest on the edge, closing for it to stay away. A rename,
    /// address edit or summary brings the sidebar at once and holds it open.
    private func update() {
        pending?.cancel()
        let held = window.isRenaming || focusOnAppear || window.isEditingAddress || window.isSummaryPresented || !window.suggestions.items.isEmpty
        let wanted = held || (isShown ? zone != .outside : zone == .edge)
        guard wanted != isShown else { return }
        if held {
            setShown(true)
            return
        }
        let delay = wanted ? reveal.openDelay : reveal.closeDelay
        pending = Task {
            try? await Task.sleep(for: delay)
            // A popover of the sidebar's (site information, downloads, summary) would go with it.
            while !wanted, !Task.isCancelled, window.holdsPeek { try? await Task.sleep(for: delay) }
            if !Task.isCancelled { setShown(wanted) }
        }
    }

    private func setShown(_ shown: Bool) {
        withAnimation(.snappy(duration: 0.2)) { isShown = shown }
    }
}

enum PeekZone {
    case outside, near, edge

    /// A little wider than the window margin, so an edge is easy to hit.
    static let edgeSize: CGFloat = 10

    /// For the hidden sidebar: the left edge of the window.
    static func left(of point: CGPoint) -> PeekZone {
        point.x < edgeSize ? .edge : .near
    }
}

/// Where the pointer is, for a hidden sidebar, judged by geometry alone: hover on the
/// panel itself flickered as it slid in under the pointer. Clicks go through to the page.
struct PeekTracker: NSViewRepresentable {
    let locate: (CGPoint) -> PeekZone
    let checkExit: Bool
    let onChange: (PeekZone) -> Void

    func makeNSView(context: Context) -> TrackerView { TrackerView() }

    func updateNSView(_ view: TrackerView, context: Context) {
        view.locate = locate
        view.onChange = onChange
        view.watchForMissedExit(checkExit)
    }

    static func dismantleNSView(_ view: TrackerView, coordinator: ()) {
        view.watchForMissedExit(false)
    }

    final class TrackerView: NSView {
        var locate: (CGPoint) -> PeekZone = { _ in .near }
        var onChange: (PeekZone) -> Void = { _ in }
        private var zone = PeekZone.outside
        private var exitCheck: Task<Void, Never>?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingAreas.isEmpty else { return }
            let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect]
            addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
        }

        override func mouseEntered(with event: NSEvent) { track(event) }
        override func mouseMoved(with event: NSEvent) { track(event) }
        override func mouseExited(with event: NSEvent) { report(.outside) }

        /// After a missed exit, moves over the page can bypass this narrow tracking area entirely.
        /// Reconcile only a visible, hovered peek. Use the normal exit path so re-entry, the user's
        /// delay, and any open popover still decide whether the panel actually closes.
        func watchForMissedExit(_ needed: Bool) {
            guard needed else {
                exitCheck?.cancel()
                exitCheck = nil
                return
            }
            guard exitCheck == nil else { return }
            exitCheck = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                    guard let self else { return }
                    if let window, !bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
                        report(.outside)
                    }
                }
            }
        }

        private func track(_ event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            // A mouseMoved delivered past the strip (after a missed mouseExited or window transition)
            // is outside, not `.near`.
            report(bounds.contains(point) ? locate(point) : .outside)
        }

        /// Only changes reach SwiftUI, so a moving pointer doesn't redraw anything.
        private func report(_ new: PeekZone) {
            guard new != zone else { return }
            zone = new
            onChange(new)
        }
    }
}

private struct SidebarBackground: View {
    let style: SidebarStyle
    let color: Color
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    var body: some View {
        switch style {
        case .solid: color
        case .translucent: VisualEffectBackground(blending: blending)
        }
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = blending
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
    }
}

/// Centers the traffic lights in the sidebar's top row.
private struct WindowConfigurator: NSViewRepresentable {
    let hidesLights: Bool

    func makeNSView(context: Context) -> TrafficLightsView { TrafficLightsView() }

    func updateNSView(_ view: TrafficLightsView, context: Context) {
        view.hidesLights = hidesLights
    }

    final class TrafficLightsView: NSView {
        private var observers: [NSObjectProtocol] = []
        private var isFullScreen = false
        var hidesLights = false {
            didSet { if hidesLights != oldValue { showOrHideLights() } }
        }

        init() {
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            guard let window else { return }
            window.isMovableByWindowBackground = false
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.willEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.windowChanged(name) }
                }
            }
            isFullScreen = window.styleMask.contains(.fullScreen)
            showOrHideLights()
            layoutTrafficLights()
        }

        private func windowChanged(_ name: Notification.Name) {
            // Noted as the transitions start and end: layout runs in between, before the style mask says.
            if name == NSWindow.willEnterFullScreenNotification || name == NSWindow.didExitFullScreenNotification {
                isFullScreen = name == NSWindow.willEnterFullScreenNotification
                showOrHideLights()
            }
            layoutTrafficLights()
        }

        override func layout() {
            super.layout()
            layoutTrafficLights()
        }

        /// Hidden rather than faded, so they take no clicks.
        private func showOrHideLights() {
            guard let window else { return }
            let hidden = hidesLights && !isFullScreen
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(type), button.isHidden != hidden else { continue }
                button.isHidden = hidden
            }
            // AppKit resets the titlebar height and button origins while the buttons are hidden.
            if !hidden { layoutTrafficLights() }
        }

        private func layoutTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let titlebar = close.superview, let container = titlebar.superview else { return }
            let height = Layout.headerHeight
            container.frame = NSRect(x: 0, y: window.frame.height - height, width: window.frame.width, height: height)
            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for (index, type) in buttons.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                button.setFrameOrigin(NSPoint(x: 14 + CGFloat(index) * 20, y: (height - button.frame.height) / 2))
            }
        }
    }
}
