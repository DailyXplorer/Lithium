import Foundation
import Testing
import WebKit
@testable import Lithium

/// A Chrome Web Store build's background uses Chrome APIs WebKit lacks as soon as it starts, as
/// 1Password's does. It runs a whole Browser, so only in a throwaway home folder (scripts/test).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct ExtensionCompatibilityTests {
    private let id = "kkllmmnnooppaabbccddeeffgghhiijj"

    private static let files = [
        "manifest.json": #"""
            {"manifest_version": 3, "name": "Chrome build", "version": "1.0",
             "permissions": ["notifications", "storage", "webNavigation"], "host_permissions": ["<all_urls>"],
             "background": {"service_worker": "background/background.js", "type": "module"},
             "content_scripts": [{"matches": ["<all_urls>"], "run_at": "document_start", "js": ["content.js"]}]}
            """#,
        "background/background.js": """
            chrome.notifications.onClicked.addListener(() => {});
            // Busy enough for WebKit to collect the API objects nothing else holds.
            for (let i = 0; i < 40; i++) { const garbage = []; for (let j = 0; j < 200000; j++) garbage.push({ j }); }
            chrome.webNavigation.onCreatedNavigationTarget.addListener(() => {});
            browser.storage.managed.onChanged.addListener(() => {});
            const policy = chrome.storage.managed.get(null);
            chrome.runtime.onMessage.addListener((message, sender, respond) => { policy.then((managed) => respond(`pong ${JSON.stringify(managed)}`)); return true; });
            """,
        // Asked again until the background has started.
        "content.js": """
            const ask = () => chrome.runtime.sendMessage({ name: 'ping' }, {}, (reply) => {
                document.documentElement.setAttribute('data-reply', reply ?? chrome.runtime.lastError?.message ?? 'nothing');
                if (!reply) setTimeout(ask, 200);
            });
            ask();
            """,
    ]

    private func archive(_ files: [String: String] = Self.files) throws -> Data {
        let source = FileManager.default.temporaryDirectory.appending(path: "extension-\(UUID())")
        let zip = FileManager.default.temporaryDirectory.appending(path: "extension-\(UUID()).zip")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: zip)
        }
        for (path, text) in files {
            let file = source.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", source.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        return try Data(contentsOf: zip)
    }

    @Test func sessionRulesWithAlternativesKeepTheirIdentity() async throws {
        var files = Self.files
        files["manifest.json"] = files["manifest.json"]?.replacingOccurrences(of: "notifications", with: "declarativeNetRequest")
        files["background/background.js"] = #"""
            const api = browser.declarativeNetRequest;
            const check = async () => {
                const condition = { regexFilter: '^https://(?:www.)?(?:example.com|example.org)/(?:news|blog)/(?:text|image).*', resourceTypes: ['sub_frame'] };
                const action = { type: 'redirect', redirect: { transform: { queryTransform: { addOrReplaceParams: [{ key: 'lang', value: 'en' }] } } } };
                const first = { id: 1, action, condition };
                const other = { id: 2, action: { type: 'block' }, condition: { urlFilter: 'other.js' } };
                // WebKit copies the batch when called. Its caller may immediately reuse the array.
                const batch = [first, other];
                const updating = api.updateSessionRules({ removeRuleIds: [1, 2], addRules: batch });
                batch.length = 0;
                await updating;
                const added = await api.getSessionRules();
                if (added.length !== 2 || added.find(r => r.id === 1)?.condition.regexFilter !== condition.regexFilter)
                    return 'unexpected rules ' + JSON.stringify(added);
                // The largest Chrome ID is still the extension's to use.
                await api.updateSessionRules({ addRules: [{ ...other, id: 2147483647 }] });
                await api.updateSessionRules({ removeRuleIds: [1, 2147483647], addRules: [first] });
                await api.updateSessionRules({ removeRuleIds: [1] });
                const left = await api.getSessionRules();
                if (left.length !== 1 || left[0].id !== 2) return 'incorrect removal ' + JSON.stringify(left);
                const invalid = { ...first, condition: { regexFilter: '(?:news|blog)+' } };
                try {
                    return await new Promise(resolve => chrome.declarativeNetRequest.updateSessionRules({addRules: [invalid]}, () =>
                        resolve(chrome.runtime.lastError ? 'ok' : 'missing callback error')));
                } catch (error) {
                    return String(error).includes('regexFilter') ? 'ok' : String(error);
                }
            };
            const result = check().catch(error => String(error));
            chrome.runtime.onMessage.addListener((message, sender, reply) => {
                result.then(answer => reply('pong ' + answer)); return true;
            });
            """#
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        let tab = browser.newTab()
        defer { browser.close(tab) }
        tab.webView.loadHTMLString("<!doctype html><title>Page</title>", baseURL: URL(string: "https://example.com/")!)
        let response = try await reply(in: tab)
        await browser.extensions.remove(id: id)
        #expect(response == "pong ok")
    }

    /// Exercise actual requests as well as getSessionRules. A leftover branch after removal
    /// would still block the page even if the extension could no longer see that rule.
    @Test func sessionRuleAlternativesMatchOnlyTheirPathsAndAllGoAwayTogether() async throws {
        var files = Self.files
        files["manifest.json"] = files["manifest.json"]?.replacingOccurrences(of: "notifications", with: "declarativeNetRequest")
        files["background/background.js"] = #"""
            const api = chrome.declarativeNetRequest;
            const block = (id, regexFilter) => ({ id, action: {type: 'block'}, condition: { regexFilter } });
            const ready = api.updateSessionRules({ addRules: [
                block(1, '/docs/(?:news|blog)/(?:text|image)$'), block(2147483647, '/other$')
            ] });
            chrome.runtime.onMessage.addListener((message, sender, reply) => {
                if (message.name === 'remove') {
                    api.updateSessionRules({removeRuleIds: [1]}, () => reply('removed'));
                } else {
                    ready.then(() => reply('pong ready'), error => reply('pong ' + error));
                }
                return true;
            });
            """#
        files["content.js"] = (Self.files["content.js"] ?? "") + """
            document.addEventListener('removeRule', () => chrome.runtime.sendMessage({ name: 'remove' }, {}, result => {
                document.documentElement.setAttribute('data-reply', 'pong ' + result);
            }));
            """
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        let paths = ["/docs/news/text", "/docs/news/image", "/docs/blog/text", "/docs/blog/image", "/docs/other/text", "/other"]
        var routes = Dictionary(uniqueKeysWithValues: paths.map { ($0, ("Content-Type: text/plain", "ok")) })
        routes["/"] = ("Content-Type: text/html", "<!doctype html><title>Page</title>")
        let (server, site) = try await LocalHTTP.serve(routes)
        defer { server.cancel() }
        let tab = browser.newTab(url: site)
        defer { browser.close(tab) }
        let ready = try await reply(in: tab)
        try #require(ready == "pong ready")
        func requests() async throws -> [Bool] {
            try #require(try await tab.webView.callAsyncJavaScript("""
                return Promise.all(paths.map(path => fetch(path, {cache: 'no-store'}).then(response => response.ok, () => false)));
                """, arguments: ["paths": paths], contentWorld: .page) as? [Bool])
        }
        let before = try await requests()
        #expect(before == [false, false, false, false, true, false])
        _ = try await tab.webView.evaluateJavaScript("""
            document.documentElement.removeAttribute('data-reply');
            document.dispatchEvent(new Event('removeRule'));
            """)
        let removed = try await reply(in: tab)
        try #require(removed == "pong removed")
        let after = try await requests()
        await browser.extensions.remove(id: id)
        #expect(after == [true, true, true, true, true, false])
    }

    @Test func aChromeBuildsBackgroundStartsAndAnswersItsContentScripts() async throws {
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let tab = browser.newTab()
        tab.webView.loadHTMLString("<!doctype html><title>Page</title>", baseURL: URL(string: "https://example.com/")!)
        #expect(try await reply(in: tab) == "pong {}")
    }

    /// A link's window gets the extensions' content scripts, so they reach their background from
    /// there too. They got no answer: the link's page was no tab WebKit knew ("Tab not found for
    /// message", in its log).
    @Test func aContentScriptInALinksWindowReachesItsBackground() async throws {
        let browser = Browser()
        browser.quickLinks.showWindow = { _, _ in nil }
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let tab = try #require(browser.quickLinks.open())
        defer { browser.close(tab) }
        tab.webView.loadHTMLString("<!doctype html><title>Link</title>", baseURL: URL(string: "https://example.com/")!)
        let inLink = try await reply(in: tab)
        #expect(inLink == "pong {}")

        // Moved to the browser window, it stays the tab extensions knew, and is still answered.
        #expect(browser.quickLinks.moveToBrowserWindow(tab))
        tab.webView.loadHTMLString("<!doctype html><title>Moved</title>", baseURL: URL(string: "https://example.com/moved")!)
        let moved = try await reply(in: tab)
        #expect(moved == "pong {}")
    }

    /// What the content script last heard from its background, once that is an answer, for ten seconds.
    private func reply(in tab: Tab) async throws -> String? {
        var reply: String?
        for _ in 0..<100 {
            reply = try? await tab.webView.callAsyncJavaScript("return document.documentElement.getAttribute('data-reply')", contentWorld: .page) as? String
            if reply?.hasPrefix("pong") == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return reply
    }

    /// Its background opens its popup twice, as 1Password's does each time its Unlock button is
    /// clicked. WebKit refuses `action.openPopup()` while the popup it last asked Lithium to show
    /// is open; with no window to show it in, as here, Lithium closes that one.
    @Test func anExtensionCanOpenItsPopupAgainWhenItCouldNotBeShown() async throws {
        let id = "ppqqrrssttuuvvwwxxyyzzaabbccddee"
        let files = [
            "manifest.json": #"""
                {"manifest_version": 3, "name": "Popup", "version": "1.0", "host_permissions": ["<all_urls>"],
                 "action": {"default_popup": "popup.html"}, "background": {"service_worker": "background.js"},
                 "content_scripts": [{"matches": ["<all_urls>"], "run_at": "document_start", "js": ["content.js"]}]}
                """#,
            "popup.html": "<!doctype html><title>Popup</title>",
            "background.js": """
                const open = () => chrome.action.openPopup().then(() => 'opened', (error) => error.message);
                chrome.runtime.onMessage.addListener((message, sender, respond) => {
                    open().then(async (first) => { await new Promise((wait) => setTimeout(wait, 1000)); respond(`${first}, ${await open()}`); });
                    return true;
                });
                """,
            "content.js": """
                const ask = () => chrome.runtime.sendMessage({ name: 'open' }, {}, (reply) => {
                    document.documentElement.setAttribute('data-reply', reply ?? chrome.runtime.lastError?.message ?? 'nothing');
                    if (!reply) setTimeout(ask, 200);
                });
                ask();
                """,
        ]
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let tab = browser.newTab()
        tab.webView.loadHTMLString("<!doctype html><title>Page</title>", baseURL: URL(string: "https://example.com/")!)

        var reply: String?
        for _ in 0..<100 {
            reply = try? await tab.webView.callAsyncJavaScript("return document.documentElement.getAttribute('data-reply')", contentWorld: .page) as? String
            if reply != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(reply == "opened, opened")
    }

    private static let pageFiles = [
        "manifest.json": #"{"manifest_version": 3, "name": "Pages", "version": "1.0"}"#,
        "page.html": "<!doctype html><title>Extension page</title>",
    ]

    private func waitForURL(_ url: URL, in tab: Tab) async throws -> URL? {
        for _ in 0..<50 where tab.webView.url != url {
            try await Task.sleep(for: .milliseconds(100))
        }
        return tab.webView.url
    }

    /// 1Password's setup page sends its own tab to its sign-in page on the web. WebKit loads
    /// nothing but the extension's pages in a web view made with its configuration.
    @Test func anExtensionPageCanSendItsTabToAWebsite() async throws {
        let id = "ffgghhiijjkkllmmnnooppaabbccddee"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let page = URL(string: "webkit-extension://\(id)/page.html")!
        let tab = browser.newTab(url: page, configuration: browser.extensions.configuration(for: page))
        #expect(try await waitForURL(page, in: tab) == page)
        _ = try? await tab.webView.callAsyncJavaScript("await new Promise((loaded) => document.readyState === 'complete' ? loaded() : addEventListener('load', loaded))", contentWorld: .page)

        let site = URL(string: "https://example.com/")!
        _ = try? await tab.webView.callAsyncJavaScript("location.href = 'https://example.com/'", contentWorld: .page)
        #expect(try await waitForURL(site, in: tab) == site)
        #expect(tab.url == site)
    }

    @Test func aWebsiteCannotSendItsTabToAnExtensionsPage() async throws {
        let id = "hhiijjkkllmmnnooppaabbccddeeffgg"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let tab = browser.newTab()
        let site = URL(string: "https://example.com/")!
        tab.webView.loadHTMLString("<!doctype html><title>Page</title>", baseURL: site)
        #expect(try await waitForURL(site, in: tab) == site)

        _ = try? await tab.webView.callAsyncJavaScript("location.href = 'webkit-extension://\(id)/page.html'", contentWorld: .page)
        try await Task.sleep(for: .seconds(2))
        let title = try? await tab.webView.callAsyncJavaScript("return document.title", contentWorld: .page) as? String
        // WebKit refuses it, and Lithium says so.
        #expect(title != nil && title != "Extension page")
    }

    /// And sends a tab on the web to one of its pages (`tabs.update`), as 1Password's does once
    /// its sign-in page is done.
    @Test func anExtensionCanSendAWebsitesTabToItsPage() async throws {
        let id = "gghhiijjkkllmmnnooppaabbccddeeff"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let context = try #require(browser.extensions.contexts[id])
        let tab = browser.newTab()
        let site = URL(string: "https://example.com/")!
        tab.webView.loadHTMLString("<!doctype html><title>Page</title>", baseURL: site)
        #expect(try await waitForURL(site, in: tab) == site)

        let page = URL(string: "webkit-extension://\(id)/page.html")!
        try await tab.loadURL(page, for: context)
        #expect(try await waitForURL(page, in: tab) == page)
        var title: String?
        for _ in 0..<50 where title != "Extension page" {
            title = try? await tab.webView.callAsyncJavaScript("return document.title", contentWorld: .page) as? String
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(title == "Extension page")
    }

    /// But never to a file on the Mac, which would load with its folder, or to Lithium's own pages.
    @Test func anExtensionCannotOpenFilesOrLithiumsPages() async throws {
        let id = "llmmnnooppaabbccddeeffgghhiijjkk"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let context = try #require(browser.extensions.contexts[id])
        let site = URL(string: "data:text/html,<title>Page</title>")!
        let tab = browser.newTab(url: site)
        defer { browser.close(tab) }

        // `tabs.create` (`openNewTabUsing`) asks the same.
        for url in [URL(filePath: "/etc/hosts"), Internal.settingsURL] {
            await #expect(throws: Extensions.RefusedAddress.self) { try await tab.loadURL(url, for: context) }
            #expect(tab.url == site)
            #expect(!Extensions.mayOpen(url))
        }
        #expect(Extensions.mayOpen(URL(string: "https://example.com/")) && Extensions.mayOpen(nil))
        #expect(Extensions.mayOpen(URL(string: "webkit-extension://\(id)/page.html")))
    }

    private func waitForTitle(_ expected: String, in tab: Tab) async throws -> String? {
        var title: String?
        for _ in 0..<50 where title != expected {
            title = try? await tab.webView.callAsyncJavaScript("return document.title", contentWorld: .page) as? String
            try await Task.sleep(for: .milliseconds(100))
        }
        return title
    }

    /// 1Password sends its sign-in tab to its page once done, after the tab may have fallen asleep.
    @Test func anExtensionCanSendASleepingWebsitesTabToItsPage() async throws {
        let id = "iijjkkllmmnnooppaabbccddeeffgghh"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let context = try #require(browser.extensions.contexts[id])
        let (server, site) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", "<!doctype html><title>Page</title>")])
        defer { server.cancel() }
        let tab = browser.newTab(url: site)
        #expect(try await waitForTitle("Page", in: tab) == "Page")
        // It sleeps with its history, which it wakes with when it stays on the same side.
        #expect(tab.history != nil)
        tab.sleep(configuration: browser.makeConfiguration(for: site))

        let page = URL(string: "webkit-extension://\(id)/page.html")!
        try await tab.loadURL(page, for: context)
        #expect(try await waitForTitle("Extension page", in: tab) == "Extension page")
        #expect(tab.webView.backForwardList.backList.isEmpty)
    }

    @Test func aTabAsleepOnAnExtensionPageCanLoadAWebsite() async throws {
        let id = "jjkkllmmnnooppaabbccddeeffgghhii"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let page = URL(string: "webkit-extension://\(id)/page.html")!
        let tab = browser.newTab(url: page, configuration: browser.extensions.configuration(for: page))
        #expect(try await waitForTitle("Extension page", in: tab) == "Extension page")
        tab.sleep(configuration: browser.makeConfiguration(for: page))

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).html")
        try "<!doctype html><title>Page</title>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        tab.load(file)
        #expect(try await waitForTitle("Page", in: tab) == "Page")
    }

    /// Command-clicking a link opens it in a new tab, also from an extension's page.
    @Test func aCommandClickInAnExtensionPageOpensANewTab() async throws {
        let id = "kkllmmnnooppaabbccddeeffgghhiijk"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.pageFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let page = URL(string: "webkit-extension://\(id)/page.html")!
        let tab = browser.newTab(url: page, configuration: browser.extensions.configuration(for: page))
        #expect(try await waitForTitle("Extension page", in: tab) == "Extension page")

        let site = URL(string: "https://example.com/")!
        _ = try? await tab.webView.callAsyncJavaScript("""
            document.body.style.margin = '0';
            document.body.appendChild(Object.assign(document.createElement('a'), { href: 'https://example.com/', style: 'display: block; height: 100vh' }));
            """, contentWorld: .page)
        // A script's click carries no modifier keys; WebKit takes them from a real event.
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.contentView = tab.webView
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        let before = browser.tabs
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 20, y: 280), modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
        let opened = { browser.tabs.first { tab in !before.contains { $0 === tab } } }
        for _ in 0..<50 where opened() == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(opened()?.url == site)
        #expect(tab.webView.url == page)
        #expect(tab.url == page)
    }

    /// Lithium sets up a page's protections with `removeAllContentRuleLists()` and
    /// `removeAllUserScripts()`. WebKit keeps an extension's declarativeNetRequest rules and content
    /// scripts apart from those, so both keep working, also with protections off for the site.
    @Test func anExtensionsRulesAndContentScriptsOutlastLithiumsProtections() async throws {
        let id = "nnooppqqrrssttuuvvwwxxyyzzaabbcc"
        let files = [
            "manifest.json": #"""
                {"manifest_version": 3, "name": "Blocker", "version": "1.0",
                 "permissions": ["declarativeNetRequest"], "host_permissions": ["<all_urls>"],
                 "declarative_net_request": {"rule_resources": [{"id": "rules", "enabled": true, "path": "rules.json"}]},
                 "content_scripts": [{"matches": ["<all_urls>"], "run_at": "document_start", "js": ["content.js"]}]}
                """#,
            "rules.json": #"[{"id": 1, "priority": 1, "action": {"type": "block"}, "condition": {"urlFilter": "blocked.js"}}]"#,
            "content.js": "document.documentElement.setAttribute('data-extension', 'ran');",
        ]
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let (server, site) = try await LocalHTTP.serve([
            "/": ("Content-Type: text/html", "<!doctype html><title>Page</title>"),
            "/next": ("Content-Type: text/html", "<!doctype html><title>Next</title>"),
            "/blocked.js": ("Content-Type: text/javascript", ""),
        ])
        defer { server.cancel() }
        let tab = browser.newTab(url: site)
        defer { browser.close(tab) }
        #expect(try await waitForTitle("Page", in: tab) == "Page")
        let run = { (script: String) async -> String? in try? await tab.webView.callAsyncJavaScript(script, contentWorld: .page) as? String }
        let fetch = { (path: String) in "return await fetch('\(path)').then(() => 'loaded', () => 'blocked')" }
        // WebKit compiles the rules once the extension has loaded.
        var fetched: String?
        for _ in 0..<50 where fetched != "blocked" {
            fetched = await run(fetch("/blocked.js"))
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(fetched == "blocked")

        browser.privacy.setEnabled(false, for: site)
        defer { browser.privacy.setEnabled(true, for: site) }
        tab.load(site.appending(path: "next"))
        #expect(try await waitForTitle("Next", in: tab) == "Next")
        #expect(await run(fetch("/blocked.js")) == "blocked", "Lithium's protections off, the extension's rules stay on")
        #expect(await run(fetch("/next")) == "loaded", "only what the rule names is blocked")
        #expect(await run("return document.documentElement.getAttribute('data-extension')") == "ran")
    }

    private static let tabsFiles = [
        "manifest.json": #"{"manifest_version": 3, "name": "Tabs", "version": "1.0", "permissions": ["tabs"]}"#,
        "page.html": #"<!doctype html><title>Tabs page</title><script src="page.js"></script>"#,
        "page.js": """
            window.moves = [];
            window.focuses = [];
            chrome.tabs.onMoved.addListener((id, info) => moves.push(info.toIndex));
            chrome.windows.onFocusChanged.addListener((id) => focuses.push(id));
            """,
    ]

    /// The active tab extensions see is the one WebKit was told of: the start page (⌘T) and a
    /// private tab leave the last normal tab active, and a closed tab is never left active.
    /// Pinning a tab sends `onMoved`, and the app leaving the front `onFocusChanged`.
    @Test func extensionsSeeTheActiveTabMovesAndFocusWebKitWasToldOf() async throws {
        let id = "mmnnooppaabbccddeeffgghhiijjkkll"
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(Self.tabsFiles), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }
        let page = URL(string: "webkit-extension://\(id)/page.html")!
        let pageTab = browser.newTab(url: page, configuration: browser.extensions.configuration(for: page))
        #expect(try await waitForTitle("Tabs page", in: pageTab) == "Tabs page")
        let run = { (script: String) async -> Any? in try? await pageTab.webView.callAsyncJavaScript(script, contentWorld: .page) }
        // By place: extensions get no `data:` address.
        let active = { await run("return (await chrome.tabs.query({active: true})).map((tab) => tab.index)") as? [Int] }
        let place = { (tab: Lithium.Tab) in browser.extensions.tabs.firstIndex(of: tab) }

        let a = browser.newTab(url: URL(string: "data:text/html,a")!)
        let b = browser.newTab(url: URL(string: "data:text/html,b")!, selecting: false)
        let p = browser.newTab(url: URL(string: "data:text/html,p")!, privateStore: .nonPersistent())
        defer { [a, b, p, pageTab].forEach(browser.close) }
        #expect(await active() == [try #require(place(a))], "a private tab shown leaves the last normal tab active")
        browser.select(a)
        browser.commandWindow.newTabFocusingAddress()
        #expect(await active() == [try #require(place(a))], "so does the start page")
        browser.close(a)
        #expect(await active() == [], "a closed tab isn't left active")

        browser.select(b)
        #expect(await active() == [try #require(place(b))])
        browser.close(b)
        #expect(browser.extensions.activeTab !== b)
        #expect(await active() == browser.extensions.activeTab.flatMap(place).map { [$0] } ?? [])

        // Above the page's tab, which pinning moves ahead of it.
        let c = browser.newTab(url: URL(string: "data:text/html,c")!, selecting: false)
        defer { browser.close(c) }
        browser.pin(pageTab)
        defer { browser.pins.filter { $0.id == pageTab.pinID }.forEach(browser.unpin) }
        let pinned = try #require(place(pageTab))
        #expect(pinned < place(c) ?? 0)
        var moves: [Int] = []
        for _ in 0..<50 where moves.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            moves = await run("return moves") as? [Int] ?? []
        }
        #expect(moves == [pinned])

        defer { browser.extensions.appDidChangeActive(true) }
        browser.extensions.appDidChangeActive(false)
        let context = try #require(browser.extensions.contexts[id])
        #expect(browser.extensions.webExtensionController(browser.extensions.controller, focusedWindowFor: context) == nil)
        var focuses: [Int] = []
        for _ in 0..<50 where focuses.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            focuses = await run("return focuses") as? [Int] ?? []
        }
        #expect(focuses.contains(-1), "no window focused: \(focuses)")
    }

    /// Options pages receive `extension-compat.js` (so Chrome-only APIs like `sidePanel`, `offscreen`,
    /// `action.getUserSettings`, and `runtime.getPlatformInfo` don't crash settings UI), and
    /// `ExtensionPopupDelegate` opens allowed popup links in a browser tab while refusing `file://`.
    @Test func optionsPageShimsAndPopupLinksWorkEndToEnd() async throws {
        let id = "aabbccddeeffaabbccddeeffaabbccdd"
        let files = [
            "manifest.json": #"""
                {"manifest_version": 3, "name": "Portable", "version": "1.0",
                 "permissions": ["sidePanel", "offscreen"],
                 "action": {},
                 "options_ui": {"page": "options.html"},
                 "background": {"service_worker": "bg.js"}}
                """#,
            "bg.js": """
                chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: false });
                """,
            "options.html": """
                <!doctype html><head><title>Options</title></head>
                <body><script src="options.js"></script></body>
                """,
            "options.js": """
                (async () => {
                  try {
                    const hasOffscreen = await chrome.offscreen.hasDocument();
                    const userSettings = await chrome.action.getUserSettings();
                    const platform = await chrome.runtime.getPlatformInfo();
                    document.documentElement.setAttribute('data-ok', `${hasOffscreen}:${userSettings.isOnToolbar}:${platform.os}`);
                  } catch (e) {
                    document.documentElement.setAttribute('data-ok', 'ERR:' + e.message);
                  }
                })();
                """,
        ]
        let browser = Browser()
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }

        let optionsURL = try #require(browser.extensions.optionsURL(for: id))
        #expect(optionsURL.lastPathComponent == "options.html")
        let optionsTab = browser.newTab(url: optionsURL, configuration: browser.extensions.configuration(for: optionsURL))
        defer { browser.close(optionsTab) }
        #expect(try await waitForTitle("Options", in: optionsTab) == "Options")

        var status: String?
        for _ in 0..<50 where status == nil {
            status = try? await optionsTab.webView.callAsyncJavaScript("return document.documentElement.getAttribute('data-ok')", contentWorld: .page) as? String
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(status == "false:true:mac")

        // Popup `window.open` delegates through `ExtensionPopupDelegate` to a browser tab and refuses `file://`.
        let popupConfig = WKWebViewConfiguration()
        popupConfig.preferences.javaScriptCanOpenWindowsAutomatically = true
        let popupWebView = WKWebView(frame: .init(x: 0, y: 0, width: 300, height: 200), configuration: popupConfig)
        let popupDelegate = ExtensionPopupDelegate(extensions: browser.extensions)
        popupWebView.uiDelegate = popupDelegate
        popupWebView.loadHTMLString("<!doctype html><body>popup</body>", baseURL: URL(string: "https://example.com/")!)
        for _ in 0..<30 where popupWebView.isLoading {
            try await Task.sleep(for: .milliseconds(50))
        }
        let (listener, target) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", "Settings")])
        defer { listener.cancel() }
        let forbidden = URL(string: "file:///etc/hosts")!
        _ = try await popupWebView.callAsyncJavaScript("window.open('\(target.absoluteString)', '_blank'); window.open('file:///etc/hosts', '_blank');", contentWorld: .page)
        for _ in 0..<30 where !browser.tabs.contains(where: { $0.url == target }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(browser.tabs.contains { $0.url == target })
        #expect(!browser.tabs.contains { $0.url == forbidden })
        browser.tabs.filter { $0.url == target }.forEach(browser.close)
    }

    /// `chrome.windows.create` opens the requested URL (and refuses local files),
    /// `chrome.contextMenus` surfaces items on normal tabs only, and extended `WKWebExtensionTab`
    /// controls update mute and zoom state.
    @Test func windowsCreateContextMenusAndTabControlsWorkEndToEnd() async throws {
        let id = "aabbccddeeff11223344556677889900"
        let files = [
            "manifest.json": #"""
                {"manifest_version": 3, "name": "WebKitAPIs", "version": "1.0",
                 "permissions": ["tabs", "contextMenus"],
                 "optional_permissions": ["cookies"],
                 "optional_host_permissions": ["https://example.com/*"],
                 "options_ui": {"page": "options.html"},
                 "background": {"service_worker": "bg.js"}}
                """#,
            "bg.js": """
                chrome.contextMenus.create({ id: 'pick', title: 'Portable Action', contexts: ['all'] });
                """,
            "options.html": """
                <!doctype html><head><title>Options</title></head><body></body>
                """,
        ]
        let (listener, page) = try await LocalHTTP.serve(["/": ("Content-Type: text/html", "Test")])
        defer { listener.cancel() }
        let browser = Browser()
        browser.showWindow = { _, _ in nil }
        await browser.extensions.waitUntilLoaded()
        try await browser.extensions.install(archive: try archive(files), id: id)
        defer { Task { await browser.extensions.remove(id: id) } }

        let context = try #require(browser.extensions.contexts[id])
        let optionsURL = try #require(context.optionsPageURL)
        let optionsTab = browser.newTab(url: optionsURL, configuration: browser.extensions.configuration(for: optionsURL))
        defer { browser.close(optionsTab) }
        #expect(try await waitForTitle("Options", in: optionsTab) == "Options")

        // `chrome.windows.create` opens a tab for an allowed URL and refuses local files.
        let created = try? await optionsTab.webView.callAsyncJavaScript(
            "const w = await chrome.windows.create({ url: '\(page.absoluteString)', focused: false }); return w?.id != null",
            contentWorld: .page
        ) as? Bool
        #expect(created == true)
        #expect(browser.tabs.contains { $0.url == page })
        let refusedFile = try? await optionsTab.webView.callAsyncJavaScript(
            "try { await chrome.windows.create({ url: 'file:///etc/hosts' }); return false; } catch { return true; }",
            contentWorld: .page
        ) as? Bool
        #expect(refusedFile == true)
        let count = browser.windows.count
        let refusedPrivate = try? await optionsTab.webView.callAsyncJavaScript(
            "try { await chrome.windows.create({ incognito: true, focused: false }); return false; } catch { return true; }",
            contentWorld: .page
        ) as? Bool
        #expect(refusedPrivate == true)
        #expect(browser.windows.count == count)

        // `chrome.contextMenus` surfaces items on normal tabs and never on private tabs.
        let normalTab = browser.newTab(url: page)
        let privateTab = browser.newTab(url: page, privateStore: .nonPersistent())
        defer { browser.close(normalTab); browser.close(privateTab) }
        var menuTitles: [String] = []
        for _ in 0..<50 where menuTitles.isEmpty {
            menuTitles = browser.extensions.menuItems(for: normalTab).map(\.title)
            if menuTitles.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(menuTitles.contains("Portable Action"))
        #expect(browser.extensions.menuItems(for: privateTab).isEmpty)

        // Extended WKWebExtensionTab controls (mute, zoom).
        try await normalTab.setMuted(true, for: context)
        #expect(normalTab.isMuted(for: context))
        try await normalTab.setZoomFactor(1.25, for: context)
        #expect(abs(normalTab.zoomFactor(for: context) - 1.25) < 0.01)

        // Revoking an optional permission from JS (`chrome.permissions.remove`) clears persisted state.
        context.setPermissionStatus(.grantedExplicitly, for: .cookies)
        let hostPattern = try WKWebExtension.MatchPattern(string: "https://example.com/*")
        context.setPermissionStatus(.grantedExplicitly, for: hostPattern)
        for _ in 0..<50 where browser.extensions.installed.first(where: { $0.id == id })?.grantedPermissions != ["cookies"] {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(browser.extensions.installed.first(where: { $0.id == id })?.grantedPermissions == ["cookies"])
        let removed = try? await optionsTab.webView.callAsyncJavaScript(
            "return await chrome.permissions.remove({ permissions: ['cookies'], origins: ['https://example.com/*'] })",
            contentWorld: .page
        ) as? Bool
        #expect(removed == true)
        for _ in 0..<50 where browser.extensions.installed.first(where: { $0.id == id })?.grantedPermissions != nil || browser.extensions.installed.first(where: { $0.id == id })?.grantedMatchPatterns != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(browser.extensions.installed.first(where: { $0.id == id })?.grantedPermissions == nil)
        #expect(browser.extensions.installed.first(where: { $0.id == id })?.grantedMatchPatterns == nil)
    }
}
