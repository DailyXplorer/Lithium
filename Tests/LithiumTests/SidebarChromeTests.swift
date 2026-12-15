import AppKit
import SwiftUI
import Testing
@testable import Lithium

/// Where the pointer reveals the hidden sidebar, judged in the tracker's top-left coordinates.
struct PeekZoneTests {
    @Test func leftEdgeTriggersPeekAcrossWindowHeight() {
        #expect(PeekZone.left(of: CGPoint(x: 0, y: 10)) == .edge)
        #expect(PeekZone.left(of: CGPoint(x: 9, y: 400)) == .edge)
        #expect(PeekZone.left(of: CGPoint(x: 10, y: 100)) == .near)
        #expect(PeekZone.left(of: CGPoint(x: 120, y: 100)) == .near)
    }
}

/// What leads the address bar: a secure page shows nothing, only one that isn't secure keeps a mark,
/// and typing or a page that isn't on the web shows the search glass.
@MainActor
struct AddressBarMarkTests {
    @Test func onlyAPageThatIsNotSecureMarksTheBar() throws {
        typealias Mark = AddressBar.LeadingMark
        let secure = try #require(URL(string: "https://example.com/"))
        let plain = try #require(URL(string: "http://neverssl.com/"))
        let settings = try #require(URL(string: "lithium://settings"))
        #expect(Mark(url: secure, connection: .secure, isEditing: false) == .nothing)
        #expect(Mark(url: plain, connection: .notEncrypted, isEditing: false) == .notSecure)
        #expect(Mark(url: secure, connection: .certificateNotValid, isEditing: false) == .notSecure)
        #expect(Mark(url: secure, connection: .secure, isEditing: true) == .search)
        #expect(Mark(url: nil, connection: nil, isEditing: false) == .search)
        #expect(Mark(url: settings, connection: .notEncrypted, isEditing: false) == .search)
    }
}

/// The sidebar chrome (nav row, address bar, tool row, and hidden-sidebar peek) in an off-screen
/// browser window. Runs a whole Browser, so only in a throwaway home folder.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct SidebarChromeTests {
    init() {
        UserDefaults.standard.removeObject(forKey: Preference.sidebarVisible)
        UserDefaults.standard.removeObject(forKey: Preference.sidebarReveal)
        UserDefaults.standard.removeObject(forKey: Preference.sidebarStyle)
        UserDefaults.standard.removeObject(forKey: Preference.agentAccess)
    }

    @Test func pageMenuSharesSiteFontChoicesWithSettingsAndKeepsPrivateChangesLocal() throws {
        let browser = Browser()
        let normal = browser.newTab(selecting: false)
        let other = browser.newTab(selecting: false, privateStore: .nonPersistent())
        let oldDefault = PageStyle.usesFontEverywhere
        let host = "news.example.com"
        let oldChoice = PageStyle.keepsSiteFont(host)
        defer {
            browser.close(other, remembering: false)
            browser.close(normal, remembering: false)
            PageStyle.setKeepsSiteFont(oldChoice, for: host)
            PageStyle.usesFontEverywhere = oldDefault
        }
        PageStyle.usesFontEverywhere = true
        PageStyle.setKeepsSiteFont(false, for: host)
        normal.restore(url: Internal.historyURL, title: "")
        #expect(browser.siteFontBinding(for: normal) == nil)
        let url = try #require(URL(string: "https://\(host)/news"))
        normal.restore(url: url, title: "")
        other.restore(url: url, title: "")
        let menu = try #require(browser.siteFontBinding(for: normal))
        #expect(!menu.wrappedValue)
        menu.wrappedValue = true
        #expect(PageStyle.siteFontDomains.contains("example.com"))
        let privateMenu = try #require(browser.siteFontBinding(for: other))
        #expect(privateMenu.wrappedValue)
        privateMenu.wrappedValue = false
        #expect(PageStyle.usesPageFont(url, privateSession: other.privateSession))
        #expect(!PageStyle.usesPageFont(url))
        menu.wrappedValue = false
        #expect(PageStyle.usesPageFont(url))
        browser.changePageFont { PageStyle.usesFontEverywhere = false }
        #expect(browser.siteFontBinding(for: normal) == nil)
    }

    /// There is no top bar: the page card reaches the top margin, and the address bar lives inside
    /// the sidebar with its prompt and stripped host display.
    @Test func addressBarLivesInSidebarWithNoTopBar() async throws {
        let (listener, base) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", "<p>hello</p>")])
        defer { listener.cancel() }
        let (browser, tab, window) = try await shownBrowser(sidebarVisible: true, url: base)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)

        let field = try #require(addressField(in: window))
        let fieldRect = topLeftFrame(of: field, in: content)
        #expect((field.placeholderAttributedString?.string ?? field.placeholderString) == "Search or type a URL")
        #expect(fieldRect.minX >= 0 && fieldRect.maxX <= Layout.sidebarWidth, "address field sits inside the sidebar: \(fieldRect)")
        #expect(fieldRect.minY >= Layout.headerHeight && fieldRect.maxY < 100, "address field sits in row 2 of the sidebar: \(fieldRect)")
        #expect(field.stringValue == "127.0.0.1")

        let pageRect = topLeftFrame(of: tab.webView, in: content)
        #expect(abs(pageRect.minY - Layout.margin) <= 1, "no top bar above the page card: \(pageRect)")
        #expect(abs(pageRect.minX - Layout.sidebarWidth) <= 1, "page card starts beside the sidebar: \(pageRect)")
    }

    /// At rest the address bar is the sidebar's gray, the current tab's, rather than a white field.
    @Test func addressBarRestsInTheCurrentTabsGray() async throws {
        let (listener, base) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", "<p>hello</p>")])
        defer { listener.cancel() }
        let (browser, _, window) = try await shownBrowser(sidebarVisible: true, url: base)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)
        let field = topLeftFrame(of: try #require(addressField(in: window)), in: content)
        let list = try #require(allSubviews(in: content).compactMap { $0 as? NSScrollView }
            .map { topLeftFrame(of: $0, in: content) }
            .filter { $0.maxX <= Layout.sidebarWidth }.max { $0.height < $1.height })
        // Past the host's text, and in the current tab's left padding, away from its icon and title.
        let bar = CGPoint(x: field.maxX - 4, y: field.midY)
        let row = CGPoint(x: list.minX + 6, y: list.minY + 17)
        let pixels = colors(at: [bar, row], in: window)
        #expect(pixels.count == 2 && pixels.areAlike, "address bar \(pixels.first ?? []) against the current tab \(pixels.last ?? [])")
    }

    /// A hidden player gives the entire space above the toolbar back to the tabs.
    @Test func pausedPlayerFreesTheSidebarWhenLeavingItsTab() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: Preference.miniPlayer)
        defaults.set(true, forKey: Preference.miniPlayer)
        defer { defaults.set(saved, forKey: Preference.miniPlayer) }
        let (browser, song, window) = try await shownBrowser(sidebarVisible: true)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let other = browser.newTab(selecting: false)
        let content = try #require(window.contentView)
        let listHeight = {
            self.allSubviews(in: content).compactMap { $0 as? NSScrollView }
                .map { self.topLeftFrame(of: $0, in: content) }
                .filter { $0.maxX <= Layout.sidebarWidth }
                .map(\.height).max() ?? 0
        }
        let height = listHeight()
        try #require(height > 0)
        let player = browser.nowPlaying
        player.receive(NowPlaying.Media(message: ["paused": false, "duration": 60], at: Date()), from: song)
        #expect(await waitUntil(5) { listHeight() < height - 50 })
        player.receive(NowPlaying.Media(message: ["paused": true, "duration": 60], at: Date()), from: song)
        browser.select(other)
        #expect(await waitUntil(5) { abs(listHeight() - height) < 1 })
        browser.select(song)
        #expect(await waitUntil(5) { listHeight() < height - 50 })
        defaults.set(false, forKey: Preference.miniPlayer)
        #expect(await waitUntil(5) { abs(listHeight() - height) < 1 })
    }

    /// A switch updates both highlights even when several selections land in a single frame.
    @Test func tabHighlightFollowsRapidSelection() async throws {
        let (browser, first, window) = try await shownBrowser(sidebarVisible: true)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let second = browser.newTab(selecting: false)
        let third = browser.newTab(selecting: false)
        let content = try #require(window.contentView)
        let list = try #require(allSubviews(in: content).compactMap { $0 as? NSScrollView }
            .map { topLeftFrame(of: $0, in: content) }
            .filter { $0.maxX <= Layout.sidebarWidth }.max { $0.height < $1.height })
        // Sample the row's left padding, away from the icon, title and buttons.
        let sidebarRowHeight: CGFloat = 34
        let points = (0..<3).map { index in
            CGPoint(x: list.minX + 6, y: list.minY + sidebarRowHeight / 2 + CGFloat(index) * (sidebarRowHeight + 2))
        }
        func highlighted(_ tab: Lithium.Tab) -> Bool {
            let pixels = colors(at: points, in: window)
            let rows = browser.commandWindow.regularTabs.prefix(3)
            guard pixels.count == 3, rows.count == 3, let index = rows.firstIndex(of: tab) else { return false }
            return !pixels.areAlike && pixels.indices.filter { $0 != index }.map { pixels[$0] }.areAlike
        }

        for tab in [first, second, third, first] {
            browser.select(third)
            browser.select(second)
            browser.select(tab)
            #expect(await waitUntil(5) { tab.loadedWebView?.window === window && highlighted(tab) })
        }
    }

    /// Hiding the sidebar hides the traffic lights and address bar; hovering the left edge slides
    /// out the full sidebar peek with traffic lights and address bar, and moving away hides it.
    @Test func hiddenSidebarPeeksOnLeftEdgeWithLightsAndAddressBar() async throws {
        let (browser, tab, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)
        let close = try #require(window.standardWindowButton(.closeButton))

        let pageRect = topLeftFrame(of: tab.webView, in: content)
        #expect(abs(pageRect.minX - Layout.margin) <= 1, "page fills the window with margin when sidebar is hidden: \(pageRect)")
        #expect(abs(pageRect.minY - Layout.margin) <= 1, "no top bar when sidebar is hidden: \(pageRect)")
        #expect(addressField(in: window) == nil)
        #expect(close.isHidden)

        // The window margin far from any shadow carries the sidebar's background color.
        let frame = CGPoint(x: 1277, y: 400)
        let peekTop = CGPoint(x: 120, y: 12)
        try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
        #expect(await waitUntil(5) { addressField(in: window) != nil && !close.isHidden })
        #expect(await waitUntil(5) { colors(at: [frame, peekTop], in: window).areAlike }, "peek slides out with the sidebar background")

        try rest(pointerAt: CGPoint(x: 600, y: 300), in: window)
        #expect(await waitUntil(5) { addressField(in: window) == nil && close.isHidden })
    }

    /// Once the pointer is over the page the narrow tracking area can miss both the exit and
    /// every subsequent move. No further event or click should be needed to dismiss the peek.
    @Test func peekRecoversFromAMissedExitAndCanReopen() async throws {
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let host = try #require(window as? PointerWindow)
        for x in [CGFloat(120), Layout.sidebarWidth + SidebarReveal.normal.margin - 1] {
            try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
            try #require(await waitUntil(3) { addressField(in: window) != nil })
            try rest(pointerAt: CGPoint(x: x, y: 300), in: window)
            try await Task.sleep(for: SidebarReveal.normal.closeDelay + .milliseconds(300))
            #expect(addressField(in: window) != nil, "the panel and its tolerance strip both hold it open")

            host.pointer = NSPoint(x: 600, y: 300)
            try #require(await waitUntil(3) { addressField(in: window) == nil })
            #expect(!browser.commandWindow.isSidebarVisible)
        }
    }

    /// ⌘L with the sidebar hidden brings the peek immediately with the address field active, holds
    /// it past the close delay while editing, and hides it again once editing ends.
    @Test func commandLOpensPeekFocusedAndHoldsWhileEditing() async throws {
        let (browser, tab, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let close = try #require(window.standardWindowButton(.closeButton))
        #expect(addressField(in: window) == nil)
        #expect(close.isHidden)

        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })
        #expect(browser.commandWindow.isEditingAddress)
        #expect(!close.isHidden, "traffic lights come out with the peek")

        // Held while editing: past the close delay the peek is still there.
        try await Task.sleep(for: .milliseconds(900))
        #expect(addressEditor(in: window) != nil)

        window.makeFirstResponder(nil)
        #expect(await waitUntil(5) { window.firstResponder === tab.contentView }, "\(String(describing: window.firstResponder))")
        #expect(await waitUntil(5) { addressField(in: window) == nil && close.isHidden })
        #expect(!browser.commandWindow.isEditingAddress)
    }

    /// ⌘B while editing the address bar ends the edit and returns keyboard focus to the page
    /// rather than leaving the hidden sidebar's peek popped open or the window beeping on keys.
    @Test func hidingSidebarEndsAddressEditing() async throws {
        let (browser, tab, window) = try await shownBrowser(sidebarVisible: true)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })

        browser.commandWindow.toggleSidebar()
        #expect(!browser.commandWindow.isEditingAddress)
        #expect(await waitUntil(5) { addressField(in: window) == nil })
        #expect(window.firstResponder === tab.contentView, "\(String(describing: window.firstResponder))")

        // The reverse too: ⌘B while editing in the peeked sidebar ends editing and focuses the page.
        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })
        browser.commandWindow.toggleSidebar()
        #expect(!browser.commandWindow.isEditingAddress)
        #expect(window.firstResponder === tab.contentView, "\(String(describing: window.firstResponder))")
    }

    /// Traffic lights stay centered in the sidebar's top row when revealed in a peek or after
    /// toggling the sidebar back on, instead of snapping to macOS's default titlebar origin.
    @Test func trafficLightsStayAlignedAfterPeekAndToggle() async throws {
        let (browser, _, window) = try await shownBrowser(sidebarVisible: true)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let close = try #require(window.standardWindowButton(.closeButton))

        func closeTopLeft() -> CGRect {
            let inWindow = close.convert(close.bounds, to: nil)
            return CGRect(x: inWindow.minX, y: window.frame.height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
        }

        let initial = closeTopLeft()
        #expect(abs(initial.minX - 14) <= 1 && abs(initial.midY - Layout.headerHeight / 2) <= 1, "initial lights: \(initial)")

        browser.commandWindow.toggleSidebar()
        #expect(await waitUntil(5) { close.isHidden })

        try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
        #expect(await waitUntil(5) { !close.isHidden })
        try await Task.sleep(for: .milliseconds(150))
        let inPeek = closeTopLeft()
        #expect(abs(inPeek.minX - 14) <= 1 && abs(inPeek.midY - Layout.headerHeight / 2) <= 1, "peeked lights: \(inPeek)")

        try rest(pointerAt: CGPoint(x: 600, y: 300), in: window)
        #expect(await waitUntil(5) { close.isHidden })

        browser.commandWindow.toggleSidebar()
        #expect(await waitUntil(5) { !close.isHidden })
        try await Task.sleep(for: .milliseconds(150))
        let restored = closeTopLeft()
        #expect(abs(restored.minX - 14) <= 1 && abs(restored.midY - Layout.headerHeight / 2) <= 1, "restored lights: \(restored)")
    }

    /// Starting capture from the peeked sidebar hides the peek and traffic lights immediately, and
    /// dragging near the left edge during capture selection does not reveal the peek.
    @Test func captureFromPeekedSidebarHidesPeekAndBlocksEdgeReveal() async throws {
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.commandWindow.capture.finish()
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let close = try #require(window.standardWindowButton(.closeButton))

        try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
        #expect(await waitUntil(5) { addressField(in: window) != nil && !close.isHidden })
        // Pointer sits over the Capture button in the peeked sidebar's footer.
        try rest(pointerAt: CGPoint(x: 84, y: 764), in: window)

        browser.commandWindow.capture.begin()
        #expect(await waitUntil(5) { addressField(in: window) == nil && close.isHidden })

        try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
        try await Task.sleep(for: .milliseconds(400))
        #expect(addressField(in: window) == nil && close.isHidden)
    }

    /// ⌘L pressed while the peek is still sliding out focuses the address bar and lets the peek
    /// close again once editing ends, rather than sticking open.
    @Test func commandLDuringPeekCloseAnimationFocusesFieldAndReleasesPeek() async throws {
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let close = try #require(window.standardWindowButton(.closeButton))

        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })
        window.makeFirstResponder(nil)
        // `close.isHidden` flips as soon as `isShown` becomes false, while the slide-out animation runs.
        #expect(await waitUntil(5) { close.isHidden })
        try await Task.sleep(for: .milliseconds(30))

        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })

        window.makeFirstResponder(nil)
        #expect(await waitUntil(5) { addressField(in: window) == nil && close.isHidden })
    }

    /// The sidebar's footer tool row orders its buttons as expected, shows the robot only when an
    /// agent connects, and clicking the sidebar's top-row toggle and footer Capture button works.
    @Test func sidebarContainsExpectedNavAndToolButtons() async throws {
        #expect(SidebarToolBar.items(hasExtensions: false, showsSummary: true, hasConnectedAgent: false)
                == [.downloads, .summary, .capture, .pageMenu])
        #expect(SidebarToolBar.items(hasExtensions: true, showsSummary: true, hasConnectedAgent: true)
                == [.downloads, .extensions, .summary, .capture, .agent, .pageMenu])
        #expect(SidebarToolBar.items(hasExtensions: false, showsSummary: false, hasConnectedAgent: false)
                == [.downloads, .capture, .pageMenu])

        let (browser, _, window) = try await shownBrowser(sidebarVisible: true)
        await browser.setAgentAccess(true)
        defer {
            Task { await browser.setAgentAccess(false) }
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)
        // Footer tool row sits above the 28pt SpaceBar (+ 10pt bottom padding + 4pt spacing):
        // y ≈ 820 - 10 - 28 - 4 - 14 = 764.
        let toolRowY = content.bounds.height - 56
        // With Downloads (x=10..38), Summary (40..68), Capture (70..98), Agent appears at x=100..128.
        let agentSlot = CGRect(x: 100, y: toolRowY - 14, width: 28, height: 28)
        let beforeAgent = pixels(in: agentSlot, of: window)

        let client = try await AgentTabsTests.Client(browser: browser)
        _ = client
        #expect(await waitUntil(5) { browser.agent?.isConnected == true })
        #expect(await waitUntil(5) { pixels(in: agentSlot, of: window) != beforeAgent }, "Agent button draws in the sidebar footer once connected")

        // Clicking Capture in the sidebar footer enters capture selection mode.
        try await click(at: CGPoint(x: 84, y: toolRowY), in: window)
        #expect(await waitUntil(5) { browser.commandWindow.capture.isSelecting })
        browser.commandWindow.capture.finish()
        try await Task.sleep(for: .milliseconds(100))

        // Clicking SidebarToggle in row 1 (right after the traffic lights) hides the sidebar.
        try await click(at: CGPoint(x: Layout.trafficLightsWidth + 14, y: Layout.headerHeight / 2), in: window)
        #expect(await waitUntil(5) { !browser.commandWindow.isSidebarVisible })
        await browser.setAgentAccess(false)
    }

    /// With the sidebar shown, Escape, Return, and a click outside the address bar leave the
    /// keyboard on the page, not on the window where keys beep.
    @Test func endingAnAddressEditGivesTheKeyboardToThePage() async throws {
        let (browser, tab, window) = try await shownBrowser(sidebarVisible: true)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let url = try #require(tab.webView.url)

        for command in [#selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:))] {
            browser.commandWindow.requestAddressFocus()
            #expect(await waitUntil(5) { addressEditor(in: window) != nil })
            let editor = try #require(addressEditor(in: window))
            editor.string = url.absoluteString
            editor.doCommand(by: command)
            #expect(window.firstResponder === tab.contentView, "\(command): \(String(describing: window.firstResponder))")
        }

        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 640, y: 300), modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1))
        browser.endEditingIfOutside(click)
        #expect(window.firstResponder === tab.contentView, "\(String(describing: window.firstResponder))")
    }

    /// ⇧⌘S with the sidebar hidden brings the peek, whose footer holds the summary popover, and
    /// keeps it open; switching tabs or navigating closes it.
    @Test func theSummaryHoldsTheSidebarPeekAndBelongsToOnePage() async throws {
        let (listener, base) = try await LocalHTTP.serve(["/a": ("Content-Type: text/html", "a"), "/b": ("Content-Type: text/html", "b")])
        defer { listener.cancel() }
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        #expect(addressField(in: window) == nil)

        browser.commandWindow.isSummaryPresented = true
        #expect(await waitUntil(5) { addressField(in: window) != nil })
        try await Task.sleep(for: .milliseconds(900))
        #expect(addressField(in: window) != nil)

        let other = browser.newTab(url: base.appending(path: "a"))
        #expect(!browser.commandWindow.isSummaryPresented)
        #expect(await waitUntil(5) { addressField(in: window) == nil })

        #expect(await waitUntil(15) { !other.isLoading && other.webView.url != nil })
        browser.commandWindow.isSummaryPresented = true
        other.load(base.appending(path: "b"))
        #expect(!browser.commandWindow.isSummaryPresented)
    }

    /// ⌘T with the sidebar hidden opens the start page and keeps the peek and keyboard in the address bar.
    @Test func commandTOpensPeekAndKeepsKeyboardInAddressBar() async throws {
        defer { UserDefaults.standard.removeObject(forKey: Preference.sidebarVisible) }
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        browser.commandWindow.newTabFocusingAddress()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })
        #expect(browser.commandWindow.selectedTab == nil)
        try await Task.sleep(for: .seconds(1))
        #expect(addressEditor(in: window) != nil)
    }

    /// A peek still out when the sidebar is shown again is not already out when the sidebar is hidden next.
    @Test func thePeekOutAsSidebarShowsIsGoneWhenHiddenAgain() async throws {
        defer { UserDefaults.standard.removeObject(forKey: Preference.sidebarVisible) }
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)
        browser.commandWindow.requestAddressFocus()
        #expect(await waitUntil(5) { addressEditor(in: window) != nil })

        browser.commandWindow.toggleSidebar()
        #expect(await waitUntil(5) { allSubviews(in: content).compactMap { $0 as? PeekTracker.TrackerView }.isEmpty })
        browser.commandWindow.toggleSidebar()
        #expect(await waitUntil(5) { addressField(in: window) == nil })
    }

    /// In macOS fullscreen, AppKit attaches visible chrome child windows (`NSToolbarFullScreenWindow`)
    /// and tooltips (`NSToolTipPanel`). Neither is a popover, so the peeked sidebar still closes once
    /// the pointer moves away, while an open `NSPopover` still holds it open.
    @Test func fullscreenChromeChildWindowDoesNotPinPeekOpen() async throws {
        let (browser, _, window) = try await shownBrowser(sidebarVisible: false)
        defer {
            browser.tabs.forEach(browser.close)
            window.orderOut(nil)
        }
        let content = try #require(window.contentView)

        // Attach a visible child window simulating AppKit's fullscreen toolbar window.
        let fullScreenChrome = FakeFullScreenToolbarWindow(
            contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 32),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        fullScreenChrome.isReleasedWhenClosed = false
        window.addChildWindow(fullScreenChrome, ordered: .above)
        defer {
            window.removeChildWindow(fullScreenChrome)
            fullScreenChrome.orderOut(nil)
        }
        #expect(fullScreenChrome.isVisible)
        #expect(!browser.commandWindow.holdsPeek, "fullscreen chrome child window must not hold the peek")

        // Hover the left edge to open the peek, then move away without clicking a tab.
        try rest(pointerAt: CGPoint(x: 4, y: 300), in: window)
        #expect(await waitUntil(5) { addressField(in: window) != nil })
        try rest(pointerAt: CGPoint(x: 600, y: 300), in: window)
        #expect(await waitUntil(5) { addressField(in: window) == nil }, "peek closes once pointer leaves despite fullscreen child window")

        // A real NSPopover attached to the window still holds the peek open.
        let popover = NSPopover()
        let vc = NSViewController()
        vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 80))
        popover.contentViewController = vc
        popover.show(relativeTo: NSRect(x: 20, y: 20, width: 10, height: 10), of: content, preferredEdge: .maxY)
        defer { popover.close() }
        #expect(browser.commandWindow.holdsPeek, "a real popover still holds the peek")
        popover.close()
        #expect(await waitUntil(2) { !browser.commandWindow.holdsPeek })
    }

    /// A `mouseMoved` event delivered with coordinates outside the tracker reports `.outside`,
    /// so a missed `mouseExited` cannot leave the peek stuck open.
    @Test func trackerReportsOutsideForMouseMovedPastBounds() throws {
        var zones: [PeekZone] = []
        let tracker = PeekTracker.TrackerView(frame: NSRect(x: 0, y: 0, width: 288, height: 820))
        tracker.locate = PeekZone.left(of:)
        tracker.onChange = { zones.append($0) }
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 820),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(tracker)
        defer { window.orderOut(nil) }

        let move = { (x: CGFloat) throws -> NSEvent in
            try #require(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: x, y: 400), modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 0, clickCount: 0, pressure: 0))
        }
        tracker.mouseMoved(with: try move(4))
        tracker.mouseMoved(with: try move(120))
        tracker.mouseMoved(with: try move(500))
        #expect(zones == [.edge, .near, .outside])
    }

    private func shownBrowser(sidebarVisible: Bool, url: URL = URL(string: "data:text/html,page")!) async throws -> (Browser, Lithium.Tab, NSWindow) {
        let browser = Browser()
        let first = browser.commandWindow
        if first.isSidebarVisible != sidebarVisible { first.toggleSidebar() }
        let tab = browser.newTab(url: url)
        let window = PointerWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 820),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = NSHostingView(rootView: BrowserView().environment(browser).environment(first))
        first.nsWindow = window
        window.orderFrontRegardless()
        #expect(await waitUntil(60) { !tab.webView.isLoading && tab.webView.url != nil && tab.webView.window === window })
        try await Task.sleep(for: .milliseconds(300))
        return (browser, tab, window)
    }

    private func topLeftFrame(of view: NSView, in content: NSView) -> CGRect {
        let rect = view.convert(view.bounds, to: content)
        return content.isFlipped ? rect : CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func allSubviews(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(allSubviews)
    }

    private func click(at point: CGPoint, in window: NSWindow) async throws {
        let content = try #require(window.contentView)
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    private func pixels(in rect: CGRect, of window: NSWindow) -> [Int] {
        guard let content = window.contentView,
              let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return [] }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / content.bounds.width
        var out: [Int] = []
        for dy in stride(from: 2, to: Int(rect.height), by: 4) {
            for dx in stride(from: 2, to: Int(rect.width), by: 4) {
                var pixel = [Int](repeating: 0, count: 4)
                bitmap.getPixel(&pixel, atX: Int((rect.minX + CGFloat(dx)) * scale), y: Int((rect.minY + CGFloat(dy)) * scale))
                out.append(contentsOf: pixel)
            }
        }
        return out
    }

    private func addressField(in window: NSWindow) -> URLTextField? {
        window.contentView.flatMap { allSubviews(in: $0).compactMap { $0 as? URLTextField }.first }
    }

    private func addressEditor(in window: NSWindow) -> NSTextView? {
        (window.firstResponder as? NSTextView).flatMap { $0.isFieldEditor && ($0.delegate as AnyObject) is URLTextField ? $0 : nil }
    }

    private func rest(pointerAt point: CGPoint, in window: NSWindow) throws {
        let content = try #require(window.contentView)
        let location = NSPoint(x: point.x, y: content.bounds.height - point.y)
        (window as? PointerWindow)?.pointer = location
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        for tracker in allSubviews(in: content).compactMap({ $0 as? PeekTracker.TrackerView }) {
            if tracker.bounds.contains(tracker.convert(location, from: nil)) {
                tracker.mouseMoved(with: event)
            } else {
                tracker.mouseExited(with: event)
            }
        }
    }

    private func colors(at points: [CGPoint], in window: NSWindow) -> [[Int]] {
        guard let content = window.contentView, let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return [] }
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / content.bounds.width
        return points.map { point in
            var pixel = [Int](repeating: 0, count: 4)
            bitmap.getPixel(&pixel, atX: Int(point.x * scale), y: Int(point.y * scale))
            return pixel
        }
    }

    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

private extension [[Int]] {
    var areAlike: Bool {
        guard let first else { return false }
        return allSatisfy { zip($0, first).allSatisfy { abs($0 - $1) <= 2 } }
    }
}

/// Stands in for AppKit's `NSToolbarFullScreenWindow` attached to fullscreen windows.
private final class FakeFullScreenToolbarWindow: OffscreenWindow {}

/// An offscreen window cannot see the test's synthetic movements through the system cursor.
private final class PointerWindow: OffscreenWindow {
    var pointer = NSPoint(x: 600, y: 300)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}
