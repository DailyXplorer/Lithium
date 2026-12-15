<p align="center"><img src="Support/AppIcon.png" width="128" height="128" alt="Lithium's icon"></p>

# Lithium

[![CI](https://github.com/DailyXplorer/Lithium/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/DailyXplorer/Lithium/actions/workflows/ci.yml)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
![macOS 15.4 or later](https://img.shields.io/badge/macOS-15.4%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)

A light, native macOS browser built on the system's WebKit (SwiftUI + WKWebView), no Chromium. Arc-style layout: navigation, address bar, pinned sites as tiles and tabs in a sidebar. Privacy first, with uBlock Origin's filter lists built in.

![Lithium's window: favorites, a folder of tabs and a music player in the sidebar, an article in the page](docs/images/window-light.jpg)

| Appearance in dark mode | Two tabs side by side | The reader |
|---|---|---|
| ![Lithium's appearance settings and sidebar in dark mode](docs/images/window-dark.jpg) | ![An essay and its documentation side by side in one window](docs/images/split-view.jpg) | ![The essay in the reader: its text alone](docs/images/reader.jpg) |

These pictures are generated, not taken from anyone's browsing. `ShowcaseShots` draws Lithium's real window off screen, in an empty profile, and loads real sites in it. The sites, their logos and what they show belong to their owners.

## Download

[**Download Lithium for Mac**](https://github.com/DailyXplorer/Lithium/releases/latest/download/Lithium.dmg) (Apple silicon, macOS 15.4 or later), then:

1. Open `Lithium.dmg` and drag Lithium to Applications.
2. Open Lithium. The first time, macOS says it could not verify the app: Lithium is signed, but not notarized by Apple, which takes a paid developer account. Open **System Settings › Privacy & Security**, scroll down to Security, and click **Open Anyway**.

Lithium checks GitHub for updates once a day. It downloads the new version, verifies its signature with Lithium's release key, and installs it when you quit. If the replacement fails, Lithium keeps the previous copy (`Model/Updater.swift`). In Settings › About Lithium, you can check for updates, turn off daily checks, or choose **Relaunch now** once an update is ready. A copy you built yourself has no updater and never asks.

## Build and run

Building needs a Mac with Xcode 27 (Swift 6.4); [CONTRIBUTING.md](CONTRIBUTING.md#prerequisites) lists the rest.

```sh
./scripts/build-app.sh --run        # builds .build/Lithium.app and opens it
./scripts/build-app.sh --install    # installs it in /Applications
./scripts/test                      # unit and end-to-end tests
./scripts/test --filter BrowserTests   # one suite
```

`scripts/test` runs the tests one at a time, in a throwaway home folder (the suites running a whole Browser only run in one), and stops them if they still run after 20 minutes (`LITHIUM_TEST_MINUTES`). Run side by side, as plain `swift test` does, the Browser suites share settings and break each other. A page a test waits for that fails or never loads fails the test after 30 seconds (`Tests/LithiumTests/Support/PageLoad.swift`) instead of waiting forever.

### Running tests

While iterating, run `scripts/test-fast` (same arguments, plus `--jobs N` and `--list-shards`). It runs the suites in about six processes side by side, each with its own home, temporary folder and settings, so the full run takes about as long as its longest suite (about 75 seconds instead of 5 minutes). Suites that play audio or video share one shard and run one after another. It prints one line per shard, the failed tests with the path of their shard's log, and the usual `Test run with … tests` summary. Before a merge, run `scripts/test`: it stays the reference.

To measure memory and CPU with many tabs, run `LITHIUM_TAB_PROBE=40 ./scripts/test --jobs 1 --filter ManyTabsProbe`. It opens local pages off screen, switches tabs, puts the background tabs to sleep and checks that one wakes up. Each `TABS` row gives the phase, open and awake tab counts, sample number, then three groups of measurements for the test host, page processes and identified helpers. Each group reports the process count, physical footprint in bytes and CPU as a percentage of one core. Shared processes count once.

For 2 to 20 public pages, run `LITHIUM_LIVE_TESTS=1 LITHIUM_TAB_PROBE=5 ./scripts/test --jobs 1 --filter ManyTabsProbe/liveSites`. This uses a temporary private session, opens Gmail's sign-in page and plays a muted YouTube video. It declines optional cookies when it recognizes the prompt. It checks playback, pause, tab switching and sleep. Network conditions, video resolution, site changes and other work on the Mac affect the results. The probe stops under memory or thermal pressure.

On the first build, `scripts/update-filters.py` downloads the filter lists and converts them (into `Sources/Lithium/Resources/Filters`, not versioned). Run it again to refresh the lists, then rebuild.

`.build` is a symlink to a folder of `~/Library/Caches/Lithium/builds` named after the checkout: iCloud-synced folders tag build products with extended attributes that break code signing, and two checkouts sharing one folder would test or ship each other's build.

## Protections

- **Site permissions.** Camera, microphone, location and download decisions apply to the exact scheme, host and port. After updating from 0.2, sites with an old host-only grant ask again. Existing blocks stay in place.
- **Network and cosmetic blocking.** uBlock Origin (filters, privacy, badware, quick-fixes, unbreak, resource-abuse), EasyList, EasyPrivacy, Peter Lowe and URLhaus, compiled into native WebKit content rules by AdGuard's converter.
- **Advanced uBO rules.** Scriptlets (anti-adblock defusers, YouTube ad removal, …), procedural cosmetics like `:has()`, and CSS injection. AdGuard's filter engine picks the rules for each page and Lithium injects them at document start, before any page script. uBO's `+js()` filters run uBlock Origin's own scriptlets with uBO's own argument parser (`Privacy/UBOScriptlets.swift`), as they would in uBO: AdGuard's look-alikes take different arguments and lack the newest ones, which YouTube's ads are fought with. `node scripts/update-ubo-scriptlets.mjs [tag]` refreshes them from a uBO release.
- **Fingerprinting protection.** WebKit's own Advanced Fingerprinting Protection (engine-level canvas noise, window-sized `screen`, link decoration filtering), plus Brave-style farbling (`Resources/Scripts/farbling.js`): deterministic noise per site and session on canvas, OffscreenCanvas, WebGL `readPixels`, audio and `hardwareConcurrency`, a reduced voice list, and the same protection for same-origin iframes. Invisible to `toString` checks.
- **Filter lists update daily** in the background (Settings, Privacy & Security, Update now to force it).
- **Also.** Tracking parameters stripped from URLs, fraudulent-site warnings, HTTPS upgrades for known hosts, popups blocked unless user-initiated.
- Site Protections in the ⋯ menu, the lock in the address bar, or ⇧⌘P turns protections off for a single site.

`Tests/Manual/protections.html` checks blocking and fingerprinting live: open it in Lithium through a `file://` URL.

## Files

Lithium shows up in Finder's Open With menu for Markdown and PDF files, without taking over as their default app.

- **Markdown** (`.md`, `.markdown`, …) renders as a formatted document, locally or when a server sends it as plain text. Rendering happens in the page after the file loads (`Model/MarkdownReader.swift`, `Resources/Scripts/markdown-reader.js`, parsed by the bundled [marked](https://github.com/markedjs/marked)), so the address, reload and history stay the file's own. HTML inside the file displays, but a content security policy stops it from running scripts.
- **PDF** files, local or from the web, open in Lithium's own viewer (`Model/PDFReader.swift`, `Views/PDFReaderView.swift`): page thumbnails or the outline on the side, a page field, zoom and fit to width or page, rotation, a two-page view, find (⌘F), print (⌘P), download (it saves the bytes the page received, so an expired link still works), and Open in Preview for signing or annotating. WebKit still loads the file, so the address, reload and history stay the file's own; Lithium reads the bytes WebKit received and draws the document with PDFKit over WebKit's viewer. That relies on two private WebKit calls (`_isDisplayingPDF`, `_getMainResourceDataWithCompletionHandler:`); without them, WebKit's viewer shows instead.
- **Reader** (⇧⌘R, or the button in the address bar on pages that look like articles) shows a page's article alone, with its text size, colors (light, sepia, dark or the system's) and font (`Model/ReaderMode.swift`, `Resources/Scripts/reader.js`). The article is found by the bundled [Readability](https://github.com/mozilla/readability), Firefox's reader, working on a copy of the page. It takes the page's place in the same web view and is rebuilt from new elements, so no page script comes along; find, zoom, print, translation and summaries work on what is read. The page waits behind it, hidden, with its styles off and its videos paused. Esc, a link or another page leaves it, and the page comes back as it was, without a reload. `LITHIUM_LIVE_READER=1 scripts/test --filter ReaderLiveTests` checks this on forty real articles (`Tests/LithiumTests/ReaderLiveTests.swift`). Nothing runs in pages until the reader is used, but for the button's check, once per page shown, which Settings can turn off.
- **Page translation** (the button in the address bar on pages in none of your languages, the ⋯ menu, View › Translate Page, or "translate" in the address bar) translates the whole page in place, on this Mac, with Apple's Translation (`Model/PageTranslator.swift`, `Resources/Scripts/page-translate.js`). Text, `alt`, `title` and `placeholder` are translated as they scroll into view, and what the page adds while translated follows; code, fields, editable text, `translate="no"` and `.notranslate` keep theirs. Show Original puts back the page's own text. A language not yet on the Mac is downloaded first, after macOS asks. The button offers "Always translate" for the language and "Never translate this site"; private tabs keep these choices in memory only. Safari's own page translation is private to Safari, so Lithium does its own. Nothing runs in pages until translation is used, but for a one-shot language check per page shown, which Settings can turn off.

A local file gets read access to its own folder, so relative images and links to neighbouring files work.

## Appearance

Settings, History and the agent log share one evenly spaced navigation list. In narrow windows it shows icons only. In short windows you can scroll to reach every section.

Lithium adapts [Astryx Neutral](https://astryx.atmeta.com/themes) to SwiftUI, AppKit, and its internal pages. It bundles variable Libre Franklin for headings, Hubot Sans for text, and Phosphor icons. The sidebar follows the light or dark appearance of macOS. In **Settings › Appearance**, choose a color or select the split black and white swatch to follow macOS again. A space with its own color keeps it.

Select a different **Interface** font to use it for both headings and text. Select **Hubot Sans** to restore the default pair. Websites follow a custom interface font unless you set a separate **Website font**.

Press **⌘B** to hide the sidebar. Rest the pointer on the left edge to bring it back temporarily. Move back onto the page and it closes on its own. Adjust the delay and how far you need to move in **Settings › Appearance › Reveal sensitivity**.

## Website fonts

To restore a site's own font, choose **Use This Site’s Font** in the sidebar's three-dot menu or turn it on under the address bar's lock. Open pages on that site change without a reload. Choose it again to use your preferred font. Private tabs keep the choice only for that private session.

Websites use DM Sans by default. You can turn off the override in **Settings › Appearance**. Elements whose own font is an icon font (Font Awesome, Material Symbols, Glyphicons, or any font drawing Private Use Area glyphs), a monospace font or a math font keep it, along with everything inside them. `Resources/Scripts/page-font.js` finds them by briefly lifting the override on new content and reading the font the site chose, before it paints. The first pass covers everything the page has parsed so far. Lithium watches for changes from that pass on. Websites get the bundled TTF to avoid decompressing it on each load. The reader and Markdown documents use the smaller WOFF2 made by `scripts/make-web-font.py`.

## Sleeping tabs

A background tab left alone for 10 minutes releases its page, unless it is playing sound or was a few minutes ago (so a pause between tracks doesn't count), using the camera or microphone, sharing the screen, or loading. A sleeping tab waits until it wakes to create its next WebKit view and configuration. It wakes when selected, on the same page with its back and forward history (WebKit's `interactionState`, which also brings back the scroll position when the page allows). Like any Back, the page may come from WebKit's cache rather than the network (⌘R fetches it again), and showing again a form's result WebKit no longer has asks before sending the form a second time, as Safari does (on Back and Reload too); a tab out of sight never sends one by itself, and a tab waking on one shows its address instead. A history with local files, `blob:` pages or Lithium's own pages in it isn't kept, nor is one whose tab shows a PDF: the tab loads its page afresh. In Low Power Mode or when the Mac runs hot, tabs sleep after 5 minutes (`defaults write app.lithium.browser tabIdleSeconds N` sets your own delay, which Low Power Mode leaves alone). For as long as macOS reports memory short, tabs idle for 5 minutes (or your own delay, if shorter) sleep, and every background tab that can when memory is critical, whatever the delay. A popup window with a size or position (a sign-in or payment window, say) and the page that opened it stay awake while both are open, so they can still talk to each other, unless memory is critical.

## Start page

A new tab (⌘T) shows a start page with nothing on it but a background, and the keyboard in the address bar, where the suggestions are. No tab opens until you go somewhere, so empty tabs never pile up. The background is Lithium's gradient, a color, a gradient between two colors, a picture (Lithium keeps its own copy) or the Mac's wallpaper, picked in Settings › Appearance. Lithium draws the page itself (`Views/StartPageView.swift`): nothing loads from the web, and no page script can take the keyboard. When the wallpaper or the picture can't be read as an image, the gradient shows instead.

## Mini player

The sidebar shows the current track while it plays, even in a background tab. Pause it and switch tabs, and the card disappears. Return to the tab and you can resume it there. Both sides of a split count as visible. An embedded video keeps the controls when another track on the same page updates its progress. When the video stops, the controls return to the track still playing (`Model/NowPlaying.swift`, `Resources/Scripts/now-playing.js`).

Leave a tab while its video plays with sound, and the video goes on playing in a small player in the page's bottom right corner, like Arc's. Coming back to the tab puts it back in the page. A muted video (an autoplaying loop, a preview) stays where it is. Pop Out Video in the page menu (⌥⌘P) does it for the tab in front, whose page then says where its video went. The player takes the tab's own web view, and `Resources/Scripts/video-popout.js` puts the video in the top layer (a manual popover) filling it, and puts it back there if the page moves its player (YouTube does when its window narrows): the site's own player keeps running, nothing is reloaded, and the page is left as it was when the video comes back. Hovering shows play and pause, 10 seconds back or forward, the time bar, sound, back to the tab and close (which pauses the video); a double click also goes back to the tab. The player stays wherever it is dropped, and keeps its distance from the nearest corner when the window changes size; its edges facing the page resize it, keeping the video's shape. It remembers its place and size. A tab whose video plays in it never sleeps.

## Screenshots

The camera button at the bottom of the sidebar captures Lithium's window, the way Arc's Portrait Mode did. Click anywhere to take the whole window, or drag to take an area. For the whole window, the preview shows it with or without the sidebar (closed by default), and sets it on the Mac's wallpaper, a solid color or nothing at all, with an optional "Made with Lithium" badge, then copies it or saves a PNG. Before that, you can draw on it: pen (P), highlighter (H), arrows (A), rectangles (R) and ellipses (O), in a choice of colors (the highlighter is always fluorescent yellow), with undo (⌘Z) and redo (⇧⌘Z). Shift draws lines and arrows at 45° steps, squares and circles. Arrows, rectangles and ellipses stay editable: grab one to move it, drag its corners to resize it, drag an arrow's middle to curve it, and ⌫ deletes it. Highlights darken what they cover like a marker, so text under them stays readable, and look the same once the mouse is let go: they are blended in Display P3, like the screen shows them while drawing. Marks are drawn as thick on the screenshot as they look in the preview, and stay on the screenshot when its background or sidebar changes (`Model/CaptureAnnotations.swift`). Lithium captures its own window through ScreenCaptureKit's current-process content (`Model/ScreenCapture.swift`), so it needs no Screen Recording permission.

## Max

Optional intelligence features, toggled one by one in Settings › Max.

- **Tidy tab titles.** Long page titles become short tab names ("WebKit project" for GitHub's full repository description). Rules strip notification counters and the site's name first, instantly and without any model (`Max/TitleCleaner.swift`). Titles still longer than a sidebar row (22 characters) go to Apple's on-device model through the Foundation Models framework (`Max/ModelTitles.swift`): one request at a time, a fresh session each, greedy decoding, in the title's own language, about half a second on an M4 Pro. Answers are validated before use (one line, 40 characters at most, no links, at least one word shared with the page's title) so a title written to steer the model can't. Names are cached per site and title; names you give tabs always win, and the original title shows on hover. Needs macOS 26 with Apple Intelligence for the model part; FoundationModels is weak-linked, so Lithium still runs on macOS 15.4 with rule-based tidying.

- **Summarize pages.** The sparkle button at the bottom of the sidebar sums up the page in one sentence and a few key points, written in your language (or the one picked in Settings › Max). With 30 words or more selected, it summarizes only the selection. Nothing runs until you click. The text comes from the page's article or main content, without menus, sidebars and footers (`Resources/Scripts/page-text.js`). Text longer than one request (about 21,000 characters on macOS 27, 8,700 on macOS 26) is summarized part by part, then the notes are merged (`Max/ModelSummaries.swift`). The model serves one request at a time, so it takes about 0.55 s per 1,000 characters on an M4 Pro: a long Wikipedia article (88,000 characters) takes about a minute. Pages are read up to 200,000 characters. A summary keeps running when its popover closes, and stays with the tab until it leaves the page. It uses the permissive guardrails Apple provides for transforming text, so news about sensitive subjects still gets summarized. Lines with a link are dropped from answers, so a page can't slip one in.

`LITHIUM_MODEL_TESTS=1 swift test` also runs the real model on sample titles and pages.

## Extensions

Extensions from the Chrome Web Store install with the store's own Add to Chrome button, and run on WebKit's own extension support (`WKWebExtension`, macOS 15.4 and later), without Chrome. On the store, Lithium presents itself as Chrome 141 and gives the page the `chrome.webstorePrivate` and `chrome.management` calls its button uses (`Resources/Scripts/webstore.js`, answered by `WebstoreBridge` in `Model/ChromeWebStore.swift`). A click asks first, in Lithium's own dialog, listing what the extension can do in Chrome's words. The package then comes from Google's update server, and must be the extension the store named (the id in the CRX3 header has to match). Lithium does not check the package's signatures: the download comes straight from Google over HTTPS. Lithium keeps its ZIP archive in `~/Library/Application Support/Lithium/Extensions`, with an unpacked copy it loads at launch (`Model/Extensions.swift`), since WebKit would unpack the archive again at every launch.

The puzzle-piece button at the bottom of the sidebar lists extensions, their badges and shortcuts to their options. Popup links open in tabs. Settings › Extensions shows load errors and lets you turn an extension off or remove it with its data. Extensions can work with tabs, open windows, add context menu items and handle keyboard shortcuts. Lithium remembers permanent optional permissions across launches while the extension still requests them. A temporary grant expires by the end of the session. Extensions cannot open private windows. Some Chrome APIs are unavailable in WebKit. Compatibility scripts help background scripts, popups and options pages load when those APIs are missing.

An extension can check for a companion app when you open its options. If the app is unregistered, Lithium disconnects the port so the extension can handle its absence. Features that depend on the app still need it. Invalid registrations and access denials still appear in Settings › Extensions.

For session rules that block or redirect requests, Lithium can split simple alternatives such as `(?:news|blog)` into up to 16 WebKit rules. The extension sees and removes them as one rule. WebKit still checks each pattern and reports unsupported expressions.

`LITHIUM_LIVE_TESTS=1 CFFIXED_USER_HOME=$(mktemp -d) swift test --filter BrowserTests/addsAnExtension` adds SponsorBlock from the real store, through its button and Lithium's dialog, and watches it skip a sponsor on YouTube.

## Passwords

Lithium encrypts its password vault and session cookies with separate keys in the login Keychain. Releases use a self-signed certificate without an Apple team ID. After an update, macOS can ask for access to each key again, even if you chose **Always Allow**. **Ask for Touch ID** in Settings › Passwords controls filling, showing, and copying passwords. It cannot change Keychain access.

Lithium can't fill or save passwords in Apple's Passwords app. Safari does it through WebKit hooks only Safari has, and other browsers through Apple's iCloud Passwords extension, whose helper app macOS 15.5 and later start only for the browsers Apple lists by team ID. Passkeys for any site take the `com.apple.developer.web-browser.public-key-credential` entitlement, which Apple grants to a developer team; Lithium's local signature has none. So Lithium hands off to the app (`Model/Passwords.swift`): Open Passwords in an editable field's menu, after Force Paste, and in Settings › Passwords. Adding iCloud Passwords from the store says why it can't work and offers the app instead. Password manager extensions such as 1Password fill and save as they do in Chrome.

## Connecting agents (lithium-mcp)

With Settings › Agents › Allow agents on, MCP clients on this Mac can use Lithium (`docs/design/agent-mcp.md`). Clients that start a command connect through `lithium-mcp`, a small bridge inside the app (`Sources/LithiumMCP`, Foundation only):

```sh
claude mcp add lithium -- /Applications/Lithium.app/Contents/MacOS/lithium-mcp
codex mcp add lithium -- /Applications/Lithium.app/Contents/MacOS/lithium-mcp
```

Other clients take `{ "mcpServers": { "lithium": { "command": "/Applications/Lithium.app/Contents/MacOS/lithium-mcp" } } }`. Settings › Agents shows all three with Copy buttons and the path of the app they're in. None of them holds the token.

- **What it does.** It reads newline-delimited JSON-RPC on stdin, posts each message to Lithium's Streamable HTTP endpoint on `127.0.0.1` with the bearer token, and writes each answer as one line on stdout. stdout carries the protocol only; its diagnostics go to stderr and never show the token.
- **Discovery.** It reads `~/Library/Application Support/Lithium/Agent/endpoint.json` (0600) each time it connects, and again when Lithium refuses it, so a relaunch, a new port or Reset Token needs no change in the client. It won't use a file other accounts can read, or one pointing anywhere but this Mac.
- **Lithium closed.** When the file names a Lithium that quit, the bridge opens it with `open -g -j`: not brought to the front, launched hidden, so nothing shows over your work. It waits up to 10 seconds for Lithium's server. With agent access off (no file), the client gets "Agent access is off. Turn it on in Lithium › Settings › Agents."
- **Reconnecting.** The client keeps its session. When Lithium's ends (relaunch, Reset Token, Stop then Allow Again), the bridge sends the client's own `initialize` and `notifications/initialized` again, then the request. What Lithium kept for the old session (snapshot baselines, site grants) starts over; after a relaunch, tab ids do too. A call cut short because Lithium quit answers an error saying it may or may not have run, and is never sent twice.
- **No prompts.** Lithium never asks you to allow an agent's action: payments, password fields, downloads, uploads and local files go through like any other, and what is sensitive is the agent's to raise with you in its own conversation. The robot at the bottom of the sidebar, the agent log and Stop Agent (⌃⌘.) are how you see and end what an agent does. Password, card and cookie values stay hidden from agents (`docs/design/agent-mcp.md`, section 13).
- **Page scripts.** Settings › Agents › Let agents run scripts in pages (off by default) adds `evaluate`, Playwright's `browser_evaluate` for Lithium, in any tab and without asking. Lithium never runs one on its own, local-file or payment pages, nor while a password or card field holds a value, and scrubs password, card and cookie values out of what scripts return (`docs/design/agent-mcp.md`, sections 6.9 and 7.5, with the limits).
- **HTTP clients** can skip the bridge: `claude mcp add --transport http lithium http://127.0.0.1:<port>/mcp --header "Authorization: Bearer <token>"`, with the address from Settings and the token from the endpoint file. That puts the token in the client's settings, and turning access off and on retires it.

`scripts/build-app.sh` copies the bridge into `Contents/MacOS` and signs it with the same identity as the app. `AgentBridgeTests` runs the built bridge against a test server, with `LITHIUM_MCP_ENDPOINT` naming a temporary endpoint file and `LITHIUM_MCP_OPEN` a stub in place of `open`, so tests never start an app.

## Settings and internal pages

Settings (`lithium://settings`, ⌘,) and History (`lithium://history`, ⌘Y) are web pages, served from `Resources/Pages`. Websites cannot open `lithium://` pages or load their files, and the page's bridge to the app (`InternalBridge`) only exists while a tab shows one. History loads older visits in batches, including visits with the same timestamp. If a deletion fails, History shows the error and keeps the entries visible.

## Shortcuts

⌘T new tab · ⌘W close tab · ⇧⌘T reopen closed tab · ⌘L address bar · ⌘B sidebar · ⌘D pin · ⌘1…9 go to item · ⌃Tab recent tabs (hold ⌃ to go further back) · ⌥⌘→ / ⌥⌘← next and previous tab · ⌘[ / ⌘] back and forward · ⌘R reload · ⌘F find · ⌘P print · ⌘G / ⇧⌘G next and previous match · ⌘Y history · ⇧⌘C copy link · ⇧⌘V paste without formatting (⌥⇧⌘V too) · ⇧⌘S summarize page · ⇧⌘P protections on or off for the site · ⌥⌘P pop out the video · ⌘, settings

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to open a pull request, the code style, tests and how to report a bug.

## License

GPL-3.0 (see `LICENSE`). Lithium bundles GPL-3.0 components: AdGuard SafariConverterLib, Scriptlets and ExtendedCss, and uBlock Origin's filter lists and scriptlets. It also bundles [marked](https://github.com/markedjs/marked) (MIT) and Mozilla's [Readability](https://github.com/mozilla/readability) (Apache-2.0, at the end of `reader.js`). Icons are [Phosphor](https://phosphoricons.com) (MIT). Hubot Sans, Libre Franklin, and DM Sans use the SIL Open Font License. [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) lists each component with its version and its license text.
