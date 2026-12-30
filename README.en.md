<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/app-icon-light.png">
    <img src="assets/logo/app-icon-light.png" width="128" alt="Naiwa">
  </picture>
</p>

<h1 align="center">Naiwa 奶蛙</h1>

<p align="center">
  A personal agent that lives on your own Mac.<br>Leave an old MacBook or a Mac mini running, and put it to work from your iPhone.
</p>

<p align="center"><a href="README.md">中文</a> · <b>English</b></p>

<table>
  <tr>
    <td align="center" width="20%"><img src="assets/screenshots/en/chat.png" alt="Chat"><br><sub><b>Chat</b><br>Quick answers now, long jobs become tasks</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/en/space.png" alt="A finished space"><br><sub><b>Small apps</b><br>Made from one sentence; ticks and totals work</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/en/notices.png" alt="Heads-up"><br><sub><b>Heads-up</b><br>What needs your OK, an answer, or your eyes</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/en/computer.png" alt="Take over the browser"><br><sub><b>Takeover</b><br>Log in on the Mac's browser from your phone</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/en/mac.png" alt="My Mac"><br><sub><b>My Mac</b><br>Online or not, which model, which logins</sub></td>
  </tr>
</table>

<sub>Screenshots use the app's built-in demo data. The app comes in English and Chinese and follows your iPhone's language.</sub>

## What it is

Naiwa is an open-source personal agent in the spirit of OpenClaw: it runs on a Mac you own, with no cloud computer to rent and no account to create. It has two parts:

- **On the Mac**, a background service that thinks, runs tasks, drives a browser, runs commands and keeps schedules.
- **On your iPhone**, a native SwiftUI app. Scan the QR code on your Mac to connect, then chat, follow progress and approve actions.

Chats, memories, documents and website logins are stored on that Mac. What leaves it is what you send to the model provider you chose, plus the websites it visits and the apps you connect.

## Get started

You need a Mac with macOS 13.5 or later (Intel or Apple silicon), [Node.js](https://nodejs.org) 22.18 or later, [Google Chrome](https://google.com/chrome), and an API key for a model.

**1. Install on the Mac**

```sh
curl -fsSL https://raw.githubusercontent.com/williamjinq/naiwa/main/install.sh | bash
naiwa setup     # pick a model and paste its key (DeepSeek, OpenAI, Anthropic, Gemini, or a local Ollama)
naiwa up        # run in the background, now and at every login
```

**2. Install the app on your iPhone**

On an iPhone with iOS 17 or later, open the [TestFlight link](https://testflight.apple.com/join/SWb6VuvV) and follow the steps.

No Mac set up yet? **Try the demo** on the app's first screen needs none. It shows sample data.

<details>
<summary>Prefer to build it yourself?</summary>

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/williamjinq/naiwa.git
cd naiwa/ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # your bundle ID and team ID
xcodegen generate
open Naiwa.xcodeproj
```

</details>

**3. Pair**

Run `naiwa pair` on the Mac and scan the QR code in the app. Each code lasts 10 minutes and connects one phone.

### Away from home

By default your phone reaches the Mac on the same Wi-Fi. To use it anywhere, install [Tailscale](https://tailscale.com) on both and run `naiwa pair` again; the QR code will include the Tailscale address. Don't forward the port to the internet.

### Keeping an old Mac online

- Keep it plugged in. Naiwa stops the Mac from idling to sleep; a laptop still sleeps with its lid closed unless a display is connected.
- Naiwa starts after you log in to the Mac. To recover from a power cut by itself, turn on automatic login in System Settings (not available with FileVault on).

## What it does

- **Spaces**: say "make me a packing list for Kyoto" or "keep track of who paid at dinner" and it writes a small working app into the Spaces tab, to tick, fill in or filter. Before saving, it test-runs the app on your Mac and presses its buttons. Change it on the phone or just say "passports are packed" in chat: both edit the same data. A space's page has no network access of its own. Trips come with real photos and a route map; a wardrobe takes photos of your clothes, cuts them out on the phone, and Naiwa plans what to wear.
- **Heads-up**: everything waiting on you in one place: actions to approve, questions it asked, tasks that failed, and what its daily patrol of your calendar, mail, reminders and documents turned up, such as a passport about to expire, a clash, or someone still waiting for a reply. The patrol only reads. It uses your model, and you can change how often it runs or turn it off.
- **Ideas for your time**: ask "I have a free day, what should I do?" and it goes through what you saved on your phone, then gives one plan and an alternate or two. Tap the card for why it fits you, tap again for the post you saved. The text and links you save are copied from the phone to the Mac; photos aren't.
- **Chat and background tasks**: answers quick things directly and turns long ones into tasks, split in parallel when that helps, then reports back. Unfinished tasks carry on after a restart.
- **Browser**: it has a Chrome of its own, separate from yours. Watch the page live on your phone; when a login or CAPTCHA comes up it hands you the browser, and later tasks stay signed in.
- **Shell**: downloads, data work, file conversion. Results land in `~/Naiwa` and can be sent to your phone.
- **Schedules**: a morning brief, a reminder, a check every few hours.
- **Memory and documents**: remembers preferences and habits; ID documents are stored encrypted and every read is logged.
- **Photos, files and voice**: send them in chat, or hold to talk.
- **Connectors**: Google Calendar, Gmail, Outlook, Notion, MCP, plus Calendar, Reminders and Health from your iPhone.

## Security

An agent reads web pages and mail, some of which may be written to mislead it, and this one runs on your real Mac. So the defaults are tight:

- **Commands run in the macOS sandbox.** They can write only to `~/Naiwa`, and can't read the rest of your home folder, open apps, read the keychain, take screenshots or reach other services on the Mac.
- **Leaving the sandbox takes your approval.** Your phone shows the whole command, every time; there is no "always allow". An approved command has your account's full access, so read it before you tap.
- **Actions that reach others are approved first**: sending mail, creating events, writing to Notion.
- **Only paired phones get in.** There is no sign-up.

What it doesn't cover: on home Wi-Fi the phone talks to the Mac over unencrypted HTTP, so use Tailscale on networks you don't trust. Sandboxed commands can use the internet, so don't put anything in `~/Naiwa` you wouldn't want to leave the Mac.

To let it read another folder, add it to `readable` in `~/.naiwa/config.json`, e.g. `["~/Documents/Bills"]`, then run `naiwa restart`.

## Commands

| Command | What it does |
|---|---|
| `naiwa status` | Running or not, the model, and the addresses your phone can use |
| `naiwa pair` | Connect a phone |
| `naiwa logs` | Follow the log |
| `naiwa restart` | Restart after changing settings or updating |
| `naiwa down` | Stop, and don't start at login |

To update: `curl -fsSL https://raw.githubusercontent.com/williamjinq/naiwa/main/install.sh | bash && naiwa restart`. The database upgrades itself.
To back up: `naiwa down`, then copy `~/.naiwa` and `~/Naiwa`. `~/.naiwa` holds keys and logins; don't share it.

## Optional features

Put a key in `~/.naiwa/.env` and run `naiwa restart` to turn its feature on. All the names are in [`worker/.dev.vars.example`](worker/.dev.vars.example).

- **Connectors**: Gmail, Notion and others go through Composio and need `COMPOSIO_API_KEY`.
- **Voice**: a Doubao Seed-ASR key. Without one, the iPhone's own recognition is used.
- **Push**: an Apple APNs key. Without one, open the app to see results.

## Layout

- `mac/`: the Mac side: the service, pairing, sandbox, browser and the `naiwa` command.
- `worker/`: the agent's backend. Runs locally on Cloudflare's open-source Workers runtime; no Cloudflare account needed.
- `ios/`: the iPhone app (SwiftUI, iOS 17+).
- `eval/`: evals for the chat agent.

The backend can also be deployed to Cloudflare (see `worker/wrangler.example.toml`), but there is no Mac there, so the shell and browser are unavailable.

To run the tests: `cd mac && pnpm test && pnpm test:e2e`.

## Why the name

Naiwa ("milk frog") is a fan-made character that grew out of Nailong. The usual story is that an AI drew Nailong wrong, people kept redrawing it and making stickers, and it became its own thing. It has no single author, and anyone can make their own version. A truly personal agent should be like that too.

<sub>Not affiliated with Nailong or its rights holders.</sub>

## License

[MIT](LICENSE)

The photos in the app's demo are from Wikimedia Commons, each under its own licence, with authors in [SpaceDemoCredits.json](ios/Naiwa/Resources/SpaceDemo/SpaceDemoCredits.json). The clothes were drawn for Naiwa.

The photo of the Nintendo Museum in the iPhone app's demo is [Nintendo Museum Entrance.jpg](https://commons.wikimedia.org/wiki/File:Nintendo_Museum_Entrance.jpg) by Nagomijirap, [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), scaled down. It is not covered by this project's MIT license.
