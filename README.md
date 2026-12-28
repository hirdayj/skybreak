<p align="center"><img src="assets/header.png" alt="Skybreak. Break the sound barrier." width="100%"></p>

<p align="center">
  <img src="https://img.shields.io/badge/status-early%20development-d59277" alt="Status: early development">
  <img src="https://img.shields.io/badge/macOS-14%2B-2b2320?logo=apple&logoColor=white" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-only-2b2320" alt="Apple silicon only">
  <img src="https://img.shields.io/badge/Chrome-extension-5479bd?logo=googlechrome&logoColor=white" alt="Works in Chrome through an extension">
</p>

<h3 align="center">The alternative to Skydive.</h3>

<p align="center">A voice agent for your Mac, wired straight into Chrome.</p>

<p align="center"><img src="assets/demo.webp" width="100%" alt="Design preview: a request is spoken, and Skybreak opens an invoice and writes the reply on a made-up mail page."></p>

<p align="center"><sub>Design preview with made-up mail.</sub></p>

## Why Skybreak

Your day happens in Chrome. Screenshot agents look at pixels. Skybreak reads the page itself, as a live stream of text.

| Direct to Chrome | |
|---|---|
| Read a page | **5 ms** |
| Click | **13 ms** |
| Close 20 tabs | **184 ms** |

<sub>One run on a GitHub Mac with real Chromium and made-up pages, December 24, 2026. Without the time a model takes to think.</sub>

- **Always listening.** Correct it, add to it or stop it mid-task.
- **Your pointer stays yours.** It has its own cursor.
- **The whole Mac.** Chrome first, every other app too.
- **Your models.** Use the subscription or API key you already have.
- **Private voice.** Speech is turned into text on your Mac.

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
  <img src="assets/how-it-works-light.svg" width="100%" alt="Voice goes to the router. The router picks one of three lanes: instant, page or deep. Then comes approval. The listener feeds into all three.">
</picture>

<table>
  <tr><td><b>Instant</b></td><td>Tabs, apps, scrolling, search</td></tr>
  <tr><td><b>Page</b></td><td>Chrome, read as text</td></tr>
  <tr><td><b>Deep</b></td><td>Any app, from a screenshot</td></tr>
  <tr><td><b>Listener</b></td><td>Live corrections during a task</td></tr>
  <tr><td><b>Approval</b></td><td>Send, delete, pay, publish</td></tr>
</table>

## Voice

On-device.

| Model | Languages | Size |
|---|---|---|
| Cohere Transcribe 2 Nano | 14 | 503 MB |
| NVIDIA Parakeet v3 | 25 | 524 MB |
| Whisper Large v3 Turbo | 99 | 591 MB |
| Moonshine Small | English | 189 MB |

## Models

**Sign in:** Claude, ChatGPT, OpenCode, Cursor, Devin, Antigravity

**API key:** Claude, OpenAI, Gemini, OpenRouter, OpenCode Go

## Get it

No download yet. The first version will be here, under Releases. It needs a Mac with Apple silicon and macOS 14 or later.

## Shortcuts

| Keys | |
|---|---|
| <kbd>⌃</kbd> <kbd>Space</kbd> | Talk |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>J</kbd> | Type |
| <kbd>esc</kbd> | Stop |

## License

Copyright (c) 2026 Hirday Josan. Skybreak is under the [GNU AGPL, version 3](LICENSE): you may use, change and share it, and if you give out or run your own version for others, you publish its code under the same license. The code comes here with the first version. Parts by others have [licenses of their own](THIRD_PARTY.md). To suggest a change, see [CONTRIBUTING.md](CONTRIBUTING.md).
