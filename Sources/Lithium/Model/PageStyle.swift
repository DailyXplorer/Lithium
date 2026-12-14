import AppKit
import WebKit

/// Styles Lithium adds to every page: no horizontal page scrolling, and the user's font instead
/// of the site's (a setting, always on for Brave Search).
@MainActor
enum PageStyle {
    /// Scrollable regions inside the page (tables, code blocks, carousels) keep working. Only at
    /// desktop widths: a fixed-width layout in a split pane, a narrow window or zoomed in would lose
    /// its right side, with no way to scroll to it (zoom narrows the width in CSS pixels).
    /// Set on `body` alone by default so `html` keeps `overflow: visible`: per CSS Overflow, any
    /// non-`visible` overflow on `html` stops `body`'s overflow (`hidden`, `clip`, `auto`, modal
    /// scroll-locks) from propagating to the viewport, unlocking vertical scroll on `body`-locked apps.
    private static let baseCSS = "@media (min-width: 1024px) { body { overflow-x: clip !important; } }"

    /// Inserted into the same sheet only when `html` itself sets a non-`visible` overflow that still
    /// allows horizontal scrolling (`overflow-x: auto`/`scroll`, or `overflow-y: scroll`/`auto`/`hidden`/`clip`):
    /// `body` does not propagate to the viewport then, so `html` must be clipped directly.
    private static let htmlCSS = "@media (min-width: 1024px) { html { overflow-x: clip !important; } }"

    /// Only overflow about a scrollbar wide (a `100vw` banner) is clipped: a layout wider than the
    /// view keeps its sideways scrolling, or its right side couldn't be reached. Measured with the
    /// clip off, as body's clip hides its content's width when html doesn't propagate it and
    /// `htmlNeedsClip` must read the page's own `html` overflow, at load and when the view is resized.
    /// Also when the page changes after load: content that gets wide (an app's table, an SPA's next
    /// route, a panel shown by a class, a late image or style sheet) changes neither html's width
    /// nor, in an app shell, body's height. A burst is measured 200 ms after it ends, a page that
    /// never stops changing once a second, and only while the window is wide. Turning the clip off
    /// restyles the page, so while it's on that only happens when one of body's children, or what
    /// overflows it, or a node that changed reaches past the right edge (absolutely positioned
    /// content doesn't widen its parent; text in body and nodes outside it aren't body's children),
    /// unless it's in a fixed box or a box that clips it; while it's off, the plain measurement is enough.
    /// A layout that narrows again is clipped again, as on resize, and one wider than the view, even
    /// for a moment, scrolls while it is. A change inside a shadow root is only measured with the
    /// next change outside one.
    private static let baseScript = script(css: baseCSS, then: """
        const wide = matchMedia('(min-width: 1024px)');
        const htmlRule = \(Self.literal(htmlCSS));
        let pending = false, settle = 0, first = 0, htmlClipped = false, htmlChanged = false;
        const changed = new Set();
        const htmlNeedsClip = () => {
          const css = getComputedStyle(document.documentElement);
          return css.overflowX === 'auto' || css.overflowX === 'scroll'
            || (css.overflowX === 'visible' && css.overflowY !== 'visible');
        };
        const check = () => {
          pending = false;
          const root = document.scrollingElement, sheet = style.sheet;
          if (!wide.matches || !root || !sheet) return;
          // Reading clientWidth before lifting the clip can force a second layout at load.
          // A hidden view with no width yet must keep its previous clipping state.
          const wasDisabled = sheet.disabled;
          sheet.disabled = true;
          const width = root.clientWidth;
          if (!width) { sheet.disabled = wasDisabled; return; }
          const tooWide = root.scrollWidth - width > 32;
          const clipHtml = !tooWide && htmlNeedsClip();
          if (clipHtml && sheet.cssRules.length < 2) sheet.insertRule(htmlRule, sheet.cssRules.length);
          else if (!clipHtml && sheet.cssRules.length > 1) sheet.deleteRule(1);
          htmlClipped = clipHtml;
          sheet.disabled = tooWide;
        };
        // Fixed boxes don't widen the page, nor do scrolling or clipping ones with what they hide.
        // An element without a box (display: contents, a framework's wrapper) is looked into.
        const reaches = (parent, limit) => [...parent.children].some(el => {
          const box = el.getBoundingClientRect();
          if (!box.width && !box.height && getComputedStyle(el).display === 'contents') return reaches(el, limit);
          if (Math.max(box.right, box.left + el.scrollWidth) <= limit) return false;
          const css = getComputedStyle(el);
          return css.position !== 'fixed' && (box.right > limit || css.overflowX === 'visible');
        });
        const right = node => {
          if (node.nodeType !== 1) {
            const range = document.createRange();
            range.selectNode(node);
            return range.getBoundingClientRect().right;
          }
          const box = node.getBoundingClientRect();
          return Math.max(box.right, box.left + node.scrollWidth);
        };
        // As in reaches: a carousel's track moving inside its clipping box mustn't restyle the page,
        // nor what's in a fixed box. A box clips only what it contains: an absolutely positioned
        // one escapes the static boxes up to the positioned one it's placed in. Text is clipped by
        // its parent's ancestors, not by the parent, whose box may grow with it.
        const clipped = node => {
          const owner = node.nodeType === 1 ? node : node.parentElement;
          let css = getComputedStyle(owner);
          if (css.position === 'fixed') return true;
          let escapes = css.position === 'absolute';
          for (let el = owner.parentElement; el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
            css = getComputedStyle(el);
            if (css.position === 'fixed') return true;
            if (escapes && css.position === 'static') continue;
            if (css.overflowX !== 'visible') return true;
            escapes = css.position === 'absolute';
          }
          return false;
        };
        const recheck = () => {
          const root = document.scrollingElement, sheet = style.sheet, body = document.body, nodes = [...changed];
          const checkHtml = htmlChanged;
          settle = first = 0;
          htmlChanged = false;
          changed.clear();
          if (!wide.matches || !root || !sheet || !body) return;
          const width = root.clientWidth;
          if (!width) return;
          const limit = width + 32;
          if (sheet.disabled) {
            if (root.scrollWidth <= limit) check();
          } else if (
            (!htmlClipped ? htmlNeedsClip() : checkHtml)
            || reaches(body, limit)
            || nodes.some(node => node.isConnected && right(node) > limit && !clipped(node))
          ) {
            check();
          }
        };
        const schedule = () => {
          const now = performance.now();
          first ||= now;
          clearTimeout(settle);
          settle = setTimeout(recheck, Math.max(0, Math.min(200, first + 1000 - now)));
        };
        // Text is measured where it lays out, which may be outside its parent's box (display: contents).
        // Read by index: `for...of` over the records and their nodes takes 2.5 times as long.
        const isSheet = node => node.localName === 'style' || node.localName === 'link';
        const observer = new MutationObserver(records => {
          const trackHtml = htmlClipped && !htmlChanged;
          for (let i = 0; i < records.length; i++) {
            const record = records[i];
            if (record.type === 'attributes') {
              if (trackHtml && record.target === document.documentElement) htmlChanged = true;
              changed.add(record.target);
              continue;
            }
            if (trackHtml && record.target.localName === 'style') htmlChanged = true;
            const added = record.addedNodes;
            for (let j = 0; j < added.length; j++) {
              if (trackHtml && isSheet(added[j])) htmlChanged = true;
              changed.add(added[j]);
            }
            if (trackHtml && !htmlChanged) {
              const removed = record.removedNodes;
              for (let j = 0; j < removed.length; j++) {
                if (isSheet(removed[j])) { htmlChanged = true; break; }
              }
            }
          }
          schedule();
        });
        const watch = () => {
          if (wide.matches) observer.observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'hidden', 'open', 'width', 'height'] });
          else observer.disconnect();
        };
        addEventListener('load', () => {
          check();
          watch();
          wide.addEventListener('change', watch);
          // An image, style sheet or video that gets its size after it's added: these events don't
          // bubble, nor reach window.
          for (const type of ['load', 'loadedmetadata']) {
            document.addEventListener(type, event => {
              if (!wide.matches) return;
              if (htmlClipped && type === 'load' && event.target.localName === 'link') htmlChanged = true;
              changed.add(event.target);
              schedule();
            }, true);
          }
        }, { once: true });
        addEventListener('resize', () => { if (!pending) { pending = true; requestAnimationFrame(check); } });
        """)

    /// Inline, since web pages cannot reach the app bundle; as WOFF2, about a third of the TTF
    /// (`scripts/make-web-font.py`), for Lithium's own pages and the reader, which load it now and then.
    static let fontBase64 = Resources.bundle.url(forResource: "DMSans", withExtension: "woff2")
        .flatMap { try? Data(contentsOf: $0) }?.base64EncodedString() ?? ""

    /// For the font script, which every page runs: the TTF itself. It makes the script three times
    /// as long, but a page has nothing to decompress, and its process spends 1.2 ms less at each load.
    static let scriptFontBase64 = Resources.bundle.url(forResource: "DMSans", withExtension: "ttf")
        .flatMap { try? Data(contentsOf: $0) }?.base64EncodedString() ?? ""

    /// Declares "Lithium DM Sans" for pages Lithium renders itself.
    static let fontFace = """
        @font-face { font-family: "Lithium DM Sans"; font-weight: 100 1000; font-style: normal;
          src: local("DM Sans"), url(data:font/woff2;base64,\(fontBase64)) format("woff2"); }
        """

    private static let fontSource = Resources.bundle.url(forResource: "page-font", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    /// Built again only when the choice changes.
    static var fontScript: WKUserScript { currentFont().script }

    static var websiteFamily: String { currentFont().family }

    /// Turns an open page's font script off; running the script again turns it back on.
    static let fontOffSource = "window.__lithiumFont?.stop();"

    private static var builtFont: (choice: String?, family: String, script: WKUserScript)?
    /// Fonts installed or removed while Lithium runs: the font is checked again at its next use.
    private static var fontSetObserver: (any NSObjectProtocol)?

    private static func currentFont() -> (family: String, script: WKUserScript) {
        let choice = FontChoice.shared.website ?? FontChoice.shared.interface
        if let builtFont, builtFont.choice == choice { return (builtFont.family, builtFont.script) }
        if fontSetObserver == nil {
            fontSetObserver = NotificationCenter.default.addObserver(forName: NSFont.fontSetChangedNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { builtFont = nil }
            }
        }
        let family = FontChoice.shared.websiteFamily
        let script = fontScript(family: family)
        builtFont = (choice, family, script)
        return (family, script)
    }

    /// DM Sans travels in the script; any other family is installed, so pages find it by name.
    static func fontScript(family: String) -> WKUserScript {
        let isBundled = family == FontChoice.dmSans
        let source = fontSource
            .replacingOccurrences(of: "__LITHIUM_FONT__", with: isBundled ? scriptFontBase64 : "")
            .replacingOccurrences(of: "__LITHIUM_FAMILY__", with: literal(isBundled ? "Lithium DM Sans" : family))
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    static var usesFontEverywhere: Bool {
        get { UserDefaults.standard.object(forKey: Preference.websiteFont) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Preference.websiteFont) }
    }

    static func scripts(for url: URL, privateSession: ObjectIdentifier? = nil, space: Space.ID? = nil) -> [WKUserScript] {
        usesPageFont(url, privateSession: privateSession, space: space) ? [baseScript, fontScript] : [baseScript]
    }

    static func usesPageFont(_ url: URL, privateSession: ObjectIdentifier? = nil, space: Space.ID? = nil) -> Bool {
        guard let host = url.host()?.lowercased() else { return usesFontEverywhere }
        return choosesPageFont(host) && !keepsSiteFont(host, privateSession: privateSession, space: space)
    }

    /// Whether the site menu offers "Use this site's font": the website font would apply but for it.
    static func offersSiteFont(_ url: URL) -> Bool {
        guard url.scheme == "http" || url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return choosesPageFont(host)
    }

    static var siteFontDomains: [String] {
        UserDefaults.standard.stringArray(forKey: siteFontKey) ?? []
    }

    /// Pages served from this Mac are a developer's own: they keep their font, whatever the list says.
    static func isLoopback(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
    }

    /// A private session's or separate space's (`Tab.siteSpace`) own choice wins, then the saved one.
    static func keepsSiteFont(_ host: String, privateSession: ObjectIdentifier? = nil, space: Space.ID? = nil) -> Bool {
        if isLoopback(host) { return true }
        let domain = SiteInfo.registrable(host)
        if let privateSession, let keeps = privateSiteFonts[privateSession]?[domain] { return keeps }
        if let space, let keeps = spaceSiteFonts[space]?[domain] { return keeps }
        return siteFontDomains.contains(domain)
    }

    /// A private tab's choice stays in memory: saved, it would record the site it visited.
    static func setKeepsSiteFont(_ keeps: Bool, for host: String, privateSession: ObjectIdentifier? = nil, space: Space.ID? = nil) {
        let domain = SiteInfo.registrable(host)
        if let privateSession {
            privateSiteFonts[privateSession, default: [:]][domain] = keeps
            return
        }
        if let space {
            var choices = spaceSiteFonts
            choices[space, default: [:]][domain] = keeps
            UserDefaults.standard.set(Space.stored(choices), forKey: spaceSiteFontKey)
            return
        }
        var domains = Set(siteFontDomains)
        if keeps { domains.insert(domain) } else { domains.remove(domain) }
        UserDefaults.standard.set(domains.sorted(), forKey: siteFontKey)
    }

    /// The private session's last tab closed: its choices go with its cookies.
    static func forget(privateSession: ObjectIdentifier) {
        privateSiteFonts[privateSession] = nil
    }

    static func forget(space: Space.ID) {
        var choices = spaceSiteFonts
        guard choices.removeValue(forKey: space) != nil else { return }
        UserDefaults.standard.set(Space.stored(choices), forKey: spaceSiteFontKey)
    }

    private static let siteFontKey = "siteFontDomains"
    private static let spaceSiteFontKey = "spaceSiteFontDomains"
    private static var spaceSiteFonts: [Space.ID: [String: Bool]] {
        Space.siteChoices(UserDefaults.standard.dictionary(forKey: spaceSiteFontKey))
    }
    /// Never saved.
    private static var privateSiteFonts: [ObjectIdentifier: [String: Bool]] = [:]

    private static func choosesPageFont(_ host: String) -> Bool {
        usesFontEverywhere || host == "search.brave.com" || host.hasSuffix(".search.brave.com")
    }

    private static func literal(_ text: String) -> String {
        (try? String(data: JSONEncoder().encode(text), encoding: .utf8)) ?? "\"\""
    }

    /// `then` runs once the style is made, with it as `style`.
    private static func script(css: String, then: String = "") -> WKUserScript {
        let literal = Self.literal(css)
        let source = """
            (() => {
              const style = document.createElement('style');
              style.textContent = \(literal);
              const attach = () => (document.head || document.documentElement).appendChild(style);
              if (document.documentElement) {
                attach();
              } else {
                new MutationObserver((_, observer) => {
                  if (document.documentElement) { observer.disconnect(); attach(); }
                }).observe(document, { childList: true });
              }
              \(then)
            })();
            """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }
}
