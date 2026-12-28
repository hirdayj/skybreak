# Skybreak browser extension

It lets the Skybreak app read a web page as text and use the page's own buttons, links and fields. No screenshot is needed, and your mouse pointer never moves. It works in browsers built on Chrome: Chrome, Edge, Brave, Arc, Vivaldi. Not in Safari or Firefox.

It talks only to the Skybreak app on the same Mac, through a small program inside Skybreak.app. It sends nothing anywhere else.

## Put it in the browser

In Skybreak: Settings, Web, Set up. It shows the steps:

1. Open `chrome://extensions` in the browser.
2. Turn on **Developer mode**, at the top right.
3. Drag the folder Skybreak shows you onto that page.

The toolbar button then says it is connected. A new version of Skybreak updates the extension by itself.

Private windows are left alone unless you allow the extension there.

## How it works

```text
extension  <- messages from the browser ->  skybreak-browser-host  <- a socket only you can open ->  Skybreak.app
```

- `extension/background.js` answers the app's requests about tabs and pages.
- `extension/content.js` goes into a page the first time the app asks about it. It lists the controls you can see, and acts on them by id, never by position.
- `extension/more.js` and `extension/lib/more.js` hold what is only asked for now and then: showing how, files, pictures, drags, videos and PDFs. They are loaded when first needed. `extension/typed.js` looks for typed text that would be lost.
- `extension/lib/visited.js` finds where you usually go. When you say "open Slack", it looks in the browser's history, the way the address bar does, and gives the app one address. Nothing else of your history leaves the browser, and no model ever sees it.
- `skybreak-browser-host` is started by the browser and passes messages on unchanged (`Sources/SkybreakBrowser`).
- At every launch the app puts the extension in `~/Library/Application Support/Skybreak/Browser extension`, and a small file named `app.skybreak.browser.json` in each browser's `NativeMessagingHosts` folder, so the browser knows where the program is. Only this extension's id may use it: don't change `key` in `manifest.json`.

The messages are in [PROTOCOL.md](PROTOCOL.md).

## What it never does

- Read, list or fill password, one-time code and card fields.
- Read or act on bank and password manager sites (`extension/lib/sites.js`).
- Work on the browser's own pages, where extensions aren't allowed.
- Click with a real click in a payment frame or a check whether you are a person.
- Show password and card fields, or other sites' frames that take text, in a picture.
- Leave a page with typed text on it, unless you said yes.

## Tests

On any computer with Node, and Playwright's Chromium for the second:

```bash
node --test browser-extension/test/unit/*.test.mjs
```

```bash
node --test browser-extension/test/e2e/extension.test.mjs
```

The other files in `test/e2e` run the same way, one at a time.

On a Mac, after a build, the whole way from the app's code to a real page:

```bash
node browser-extension/test/e2e/mac.mjs .build/release
```

From [Benson](https://github.com/kenveroworks/benson) by Kenvero (MIT, see [LICENSE](LICENSE)), changed for Skybreak.
