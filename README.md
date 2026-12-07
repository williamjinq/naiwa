<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo/app-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/logo/app-icon-light.png">
    <img src="assets/logo/app-icon-light.png" width="128" alt="Naiwa">
  </picture>
</p>

<h1 align="center">Naiwa</h1>

<p align="center">
  A personal cloud agent for iPhone. Chat, hold to talk, remember preferences, and run cloud routines.
</p>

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

## Why Naiwa

Naiwa (奶蛙, "milk frog") is a Chinese internet meme: a bulgy-eyed yellow frog that grew out of fan remixes of Nailong (奶龙), a cartoon dragon. It has no single author. It started, as far as anyone can trace, with AI image tools getting the dragon wrong, and became a character because thousands of people kept redrawing, animating and passing it on.

So the frog is a remix that belongs to everyone who remakes it, which is what open source is too. That is why it's the face of this project: take Naiwa, change it, and run your own.

<sub>This project is not affiliated with Nailong or its rights holders.</sub>

## What it does

- **Chat** with a per-user router that answers quickly and hands longer jobs to **background tasks** (Cloudflare Workflows), which report back into the chat and can run sub-tasks in parallel.
- **Approvals**: anything that sends, books, buys or writes on your behalf waits for a tap. You can allow a tool always, and sub-tasks surface their approvals in one list.
- **Document wallet**: passport, ID, driver's license, loyalty cards and addresses, ready for filling forms. Each read states its purpose and is logged where you can see it.
- **Hold to talk**: speech-to-text through Doubao Seed-ASR, falling back to Apple's on-device recognizer.
- **Memory**: preferences, people, places and habits it learns from chats and task results.
- **Routines**: scheduled tasks that run at their wall-clock time in your timezone, with push notifications.
- **Connectors**: Google Calendar, Outlook, Gmail and Notion; Apple Calendar, Reminders and Health data synced from the phone.
- **Cloud computers**: each task can get a disposable Linux desktop (E2B) with Chrome, which you can watch live and take over from the app.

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
