# Contributing

Issues and pull requests are welcome in English or Chinese. 中英文都可以。

## Where things are

- `mac/`: the host on your Mac: pairing, sandbox, browser, the `naiwa` command. TypeScript, run directly by Node.
- `worker/`: the agent: chat, background tasks, spaces, heads-up, connectors. Runs in Cloudflare's open-source Workers runtime on your Mac.
- `ios/`: the iPhone app. SwiftUI; the Xcode project is generated from `project.yml`.
- `eval/`: checks of the agent's behaviour with a real model.

## Work on it without touching your own Naiwa

```sh
./install.sh
mkdir -p ~/naiwa-dev/home && cp ~/.naiwa/.env ~/naiwa-dev/home/
echo '{"port": 8890, "workspace": "~/naiwa-dev/work"}' > ~/naiwa-dev/home/config.json
cd mac && NAIWA_HOME=~/naiwa-dev/home node src/cli.ts start
```

The iPhone app has a demo mode that needs no Mac: launch it with `-naiwaDemo 1 -naiwaDemoHome 1` (tabs 0–3).

## Before a pull request

```sh
cd worker && pnpm typecheck
cd ../mac && pnpm typecheck && pnpm test && pnpm test:e2e
```

- Changed what the agent says or does? Run `pnpm eval:spaces` in `mac/` or the evals in `eval/` and say how they did. They call the model you configured and cost money.
- Database changes go in a new file in `worker/migrations/`, and into `worker/schema.sql`. Don't edit a migration that has shipped.
- Text in the app: write it in Chinese in the code and add the English to `Localizable.xcstrings`. If you only speak one of the two, say so in the pull request.
- Anything that lets the agent do more on the Mac needs a test showing what it still can't do.
