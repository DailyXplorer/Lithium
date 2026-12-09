import Foundation
import Security
import SwiftUI
import Testing
import WebKit
@testable import Lithium

@MainActor
struct SiteInfoTests {
    /// The panel and the lock in the address bar both go by the address: WebKit commits an https
    /// page only with a valid certificate, whether or not its web view has the trust to show.
    @Test func siteInfoIsSecureForHTTPSOnly() {
        #expect(SiteInfo(url: URL(string: "https://www.youtube.com/watch?v=x")!).connection == .secure)
        #expect(SiteInfo(url: URL(string: "HTTPS://example.com/")!).connection == .secure)
        #expect(SiteInfo(url: URL(string: "http://example.com/")!).connection == .notEncrypted)
        #expect(SiteInfo.Connection(url: nil, loadError: nil) == .notEncrypted)
        #expect(SiteInfo(url: URL(string: "https://gist.github.com/")!).site == "github.com")
    }

    /// Lithium's error page keeps the https address that failed; it is never secure.
    @Test func siteInfoOfAnErrorPageIsNotSecure() {
        let url = URL(string: "https://expired.badssl.com/")!
        let expired = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateHasBadDate)
        let refused = NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        #expect(SiteInfo(url: url, loadError: expired).connection == .certificateNotValid)
        #expect(SiteInfo(url: url, loadError: refused).connection == .certificateNotValid)
        #expect(SiteInfo(url: url, loadError: offline).connection == .notLoaded)
        #expect(SiteInfo.Connection.certificateNotValid.reason == "Certificate not valid")
        #expect(SiteInfo.Connection.notLoaded.reason == "Page didn’t load")
    }

    /// No lookup for a page that isn't secure: it would show the certificate WebKit refused.
    @Test func siteInfoOfAnErrorPageLooksUpNoCertificate() async {
        let info = SiteInfo(url: URL(string: "https://expired.badssl.com/")!, loadError: NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted))
        var asked = false
        info.fetchTrust = { _ in asked = true; return nil }
        await info.loadCertificate(trust: nil)
        #expect(!asked)
        #expect(info.certificate == .loading)
    }

    @Test func siteInfoAsksTheCertificateOfThePageServer() {
        #expect(SiteInfo.certificateURL(for: URL(string: "https://example.com:8443/a/b?q=1#top")!)?.absoluteString == "https://example.com:8443/")
        #expect(SiteInfo.certificateURL(for: URL(string: "https://[::1]/page")!)?.absoluteString == "https://[::1]/")
        #expect(SiteInfo.certificateURL(for: URL(string: "https://[::1]:8443/")!)?.absoluteString == "https://[::1]:8443/")
        #expect(SiteInfo.certificateURL(for: URL(string: "https://user:pw@example.com/")!)?.absoluteString == "https://example.com/")
    }

    /// Collapsing the certificate mid-lookup cancels it; expanding again asks again.
    @Test func siteInfoRetriesACancelledLookup() async {
        let info = SiteInfo(url: URL(string: "https://example.com:8443/page")!)
        var asked: [URL] = []
        info.fetchTrust = { url in
            asked.append(url)
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        let lookup = Task { await info.loadCertificate(trust: nil) }
        while asked.isEmpty { await Task.yield() }
        lookup.cancel()
        await lookup.value
        #expect(info.certificate == .loading)

        info.fetchTrust = { url in asked.append(url); return nil }
        await info.loadCertificate(trust: nil)
        #expect(asked.map(\.absoluteString) == ["https://example.com:8443/", "https://example.com:8443/"])
        #expect(info.certificate == .unavailable)
    }

    /// Reading a trust nothing has evaluated has Security evaluate it, which may block: the panel
    /// reads it off the main thread (`SiteInfo.certificate(from:)` asserts so in debug builds).
    @Test func siteInfoReadsTheCertificateOffTheMainThread() async throws {
        var anchors: CFArray?
        #expect(SecTrustCopyAnchorCertificates(&anchors) == errSecSuccess)
        let anchor = try #require((anchors as? [SecCertificate])?.first)
        var made: SecTrust?
        #expect(SecTrustCreateWithCertificates(anchor, SecPolicyCreateSSL(true, "example.com" as CFString), &made) == errSecSuccess)
        let trust = try #require(made)

        let info = SiteInfo(host: "example.com")
        await info.loadCertificate(trust: trust)
        guard case .found(let certificate) = info.certificate else {
            Issue.record("no certificate read: \(info.certificate)")
            return
        }
        #expect(certificate.subject == SecCertificateCopySubjectSummary(anchor) as String?)
        #expect(certificate.issuer == certificate.subject)
    }

    @Test func siteInfoSummarizesPermissions() {
        #expect(SiteInfoView.permissionSummary([:]) == "Ask")
        #expect(SiteInfoView.permissionSummary([.camera: .allow]) == "Camera allowed")
        #expect(SiteInfoView.permissionSummary([.location: .deny]) == "Location blocked")
        #expect(SiteInfoView.permissionSummary([.camera: .allow, .microphone: .allow]) == "2 allowed")
        #expect(SiteInfoView.permissionSummary([.camera: .allow, .microphone: .allow, .downloads: .deny]) == "2 allowed, 1 blocked")
    }

    /// The popover takes the panel's preferred size: it has to grow with the certificate lines,
    /// shrink back without them, and hold the whole panel each time.
    @Test func siteInfoPanelSizeFollowsTheCertificate() async throws {
        Theme.registerFonts()
        let state = CertificateToggle()
        let certificate = SiteInfo.Certificate(subject: "*.google.com", issuer: "WR2", validUntil: DateComponents(calendar: .current, year: 2026, month: 12, day: 8).date)
        let panel = SiteInfoView(host: "www.youtube.com", favicon: nil, connection: .secure, certificate: .found(certificate), cookieCount: 29, canClear: true, permissions: [:], showsCertificate: Binding(get: { state.isShown }, set: { state.isShown = $0 }))
        let controller = NSHostingController(rootView: panel)
        controller.sizingOptions = [.preferredContentSize]
        controller.view.layoutSubtreeIfNeeded()

        func settledHeight() async -> CGFloat {
            let deadline = Date().addingTimeInterval(1)
            repeat {
                try? await Task.sleep(for: .milliseconds(20))
                controller.view.layoutSubtreeIfNeeded()
            } while controller.preferredContentSize != controller.view.fittingSize && Date() < deadline
            #expect(controller.preferredContentSize == controller.view.fittingSize, "the popover is given the size the panel needs: \(controller.preferredContentSize) \(controller.view.fittingSize)")
            #expect(controller.preferredContentSize.width == 280)
            return controller.preferredContentSize.height
        }
        let collapsed = await settledHeight()
        state.isShown = true
        let expanded = await settledHeight()
        state.isShown = false
        let collapsedAgain = await settledHeight()

        // Header, divider, two rows and the button, each between 16 points of padding.
        #expect(collapsed > 150)
        // "Issued by WR2" and "Expires Dec 8, 2026", one line of 12 points each.
        #expect(expanded - collapsed >= 28)
        #expect(collapsedAgain == collapsed)
    }

    /// Every switch in the lock's panel and the shield's panel ends at the panel's right padding,
    /// in line with the values of the rows above, instead of sitting where its width centres it.
    @Test func popoverSwitchesAlignRight() throws {
        Theme.registerFonts()
        let siteInfo = SiteInfoView(host: "www.youtube.com", favicon: nil, connection: .secure, certificate: .loading, cookieCount: 15, canClear: true, permissions: [:], protections: .constant(true), usesSiteFont: .constant(false), showsCertificate: .constant(false))
        let shield = ShieldView(host: "youtube.com", isOn: .constant(true), updated: nil)
        for (view, width) in [(AnyView(siteInfo), 280.0), (AnyView(shield), 260.0)] {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            // Never shown: a window only so the switches lay out as they would in the popover.
            let window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: hosting.frame.width, height: hosting.frame.height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            defer { window.contentView = nil }
            hosting.layoutSubtreeIfNeeded()

            func switches(in view: NSView) -> [NSSwitch] {
                (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches(in:))
            }
            let found = switches(in: hosting)
            #expect(found.count == (width == 280 ? 2 : 1))
            for control in found {
                let frame = control.convert(control.bounds, to: hosting)
                #expect(abs(frame.maxX - (width - 16)) <= 2, "switch ends at \(frame.maxX) in a \(width)-wide panel")
            }
        }
    }

    /// The panel with sample values, for a look without launching the app:
    /// `LITHIUM_SNAPSHOT_DIR=/tmp/shots ./scripts/test --filter SiteInfo`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LITHIUM_SNAPSHOT_DIR"] != nil, "Writes PNGs only when LITHIUM_SNAPSHOT_DIR is set"))
    func siteInfoSnapshots() throws {
        let directory = URL(filePath: ProcessInfo.processInfo.environment["LITHIUM_SNAPSHOT_DIR"]!)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Theme.registerFonts()
        let certificate = SiteInfo.Certificate(subject: "*.google.com", issuer: "WR2", validUntil: DateComponents(calendar: .current, year: 2026, month: 12, day: 8).date)
        let shots: [(String, SiteInfoView)] = [
            ("secure", SiteInfoView(host: "www.youtube.com", favicon: nil, connection: .secure, certificate: .loading, cookieCount: 29, canClear: true, permissions: [:], showsCertificate: .constant(false))),
            ("secure-certificate", SiteInfoView(host: "www.youtube.com", favicon: nil, connection: .secure, certificate: .found(certificate), cookieCount: 29, canClear: true, permissions: [:], showsCertificate: .constant(true))),
            ("http", SiteInfoView(host: "neverssl.com", favicon: nil, connection: .notEncrypted, certificate: .loading, cookieCount: 0, canClear: false, permissions: [:], showsCertificate: .constant(false))),
            ("certificate-not-valid", SiteInfoView(host: "expired.badssl.com", favicon: nil, connection: .certificateNotValid, certificate: .loading, cookieCount: 0, canClear: false, permissions: [:], showsCertificate: .constant(false))),
            ("camera", SiteInfoView(host: "meet.google.com", favicon: nil, connection: .secure, certificate: .loading, cookieCount: 12, canClear: true, permissions: [.camera: .allow], showsCertificate: .constant(false))),
        ]
        for (name, view) in shots {
            for isDark in [false, true] {
                let renderer = ImageRenderer(content: view
                    .foregroundStyle(isDark ? Color.white : Color.black)
                    .background(isDark ? Color(white: 0.17) : Color(white: 0.97))
                    .environment(\.colorScheme, isDark ? .dark : .light))
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                let png = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
                try png.write(to: directory.appending(path: "site-info-\(name)-\(isDark ? "dark" : "light").png"))
            }
        }
    }
}

@MainActor
@Observable private final class CertificateToggle {
    var isShown = false
}

extension BrowserTests {
    /// youtube.com's page comes from its service worker, or over a connection already open: its
    /// web view has no `serverTrust`, which made the panel call it not secure.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LITHIUM_NETWORK_TESTS"] == "1", "Loads youtube.com"))
    func siteInfoOfAPageWithoutServerTrust() async throws {
        let browser = Browser()
        let tab = browser.newTab(url: URL(string: "https://www.youtube.com/")!)
        defer { browser.close(tab) }
        #expect(await siteInfoPoll(30) { tab.loadedWebView?.isLoading == false && tab.loadedWebView?.url?.host() == "www.youtube.com" })
        let trust = tab.loadedWebView?.serverTrust
        print("youtube.com serverTrust:", trust as Any)
        let info = SiteInfo(url: try #require(tab.url))
        #expect(info.connection == .secure)
        await info.loadCertificate(trust: trust)
        guard case .found(let certificate) = info.certificate else { Issue.record("no certificate: \(info.certificate)"); return }
        #expect(certificate.subject.hasSuffix("google.com"))
        #expect((certificate.validUntil ?? .distantPast) > Date())
    }

    /// A page refused for its certificate shows Lithium's error page at the https address: the
    /// lock and the panel say it isn't secure until another page commits.
    @Test func siteInfoOfACertificateErrorPage() async throws {
        let browser = Browser()
        let tab = browser.newTab(url: URL(string: "about:blank")!)
        defer { browser.close(tab) }
        #expect(await siteInfoPoll(10) { tab.loadedWebView?.isLoading == false })
        let url = URL(string: "https://expired.badssl.com/")!
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateHasBadDate, userInfo: [NSURLErrorFailingURLErrorKey: url])
        tab.webView(tab.webView, didFailProvisionalNavigation: nil, withError: error)
        #expect(await siteInfoPoll(10) { tab.title == "Can’t open this page" })
        #expect(tab.url == url)
        #expect(tab.connection == .certificateNotValid)
        #expect(SiteInfo(url: try #require(tab.url), loadError: tab.loadError).connection == .certificateNotValid)

        tab.webView.loadHTMLString("<title>Fine</title>", baseURL: url)
        #expect(await siteInfoPoll(10) { tab.title == "Fine" })
        #expect(tab.connection == .secure)
        #expect(tab.loadError == nil)
    }

    /// Site settings… opens one site's settings: its permissions and its cookies.
    @Test func siteInfoOpensTheSiteSettings() async throws {
        let browser = Browser()
        browser.permissions.set(.allow, for: .camera, origin: "https://www.example.com")
        defer { browser.permissions.set(nil, for: .camera, origin: "https://www.example.com") }
        browser.openSettings(section: "site/https%3A%2F%2Fwww.example.com")
        let tab = try #require(browser.commandWindow.selectedTab)
        defer { browser.close(tab) }
        var page: [String: Any]?
        let deadline = Date().addingTimeInterval(15)
        while page == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            page = try? await tab.webView.callAsyncJavaScript("""
                const cookies = document.querySelector('#site-cookies')?.textContent;
                if (!cookies) return null;
                return {
                    active: document.querySelector('section.active')?.id,
                    host: document.querySelector('#site-host').textContent,
                    rows: [...document.querySelectorAll('#site-permissions .row')].map((r) => r.querySelector('.title').textContent + ':' + r.querySelector('select').value),
                    cookies,
                    clear: document.querySelector('#site-clear').textContent,
                    nav: document.querySelector('nav a.active')?.textContent,
                };
                """, contentWorld: .page) as? [String: Any]
        }
        let values = try #require(page)
        #expect(values["active"] as? String == "site")
        #expect(values["host"] as? String == "example.com")
        #expect(values["rows"] as? [String] == ["Camera:allow", "Microphone:", "Location:", "Downloads:"])
        #expect(values["cookies"] as? String == "0 cookies")
        #expect(values["clear"] as? String == "Clear site data")
        #expect(values["nav"] as? String == "Site permissions")

        // An answer for another site, come in late, leaves this one's alone.
        let late = try await tab.webView.callAsyncJavaScript("""
            renderSite({ host: 'other.example', cookies: 7, hasData: true });
            const late = [document.querySelector('#site-cookies').textContent, document.querySelector('#site-clear').disabled];
            renderSite({ host: 'www.example.com', cookies: 1, hasData: true });
            return [...late, document.querySelector('#site-cookies').textContent, document.querySelector('#site-clear').disabled];
            """, contentWorld: .page) as? [Any]
        #expect(late?.compactMap { $0 as? String } == ["0 cookies", "1 cookie"])
        #expect(late?.compactMap { $0 as? Bool } == [true, false])

        if let path = ProcessInfo.processInfo.environment["LITHIUM_SNAPSHOT_DIR"] {
            let window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 900, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = tab.webView
            // A window never shown doesn't run the page's entrance animation, which starts transparent.
            _ = try await tab.webView.evaluateJavaScript("document.head.append(Object.assign(document.createElement('style'), { textContent: '* { animation: none !important }' }))")
            for isDark in [false, true] {
                window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(500))
                let image = try await tab.webView.takeSnapshot(configuration: nil)
                let png = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
                try png.write(to: URL(filePath: path).appending(path: "site-settings-\(isDark ? "dark" : "light").png"))
            }
            window.contentView = nil
        }
    }

    /// A permission granted through Site Info -> Site settings on a non-standard port is keyed by
    /// the exact same origin WebKit passes in `WKSecurityOrigin`, and never leaks to another port.
    @Test func sitePanelGrantMatchesWebKitSecurityOriginWithNonStandardPort() async throws {
        @MainActor
        final class OriginCatcher: NSObject, WKScriptMessageHandler {
            var frame: WKFrameInfo?
            func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
                frame = message.frameInfo
            }
        }

        func captureFrame(at url: URL) async throws -> WKFrameInfo {
            let catcher = OriginCatcher()
            let configuration = WKWebViewConfiguration()
            configuration.userContentController.add(catcher, name: "origin")
            let webView = WKWebView(frame: .zero, configuration: configuration)
            let load = PageLoad()
            webView.navigationDelegate = load
            webView.load(URLRequest(url: url))
            try await load.wait()
            for _ in 0..<50 where catcher.frame == nil { try await Task.sleep(for: .milliseconds(20)) }
            return try #require(catcher.frame)
        }

        let html = "<script>window.webkit.messageHandlers.origin.postMessage('hi')</script>"
        let (listenerA, baseA) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", html)])
        defer { listenerA.cancel() }
        let (listenerB, baseB) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", html)])
        defer { listenerB.cancel() }

        let frameA = try await captureFrame(at: baseA)
        let frameB = try await captureFrame(at: baseB)
        let originA = try #require(SitePermissions.origin(for: baseA))
        let originB = try #require(SitePermissions.origin(for: baseB))
        #expect(originA != originB)
        #expect(SitePermissions.origin(protocol: frameA.securityOrigin.protocol, host: frameA.securityOrigin.host, port: frameA.securityOrigin.port) == originA)
        #expect(SitePermissions.origin(protocol: frameB.securityOrigin.protocol, host: frameB.securityOrigin.host, port: frameB.securityOrigin.port) == originB)

        let browser = Browser()
        defer {
            browser.permissions.set(nil, for: .camera, origin: originA)
            browser.permissions.set(nil, for: .camera, origin: originB)
        }
        let pageTab = browser.newTab(url: baseA)
        defer { browser.close(pageTab) }
        let deadlineLoad = Date().addingTimeInterval(15)
        while pageTab.url?.port != baseA.port, Date() < deadlineLoad { try await Task.sleep(for: .milliseconds(50)) }

        // Open Site settings using the exact route SiteInfoPanel builds for this tab's URL.
        let info = SiteInfo(url: try #require(pageTab.url), store: pageTab.dataStore)
        browser.openSettings(section: SiteInfoPanel.settingsSection(for: pageTab.url, fallbackHost: info.host))
        let settingsTab = try #require(browser.commandWindow.selectedTab)
        defer { browser.close(settingsTab) }

        var heading: String?
        let deadline = Date().addingTimeInterval(15)
        while heading == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            heading = try? await settingsTab.webView.callAsyncJavaScript("""
                const select = document.querySelector('#site-permissions .row select');
                if (!select) return null;
                select.value = 'allow';
                select.dispatchEvent(new Event('change'));
                return document.querySelector('#site-host').textContent;
                """, contentWorld: .page) as? String
        }
        #expect(heading == originA)

        let waitGrant = Date().addingTimeInterval(10)
        while browser.permissions.decisions(for: originA, privateSession: nil)[.camera] != .allow, Date() < waitGrant {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(browser.permissions.decisions(for: originA, privateSession: nil) == [.camera: .allow])

        // WebKit presenting frameA's WKSecurityOrigin gets an immediate grant with no prompt.
        let decisionA = await pageTab.webView(pageTab.webView, decideMediaCapturePermissionsFor: frameA.securityOrigin, initiatedBy: frameA, type: .camera)
        #expect(decisionA == .grant)
        #expect(browser.permissions.pending.isEmpty)

        // WebKit presenting frameB's WKSecurityOrigin (same host, different port) still prompts.
        let decisionB = Task {
            await pageTab.webView(pageTab.webView, decideMediaCapturePermissionsFor: frameB.securityOrigin, initiatedBy: frameB, type: .camera)
        }
        let waitPrompt = Date().addingTimeInterval(10)
        while !browser.permissions.pending.contains(where: { $0.tabID == pageTab.id }), Date() < waitPrompt {
            try await Task.sleep(for: .milliseconds(20))
        }
        let promptB = try #require(browser.permissions.pending.first { $0.tabID == pageTab.id })
        #expect(promptB.origin == originB)
        browser.permissions.dismiss(promptB)
        #expect(await decisionB.value == .deny)
    }

    /// An origin's site settings page surfaces an inherited legacy host-only block instead of
    /// showing "Ask", and links to the host entry where that block can be lifted.
    @Test func originSettingsShowsInheritedLegacyHostBlockAndWhereToLiftIt() async throws {
        let host = "legacy-block-\(UUID().uuidString.prefix(8).lowercased()).example"
        let origin = "https://\(host)"
        let browser = Browser()
        browser.permissions.set(.deny, for: .location, origin: host)
        defer {
            browser.permissions.set(nil, for: .location, origin: host)
            browser.permissions.set(nil, for: .location, origin: origin)
        }

        browser.openSettings(section: SiteInfoPanel.settingsSection(for: URL(string: origin), fallbackHost: host))
        let tab = try #require(browser.commandWindow.selectedTab)
        defer { browser.close(tab) }

        var locationRow: [String: Any]?
        let deadline = Date().addingTimeInterval(15)
        while locationRow == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            locationRow = try? await tab.webView.callAsyncJavaScript("""
                const row = [...document.querySelectorAll('#site-permissions .row')].find((r) => r.querySelector('.title')?.textContent === 'Location');
                if (!row) return null;
                const select = row.querySelector('select');
                const link = row.querySelector('.hint a');
                return {
                    selectedLabel: select?.selectedOptions[0]?.textContent ?? '',
                    hint: row.querySelector('.hint')?.textContent ?? '',
                    linkHref: link?.getAttribute('href') ?? '',
                };
                """, contentWorld: .page) as? [String: Any]
        }
        let row = try #require(locationRow)
        #expect(row["selectedLabel"] as? String == "Blocked (host)")
        #expect((row["hint"] as? String)?.contains(host) == true)
        #expect(row["linkHref"] as? String == "#site/\(host)")
    }

    /// The rule count and the list sources wait behind Details; the update action stays up front.
    @Test func settingsKeepsRuleCountBehindDetails() async throws {
        let browser = Browser()
        browser.openSettings(section: "privacy")
        let tab = try #require(browser.commandWindow.selectedTab)
        defer { browser.close(tab) }
        var page: [String: Any]?
        let deadline = Date().addingTimeInterval(15)
        while page == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
            page = try? await tab.webView.callAsyncJavaScript("""
                const rules = document.querySelector('#rules')?.textContent;
                if (!rules) return null;
                const details = document.querySelector('#privacy details');
                return {
                    rules,
                    inDetails: details.contains(document.querySelector('#rules')),
                    open: details.open,
                    updated: document.querySelector('#updated').textContent,
                    update: document.querySelector('#update').textContent,
                    active: document.querySelector('section.active')?.id,
                };
                """, contentWorld: .page) as? [String: Any]
        }
        let values = try #require(page)
        #expect(values["active"] as? String == "privacy")
        #expect(values["rules"] as? String == "\(browser.privacy.ruleCount.formatted(.number.locale(Locale(identifier: "en")))) rules from:")
        #expect(values["inDetails"] as? Bool == true)
        #expect(values["open"] as? Bool == false)
        // With no lists bundled in tests, the browser may be downloading them.
        let updated = try #require(values["updated"] as? String)
        if values["update"] as? String == "Updating" {
            #expect(updated == "Updating…")
        } else {
            #expect(values["update"] as? String == "Update now")
            #expect(updated.hasPrefix("Updated ") || updated == "Not updated yet", "\(updated)")
        }
    }

    private func siteInfoPoll(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}
