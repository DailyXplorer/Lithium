import Foundation
import Observation

enum PermissionKind: String, Codable, CaseIterable, Identifiable {
    case camera, microphone, location, downloads
    var id: Self { self }

    var label: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .downloads: "Downloads"
        }
    }

    var icon: Phosphor {
        switch self {
        case .camera: .camera
        case .microphone: .microphone
        case .location: .location
        case .downloads: .download
        }
    }
}

enum PermissionDecision: String, Codable {
    case allow, deny
}

/// A site origin asking for one or more capabilities; answered once for all of them.
struct PermissionRequest: Identifiable, Equatable {
    let id = UUID()
    let tabID: Tab.ID
    let origin: String
    let kinds: [PermissionKind]
    var privateSession: ObjectIdentifier? = nil
    /// `Tab.siteSpace`.
    var space: Space.ID? = nil

    var displayOrigin: String { SitePermissions.displayName(for: origin) }
}

/// Per-origin answers to camera, microphone, location and download prompts. A private tab's stay in
/// memory: saved, they would record the site and carry its grant into normal browsing. A separate
/// space's are kept until Lithium quits: Settings lists only shared ones, so a saved grant
/// couldn't be taken back.
@MainActor
@Observable
final class SitePermissions {
    private(set) var decisions: [String: [PermissionKind: PermissionDecision]]
    private(set) var pending: [PermissionRequest] = []
    @ObservationIgnored private var waiting: [PermissionRequest.ID: [CheckedContinuation<Bool, Never>]] = [:]
    private var privateDecisions: [ObjectIdentifier: [String: [PermissionKind: PermissionDecision]]] = [:]
    private var spaceDecisions: [Space.ID: [String: [PermissionKind: PermissionDecision]]] = [:]

    /// A newer build's answers, written back as they were so an older build doesn't erase them.
    @ObservationIgnored private var unknown: [String: [String: String]] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    private static let storageKey = "sitePermissions"

    /// Canonical web origin (`scheme://host` or `scheme://host:port`), omitting default ports for
    /// `http` (80) and `https` (443). Nil for opaque origins missing a scheme or host.
    nonisolated static func origin(protocol scheme: String, host: String, port: Int = 0) -> String? {
        let scheme = scheme.trimmingCharacters(in: .whitespaces).lowercased()
        let bareHost = unbracketedHost(host.trimmingCharacters(in: .whitespaces).lowercased())
        guard !scheme.isEmpty, !bareHost.isEmpty, port >= 0 else { return nil }
        let formattedHost = bareHost.contains(":") ? "[\(bareHost)]" : bareHost
        let isDefaultPort = port == 0 || (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
        return isDefaultPort ? "\(scheme)://\(formattedHost)" : "\(scheme)://\(formattedHost):\(port)"
    }

    nonisolated static func origin(for url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host() else { return nil }
        return origin(protocol: scheme, host: host, port: url.port ?? 0)
    }

    /// True for full-origin keys (`scheme://host[:port]`), false for legacy host-only keys.
    nonisolated static func isOrigin(_ key: String) -> Bool {
        key.contains("://")
    }

    /// Lowercase host without IPv6 brackets, used to associate cookies and legacy host-only blocks.
    nonisolated static func host(of key: String) -> String {
        if isOrigin(key), let host = URL(string: key)?.host()?.lowercased() {
            return unbracketedHost(host)
        }
        return unbracketedHost(key.lowercased())
    }

    /// Compact label for prompts and Settings: standard HTTPS omits the scheme, while non-HTTPS
    /// schemes and non-default ports stay visible so distinct origins never look identical.
    nonisolated static func displayName(for origin: String) -> String {
        guard isOrigin(origin),
              let url = URL(string: origin),
              let scheme = url.scheme?.lowercased(),
              let rawHost = url.host()?.lowercased() else {
            return origin
        }
        let bareHost = unbracketedHost(rawHost)
        let formattedHost = bareHost.contains(":") ? "[\(bareHost)]" : bareHost
        let authority = url.port.map { "\(formattedHost):\($0)" } ?? formattedHost
        return scheme == "https" ? authority : "\(scheme)://\(authority)"
    }

    /// Canonicalizes full-origin strings (`HTTPS://Example.COM:443` -> `https://example.com`)
    /// while leaving legacy host-only keys in lowercase without IPv6 brackets.
    nonisolated static func normalize(_ key: String) -> String {
        if isOrigin(key) {
            return URL(string: key).flatMap(origin(for:)) ?? key
        }
        return unbracketedHost(key.trimmingCharacters(in: .whitespaces).lowercased())
    }

    nonisolated private static func unbracketedHost(_ host: String) -> String {
        host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.storageKey) as? [String: [String: String]] ?? [:]
        var decisions: [String: [PermissionKind: PermissionDecision]] = [:]
        var migrated = false
        for (rawKey, entries) in stored {
            let keyIsOrigin = Self.isOrigin(rawKey)
            let key = Self.normalize(rawKey)
            if key != rawKey { migrated = true }
            for (kindKey, value) in entries {
                if let kind = PermissionKind(rawValue: kindKey), let decision = PermissionDecision(rawValue: value) {
                    // Legacy host-only positive grants would silently cover every scheme and port on
                    // that host; drop them so the user is asked again with the full origin.
                    if !keyIsOrigin && decision == .allow {
                        migrated = true
                        continue
                    }
                    decisions[key, default: [:]][kind] = decision
                } else {
                    unknown[key, default: [:]][kindKey] = value
                }
            }
        }
        self.decisions = decisions
        if migrated { save() }
    }

    func decisions(for origin: String, privateSession: ObjectIdentifier?, space: Space.ID? = nil) -> [PermissionKind: PermissionDecision] {
        let origin = Self.normalize(origin)
        if let privateSession {
            return privateDecisions[privateSession]?[origin] ?? [:]
        }
        if let space {
            return spaceDecisions[space]?[origin] ?? [:]
        }
        var result = decisions[origin] ?? [:]
        // Preserve legacy host-only blocks until overridden per origin or cleared in Settings.
        if Self.isOrigin(origin), let legacy = decisions[Self.host(of: origin)] {
            for (kind, decision) in legacy where decision == .deny && result[kind] == nil {
                result[kind] = .deny
            }
        }
        return result
    }

    /// A private session or separate space counts only its own answers: the normal ones would tell
    /// the site who this is.
    func request(_ kinds: [PermissionKind], origin: String, tabID: Tab.ID, privateSession: ObjectIdentifier? = nil, space: Space.ID? = nil) async -> Bool {
        let origin = Self.normalize(origin)
        let stored = decisions(for: origin, privateSession: privateSession, space: space)
        let known = kinds.map { stored[$0] }
        if known.contains(.deny) { return false }
        if known.allSatisfy({ $0 == .allow }) { return true }

        // The same question again (a frame retrying its download) waits on the prompt already shown.
        if let shown = pending.first(where: { $0.tabID == tabID && $0.origin == origin && $0.kinds == kinds }) {
            return await withCheckedContinuation { waiting[shown.id, default: []].append($0) }
        }
        let request = PermissionRequest(tabID: tabID, origin: origin, kinds: kinds, privateSession: privateSession, space: space)
        return await withCheckedContinuation { continuation in
            waiting[request.id] = [continuation]
            pending.append(request)
        }
    }

    func answer(_ request: PermissionRequest, allow: Bool) {
        if let session = request.privateSession {
            for kind in request.kinds {
                privateDecisions[session, default: [:]][request.origin, default: [:]][kind] = allow ? .allow : .deny
            }
        } else if let space = request.space {
            for kind in request.kinds {
                spaceDecisions[space, default: [:]][request.origin, default: [:]][kind] = allow ? .allow : .deny
            }
        } else {
            for kind in request.kinds {
                set(allow ? .allow : .deny, for: kind, origin: request.origin)
            }
        }
        resolve(request.id, allow)
    }

    /// The private session's last tab closed: its answers go with its cookies.
    func forget(privateSession: ObjectIdentifier) {
        privateDecisions[privateSession] = nil
    }

    func forget(space: Space.ID) {
        spaceDecisions[space] = nil
    }

    /// Denied this once, without remembering anything.
    func dismiss(_ request: PermissionRequest) {
        resolve(request.id, false)
    }

    func cancel(tabID: Tab.ID) {
        pending.filter { $0.tabID == tabID }.forEach { resolve($0.id, false) }
    }

    func set(_ decision: PermissionDecision?, for kind: PermissionKind, origin: String) {
        let origin = Self.normalize(origin)
        // Never persist a new host-only positive grant: callers must scope grants to a full origin.
        guard decision != .allow || Self.isOrigin(origin) else { return }
        var entries = decisions[origin] ?? [:]
        entries[kind] = decision
        decisions[origin] = entries.isEmpty ? nil : entries
        // A newer build's decision for this kind gives way to the user's answer here.
        unknown[origin]?[kind.rawValue] = nil
        if unknown[origin]?.isEmpty == true { unknown[origin] = nil }
        save()
    }

    private func resolve(_ id: PermissionRequest.ID, _ allow: Bool) {
        pending.removeAll { $0.id == id }
        waiting.removeValue(forKey: id)?.forEach { $0.resume(returning: allow) }
    }

    private func save() {
        var stored = unknown
        for (origin, entries) in decisions {
            for (kind, decision) in entries { stored[origin, default: [:]][kind.rawValue] = decision.rawValue }
        }
        defaults.set(stored, forKey: Self.storageKey)
    }
}
