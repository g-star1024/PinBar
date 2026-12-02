# Debug: network-editor-failures

- Project root: `/Users/huluobo/WorkBuddy/MenubarX/PinBar`
- Evidence directory: `/tmp/pinbar-debug-network-editor-failures`
- Log: `/tmp/pinbar-debug-network-editor-failures/trae-debug-log-network-editor-failures.ndjson`
- Environment: `/tmp/pinbar-debug-network-editor-failures/network-editor-failures.env`
- Status: fixed; targeted runtime regression and Release verification completed

## Static findings

| ID | Finding | Resolution |
| --- | --- | --- |
| H1 | Address input needed explicit URL/search normalization and failed navigations needed to retain the submitted address. | Keep HTTP/HTTPS, local file, bare-domain and search handling explicit; preserve failed request state for retry. |
| H2 | Rendering an error document could lose the failed URL if `about:blank` were treated as a successful navigation. | Keep the failed URL separately, ignore internal error-document completion, and reload the original request on retry. |
| H3 | The resize overlay needed an explicit toolbar exclusion so it could not intercept toolbar clicks. | Exclude the toolbar from resize hit-testing; keep resize handling active only on panel edges. |
| H4 | The script editor needed explicit window fronting and app activation. | `showEditor()` now shows the window, makes it key, orders it front, and activates PinBar. |
| H5 | WebView and helper URL sessions did not share an explicit app-level proxy policy. | Default to macOS system proxy settings, optionally override only inside PinBar, and apply one policy to WebView, scripts, favicons, ad rules and update checks. |
| H6 | Switching tabs while the address field was editing skipped visible URL synchronization. Shift-modified shortcuts could also arrive as uppercase letters. | End editing before tab switching/closing, immediately sync the target URL, and match shortcut keys case-insensitively. |

## Pre-fix runtime evidence

- The current macOS environment used FlClash at `127.0.0.1:7890` for HTTP, HTTPS and SOCKS.
- `curl -I --max-time 15 -x http://127.0.0.1:7890 https://www.google.com` returned a successful CONNECT and HTTP/2 200.
- `curl -I --max-time 15 --noproxy '*' https://www.google.com` failed with `SSL_ERROR_SYSCALL` in the same environment.
- The old PinBar instance recorded `NSURLErrorDomain -1001` for a Google search.
- After `⌘N` with the address field focused, the saved session contained two tabs with active index 1 and the WebView showed `https://www.google.com/`, but the address field still showed `https://www.google.com/search?q=PinBar`.
- `⇧⌘W` did not close the current tab before shortcut normalization was fixed.

These results establish this machine's proxy-vs-direct behavior and the old app's failures; they do not claim that every WKWebView on every macOS setup bypasses system proxies.

## Post-fix runtime verification

### Network

- Google home and a real `PinBar` Google search loaded in the app, including search results and GitHub links.
- `http://127.0.0.1:8899/` loaded the local directory listing; the local HTTP server logged two `GET / HTTP/1.1 200` requests, verifying the loopback exception.
- Custom HTTP proxy `127.0.0.1:7890` was applied only to PinBar; Google then loaded successfully. Toggling it off restored system-proxy mode and `pinbar.proxyEnabled = 0`.
- The script editor's “全部更新” changed from “更新中…” to “所有脚本均已是最新”.
- “检查更新” returned “当前已是最新版本！” for `v0.3.0` through the unified URL session policy.
- Proxy failure failover is disabled so a failed configured proxy does not silently become a direct connection.

### Controls and scripts

- Back, forward, reload, detach/reattach, upward-opening menus and automatic-refresh selection were exercised in the UI.
- The script editor opened successfully. GreasyFork page URL and OpenUserJS direct `.user.js` installation succeeded; the three existing scripts remain in `scripts.json`.
- Device selection, pinning/unpinning, search-engine switching, hover expansion, rounded-icon, default window-size and privacy/ad-blocking switches were exercised and restored.
- A full restart restored the saved Google search URL and title instead of `about:blank`.
- After the tab fix, `⌘N` with the address field focused opened Google and immediately displayed `https://www.google.com/`; `⇧⌘W` closed it and restored the original single search tab with the matching address.
- Final preferences show one saved tab at active index 0, custom proxy off, pinning off, iPhone 14 Pro Max device mode, and `430 × 932` panel size.
- The menu-bar pushpin is a template image; the dark menu bar renders it white, while macOS can automatically tint it dark on a light menu bar. Visual evidence: `/tmp/pinbar-template-icon-closeup.png`.

## Release verification

- Release build command completed with exit code 0 using `ONLY_ACTIVE_ARCH=NO ARCHS='arm64 x86_64'`.
- `lipo -info` reported `x86_64 arm64`.
- `codesign --verify --deep --strict build/Build/Products/Release/PinBar.app` completed with exit code 0.
- Bundle identifier is `com.pinbar.app`; signature is Ad Hoc (`Signature=adhoc`, no team identifier).
- The follow-up v0.3.1 package is built by GitHub Actions; see the corresponding workflow run and GitHub Release for its online build result.

## Not covered by runtime acceptance

- PAC parsing/selection and live macOS system-proxy changes while PinBar is running.
- Custom SOCKS5 proxy runtime behavior.
- A forced fresh ad-block rule download; the existing rules were still inside their seven-day refresh interval.
- A guaranteed uncached favicon fetch; cached icon hits do not prove network access.
- Full media/permission scenarios for picture-in-picture, mute and site permissions.
- UserScript Zone installation: its `/go/` endpoint returned a human-verification page rather than UserScript source, so it is not marked as passed and no bypass was attempted.
- Website-data deletion was not executed.

Temporary debug event transport, `debug-point` instrumentation and `PB_DEBUG_*` launch branches were removed after verification.
