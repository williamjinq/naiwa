# Naiwa eval

Eval workbench for the chat router, built on [promptfoo](https://promptfoo.dev) (MIT). Each test runs
**one real router turn**: the production system prompt from `worker/src/llm.ts`, the router's tools
and `runToolLoop`, against a throwaway in-memory D1 (`worker/schema.sql` + `migrations/`). Nothing is
reimplemented, so a prompt edit in the worker shows up here on the next run without deploying.

```
eval/
  promptfooconfig.yaml   providers (models / prompt variants) to compare, the global voice rubric
  cases/*.yaml           test cases: routing, tasks, reactions, voice, memory
  asserts.ts             deterministic checks: style (every case) and check (per case)
  harness/run.ts         seeds a fake user (memory, tasks, phone data, history) and runs runAgentTurn
  harness/provider.ts    promptfoo provider wrapping run.ts
  harness/judge.ts       grader for llm-rubric, through the worker's own model client
  harness/cli.ts         one turn from the terminal
```

## Setup

```sh
cd eval
npm install
cp .env.example .env   # fill in LLM_API_KEY (same key as the worker's secret)
```

## Use

```sh
npm run eval                 # run every case; results land in .promptfoo/ (gitignored)
npm run view                 # web UI: table, diffs between runs, per-case tool calls and system prompt
npm run eval -- --filter-metadata suite=routing      # one suite
npm run eval -- --filter-pattern 晚安                 # cases whose description matches
npm run eval:repeat          # every case 3×, to see how flaky a behavior is
npm run case -- "Costco 加油要会员卡吗"                # one ad-hoc turn in the terminal
npm run case -- cases/tasks.yaml 2 --system          # one case, plus the full system prompt
```

In the UI each output starts with one `⟦tool …⟧` line per tool call (`(stub)` = answered from the
case's mocks, `(rejected)` = refused by the router's rules), then the reply. Click a cell for the
metadata: every tool call with its args and output, and the exact system prompt.

## Langfuse (optional)

With `LANGFUSE_PUBLIC_KEY` / `LANGFUSE_SECRET_KEY` (and `LANGFUSE_BASE_URL` for the US region) in
`.env`, every run also lands in Langfuse, next to production chats:

- each case becomes an item of the `naiwa-router` dataset (stable id per suite + description);
- each `npm run eval` × provider column becomes an **experiment** (`2026-12-07 18:44 · prod`), so
  runs compare side by side per case in Langfuse's Experiments view;
- each turn is a full trace (environment `eval`): system prompt, every model round with token
  usage, every tool call;
- after the run, `harness/push.ts` writes the grades as scores on each item: `style`, `voice`,
  `check` and `pass`, with the grader's reason as the comment.

`npm run case` turns are traced too (no experiment). Use a Langfuse API key with the Developer
role here; the worker's production key only needs the Application role.

### Tuning loop

1. Find a failing case in the UI (or turn a bad real conversation into a case, below).
2. Edit the prompt in `worker/src/llm.ts` (or tool descriptions in `worker/src/agent/tasks.ts`, `tools.ts`).
3. `npm run eval`, then compare with the previous run in the UI (eval picker at the top).

To try a variant without touching the worker, add a provider in `promptfooconfig.yaml` with
`systemAppend` / `systemReplace`, or a different `model` / `thinkingLevel`: each provider is a column,
so variants are graded side by side on the same cases.

## Writing cases

A case's `vars` describe the user's world and what they send now (all optional except one of
`message` / `tap`):

```yaml
- description: 任务在等用户回答 → 用 message_task 转过去
  metadata: { suite: tasks }
  vars:
    message: 三千以内吧                    # or tap: 👍  (a reaction on the last assistant reply)
    history:                              # oldest first; reactions: ['👎'] marks a user reaction
      - { role: assistant, content: 挑笔记本那边想问你：预算上限大概多少？ }
    profile: 在上海工作，吃素                # the dreamed profile
    memories: [{ title: 饮食, content: 蛋奶素, kind: preference, pinned: true }]
    tasks: [{ title: 轻薄本选购, status: waiting_input, question: 预算上限大概多少？ }]
    connectors: [{ kind: gmail }]         # connected apps (listed in the prompt; their tools run in task workers)
    device:                               # phone data; turns on calendar / reminders / health tools
      calendar: { events: [{ title: 评审, start: '@tomorrowT14:00:00+08:00' }] }
    mocks:                                # tool name → what it returns
      web_search: { summary: ..., results: [...] }
    timezone: America/Los_Angeles
    allowQuestion: true                   # this reply may end on a question
  assert:
    - type: javascript
      value: file://asserts.ts:check
      config: { called: [message_task], notCalled: [delegate_task], maxBubbles: 1 }
```

- `@yesterday` / `@today` / `@tomorrow` in any string become that date in the case's timezone.
- `web_search` and `fetch_webpage` never hit the network: they return the case's mock, or a "no
  fixture" note. Other tools (memory, routines, tasks) run for real against the throwaway database;
  `delegate_task` creates the task row but starts no worker.
- `check` config: `called`, `notCalled`, `silent`, `reaction`, `choices`, `maxChars` (字: a CJK
  character or an English word each count one), `maxBubbles`, `includes` / `excludes` (regexes),
  `args: { tool: { field: regex } }`. Anything else: an inline `javascript` assertion reading
  `context.providerResponse.metadata` (`reply`, `reaction`, `calls`), or an `llm-rubric`.
- Every case also gets `style` (the hard Voice rules) and the `voice` rubric from `defaultTest`.

## Judge

`llm-rubric` goes through `harness/judge.ts`, which calls the worker's own model client. `JUDGE_*` in
`.env` picks the grader; anything unset falls back to `LLM_*`. Prefer a judge that isn't the model
under test.

## Scope

Covers the chat router (`mode: 'router'`). Background task workers (`taskWorkflow.ts`) and relays
aren't wired in yet; the same pattern (seed, run, assert on calls) extends to them.
