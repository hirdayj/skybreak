# Skybreak browser protocol, version 1

The extension and a Skybreak app (the Mac app today; a Safari, Windows or Linux host can reuse the same
messages) exchange JSON objects. Nothing in the protocol is specific to macOS.

## Transport

- **Extension to host:** Chrome native messaging. Each message is UTF-8 JSON preceded by its length as
  a 32-bit unsigned integer in native byte order (little-endian on every current platform). The
  browser takes at most 1 MB per message from the host.
- **Host to app:** the same framing over a local channel only the user can open. On macOS that is the
  Unix socket `~/Library/Application Support/Skybreak/Browser/bridge.sock` (folder 0700, socket 0600);
  `SKYBREAK_BROWSER_SOCKET` overrides it for tests. A Windows host would use a named pipe with a user-only
  ACL, a Linux host a Unix socket under `$XDG_RUNTIME_DIR`.
- The host forwards frames unchanged in both directions. It adds two messages of its own:
  - to the app, first on every connection: `{"v":1,"event":"host","data":{"name","version","origin","browserPID","pid"}}`
    (`origin` is the `chrome-extension://<id>/` argument the browser started the host with);
  - to the extension, whenever the app connects or goes away: `{"v":1,"event":"skybreak","data":{"connected":true}}`.
- The app checks the peer (same user), takes the browser from the host's parent process, and drops a
  connection whose origin is not one of Skybreak's extension ids.

## Messages

Requests go from the app to the extension; answers come back with the same `id`.

```
{"v":1, "id":7, "method":"snapshot", "params":{"maxElements":120}}
{"v":1, "id":7, "ok":true, "result":{...}}
{"v":1, "id":7, "ok":false, "error":{"code":"sensitive_site", "message":"..."}}
```

`v` is 1. Unknown methods answer `unknown_method`; unknown fields are ignored, so either side can add
optional fields without a new version.

`evaluate`, `watch`, `realKeys`, `keys`, `drag`, `pdf`, `picture` and a `click` with `real: true` go through Chrome's debugger connection. It is made when
first needed, and Chrome shows a bar while it is there. Only a short list of its commands can be used (`lib/debug.js`). Scripts
that name cookies, storage or saved passwords are refused, and so are pages of banks and password managers.

Requests about a page act on the active tab of the browser's last focused window, or on `tabId` when
given. Element actions name an element by the `id` and `docId` of the snapshot it came from; a page that
has been replaced since answers `stale_element`. With `name?` and `context?` they also say what the owner was
shown there, and an element that is called something else by now answers `stale_element` too. An answer with
`leaving: true` means that the page is on its way out: wait for the new one before the next look.

| Method | Params | Result |
| --- | --- | --- |
| `hello` | `app`, `appVersion`, `protocol`, `sensitiveHosts?` (hosts to refuse, added to the built-in list) | `protocol`, `extension {id, version}`, `browser {name, userAgent}`, `incognitoAllowed`, `methods` |
| `state` | `tabId?` | `tab`, `window`, `page` ("ok" or the error code a page request would get) |
| `pageChange` | `tabId`, `docId`, `since {docId, seq}`, `waitMs` (0 to 500) | `changed` (page may have changed since the snapshot). The first call arms observation and returns true. No page contents. A stale document or sequence also signals a fresh read. |
| `snapshot` | `tabId?`, `maxElements` (1 to 400), `textChars?` (0 to 12000), `since? {docId, seq}` | `tab`, `window`, `zoom`, `docId`, `seq`, `url`, `title`, `readyState`, `viewport`, `elements`, `text?`, `secureRects`, `opaqueFrames`, `drawn` (half of the view is painted), `busy` (something in view says that it is still loading), `truncated`, `ms`. When `since` names the last read of the same page, only what changed: `delta: true`, `elements` (new and changed), `removed` (ids), and `text` only if it changed |
| `click` | `tabId`, `id`, `docId`, `count?` (1 or 2), `button?` ("left", "right"), `real?` (a real click through the debugger, also in another site's frame, but never in one for payments or a check whether a person is there), `leave?` (the owner said yes to losing what is typed) | `point`, `value?` (a toggle's new state), `openedTabId?`, `mutated` (false when nothing on the page changed within 400 ms of the click) |
| `type` | `tabId`, `id`, `docId`, `text`, `replace?` (default true) | `length`, `matches`, `cut: true` when the field takes no more than `length`; for a drop-down `selected`; for a checkbox `value` |
| `select` | `tabId`, `id`, `docId`, `option` (label or value, case-insensitive, prefix allowed) | `selected` |
| `focus` | `tabId`, `id`, `docId` | `focused` |
| `hover` | `tabId`, `id`, `docId` | `mutated` |
| `press` | `tabId?`, `key` (such as `enter`, `escape`, `arrowdown`), `id?` + `docId?`, `focused?` (only when the cursor is still in that field) | `submitted?` (Enter sent a form), `typed?`, `mutated?` |
| `tabs` | | `tabs`: `id`, `url`, `title`, `active`, `sensitive` (a bank or password site), and when known `idleMs` (since it was last in front), `shown` (in front in its window), `pinned`, `audible`, `muted`, `asleep`, `windowId`, `index`, `groupId`. `privateTabs`: how many private ones there are, never which |
| `visited` | `name` | `url?`: where the owner usually goes for that name, from the browser's history. One address and nothing else of the history, never one with a bank, a login or a search in it. Nothing when they don't go there often |
| `closeTabs` | `tabIds`, `sensitive?` (also bank and password sites), `leave?` | `closed` (`id`, `url`, `title`, and what is needed to bring it back), `stayed` (ids). One call to Chrome, and no waiting for the page in front |
| `openTabs` | `tabs` (`url`, and optionally `windowId`, `index`, `pinned`), `active?`, `tabId?` (as for `openTab`) | `tabIds` |
| `setTabs` | `tabIds`, `change` (`pin`, `unpin`, `mute`, `unmute`, `sleep`, `group`, `ungroup`, `newWindow`) | `tabIds` that changed |
| `readTabs` | `tabIds` (30 at most), `maxChars?` | for each tab `id`, `title`, `url`, `text`, `truncated`, or `error` |
| `unsavedTabs` | `tabIds`, `timeoutMs?` (300) | `tabIds` with text somebody typed and didn't send, `unchecked` (tabs that gave no answer in time, or can't be looked at) |
| `evaluate` | `tabId?`, `docId?` (only on that same page), `code`, `readOnly?`, `timeoutMs?` | `tabId`, and `value` (JSON), or `error`, or `changes: true` when `readOnly` was asked and the script wanted to change something. Then nothing was changed. `left: true`: it ran, and the page left before it could answer, so it must not be run again. Refused while a password or card field on the page is filled in |
| `watch` | `tabId?`, `host` (it stays there), `code` (a function that only looks), `memory?`, `sign?`, `allowed?` (ids from `ask`), `times?`, `timeoutMs` (50 to 2000), `slow?` | One stretch of a watch: `acted`, `memory`, `sign`, and `done` with `value` (JSON), `enough`, `ask` (what it wants to click or press, nothing was done yet), `moved` (another site), `taken` (rows, as a JSON list), `progress`, `error`, `trouble` (it may still work), `same` (how often it gave back what was done) |
| `outline` | `tabId?`, `maxChars?` | `text`: tags, classes and a few words, what repeats shown twice and counted. Never what is typed in a field |
| `pasteSpot` | `tabId?`, `docId?` | Where a paste would go: `editor` (stable element ID if available), `kind` (`line`, `text`, `editor` or `drawn`), `newLine` (there is text in the last line already). Puts the cursor in the biggest editor when it is nowhere |
| `paste` | `tabId?`, `docId?`, `ends` (the first and the last row) | Checks the document and the prepared editor again before using the browser’s paste command. `changed`, `rows`, `lines`, `ends` (both are there), or `unseen` when the page draws its own text |
| `copyAll` | `tabId?` | Selects all and copies, for a page that draws its own text. The app reads the clipboard |
| `letGo` | | Ends every watch and script within 300 ms, and lets go of the debugger |
| `realKeys` | `tabId?`, `text?`, `key?` | `tabId`. Keys as if from the keyboard, for the field that has the focus. Never into a password field |
| `picture` | `tabId?`, `quality?`, `maxWidth?` (1568) | `tabId`, `docId`, `image` (JPEG, base64), `width`, `height`, `viewWidth`, `viewHeight` (CSS pixels), `hidden` (how many places are black). Only the page, also of a tab that isn't in front. Password and card fields are black, and so are other sites' frames that take text or belong to a payment |
| `guide` | `tabId`, `id`, `docId`, `number`, `text`, `waitMs?` (500, 5000 at most); or `tabId` and `again` to go on waiting; or `off` | `state`: `waiting`, `clicked` (with `leaving`) or `off`. An outline, an arrow and a few words on the real thing. Only the owner's own click counts, and for a field that something was written. `stale_element` when it is gone |
| `filePart` | `file` (a made-up id), `part`, `of` (80 at most), `data` (base64, 900000 characters at most) | `have`. One file at a time, kept for a minute |
| `upload` | `tabId`, `id`, `docId`, `file`, `fileName`, `fileType?` | `mutated`. Into the file field that belongs to the element, or dropped on it. The app asks the owner first, always |
| `drag` | `tabId`, `id`, `to` (another id), `docId`, `toName?`, `toContext?` | `mutated`. With a real press and release. Both have to fit in the window |
| `reloadTab` | `tabId?`, `leave?` | `tabId`, `mutated`, `leaving` |
| `zoom` | `tabId?`, `to` (`in`, `out`, `reset`, or per cent) | `tabId`, `mutated`, `zoom` (per cent) |
| `moveTab` | `tabId?`, `to` (`left`, `right`, `first`, `last`) | `tabId`, `mutated` |
| `media` | `tabId?`, `step` (`play`, `pause`, `skip`), `seconds?` | `tabId` (another one when only that one makes a sound), `playing`, `at`, `mutated` |
| `keys` | `tabId?`, `key` (such as `cmd+shift+k`) | `tabId`. For the page, not for the browser's own shortcuts. Never in a password field |
| `pdf` | `tabId?` | `tabId`, `data` (base64), `title`. Not while a password or card number is filled in |
| `switchTab`, `closeTab` | `tabId` | `tabId` |
| `back`, `forward` | `tabId?`, `leave?` | `tabId`, `mutated` (false when there was nowhere to go) |
| `scroll` | `tabId?`, `id?` + `docId?`, or `x`/`y` (viewport CSS px), `dx`, `dy` (CSS px, positive is right/down) | `moved` |
| `inspect` | `tabId`, `id`, `docId`, `dialog?`; or `tabId` and `dialog` alone for what has the focus | `role`, `value`, `disabled`, `expanded`, `selected`, `focused`; with `dialog: true`, `dialog {text, defaultButton}` when the element is in a dialog (its text without the names of its controls, and the button Return presses) |
| `readText` | `tabId?`, `maxChars` (200 to 200000) | `text`, `truncated`, `title`, `url` |
| `waitSettled` | `tabId?`, `timeoutMs`, `quietMs?` (300), `busyMs?` (1500), `early?` (don't wait for pictures and other files) | `settled` (loaded, then no new page structure for `quietMs`, or still changing `busyMs` after load), `quiet`, `readyState`, `waitedMs`, `tabId` |
| `reload` | | none. The extension itself starts again, to load a new version |
| `navigate` | `tabId?`, `url` (http or https only) | `tabId` |
| `search` | `text`, `tabId?` | `tabId`, `reused`, `navigated`. With the search engine the owner chose, in the tab in front when it is empty. `tabId?` as for `openTab` |
| `openTab` | `url`, `tabId?`, `active?`, `reuseHost?`, `keepPathIfRoot?`, `focusWindow?`, `newWindow?` | `tabId`, `reused`, `navigated`. It comes in the window of `tabId`, the page the job is on, and without one in the window used last. `newWindow`: in a window of its own |

`type` on a `<select>` chooses the option; on a checkbox it takes "on" or "off". A click on a link with
a `target` opens it with the browser's tab API, since a page event cannot get past the pop-up blocker.

`would_lose` comes before a click on a link that leaves the page, `back`, `forward` and `reloadTab`. A link counts more than one
short line as typed text, the others anything at all. A search box never counts.

`webmcpTools` in a snapshot is what the site says it offers to agents: `name`, `description`, `parameters`. It is the site's own
text, so it is as little trusted as the rest of the page. Nothing calls these.

### Elements

```
{"id":"e12", "role":"button", "name":"Sign in", "rect":[x, y, w, h], "point":[x, y],
 "value":"...", "disabled":true, "expanded":false, "selected":true, "focused":true,
 "multiline":true, "options":["..."], "generic":true, "href":"...", "context":"...", "submits":true, "form":"search"}
```

- `role` follows ARIA: `button`, `link`, `checkbox`, `radio`, `switch`, `tab`, `menuitem`, `option`,
  `combobox`, `textbox`, `searchbox`, `slider`, `spinbutton`, `treeitem`, `gridcell`, `listbox`. A
  `<select>` has `options`. `generic` marks a control found by its pointer cursor or click handler.
- `context` is the row or card around a control, when several share a name. `submits` marks a button that
  sends a form, and `form` is `search` or `form` for a form's fields and its button. The app needs both to
  know when to ask first.
- A sign-in button can have `signIn: true`. Chrome may withhold the values until a trusted gesture.
  `autofilled: true` on that button means Chrome marked its password as autofilled. Its absence is inconclusive.
  Autofilled text inputs carry the flag in place of their value. Password fields have no element id.
  An ordinary single left click on a sign-in button requests one trusted Chrome click before sending any DOM events.
  The same frame restrictions apply as for `real: true`. Delivery of the click alone does not establish that sign-in succeeded.
- `rect` and `point` are CSS pixels of the top-level viewport, clipped to it, with same-origin frames
  offset into it. `point` is a spot inside the element that a real click would reach (it is not
  covered).
- Only visible, uncovered controls are listed. Password fields (and one-time codes, card security
  codes) are never listed and their contents are never read; their rects are in `secureRects`, for
  masking screenshots.

## Errors

| Code | Meaning | App |
| --- | --- | --- |
| `restricted_page` | not a web page, or one the browser keeps extensions off | the deep lane |
| `sensitive_site` | a bank or password manager site | say so and stop |
| `incognito` | a private window the extension may not use | the deep lane |
| `no_tab` | no window or tab | the deep lane |
| `unsupported` | needs a real click (a file picker, a native drop-down) | the deep lane |
| `bad_request`, `unknown_method` | | the deep lane |
| `timeout`, `internal` | the page may or may not have done it | the deep lane for reading. After an action, say that it is not known. Never do it a second time by itself |
| `stale_element`, `navigated` | the page changed since the snapshot | report, look again (`navigated` as the answer to a click: the click changed the page) |
| `not_visible` | covered or off screen | report |
| `disabled`, `not_editable`, `password_field` | | report |
| `would_lose` | something typed on the page would be lost. Nothing was done | ask the owner, and then send it again with `leave: true` |
| `page_asks` | the page itself is asking "Leave site?" and answers nothing until then | say so |
| `canceled` | the owner clicked "Cancel" on Chrome's own bar | stop the whole task, like "stop" |
| `not_found` | no such option (the message lists the options) | report |
