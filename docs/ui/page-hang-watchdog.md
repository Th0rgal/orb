# Page hang watchdog (Linux `--leanui-wpe` shell)

## What happened

On 10 Dec 2026 the desktop web page stopped running scripts at 12:27 and kept
spinning one CPU core until the user restarted Orb an hour later. The window kept
showing its last frame: a mission that had finished at 12:30 stayed "active" in
the sidebar, and sidebar actions that run page script (Copy ID, Settings, Archive)
did nothing. The page's own diagnostics (`orb/src/diagnostics.ts`) run on the same
thread, so they could not report it; the log just stops.

The page process's core dump showed the main thread inside one sync-WebSocket
`message` handler (`orb/src/stream.ts`), in `JSON.parse` building a `SyntaxError`.
About 95 000 leftover messages read `Unexpected identifier "wF"`: the account
helpers decoded the session token as a JWT on every call. Orb's token
(`orb-jwt-v2:<user>:<role>:<epoch>:<exp>.<hmac>`) has two parts, so the "payload"
is the binary HMAC and every call threw. `folderLabel()` runs per folder row on
each sidebar rebuild, so each sync update threw once per folder. What kept the
handler from ever returning was not identified: the dump has no JavaScript frame
names.

## Rules

1. **Decode the session token once per token.** `tokenClaims()` in
   `orb/src/tokenClaims.ts` is the only place that reads token claims. It caches
   the result per token and returns `null` for Orb's own tokens. It lives outside
   `api.ts` so tests that mock `api` keep the real decoder. Callers keep their
   fallbacks (`"default"` for folder labels, `""` for clipboard references,
   `"authenticated"` for `/btw` threads) because those are storage keys.
2. **The shell watches the page.** `lean/OrbDesktop/OrbDesktop/PageWatchdog.lean`:
   while the window is focused, the shell runs a ping script at most every 2 s
   on wakes it already has. If a ping is unanswered for 8 s, it draws a native
   notice over the web pane, "Orb stopped responding", with **Restart Orb**. The
   notice goes away if the page answers. Only an unanswered ping adds a timer
   (one check per second), so an idle window stays free. The monotonic clock
   stops during suspend, so closing the lid is not a hang.
3. **Restart relaunches the shell** with the same binary and arguments after this
   process exits. The stuck page process exits with its host. A same-URL reload
   is not enough: it is queued behind the stuck script.

## Catching the loop next time

Start Orb with `ORB_DEBUG=1` to enable WebKit's developer extras in
`orb-webview-host`. A stuck page's core dump (`coredumpctl list WPEWebProcess`)
still shows only native frames. Messages left in its heap
(`strings -n 12 <core> | grep 'JSON Parse error'`) name what was being parsed.

## Platforms

- Linux `--leanui-wpe`: watchdog and notice (this document).
- macOS shell (`macos_shell/main.swift`): no watchdog yet. WKWebView reports
  web-process termination, not hangs, so it would need the same ping.
- Android: not affected. It reads the token through `OrbSessionRefresh.kt` and
  has no per-row token decode.

When the compositor suspends repaint, the shell drops any outstanding ping
deadline and tells WPE that the page is hidden. It keeps servicing IPC. A
previously confirmed hang stays visible until a reply or page load. On resume
the shell repaints and can ping again. Keyboard focus alone never hides a tile.
