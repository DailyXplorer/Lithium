import AppKit
import Darwin
import SwiftUI
import Testing
import WebKit
@testable import Lithium

/// LITHIUM_TAB_PROBE=40 ./scripts/test --jobs 1 --filter ManyTabsProbe
/// Each row measures the live browser, including the test host. No performance threshold:
/// the machine and its other work affect these numbers.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LITHIUM_TAB_PROBE"] != nil
    && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil))
struct ManyTabsProbe {
    @Test func openSwitchAndSleep() async throws {
        let count = try #require(Int(ProcessInfo.processInfo.environment["LITHIUM_TAB_PROBE"] ?? ""))
        try #require(count >= 2)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let browser = Browser()
        let window = makeWindow(browser, width: 1280)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            browser.tabs.forEach(browser.close)
            window.close()
        }

        // Local files exercise the default font override. Loopback sites keep their own font.
        var opened: [Lithium.Tab] = []
        for i in 1...count {
            try checkPressure()
            let file = folder.appending(path: "page-\(i).html")
            try Self.page(i).write(to: file, atomically: true, encoding: .utf8)
            let start = ProcessInfo.processInfo.systemUptime
            let tab = browser.newTab(url: file)
            let view = try allowFrames(tab)
            opened.append(tab)
            try await verify(tab, in: window, title: "Page \(i)")
            print("OPEN \(i) \((ProcessInfo.processInfo.systemUptime - start) * 1000)")
            if i == 1 || i == 10 || i == 20 || i == count {
                let visible = try await view.evaluateJavaScript("document.visibilityState")
                try #require(visible as? String == "visible")
                if i > 1 {
                    let hidden = try await opened[i - 2].loadedWebView?.evaluateJavaScript("document.visibilityState")
                    try #require(hidden as? String == "hidden")
                }
                try await measure("idle", tabs: opened, awake: i)
            }
        }

        let cursor = try await switchTabs(opened, from: count - 1, in: window, browser: browser)
        try await measureSleep(opened, keeping: opened[cursor], browser: browser)
        try #require(opened.filter(\.isAsleep).count == count - 1 && !opened[cursor].isAsleep)
        let next = (cursor + 1) % count
        browser.select(opened[next])
        try await verify(opened[next], in: window, title: "Page \(next + 1)")
    }

    private func makeWindow(_ browser: Browser, width: CGFloat) -> NSWindow {
        let model = browser.commandWindow
        let window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: width, height: 820),
                                     styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BrowserView().environment(browser).environment(model))
        model.nsWindow = window
        window.orderFrontRegardless()
        return window
    }

    private func allowFrames(_ tab: Lithium.Tab) throws -> WKWebView {
        // Allow the selected page to draw frames while the window stays off screen.
        // Detached background pages remain hidden.
        let view = try #require(tab.loadedWebView)
        let selector = Selector(("_setWindowOcclusionDetectionEnabled:"))
        if view.responds(to: selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(view.method(for: selector), to: Setter.self)(view, selector, false)
        }
        return view
    }

    /// Requires both LITHIUM_LIVE_TESTS=1 and LITHIUM_TAB_PROBE set to a count from 2 through 20.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LITHIUM_LIVE_TESTS"] == "1"))
    func liveSites() async throws {
        try #require(Lithium.Tab.canMute)
        let store = WKWebsiteDataStore.nonPersistent()
        let browser = Browser()
        let window = makeWindow(browser, width: 1440)
        defer {
            window.orderOut(nil)
            window.contentView = nil
            browser.tabs.forEach(browser.close)
            window.close()
        }

        let addresses = [
            "mail.google.com/mail/",
            "en.wikipedia.org/wiki/WebKit",
            "developer.mozilla.org/en-US/docs/Web/API",
            "news.ycombinator.com/",
            "docs.python.org/3/library/",
            "webkit.org/blog/",
            "www.python.org/",
            "github.com/swiftlang/swift",
            "en.wikipedia.org/wiki/MacOS",
            "developer.mozilla.org/en-US/docs/Web/CSS",
            "www.w3.org/",
            "go.dev/doc/",
            "github.com/WebKit/WebKit",
            "en.wikipedia.org/wiki/Web_browser",
            "docs.python.org/3/",
            "developer.mozilla.org/en-US/docs/Web/JavaScript",
            "www.swift.org/blog/",
            "en.wikipedia.org/wiki/Swift_(programming_language)",
            "www.rust-lang.org/",
            "www.youtube.com/watch?v=aqz-KE-bpKQ"
        ]
        let count = try #require(Int(ProcessInfo.processInfo.environment["LITHIUM_TAB_PROBE"] ?? ""))
        try #require((2...addresses.count).contains(count))
        var tabs: [Lithium.Tab] = []
        for address in Array(addresses.prefix(count - 1)) + [addresses.last!] {
            try checkPressure()
            let url = try #require(URL(string: "https://" + address))
            // Mute the whole page before navigation, including frames and a video that autoplays.
            let tab = browser.newTab(privateStore: store)
            tab.isMuted = true
            tab.load(url)
            let view = try allowFrames(tab)
            try #require(view.configuration.websiteDataStore === store)
            let deadline = ProcessInfo.processInfo.systemUptime + 35
            while tab.isLoading || tab.webProcessIdentifier == nil || view.title?.isEmpty != false || view.window !== window {
                try #require(ProcessInfo.processInfo.systemUptime < deadline && !tab.isShowingError)
                try await Task.sleep(for: .milliseconds(100))
            }
            let valid = try await view.callAsyncJavaScript("""
                for (let i = 0; i < 50 && (document.hidden || document.body.innerText.length <= 100); i++) {
                  await new Promise(resolve => setTimeout(resolve, 100));
                }
                return (performance.getEntriesByType("navigation")[0]?.responseStatus ?? 200) < 400 &&
                  document.visibilityState === 'visible' && document.body.innerText.length > 100 &&
                  !document.querySelector('#challenge-running, #challenge-form, #captcha-form')
                """, contentWorld: .defaultClient)
            print("SITE \(tabs.count) \(view.url?.host() ?? "-") \(valid as? Bool == true) \(tab.isShowingError)")
            try #require(!tab.isShowingError && valid as? Bool == true)
            if tabs.isEmpty {
                // In an ephemeral store Gmail redirects to sign-in. Never enter credentials.
                let signIn = try await view.evaluateJavaScript("location.hostname === 'accounts.google.com' && !!document.querySelector('#identifierId')")
                try #require(signIn as? Bool == true)
            }
            tabs.append(tab)
        }
        try await exerciseVideo(in: tabs, browser: browser)
        try await measure("signin", tabs: tabs, awake: tabs.count)
        _ = try await switchTabs(tabs, from: 0, in: window, browser: browser)
        browser.select(tabs[0])
        try await measureSleep(tabs, keeping: tabs[0], browser: browser)
    }

    private func switchTabs(_ tabs: [Lithium.Tab], from index: Int, in window: NSWindow, browser: Browser) async throws -> Int {
        var cursor = index
        try await measure("switch", tabs: tabs, awake: tabs.count) {
            for _ in 0..<4 {
                cursor = (cursor + 1) % tabs.count
                let tab = tabs[cursor]
                browser.select(tab)
                try await Task.sleep(for: .milliseconds(250))
                try #require(browser.commandWindow.selectedTab === tab && tab.loadedWebView?.window === window)
            }
        }
        return cursor
    }

    private func measureSleep(_ tabs: [Lithium.Tab], keeping shown: Lithium.Tab, browser: Browser) async throws {
        // Allow WebKit to reclaim drawing surfaces before measuring the effect of sleep.
        try await measure("settled", tabs: tabs, awake: tabs.count)
        // Avoid keeping a page alive in the instrument that checks its release.
        let views = NSMapTable<NSNumber, WKWebView>.strongToWeakObjects()
        let previousIDs = tabs.map(\.webProcessIdentifier)
        for (index, tab) in tabs.enumerated() {
            if let view = tab.loadedWebView { views.setObject(view, forKey: NSNumber(value: index)) }
        }
        let previous = Set(previousIDs.compactMap { $0 })
        let start = ProcessInfo.processInfo.systemUptime
        browser.sleepOtherTabs(than: shown)
        // The foreground page can share a process. Only follow processes it no longer uses.
        var pending = previous.subtracting(tabs.compactMap(\.webProcessIdentifier))
        let owners = Dictionary(grouping: previousIDs.indices) { previousIDs[$0] }
        var sampler = ResourceSampler()
        var waiting = Set(tabs.indices.filter { tabs[$0].isAsleep })
        for tick in 0...100 {
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            for index in waiting where views.object(forKey: NSNumber(value: index)) == nil {
                print("VIEW \(index) releasedByMs=\(elapsed)")
                waiting.remove(index)
            }
            for pid in pending {
                let indices = owners[pid] ?? []
                if kill(pid, 0) != 0 {
                    print("PROCESS \(indices) exitedByMs=\(elapsed)")
                    pending.remove(pid)
                } else if [0, 1, 5, 10, 20, 50, 100].contains(tick) {
                    // A PID can outlive its view. An unreadable sample isn't zero memory.
                    let sample = sampler.sample(pid)
                    let bytes = sample.map { String($0.footprint) } ?? "n/a"
                    let cpu = sample?.cpu.map { String($0) } ?? "n/a"
                    print("PROCESS \(indices) ms=\(elapsed) bytes=\(bytes) cpu=\(cpu)")
                }
            }
            if pending.isEmpty && waiting.isEmpty || tick == 100 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(waiting.isEmpty)
        try #require(pending.isEmpty)
        let awake = tabs.count { !$0.isAsleep }
        try #require(awake >= 1 && !shown.isAsleep)
        try await measure("sleep", tabs: tabs, awake: awake)
    }

    private func exerciseVideo(in tabs: [Lithium.Tab], browser: Browser) async throws {
        let video = try #require(tabs.last)
        let player = try #require(video.loadedWebView)
        try await Task.sleep(for: .seconds(4))
        // Decline optional cookies only in this throwaway profile.
        let declined = try await player.evaluateJavaScript("""
            (() => {
              if (location.hostname !== 'www.youtube.com') return false;
              const reject = [...document.querySelectorAll('button')].find(b => /^(Reject all|Tout refuser)$/i.test(b.innerText.trim()));
              if (reject) reject.click();
              return !!reject;
            })()
            """)
        if declined as? Bool == true { try await Task.sleep(for: .seconds(6)) }
        try #require(player.url?.host() == "www.youtube.com")
        let started = try await player.callAsyncJavaScript("""
            const video = document.querySelector('video');
            video.muted = true;
            return await Promise.race([
              video.play().then(() => true),
              new Promise(resolve => setTimeout(() => resolve(false), 10000))
            ]);
            """, contentWorld: .page)
        try #require(started as? Bool == true)
        try await Task.sleep(for: .seconds(3))
        func state() async throws -> [Double] {
            let value = try await player.callAsyncJavaScript("""
                const v = document.querySelector('video');
                if (!v || document.hidden || !v.muted || document.querySelector('.ad-showing') ||
                    location.hostname !== 'www.youtube.com' || v.readyState < 2) return [];
                const q = v.getVideoPlaybackQuality();
                return [v.currentTime, q.totalVideoFrames, q.droppedVideoFrames, v.videoWidth, v.videoHeight];
                """, contentWorld: .defaultClient)
            let state = try #require(value as? [Double])
            print("VIDEO \(state)")
            try #require(state.count == 5 && state[3] > 0)
            return state
        }
        let start = try await state()
        try await measure("video", tabs: tabs, awake: tabs.count)
        let end = try await state()
        try #require(end[0] - start[0] >= 5 && end[1] - end[2] > start[1] - start[2])
        _ = try await player.evaluateJavaScript("document.querySelector('video').pause()")
        try await measure("paused", tabs: tabs, awake: tabs.count)
        let paused = try await state()
        try #require(abs(paused[0] - end[0]) < 1)
        browser.select(tabs[0])
        try await Task.sleep(for: .seconds(1))
        let hidden = try await player.evaluateJavaScript("document.hidden && document.querySelector('video').paused")
        try #require(hidden as? Bool == true)
    }

    private static func page(_ index: Int) -> String {
        let rows = (0..<200).map { n in
            "<section><i>home</i><b>Item \(n)</b><p>Article \(index) with <a href='#details'>details</a> and a summary.</p></section>"
        }.joined()
        return """
            <!doctype html><title>Page \(index)</title>
            <style>body{font-family:Georgia}i{font-family:'Material Symbols Outlined'}section{padding:8px}i{margin-right:8px}</style>
            <h1>Reading list</h1>\(rows)
            """
    }

    private func verify(_ tab: Lithium.Tab, in window: NSWindow, title: String) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while tab.isLoading || tab.webProcessIdentifier == nil || tab.loadedWebView?.window !== window || tab.loadedWebView?.title != title {
            try #require(ProcessInfo.processInfo.systemUptime < deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
        let page = try #require(tab.loadedWebView)
        let ready = try await page.callAsyncJavaScript("""
            await document.fonts.ready;
            for (let i=0; i<100 && !document.querySelector('i[data-lithium-font-keep]'); i++) {
              await new Promise(resolve => setTimeout(resolve, 20));
            }
            return document.querySelectorAll('section').length === 200 && document.body.offsetHeight > 0
              && document.querySelectorAll('i[data-lithium-font-keep]').length === 200
              && getComputedStyle(document.querySelector('i')).fontFamily.includes('Material Symbols')
              && getComputedStyle(document.querySelector('h1')).fontFamily.includes('Lithium DM Sans');
            """, contentWorld: .defaultClient)
        try #require(ready as? Bool == true)
    }

    private func checkPressure() throws {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        let thermal = ProcessInfo.processInfo.thermalState
        try #require(status == 0 && level == 1 && (thermal == .nominal || thermal == .fair))
    }

    // Include only helpers attributable to this run, even with other browsers open.
    // Reading Tab.webView would wake sleeping tabs.
    private func helperProcesses(for tabs: [Lithium.Tab]) -> Set<pid_t> {
        var helpers = Set<pid_t>()
        for tab in tabs {
            guard let page = tab.loadedWebView, page.responds(to: Selector(("_gpuProcessIdentifier"))),
                  let pid = (page.value(forKey: "_gpuProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else { continue }
            helpers.insert(pid)
        }
        guard let handle = dlopen(nil, RTLD_NOW) else { return helpers }
        defer { dlclose(handle) }
        if let symbol = dlsym(handle, "responsibility_get_pid_responsible_for_pid") {
            let owner = unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
            var pids = [pid_t](repeating: 0, count: 8192)
            let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
            for pid in pids.prefix(max(0, Int(n))) where pid > 0 && owner(pid) == getpid() { helpers.insert(pid) }
        }
        helpers.remove(getpid())
        return helpers
    }

    private func measure(_ label: String, tabs: [Lithium.Tab], awake: Int,
                         work: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) async throws {
        try await Task.sleep(for: .seconds(6))
        // WebKit can share a process. Include each PID in exactly one group.
        let pages = Set(tabs.compactMap(\.webProcessIdentifier))
        let helpers = helperProcesses(for: tabs).subtracting(pages)
        let groups: [Set<pid_t>] = [[getpid()], pages, helpers]
        var sampler = ResourceSampler()
        for round in 0...5 {
            if round > 0 { try await work() }
            try checkPressure()
            let current = tabs.compactMap(\.webProcessIdentifier)
            try #require(current.count == awake && Set(current) == pages)
            var line = "TABS \(label) \(tabs.count) \(awake) \(round)"
            for group in groups {
                var bytes: UInt64 = 0, cpu = 0.0
                for pid in group {
                    let reading = sampler.sample(pid)
                    let sample = try #require(reading)
                    bytes += sample.footprint
                    if round > 0 { cpu += try #require(sample.cpu) }
                }
                line += " \(group.count) \(bytes) \(cpu)"
            }
            if round > 0 { print(line) }
        }
    }
}
