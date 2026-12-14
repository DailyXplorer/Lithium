import Foundation
import WebKit

/// Runs `extension-compat.js` (Chrome APIs WebKit lacks) before an extension's background, options
/// page, and popup. WebKit can't inject user scripts into service workers, MV2 background pages,
/// or extension popups, so their entry points load `/lithium-compat.js` first.
enum ExtensionCompatibility {
    static let script = "lithium-compat.js"
    static let worker = "lithium-background.js"

    static let source = Resources.bundle.url(forResource: "extension-compat", withExtension: "js")
        .flatMap { try? Data(contentsOf: $0) } ?? Data()

    @MainActor static let userScript = WKUserScript(
        source: String(decoding: source, as: UTF8.self),
        injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page
    )

    struct OutsideFolder: Error {}

    /// Prepares the unpacked extension in `folder`; idempotent.
    /// Leaves extensions with no background, options page, or popup untouched.
    static func apply(to folder: URL) throws {
        let file = folder.appending(path: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: file), options: .json5Allowed) as? [String: Any] else { return }
        let base = folder.standardizedFileURL.resolvingSymlinksInPath()

        var background = manifest["background"] as? [String: Any]
        let serviceWorker = background?["service_worker"] as? String
        let backgroundScripts = background?["scripts"] as? [String]
        let htmlPages = Self.htmlPages(in: manifest)

        // Nothing to prepare: leave the folder untouched.
        guard serviceWorker != nil || (backgroundScripts?.isEmpty == false) || !htmlPages.isEmpty else { return }

        // Validate every referenced path before writing anything into the folder.
        var workerTarget: (directory: String, name: String, folder: URL)?
        if let original = serviceWorker {
            let directory = (original as NSString).deletingLastPathComponent
            let name = (original as NSString).lastPathComponent
            let target = try validatedFolder(base: base, relativeDirectory: directory)
            workerTarget = (directory, name, target)
        }
        let validatedHTML = try htmlPages.map { try validatedFile(base: base, relativePath: $0) }

        let script = folder.appending(path: Self.script)
        if (try? Data(contentsOf: script)) != source { try source.write(to: script, options: .atomic) }

        var manifestChanged = false

        // MV3 service worker: wrap with a loader that imports `/lithium-compat.js` first.
        if let target = workerTarget, target.name != worker, var bg = background {
            // Next to the extension's own so its relative paths still resolve. Names are JSON strings: a
            // quote in one can't add code.
            let load = bg["type"] as? String == "module"
                ? "import \"/\(Self.script)\";\nimport \(try jsonString("./\(target.name)"));\n"
                : "importScripts(\"/\(Self.script)\", \(try jsonString(target.name)));\n"
            try Data(load.utf8).write(to: target.folder.appending(path: worker), options: .atomic)
            bg["service_worker"] = (target.directory as NSString).appendingPathComponent(worker)
            background = bg
            manifest["background"] = bg
            manifestChanged = true
        }

        // MV2 background scripts: prepend `lithium-compat.js` so shims exist before the first script runs.
        if var scripts = backgroundScripts, !scripts.isEmpty, scripts.first != Self.script, var bg = background {
            scripts.insert(Self.script, at: 0)
            bg["scripts"] = scripts
            manifest["background"] = bg
            manifestChanged = true
        }

        if manifestChanged {
            try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: file, options: .atomic)
        }

        // Extension HTML pages (options, popups, MV2 background page): inject `<script src="/lithium-compat.js">`
        // so pages using Chrome-only APIs (like `chrome.sidePanel` or `chrome.notifications`) don't throw on load.
        // Same-origin `/lithium-compat.js` satisfies MV3 `script-src 'self'` CSP.
        for pageURL in validatedHTML {
            guard FileManager.default.fileExists(atPath: pageURL.path),
                  let html = try? String(contentsOf: pageURL, encoding: .utf8) else { continue }
            let updated = Self.injectCompatTag(into: html)
            if updated != html {
                try Data(updated.utf8).write(to: pageURL, options: .atomic)
            }
        }
    }

    /// Reads the declared options page relative path from `manifest.json` (`options_page` or `options_ui.page`).
    static func optionsPagePath(in folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else { return nil }
        if let path = (manifest["options_ui"] as? [String: Any])?["page"] as? String, !path.isEmpty { return path }
        if let path = manifest["options_page"] as? String, !path.isEmpty { return path }
        return nil
    }

    private static func htmlPages(in manifest: [String: Any]) -> [String] {
        var pages: [String] = []
        let add = { (raw: Any?) in
            guard let path = raw as? String, !path.isEmpty else { return }
            let clean = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
            let stripped = clean.split(separator: "?", maxSplits: 1).first.map(String.init) ?? clean
            if !stripped.isEmpty, !pages.contains(stripped) { pages.append(stripped) }
        }
        add((manifest["background"] as? [String: Any])?["page"])
        add(manifest["options_page"])
        add((manifest["options_ui"] as? [String: Any])?["page"])
        add((manifest["action"] as? [String: Any])?["default_popup"])
        add((manifest["browser_action"] as? [String: Any])?["default_popup"])
        add((manifest["page_action"] as? [String: Any])?["default_popup"])
        return pages
    }

    private static func validatedFolder(base: URL, relativeDirectory: String) throws -> URL {
        // The path comes from the package: `..` or a link must not have Lithium write elsewhere on the Mac.
        let trimmed = relativeDirectory.hasPrefix("/") ? String(relativeDirectory.dropFirst()) : relativeDirectory
        let target = base.appending(path: trimmed).standardizedFileURL.resolvingSymlinksInPath()
        guard target.pathComponents.starts(with: base.pathComponents) else { throw OutsideFolder() }
        return target
    }

    private static func validatedFile(base: URL, relativePath: String) throws -> URL {
        let trimmed = relativePath.hasPrefix("/") ? String(relativePath.dropFirst()) : relativePath
        let target = base.appending(path: trimmed).standardizedFileURL.resolvingSymlinksInPath()
        guard target.pathComponents.starts(with: base.pathComponents) else { throw OutsideFolder() }
        return target
    }

    /// Inserts `<script src="/lithium-compat.js"></script>` before any extension script; idempotent.
    static func injectCompatTag(into html: String) -> String {
        let tag = "<script src=\"/\(Self.script)\"></script>"
        guard !html.contains(Self.script) else { return html }
        if let head = html.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) {
            var copy = html
            copy.insert(contentsOf: "\n\(tag)", at: head.upperBound)
            return copy
        }
        if let firstScript = html.range(of: "<script", options: .caseInsensitive) {
            var copy = html
            copy.insert(contentsOf: "\(tag)\n", at: firstScript.lowerBound)
            return copy
        }
        // A script before the doctype would put an otherwise standard page in quirks mode.
        return "\(html)\n\(tag)"
    }

    private static func jsonString(_ string: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
    }
}
