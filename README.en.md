<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/app-icon-light.png">
    <img src="assets/logo/app-icon-light.png" width="128" alt="Naiwa">
  </picture>
</p>

<h1 align="center">Naiwa</h1>

<p align="center">
  An open-source personal agent — an open alternative to mobile personal agents like Muse, with a native iOS app and a self-hostable cloud backend.
</p>

<p align="center"><a href="README.md">中文</a> · <b>English</b></p>

<table>
  <tr>
    <td align="center" width="20%"><img src="assets/screenshots/chat.png" alt="Chat"><br><sub><b>Chat</b><br>Quick replies; long jobs become task cards</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/tasks.png" alt="Tasks"><br><sub><b>Tasks</b><br>Running, waiting on you, done</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/approvals.png" alt="Approvals"><br><sub><b>Approvals</b><br>Confirm before it sends, books or buys</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/computer.png" alt="Cloud computer"><br><sub><b>Cloud computer</b><br>Watch live, take over to log in</sub></td>
    <td align="center" width="20%"><img src="assets/screenshots/about.png" alt="About you"><br><sub><b>About you</b><br>Memory and a document wallet</sub></td>
  </tr>
</table>

<sub>Screenshots use the app's built-in demo data.</sub>

## What it is

Personal agents like Muse turn AI on your phone into more than a chat box: connected to your calendar, email, health data and personal documents, remembering how you like things done, running longer jobs in the background on a cloud computer, and checking with you before sending, booking or buying.

Because a personal agent touches your most private data and accounts, it shouldn't have to be a closed box. **Naiwa is an open-source take on the same idea** — a native iOS app and a Cloudflare backend you run yourself, with your own model keys, your own database, and code you can read and change.

## Why Naiwa

Naiwa (奶蛙, "milk frog") is a fan remix of Nailong (奶龙), a Chinese cartoon dragon. The usual story is that an AI image tool drew Nailong wrong, and people kept redrawing it and making stickers from there. It has no single author and belongs to no company — anyone can take it and make their own version.

Open source works the same way: a personal agent should belong to the person using and shaping it. So we named it after the frog.

<sub>This project is not affiliated with Nailong or its rights holders.</sub>

## What it does

- **Chat & background tasks**: a per-user router agent answers quickly and hands longer jobs to **background tasks** (Cloudflare Workflows), which can split into parallel sub-tasks and report back into the chat when done.
- **Cloud computers**: each task can spin up a disposable Linux desktop (E2B) with Chrome that you can watch live in the app and take over whenever a login or captcha comes up.
- **Approvals**: anything that sends, books, buys or writes on your behalf waits for a tap. You can allow a tool always, and sub-tasks surface their approvals in one list.
- **Memory & document wallet**: learns your preferences, people, places and habits from chats and task results; keeps your passport, ID, driver's license, loyalty cards and addresses ready for filling forms, with every read stating its purpose and logged where you can see it.
- **Connectors & routines**: connects to Google Calendar, Outlook, Gmail and Notion, and syncs Apple Calendar, Reminders and Health data from your phone; runs scheduled routines at their wall-clock time in your timezone with push notifications.
- **Hold to talk**: speech-to-text through Doubao Seed-ASR, falling back to Apple's on-device recognizer.

## Layout

- `ios/`: the iOS app (SwiftUI, iOS 17+). `xcodegen generate` builds `Naiwa.xcodeproj` from `project.yml`.
- `worker/`: the main backend: Cloudflare Worker + D1 + Durable Objects + Workflows + R2.
- `worker/computer-template/`: the E2B template for task cloud computers.
- `server/`: an optional standalone Node/Hono + SQLite server (Docker, `fly.toml`, `render.yaml`).
- `eval/`: eval workbench for the chat agent (promptfoo over the real worker prompt and tools; see `eval/README.md`).
- `assets/`: app icons and stickers.

## Run your own

### 1. Backend (Cloudflare Worker)

Needs a Cloudflare account; the Workers Free plan is enough to start.

```sh
cd worker
npm install
cp wrangler.example.toml wrangler.toml   # edit [vars]: APPLE_BUNDLE_ID, LLM_PROVIDER / LLM_BASE_URL / LLM_MODEL
npx wrangler login
./scripts/deploy-cf.sh                   # creates D1 + R2, applies schema.sql, deploys
npx wrangler secret put LLM_API_KEY      # plus any optional secrets below
```

Every secret is listed in [`worker/.dev.vars.example`](worker/.dev.vars.example). Only `LLM_API_KEY` is needed to chat; without it the worker answers in a demo mode. Each optional group switches on one feature: Google sign-in, voice input, push (APNs), connectors (Microsoft, Composio), cloud computers (E2B).

For local development, copy `.dev.vars.example` to `.dev.vars`, then `npm run db:init:local && npm run dev`.

Cloud computers also need the E2B template built once: `cd worker/computer-template && npm install && E2B_API_KEY=… SANDBOX_API_KEY=… npm run build`.

### 2. iOS app

Needs Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # your bundle ID, team ID, worker URL
xcodegen generate
open Naiwa.xcodeproj
```

Sign in with Apple, push notifications and HealthKit need an Apple Developer account with those capabilities enabled for your bundle ID. The worker's `APPLE_BUNDLE_ID` must match `NAIWA_BUNDLE_ID`.

## License

[MIT](LICENSE)
