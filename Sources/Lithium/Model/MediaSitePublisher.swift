import AppKit
import CryptoKit

/// WebKit's Now Playing report can identify the browser without identifying the site.
/// Only a matching Notchord process gets the host. A distributed notification carries no data.
@MainActor
final class MediaSitePublisher: NSObject {
    struct Site: Codable, Equatable {
        let host: String
        let titleHash: Data

        init?(origin: String?, title: String) {
            guard let origin, let url = URL(string: origin), ["https", "http"].contains(url.scheme),
                  let host = url.host(), !host.isEmpty else { return nil }
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !title.isEmpty else { return nil }
            self.host = host.lowercased()
            titleHash = Data(SHA256.hash(data: Data(title.utf8)))
        }
    }

    private static let request = Notification.Name("com.local.notchord.requestMediaSite")
    private var site: Site?

    func update(origin: String?, title: String) {
        guard let next = Site(origin: origin, title: title) else { return clear() }
        guard next != site else { return }
        if site == nil {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(reply), name: Self.request, object: nil)
        }
        site = next
        reply()
    }

    func clear() {
        guard site != nil else { return }
        DistributedNotificationCenter.default().removeObserver(self, name: Self.request, object: nil)
        site = nil
        reply()
    }

    @objc private func reply(_ notification: Notification? = nil) {
        guard Bundle.main.bundleIdentifier == "app.lithium.browser",
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.local.notchord").first,
              let data = try? JSONEncoder().encode(site) else { return }
        let pid = app.processIdentifier
        // A missing receiver, including an older version of Notchord, must never stall playback.
        Self.delivery.async { Self.deliver(data, to: pid) }
    }

    private static let delivery = DispatchQueue(label: "MediaSitePublisher")

    nonisolated static func deliver(_ data: Data, to pid: pid_t) {
        let path = "/tmp/notchord-\(getuid())-\(pid).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t($0.pointee.sa_len)) }
        }
        // A path is not a process identity. Verify the kernel's peer PID before writing anything.
        var peer: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: peer))
        var enabled: Int32 = 1
        guard connected == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &size) == 0, peer == pid,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
        else { return }
        // Closing before the receiver accepts can make LOCAL_PEERPID fail with ENOTCONN.
        // Send EOF, then let the receiver close first. Bound the wait on the delivery queue.
        let written = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
        guard written == data.count, shutdown(fd, SHUT_WR) == 0 else { return }
        var wait = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&wait, 1, 250)
    }
}
