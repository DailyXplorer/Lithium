import SwiftUI

extension Browser {
    /// A menu can stay open through a navigation. Keep its choice scoped to the site it showed.
    func siteFontBinding(for tab: Tab) -> Binding<Bool>? {
        _ = pageFontRevision
        guard let url = tab.url, PageStyle.offersSiteFont(url), let host = url.host()?.lowercased() else { return nil }
        let session = tab.privateSession, space = tab.siteSpace
        return Binding(
            get: { PageStyle.keepsSiteFont(host, privateSession: session, space: space) },
            set: { keeps in
                self.changePageFont { PageStyle.setKeepsSiteFont(keeps, for: host, privateSession: session, space: space) }
            }
        )
    }
}

struct SiteInfoPanel: View {
    let tab: Tab

    /// Settings hash route for a page's origin, percent-encoded so scheme colons and slashes survive.
    nonisolated static func settingsSection(for url: URL?, fallbackHost: String) -> String {
        let permissionOrigin = url.flatMap(SitePermissions.origin(for:)) ?? fallbackHost
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let target = permissionOrigin.addingPercentEncoding(withAllowedCharacters: unreserved) ?? fallbackHost
        return "site/\(target)"
    }

    var body: some View {
        if let url = tab.url {
            LiveSiteInfo(tab: tab, info: SiteInfo(url: url, loadError: tab.loadError, store: tab.dataStore))
                .id("\(url.absoluteString) \(tab.connection)")
        }
    }
}

private struct LiveSiteInfo: View {
    let tab: Tab
    @State var info: SiteInfo
    @State private var showsCertificate = false
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let url = tab.url
        let permissionOrigin = url.flatMap(SitePermissions.origin(for:)) ?? info.host
        SiteInfoView(
            host: info.host,
            favicon: tab.favicon,
            connection: info.connection,
            certificate: info.certificate,
            cookieCount: info.cookieCount,
            canClear: info.hasData && !info.isClearing,
            permissions: browser.permissions.decisions(for: permissionOrigin, privateSession: tab.privateSession, space: tab.siteSpace),
            protections: Binding(
                get: { browser.privacy.isEnabled(for: tab.url, privateSession: tab.privateSession, space: tab.siteSpace) },
                set: { browser.setProtections($0, for: tab) }
            ),
            usesSiteFont: browser.siteFontBinding(for: tab),
            siteFontIsFixed: PageStyle.isLoopback(info.host),
            showsCertificate: $showsCertificate,
            onClear: {
                Task {
                    await browser.clearData([info]).value
                    browser.navigate(tab, .reload)
                }
            },
            onOpenSettings: {
                dismiss()
                browser.openSettings(section: SiteInfoPanel.settingsSection(for: url, fallbackHost: info.host))
            }
        )
        .task { await info.load() }
        // Read when asked, so it is the trust of the page committed by then.
        .task(id: showsCertificate) {
            if showsCertificate { await info.loadCertificate(trust: tab.loadedWebView?.serverTrust) }
        }
    }
}

/// The panel from plain values, so it also draws without a tab.
struct SiteInfoView: View {
    let host: String
    let favicon: NSImage?
    let connection: SiteInfo.Connection
    let certificate: SiteInfo.CertificateLookup
    let cookieCount: Int?
    let canClear: Bool
    let permissions: [PermissionKind: PermissionDecision]
    var protections: Binding<Bool>?
    /// Nil where the website font wouldn't apply anyway.
    var usesSiteFont: Binding<Bool>?
    var siteFontIsFixed = false
    @Binding var showsCertificate: Bool
    var onClear: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    /// "Ask" until the site has an answer; one answer is named, more are counted.
    static func permissionSummary(_ decisions: [PermissionKind: PermissionDecision]) -> String {
        let allowed = PermissionKind.allCases.filter { decisions[$0] == .allow }
        let blocked = PermissionKind.allCases.filter { decisions[$0] == .deny }
        switch (allowed.count, blocked.count) {
        case (0, 0): return "Ask"
        case (1, 0): return "\(allowed[0].label) allowed"
        case (0, 1): return "\(blocked[0].label) blocked"
        default:
            return [(allowed.count, "allowed"), (blocked.count, "blocked")]
                .filter { $0.0 > 0 }
                .map { "\($0.0) \($0.1)" }
                .joined(separator: ", ")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                Favicon(image: favicon, fallback: host, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                        .font(Theme.heading())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if connection == .secure {
                        // Not animated: the popover kept its old height and cut the panel at both ends.
                        Button { showsCertificate.toggle() } label: {
                            HStack(spacing: 3) {
                                Text("Secure")
                                Icon(showsCertificate ? .caretDown : .forward, size: 10)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Certificate")
                        if showsCertificate { certificateLines }
                    } else {
                        Text("Not secure").foregroundStyle(Color.orange)
                        Text(connection.reason).foregroundStyle(.secondary)
                    }
                }
                .font(Theme.font(12))
            }

            Divider().padding(.vertical, 12)

            VStack(spacing: 8) {
                Row(label: "Cookies") {
                    Text(cookieCount.map(String.init) ?? "–").monospacedDigit()
                    if canClear {
                        Button("Clear", action: onClear)
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Row(label: "Permissions") {
                    Text(Self.permissionSummary(permissions))
                }
                if let protections {
                    SwitchRow(label: "Block ads and trackers", isOn: protections)
                }
                if let usesSiteFont {
                    SwitchRow(label: "Use this site's font", isOn: usesSiteFont)
                        .disabled(siteFontIsFixed)
                        .help(siteFontIsFixed ? "Pages on this Mac keep their font" : "Instead of your font")
                }
            }

            Button(action: onOpenSettings) {
                Text("Site settings…")
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous).fill(.primary.opacity(0.07)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 14)
        }
        .font(Theme.font(13))
        .padding(16)
        .frame(width: 280)
    }

    @ViewBuilder private var certificateLines: some View {
        Group {
            switch certificate {
            case .loading:
                Text("Loading…")
            case .unavailable:
                Text("Certificate unavailable")
            case .found(let certificate):
                Text("Issued by \(certificate.issuer)").lineLimit(1).truncationMode(.tail)
                if let validUntil = certificate.validUntil {
                    Text("Expires \(validUntil.formatted(date: .abbreviated, time: .omitted))")
                }
            }
        }
        .foregroundStyle(.tertiary)
        .textSelection(.enabled)
    }
}

private struct Row<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value
        }
    }
}

/// A bare `Toggle` only takes its own width, so the column centred it.
private struct SwitchRow: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        Row(label: label) {
            Toggle(label, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}
