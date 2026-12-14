import Foundation
import Testing
@testable import Lithium

/// Permissions are scoped to a full origin (scheme, host, port), and legacy host-only positive
/// grants are dropped on load so the user is asked again with the full origin.
@MainActor
struct SitePermissionsTests {
    @Test func legacyHostOnlyAllowIsDroppedOnLoadWhileDenyStaysBlocked() async throws {
        let suite = "site-permissions-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([
            "a.example": ["camera": "allow", "location": "deny"],
            "b.example": ["microphone": "allow", "downloads": "allow"],
        ], forKey: "sitePermissions")

        let permissions = SitePermissions(defaults: defaults)
        #expect(permissions.decisions["a.example"] == [.location: .deny])
        #expect(permissions.decisions["b.example"] == nil)

        let saved = defaults.dictionary(forKey: "sitePermissions") as? [String: [String: String]]
        #expect(saved == ["a.example": ["location": "deny"]])

        // Legacy host-only deny continues to block full origins on that host until overridden.
        let tabID = Tab.ID()
        #expect(await !permissions.request([.location], origin: "https://a.example", tabID: tabID))
        #expect(await !permissions.request([.location], origin: "http://a.example:8080", tabID: tabID))
        // Legacy host-only allow was dropped, so camera prompts again.
        let camera = Task { await permissions.request([.camera], origin: "https://a.example", tabID: tabID) }
        let prompt = try #require(await nextPrompt(in: permissions, for: tabID))
        #expect(prompt.origin == "https://a.example")
        permissions.dismiss(prompt)
        #expect(await !camera.value)

        // An explicit per-origin Allow overrides a legacy host-only block only for that origin.
        permissions.set(.allow, for: .location, origin: "https://a.example")
        #expect(await permissions.request([.location], origin: "https://a.example", tabID: tabID))
        #expect(await !permissions.request([.location], origin: "http://a.example:8080", tabID: tabID))

        // Setting a bare-host positive grant directly is refused.
        permissions.set(.allow, for: .camera, origin: "a.example")
        #expect(permissions.decisions["a.example"]?[.camera] == nil)
    }

    @Test func sameHostDifferentPortsAndSchemesDoNotShareGrants() async throws {
        let suite = "site-permissions-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let permissions = SitePermissions(defaults: defaults)
        let tabA = Tab.ID(), tabB = Tab.ID(), tabC = Tab.ID()

        let first = Task { await permissions.request([.camera, .microphone], origin: "http://localhost:3000", tabID: tabA) }
        let promptA = try #require(await nextPrompt(in: permissions, for: tabA))
        #expect(promptA.displayOrigin == "http://localhost:3000")
        permissions.answer(promptA, allow: true)
        #expect(await first.value)

        // Another port on the same host must ask separately.
        let otherPort = Task { await permissions.request([.camera], origin: "http://localhost:8080", tabID: tabB) }
        let promptB = try #require(await nextPrompt(in: permissions, for: tabB))
        #expect(promptB.origin == "http://localhost:8080")
        #expect(promptB.displayOrigin == "http://localhost:8080")
        permissions.dismiss(promptB)
        #expect(await !otherPort.value)

        // Same host and default port under a different scheme must also ask separately.
        permissions.set(.allow, for: .location, origin: "https://example.com")
        let httpSameHost = Task { await permissions.request([.location], origin: "http://example.com", tabID: tabC) }
        let promptC = try #require(await nextPrompt(in: permissions, for: tabC))
        #expect(promptC.origin == "http://example.com")
        permissions.dismiss(promptC)
        #expect(await !httpSameHost.value)
    }

    @Test func originNormalizationAndDisplayNames() throws {
        #expect(SitePermissions.origin(protocol: "HTTPS", host: "Example.COM", port: 443) == "https://example.com")
        #expect(SitePermissions.origin(protocol: "https", host: "example.com", port: 0) == "https://example.com")
        #expect(SitePermissions.origin(protocol: "https", host: "example.com", port: 8443) == "https://example.com:8443")
        #expect(SitePermissions.origin(protocol: "http", host: "example.com", port: 80) == "http://example.com")
        #expect(SitePermissions.origin(protocol: "http", host: "example.com", port: 443) == "http://example.com:443")
        #expect(SitePermissions.origin(protocol: "http", host: "::1", port: 3000) == "http://[::1]:3000")
        #expect(SitePermissions.origin(protocol: "http", host: "[::1]", port: 3000) == "http://[::1]:3000")
        #expect(SitePermissions.origin(protocol: "", host: "example.com", port: 0) == nil)
        #expect(SitePermissions.origin(protocol: "https", host: "", port: 0) == nil)

        #expect(SitePermissions.origin(for: try #require(URL(string: "https://Example.COM:443/path?q=1"))) == "https://example.com")
        #expect(SitePermissions.origin(for: try #require(URL(string: "http://127.0.0.1:8080/test"))) == "http://127.0.0.1:8080")

        #expect(SitePermissions.displayName(for: "https://meet.google.com") == "meet.google.com")
        #expect(SitePermissions.displayName(for: "https://example.com:8443") == "example.com:8443")
        #expect(SitePermissions.displayName(for: "http://example.com") == "http://example.com")
        #expect(SitePermissions.displayName(for: "http://localhost:3000") == "http://localhost:3000")
        #expect(SitePermissions.displayName(for: "http://[::1]:3000") == "http://[::1]:3000")
        #expect(SitePermissions.host(of: "http://[::1]:3000") == "::1")
    }

    private func nextPrompt(in permissions: SitePermissions, for tabID: Tab.ID) async -> PermissionRequest? {
        for _ in 0..<50 {
            if let prompt = permissions.pending.first(where: { $0.tabID == tabID }) { return prompt }
            await Task.yield()
        }
        return nil
    }
}
