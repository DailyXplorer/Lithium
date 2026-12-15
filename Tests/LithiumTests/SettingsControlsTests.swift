import Foundation
import Testing
import WebKit
@testable import Lithium

/// Settings' controls share one look: dropdowns, text fields and colour wells take the segmented
/// control's and the swatches' measures. Hover and the keyboard focus ring need a pointer and a
/// focused window, so the snapshots show those.
@MainActor
struct SettingsControlsTests {
    /// Quitting enters a nested event loop while the app waits for its last main-actor save.
    /// Exercise that wait without terminating the test host or installing an update.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
    func relaunchFromSettingsLetsTheQuitSaveFinish() async throws {
        let browser = Browser()
        let bridge = InternalBridge(browser: browser)
        var quitRequests = 0
        var savedBeforeReply: Bool?
        bridge.relaunch = {
            quitRequests += 1
            var saved = false
            Task { @MainActor in saved = true }
            let deadline = Date().addingTimeInterval(1)
            while !saved && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            savedBeforeReply = saved
        }
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://settings#about")!))
        try await loaded.wait()
        let label = try await webView.callAsyncJavaScript("""
            const state = await call('state');
            state.about.update = {state: 'ready', version: '2.0', automatic: true, checked: 0};
            render(state);
            const button = $('#update-action');
            button.click();
            return button.textContent;
            """, contentWorld: .page) as? String
        #expect(label == "Relaunch now")
        // The nested run loop can resume this test after the request starts but before it replies.
        // Wait for the result, including a failed save, then check what happened before the reply.
        try #require(await poll(5) { savedBeforeReply != nil })
        #expect(quitRequests == 1)
        #expect(savedBeforeReply == true)
    }

    private static let probe = """
        const until = async (test) => { for (let i = 0; i < 200 && !test(); i++) await new Promise((r) => setTimeout(r, 50)); return test(); };
        const problems = [];
        const check = (name, actual, expected) => { if (actual !== expected) problems.push(`${name}: ${actual}, not ${expected}`); };
        const segmented = $('#start-kind'), seg = getComputedStyle(segmented);
        const height = segmented.getBoundingClientRect().height;
        const text = getComputedStyle(segmented.querySelector('button')).fontSize;
        for (const hash of ['appearance', 'max', 'permissions', 'site/www.example.com']) {
          // `hashchange` comes as a later task: until then the old section is still the active one.
          location.hash = hash;
          // A section that never shows would leave the previous one's dropdowns to be measured.
          if (!(await until(() => $('#' + hash.split('/')[0]).classList.contains('active')))) { problems.push(`${hash}: never shown`); continue; }
          const selects = document.querySelectorAll('section.active select');
          if (!selects.length) problems.push(`${hash}: no dropdown`);
          for (const select of selects) {
            const name = `${hash} ${select.id || 'permission'}`;
            const style = getComputedStyle(select), caret = getComputedStyle(select.parentElement, '::after');
            const box = select.getBoundingClientRect();
            check(`${name} wrapper`, select.parentElement.className, 'select');
            check(`${name} appearance`, style.appearance || style.webkitAppearance, 'none');
            check(`${name} height`, box.height, height);
            check(`${name} radius`, style.borderTopLeftRadius, seg.borderTopLeftRadius);
            check(`${name} border`, `${style.borderTopWidth} ${style.borderTopColor}`, `${seg.borderTopWidth} ${seg.borderTopColor}`);
            check(`${name} text size`, style.fontSize, text);
            check(`${name} caret`, /caret-down/.test(caret.webkitMaskImage || caret.maskImage), true);
            const row = select.closest('.row');
            if (row) check(`${name} right edge`, box.right, row.getBoundingClientRect().right);
          }
        }
        location.hash = 'appearance';
        await until(() => $('#appearance').classList.contains('active'));
        const [interfaceFont, websiteFont] = [$('#interface-font'), $('#website-family')].map((s) => s.getBoundingClientRect().width);
        check('font pickers line up', interfaceFont, websiteFont);
        if (interfaceFont < 200) problems.push(`font picker ${interfaceFont}px wide`);
        // A long family name widens both pickers rather than being clipped under the caret.
        const long = 'Noto Sans Egyptian Hieroglyphs', picker = $('#interface-font'), picked = picker.value;
        const added = [picker, $('#website-family')].map((s) => s.appendChild(new Option(long, long)));
        picker.value = long;
        const pickerStyle = getComputedStyle(picker), ruler = document.body.appendChild(document.createElement('span'));
        Object.assign(ruler.style, { position: 'absolute', whiteSpace: 'nowrap', fontFamily: pickerStyle.fontFamily,
          fontSize: pickerStyle.fontSize, fontWeight: pickerStyle.fontWeight, letterSpacing: pickerStyle.letterSpacing });
        ruler.textContent = long;
        const room = picker.clientWidth - parseFloat(pickerStyle.paddingLeft) - parseFloat(pickerStyle.paddingRight);
        if (room < ruler.getBoundingClientRect().width) problems.push(`long font name clipped: ${room}px for ${ruler.getBoundingClientRect().width}px`);
        ruler.remove();
        added.forEach((option) => option.remove());
        picker.value = picked;

        const select = $('#summary-language');
        select.disabled = true;
        check('disabled dropdown', getComputedStyle(select).opacity, '0.5');
        check('disabled caret', getComputedStyle(select.parentElement, '::after').opacity, '0.5');
        select.disabled = false;

        const field = $('#site-font-site').getBoundingClientRect(), add = $('#site-font-form button');
        check('text field height', field.height, add.getBoundingClientRect().height);
        check('text field radius', getComputedStyle($('#site-font-site')).borderTopLeftRadius, getComputedStyle(add).borderTopLeftRadius);
        check('button radius', getComputedStyle(add).borderTopLeftRadius, seg.borderTopLeftRadius);
        // The sample state shows one start page background at a time: show every well's row to measure them all.
        for (const row of ['#color-row', '#start-color-row', '#start-gradient-row']) $(row).style.display = '';
        const swatch = $('#swatches .swatch').getBoundingClientRect();
        for (const well of document.querySelectorAll('#appearance input[type=color]')) {
          const box = well.getBoundingClientRect();
          check(`${well.id} size`, `${box.width}x${box.height}`, `${swatch.width}x${swatch.height}`);
          check(`${well.id} shape`, getComputedStyle(well).borderTopLeftRadius, '50%');
        }
        return problems;
        """

    @Test func dropdownsAndFieldsMatchTheOtherControls() async throws {
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(SampleBridge(), contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://settings#appearance")!))
        try await loaded.wait()
        // Waited for from here, like `segmentedLabelsStayOnOneLine`, and the probe skipped on a
        // render that stops early: it reads dropdowns only a finished render builds.
        try #require(await poll(15) {
            (try? await webView.evaluateJavaScript("$('#version').textContent !== '' && $('#interface-font').options.length > 1") as? Bool) == true
        }, "Settings rendered")
        let problems = try #require(try await webView.callAsyncJavaScript(Self.probe, contentWorld: .page) as? [String])
        for problem in problems { Issue.record("\(problem)") }
    }

    /// Every segmented control in every section, with each section shown at once: its labels stay
    /// on one line so its pills are all as tall, and it stays inside its row. At the default width
    /// it sits beside its label; `wide` is false at the narrowest a tab gets (the smallest window
    /// with the sidebar), where it may go under its label instead.
    private static func segmentProbe(wide: Bool) -> String {
        """
        const problems = [];
        if (innerWidth !== width) problems.push(`page is ${innerWidth}px, not ${width}px`);
        const sections = [...document.querySelectorAll('section')];
        sections.forEach((s) => s.style.display = 'block');
        const controls = document.querySelectorAll('.segmented');
        if (controls.length < 4) problems.push(`${controls.length} segmented controls`);
        for (const control of controls) {
          const name = `${width}px ${control.id}`, box = control.getBoundingClientRect(), row = control.closest('.row');
          const buttons = [...control.querySelectorAll('button')];
          for (const button of buttons) {
            const text = document.createRange();
            text.selectNodeContents(button);
            const lines = new Set([...text.getClientRects()].map((r) => Math.round(r.top))).size;
            if (lines !== 1) problems.push(`${name} “${button.textContent}” on ${lines} lines`);
            const height = button.getBoundingClientRect().height, first = buttons[0].getBoundingClientRect().height;
            if (height !== first) problems.push(`${name} “${button.textContent}” ${height}px tall, not ${first}px`);
          }
          const past = box.right - row.getBoundingClientRect().right;
          if (past > 0.5) problems.push(`${name} overflows its row by ${past.toFixed(1)}px (${box.width.toFixed(1)}px wide)`);
          if (\(wide) && box.top >= row.firstElementChild.getBoundingClientRect().bottom) problems.push(`${name} under its label`);
        }
        sections.forEach((s) => s.style.display = '');
        const labels = [...document.querySelectorAll('#energy-saving button')].map((b) => b.textContent).join(' · ');
        if (labels !== 'Always · On battery · Off') problems.push(`energy saving: ${labels}`);
        return problems;
        """
    }

    @Test func segmentedLabelsStayOnOneLine() async throws {
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(SampleBridge(), contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://settings#advanced")!))
        try await loaded.wait()
        // The smallest window (`LithiumApp`) less the sidebar and the page's margin.
        for width in [960, 760 - Int(Layout.sidebarWidth + Layout.margin)] {
            webView.frame.size.width = CGFloat(width)
            // Waited for and checked from here: a page outside any window gets its timers about once
            // a second, so a wait in the page that never ends (a render stopped by a missing key in
            // the sample state) took minutes, then measured an unrendered page.
            #expect(await poll(15) {
                (try? await webView.evaluateJavaScript("$('#version').textContent !== '' && innerWidth === \(width)") as? Bool) == true
            }, "Settings rendered at \(width)px")
            let problems = try #require(try await webView.callAsyncJavaScript(Self.segmentProbe(wide: width == 960), arguments: ["width": width], contentWorld: .page) as? [String])
            for problem in problems { Issue.record("\(problem)") }
        }
    }

    /// Measure the actual hit areas. Margins on neighboring links can collapse or override each other.
    @Test(arguments: ["settings#about", "history", "agents"])
    func internalNavigationHasUniformSpacing(_ page: String) async throws {
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(SampleBridge(), contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1345, height: 480), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: try #require(URL(string: "lithium://\(page)"))))
        try await loaded.wait()
        for width in [1345, 761, 760, 512] {
            webView.frame.size.width = CGFloat(width)
            try #require(await poll(5) {
                (try? await webView.evaluateJavaScript("innerWidth === \(width) && !!document.querySelector('nav a.active')") as? Bool) == true
            })
            let gaps = try await webView.callAsyncJavaScript("""
                await document.fonts.ready;
                const nav = document.querySelector('nav');
                const rows = [...nav.querySelectorAll('a')].map(a => a.getBoundingClientRect());
                if (nav.scrollWidth > nav.clientWidth || rows.some(r => r.height < 38 || r.left !== rows[0].left))
                    throw new Error('Navigation rows are clipped, compressed or misaligned');
                return rows.slice(1).map((row, i) => row.top - rows[i].bottom);
                """, contentWorld: .page)
            let distances = try #require(gaps as? [Double])
            #expect(distances.count >= 10)
            #expect(distances.allSatisfy { abs($0 - 2) < 0.1 }, "\(page), \(width)px: \(distances)")
        }
    }

    @Test func fontsLoadAndPermissionsFitTheNarrowestPage() async throws {
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(SampleBridge(), contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 760 - Layout.sidebarWidth - Layout.margin, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://settings#permissions")!))
        try await loaded.wait()
        try #require(await poll(15) {
            (try? await webView.evaluateJavaScript("document.querySelectorAll('#permission-list select').length === 8") as? Bool) == true
        })
        let problems = try await webView.callAsyncJavaScript("""
            const issues = [];
            for (const [selector, family] of [['body', 'Hubot Sans'], ['#permissions h2', 'Libre Franklin']]) {
              const actual = getComputedStyle(document.querySelector(selector)).fontFamily.split(',')[0].replace(/"/g, '');
              if (actual !== family || !(await document.fonts.load('14px "' + family + '"')).length) issues.push(family);
            }
            const main = document.querySelector('main');
            if (main.scrollWidth > main.clientWidth) issues.push('Permissions overflow');
            for (const field of document.querySelectorAll('#permission-list select')) {
              if (!field.offsetWidth || field.getBoundingClientRect().right > innerWidth) issues.push('Missing control');
            }
            return issues;
            """, contentWorld: .page)
        #expect(problems as? [String] == [])
    }

    /// Answers like `SampleBridge`, slowly, and counts the sidebar colors it is sent.
    @MainActor
    private final class SlowBridge: NSObject, WKScriptMessageHandlerWithReply {
        var colors: [String] = []

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            let body = message.body as? [String: Any]
            if body?["action"] as? String == "setSidebarColor", let color = body?["value"] as? String {
                colors.append(color)
                try? await Task.sleep(for: .milliseconds(100))
                return (nil, nil)
            }
            return await SampleBridge().userContentController(controller, didReceive: message)
        }
    }

    /// A drag in the color picker sends a color at every step: one goes to the app at a time,
    /// then the last one, not each of them.
    @Test func aColorDragSendsOneColorAtATime() async throws {
        let bridge = SlowBridge()
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://settings#appearance")!))
        try await loaded.wait()
        // Only the colors sent are counted: the well's own setter, without the page's re-render.
        _ = try await webView.callAsyncJavaScript("""
            const well = $('#custom-color');
            well.oninput = (event) => call('setSidebarColor', event.target.value);
            well.click();
            for (let i = 1; i <= 30; i++) colorPicked('#0000' + String(i).padStart(2, '0'));
            """, contentWorld: .page)
        for _ in 0..<50 where bridge.colors.last != "#000030" { try await Task.sleep(for: .milliseconds(100)) }
        #expect(bridge.colors.first == "#000001")
        #expect(bridge.colors.last == "#000030")
        #expect(bridge.colors.count <= 3)
    }

    private func poll(_ seconds: Double, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await condition()
    }
}
