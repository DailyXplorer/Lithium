import Testing
import WebKit
@testable import Lithium

/// The History page, with visits from a bridge standing in for Lithium's.
@MainActor
struct HistoryPageTests {
    /// 600 visits a minute apart, ids counting down with time, sent a page at a time as `InternalBridge` does.
    @MainActor
    private final class Visits: NSObject, WKScriptMessageHandlerWithReply {
        var asked: [Any] = []
        let newest = Date().timeIntervalSince1970 * 1000

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            let body = message.body as? [String: Any]
            guard body?["action"] as? String == "history" else { return (nil, nil) }
            asked.append(body?["value"] ?? NSNull())
            let before = (body?["value"] as? [String: Any])?["before"] as? [String: Any]
            let beforeID = before?["id"] as? Int
            let start = beforeID.map { $0 - 1 } ?? 600
            let ids = stride(from: start, to: max(start - InternalBridge.historyPageLength, 0), by: -1)
            let newest = newest
            return (ids.map { id -> [String: Any] in
                let ms = newest - Double(600 - id) * 60_000
                return ["id": id, "url": "https://example.com/\(id)", "title": "Visit \(id)", "time": ms, "visitedAt": ms / 1000]
            }, nil)
        }
    }

    /// Only the newest 500 visits showed. The next page goes on from the last visit shown, under
    /// the same day heading, and the page stops asking once a page comes back short.
    @Test(.timeLimit(.minutes(1))) func olderVisitsLoadAfterTheFirstPage() async throws {
        let visits = Visits()
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(visits, contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://history")!))
        try await loaded.wait()

        func rows(_ count: Int) async throws -> Bool {
            for _ in 0..<100 {
                let shown = try await webView.callAsyncJavaScript("return document.querySelectorAll('.visit').length", contentWorld: .page) as? Int
                if shown == count { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }

        #expect(try await rows(500))
        // What the end of the list coming into view runs.
        _ = try await webView.callAsyncJavaScript("more()", contentWorld: .page)
        #expect(try await rows(600))
        let next = try #require(visits.asked.last as? [String: Any])
        let cursor = try #require(next["before"] as? [String: Any])
        let expectedTime = (visits.newest - Double(600 - 101) * 60_000) / 1000
        #expect(cursor["id"] as? Int == 101 && cursor["visitedAt"] as? Double == expectedTime && next["query"] as? String == "")

        let headings = try await webView.callAsyncJavaScript(
            "const labels = [...document.querySelectorAll('.day h3')].map((h) => h.textContent); return labels.length === new Set(labels).size",
            contentWorld: .page
        ) as? Bool
        #expect(headings == true)
        let asked = visits.asked.count
        // Messages arrive in order: once the second is answered, any page the first asked for is counted.
        _ = try await webView.callAsyncJavaScript("more(); await call('ping')", contentWorld: .page)
        #expect(visits.asked.count == asked)
    }

    /// Show All History with the History tab already in front: a visit made meanwhile in a tab
    /// never selected (an agent's, a background link) is listed, though the page was never hidden.
    @Test(.timeLimit(.minutes(1))) func showingHistoryAgainListsANewVisit() async throws {
        let browser = Browser()
        browser.openHistory()
        let tab = try #require(browser.commandWindow.selectedTab)
        defer { browser.close(tab) }
        let marker = "history-refresh-\(UUID().uuidString)"
        let url = try #require(URL(string: "https://example.com/?\(marker)"))
        defer { browser.history.visits(matching: marker).forEach { browser.history.delete($0) } }

        // Polls until the marker's row shows; nil until the list has rendered at all.
        func listed() async -> Bool? {
            var answer: Bool?
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(50))
                answer = try? await tab.webView.callAsyncJavaScript(
                    "return document.querySelector('#list .visit, #list .empty') ? [...document.querySelectorAll('#list .visit')].some((a) => a.href.includes(marker)) : null",
                    arguments: ["marker": marker], contentWorld: .page
                ) as? Bool
                if answer == true { return true }
            }
            return answer
        }
        #expect(await listed() == false)

        browser.history.record(url, title: "")
        browser.openHistory()
        #expect(browser.commandWindow.selectedTab === tab)
        #expect(await listed() == true)
    }

    /// A failed single-visit delete keeps the row in place and reports the error; a failed clear
    /// reports failure while a compaction-only failure shows the cleared list with a warning.
    @Test(.timeLimit(.minutes(1))) func deleteAndClearErrorsShowTheRightState() async throws {
        @MainActor
        final class FailingBridge: NSObject, WKScriptMessageHandlerWithReply {
            var visits: [[String: Any]] = [
                ["id": 2, "url": "https://swift.org/", "title": "Swift", "time": Date().timeIntervalSince1970 * 1000],
                ["id": 1, "url": "https://webkit.org/", "title": "WebKit", "time": Date().timeIntervalSince1970 * 1000 - 60_000],
            ]
            var clearReply: [String: Any] = ["status": "failed", "error": "Couldn’t clear history."]

            func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
                let body = message.body as? [String: Any]
                switch body?["action"] as? String {
                case "history":
                    return (visits, nil)
                case "deleteVisit":
                    return (["deleted": false, "error": "Couldn’t remove that visit from history."], nil)
                case "clearHistory":
                    if clearReply["status"] as? String == "clearedWithoutVacuum" { visits = [] }
                    return (clearReply, nil)
                default:
                    return (nil, nil)
                }
            }
        }

        let bridge = FailingBridge()
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://history")!))
        try await loaded.wait()

        // Wait for the initial 2 rows to render.
        var rendered = false
        for _ in 0..<100 {
            if (try? await webView.callAsyncJavaScript("return document.querySelectorAll('.visit').length", contentWorld: .page) as? Int) == 2 {
                rendered = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(rendered)
        // A shared display rule can override the hidden attribute and leave a blank row.
        let emptyStatusHeight = try await webView.evaluateJavaScript("$('#status').getBoundingClientRect().height") as? Double
        #expect(emptyStatusHeight == 0)

        // Single delete failure: row stays in the list and error status shows.
        _ = try await webView.callAsyncJavaScript("document.querySelector('.visit .remove').click(); await call('ping')", contentWorld: .page)
        let afterDelete = try #require(try await webView.callAsyncJavaScript("""
            const status = document.querySelector('#status');
            return {
                rows: document.querySelectorAll('.visit').length,
                statusText: status ? status.textContent : '',
                statusHidden: status ? status.hidden : true,
                statusError: status ? status.classList.contains('error') : false,
            };
            """, contentWorld: .page) as? [String: Any])
        #expect(afterDelete["rows"] as? Int == 2)
        #expect(afterDelete["statusHidden"] as? Bool == false)
        #expect(try await webView.evaluateJavaScript("$('#status').getBoundingClientRect().height > 0") as? Bool == true)
        #expect(afterDelete["statusError"] as? Bool == true)
        #expect((afterDelete["statusText"] as? String)?.isEmpty == false)

        // Full clear failure: rows stay and error shows.
        _ = try await webView.callAsyncJavaScript("window.confirm = () => true; document.querySelector('#clear').click(); await call('ping')", contentWorld: .page)
        let afterFailedClear = try #require(try await webView.callAsyncJavaScript("""
            const status = document.querySelector('#status');
            return {
                rows: document.querySelectorAll('.visit').length,
                statusText: status ? status.textContent : '',
                statusHidden: status ? status.hidden : true,
                statusError: status ? status.classList.contains('error') : false,
            };
            """, contentWorld: .page) as? [String: Any])
        #expect(afterFailedClear["rows"] as? Int == 2)
        #expect(afterFailedClear["statusHidden"] as? Bool == false)
        #expect(afterFailedClear["statusError"] as? Bool == true)

        // Clear succeeded but VACUUM failed: list is empty and non-error warning shows.
        bridge.clearReply = ["status": "clearedWithoutVacuum", "warning": "History was cleared, but the database file couldn’t be compacted."]
        _ = try await webView.callAsyncJavaScript("document.querySelector('#clear').click(); await call('ping')", contentWorld: .page)
        let afterPartialClear = try #require(try await webView.callAsyncJavaScript("""
            const status = document.querySelector('#status');
            return {
                rows: document.querySelectorAll('.visit').length,
                empty: document.querySelector('.empty')?.textContent ?? '',
                statusText: status ? status.textContent : '',
                statusHidden: status ? status.hidden : true,
                statusError: status ? status.classList.contains('error') : false,
            };
            """, contentWorld: .page) as? [String: Any])
        #expect(afterPartialClear["rows"] as? Int == 0)
        #expect(afterPartialClear["empty"] as? String == "No history yet.")
        #expect(afterPartialClear["statusHidden"] as? Bool == false)
        #expect(afterPartialClear["statusError"] as? Bool == false)
        #expect((afterPartialClear["statusText"] as? String)?.contains("compacted") == true)
    }

    /// While a full history clear is running, per-row delete buttons are disabled and cannot
    /// trigger `deleteVisit` until the clear finishes.
    @Test(.timeLimit(.minutes(1))) func singleDeletesAreDisabledWhileClearing() async throws {
        @MainActor
        final class PendingClearBridge: NSObject, WKScriptMessageHandlerWithReply {
            var deleteCalls = 0
            var finishClear: CheckedContinuation<(Any?, String?), Never>?

            func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
                let body = message.body as? [String: Any]
                switch body?["action"] as? String {
                case "history":
                    return ([["id": 1, "url": "https://swift.org/", "title": "Swift", "time": Date().timeIntervalSince1970 * 1000]], nil)
                case "deleteVisit":
                    deleteCalls += 1
                    return (["deleted": true], nil)
                case "clearHistory":
                    return await withCheckedContinuation { finishClear = $0 }
                default:
                    return (nil, nil)
                }
            }
        }

        let bridge = PendingClearBridge()
        let configuration = WKWebViewConfiguration()
        InternalSchemeHandler.shared.install(on: configuration)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: InternalBridge.name)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 700), configuration: configuration)
        let loaded = PageLoad()
        webView.navigationDelegate = loaded
        webView.load(URLRequest(url: URL(string: "lithium://history")!))
        try await loaded.wait()

        var rendered = false
        for _ in 0..<100 {
            if (try? await webView.callAsyncJavaScript("return document.querySelectorAll('.visit').length", contentWorld: .page) as? Int) == 1 {
                rendered = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(rendered)

        _ = try await webView.callAsyncJavaScript("window.confirm = () => true; document.querySelector('#clear').click()", contentWorld: .page)
        for _ in 0..<100 where bridge.finishClear == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(bridge.finishClear != nil)

        let duringClear = try #require(try await webView.callAsyncJavaScript("""
            const remove = document.querySelector('.visit .remove');
            remove.click();
            return { clearDisabled: document.querySelector('#clear').disabled, removeDisabled: remove.disabled, rows: document.querySelectorAll('.visit').length };
            """, contentWorld: .page) as? [String: Any])
        #expect(duringClear["clearDisabled"] as? Bool == true)
        #expect(duringClear["removeDisabled"] as? Bool == true)
        #expect(duringClear["rows"] as? Int == 1)
        #expect(bridge.deleteCalls == 0)

        bridge.finishClear?.resume(returning: (["status": "failed", "error": "Couldn’t clear history."], nil))
        bridge.finishClear = nil
        _ = try await webView.callAsyncJavaScript("await call('ping')", contentWorld: .page)
        let afterClear = try #require(try await webView.callAsyncJavaScript("""
            return { clearDisabled: document.querySelector('#clear').disabled, removeDisabled: document.querySelector('.visit .remove').disabled };
            """, contentWorld: .page) as? [String: Any])
        #expect(afterClear["clearDisabled"] as? Bool == false)
        #expect(afterClear["removeDisabled"] as? Bool == false)
    }
}
