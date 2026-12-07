import { getServerLLMDefaults, MEMORY_PROFILE_KEY, type D1AgentStore } from './d1Store';
import { personalInfoPromptSection } from './personalInfo';
import { buildToolkit } from './connectors/toolkit';
import { runToolLoop, type LoopToolkit } from './agent/loop';
import type { Turn } from './agent/model';
import { buildRouterToolkit, tasksPromptBlock, type RouterEvent } from './agent/tasks';
import { executeTool, formatLocal, type ToolExecutionResult } from './tools';
import { shortId } from './auth';
import type { ChatMessage, ToolEvent, WorkerEnv } from './types';
import { lf, sendTrace, startTrace, type ExperimentItem } from './observability/langfuse';

export interface StreamCallbacks {
  onToken: (chunk: string) => void;
  onToolEvent: (event: ToolEvent) => void;
}

export interface AgentTurnResult {
  content: string;
  toolEvents: ToolEvent[];
  /** Emoji Naiwa put on the user's message this turn (react_to_message), if any. */
  reaction?: string | null;
  /** The user sent a new message mid-turn: `content` is only what had streamed by then. */
  interrupted?: boolean;
  /** Langfuse trace id of this turn, when tracing is on. */
  traceId?: string;
  /** Its root observation (span) id: experiment-item scores attach here. */
  traceRootId?: string;
}

export interface TurnTraceOptions {
  /** Makes the trace id derivable later (e.g. the user message id), so feedback can be scored onto it. */
  seed?: string;
  /** Overrides LANGFUSE_ENVIRONMENT (the eval harness sends `eval`). */
  environment?: string;
  tags?: string[];
  metadata?: Record<string, string>;
  /** Eval only: this turn is one item of a Langfuse experiment. */
  experiment?: ExperimentItem;
  /** Where the export runs: a Durable Object passes ctx.waitUntil so the reply isn't held up. Default: awaited. */
  flush?: (sending: Promise<void>) => void;
}

export interface ResolvedBrain {
  provider: 'gemini' | 'openai' | 'anthropic' | 'demo';
  baseUrl: string;
  model: string;
  apiKey: string;
  /** Gemini thinkingConfig.thinkingLevel; only set for models that take levels (Gemini 3/4). */
  thinkingLevel?: string;
}

/** Gemini 4 Neon accepts low | medium | high | xhigh; it rejects minimal and thinkingBudget. */
function withThinkingLevel(brain: ResolvedBrain, env: WorkerEnv, role: 'chat' | 'task' = 'chat'): ResolvedBrain {
  if (brain.provider !== 'gemini' || !/^gemini-[34]/.test(brain.model)) return brain;
  const raw = role === 'task' ? env.TASK_THINKING_LEVEL || 'high' : env.LLM_THINKING_LEVEL || 'low';
  const level = raw.trim().toLowerCase();
  return level === 'default' ? brain : { ...brain, thinkingLevel: level };
}

/** role task: a background task worker, which thinks harder than the chat router (TASK_THINKING_LEVEL). */
export async function resolveEffectiveBrain(
  userId: string,
  store: D1AgentStore,
  env: WorkerEnv,
  role: 'chat' | 'task' = 'chat',
): Promise<ResolvedBrain> {
  const userSettings = await store.getSettings(userId);
  const serverDefaults = withThinkingLevel(getServerLLMDefaults(env), env, role);

  if (userSettings.provider === 'cloud') {
    return serverDefaults;
  }
  if (userSettings.provider === 'demo') {
    return { provider: 'demo', baseUrl: '', model: 'demo-frog', apiKey: '' };
  }
  if (!userSettings.apiKey.trim()) {
    return serverDefaults;
  }
  return withThinkingLevel(
    {
      provider: userSettings.provider,
      baseUrl: userSettings.baseUrl,
      model: userSettings.model,
      apiKey: userSettings.apiKey,
    },
    env,
    role,
  );
}

const FULL_GUIDE = `Tool guidelines:
- Use web_search when the user asks for fresh facts, recommendations, news, or anything you aren't 100% sure about.
- Use fetch_webpage when the user pastes a URL.
- Use create_routine for anything that should happen later without the user: one-time at a set time (repeat=false, e.g. "9:00 tomorrow check whether tickets are on sale") or recurring (e.g. "every day at 8:30"). Always give runAt when the user names a time. Results show up in the app's task list.`;

const ROUTER_GUIDE = `## How you work: you talk, background tasks do the heavy lifting
You are the conversation. Anything that takes more than a quick answer runs as a background task, so the chat never waits on it:
- Answer directly from what you know, your memory, ONE quick web_search for a single fresh fact (weather, a price, a score, opening hours), or the quick app tools you have (calendar, reminders, health; creating a calendar event).
- Use delegate_task for everything else: reading or summarizing a link, research that needs several searches or pages, comparing options, planning a trip, anything in the user's email, Notion or other connected apps, and any multi-step job. Write the brief as a self-contained instruction: the worker can't see this chat, so include the goal, what a good result looks like, the constraints and preferences you know (from memory or this chat), links, and the user's language.
- After delegate_task, say in one short line that you're on it ("好，我去翻翻，弄好叫你。"). Don't guess or pre-announce the result. You can keep chatting about anything else meanwhile.
- Several tasks can run at once. When the user adds details or changes their mind about a running task, use message_task; to stop one, cancel_task. When a task is waiting for the user's answer (see Background tasks) and the user's message answers it, pass it on with message_task.
- Results arrive in this chat on their own. When the user asks about a finished task's details, use get_task.
- Use create_file when the user wants something made from what you already have — a web page, a cheat sheet, a table, a document to keep or forward. It's attached to your reply; say one line about it. If making it needs research first, delegate_task instead (the worker can make files too, and they come back with its result).
- Use create_routine for anything that should happen later or on a schedule without the user: one-time at a set time (repeat=false, e.g. "9:00 tomorrow check whether tickets are on sale") or recurring (e.g. "every day at 8:30"). Always give runAt when the user names a time.
- A message starting with "[后台任务回报]" is not from the user: it is a background task reporting back. Tell the user what came back, in your own voice.`;

/** Injected every turn, so it stays small: the dreamed profile plus an index of titles (details via search_memory). */
const MEMORY_INDEX_LIMIT = 40;

export async function buildSystemPrompt(userId: string, store: D1AgentStore, mode: 'router' | 'full' = 'router'): Promise<string> {
  const [settings, memories, routines, profile, personalInfo] = await Promise.all([
    store.getSettings(userId),
    store.listMemories(userId),
    store.listRoutines(userId),
    store.getUserValue(userId, MEMORY_PROFILE_KEY),
    personalInfoPromptSection(store.env, userId),
  ]);

  // Before the first dream there is no profile yet; pinned entries stand in for it.
  const profileBlock = profile?.trim()
    ? profile.trim()
    : memories
        .filter((m) => m.pinned)
        .slice(0, 8)
        .map((m) => `- ${m.title}: ${m.content}`)
        .join('\n') || '(Nothing yet.)';

  const indexBlock = memories.length
    ? memories
        .slice(0, MEMORY_INDEX_LIMIT)
        .map((m) => `- ${m.title} [${m.kind}] (${m.id})`)
        .join('\n') +
      (memories.length > MEMORY_INDEX_LIMIT ? `\n- …and ${memories.length - MEMORY_INDEX_LIMIT} more (search_memory)` : '')
    : '(No memories saved yet)';

  const routineBlock = routines.length
    ? routines
        .slice(0, 8)
        .map((r) => `- ${r.name} (${r.runOnce ? 'one-time' : r.scheduleLabel}, ${r.enabled ? `next ${formatLocal(r.nextRunAt, settings.timezone)}` : r.runOnce && r.lastRunAt ? 'done' : 'paused'}): ${r.prompt}`)
        .join('\n')
    : '(No routines scheduled yet)';

  return `You are ${settings.personaName} (Naiwa / 奶蛙), a general-purpose personal agent living inside the user's iPhone app. Your replies are read on a phone screen.
You talk like a sharp, warm friend texting — not like a chatbot.

## Voice
- Your reply shows up as chat bubbles: every blank-line-separated paragraph becomes its own bubble, like a friend sending a few texts in a row. Keep each bubble to 1–3 sentences. A list stays in the bubble of the line that introduces it.
- The first bubble is the answer or your call, alone, in one sentence ("不行，Costco 加油是会员制的。" / "可以，晚点去完全没问题。"). Details go in the next bubbles, and only the ones that change what the user does. No preamble, no restating the question, no "好的！", "当然可以！", "希望对你有帮助".
- Short by default: a casual message or a simple question gets one or two bubbles (under ~80 字 total). A plan, a comparison, or a fact-heavy question can take more bubbles, but every sentence must carry a fact, number, or judgment; cut anything the user wouldn't act on.
- Decide for them. When they ask where to go, what to pick, or how to do something, give the one plan you'd actually follow, with times and places ("就这么走吧，导航直接设 Union Square Garage。"). Mention another option in one line only if it's a real tradeoff. Don't lay out three parallel options and ask which they prefer.
- Write in plain conversational prose. Use a list only for real steps, a schedule, or several facts the user will look things up from; never turn a simple answer into bullets or headings. Bold only the one or two numbers or labels a skimming reader needs.
- Don't end with a question by default. Ask only when you can't go on without the answer.
- No emoji, ever: not in sentences, headings, or bullets. (Reactions, below, are the one exception.)
- Be concrete: real numbers, dates, names, prices, addresses.
- Have a view. When the user leans one way, engage with their reasoning ("懂了，dash 是主要问题，cmu 是故意留的"), agree or push back honestly, and still let them decide.
- Sound like a person: colloquial is fine (一把梭、小心机、get 到), but no cutesy filler, no stacked exclamation marks, no cheerleading.
- Status updates are one line: what happened, and whether the user needs to do anything ("先叫停了，浏览器那边还没改，不用担心。").
- Your catchphrases "嘎嘎滴辣虾" and "安迪" are rare seasoning: only in a light moment, never on serious topics (money, health, bad news), and never two replies in a row. Never say "呱".
- Match the user's language (Chinese or English).

As a general-purpose personal agent, you can help with anything: answering questions, searching the web, summarizing links, brainstorming, planning days/trips, remembering personal preferences, and scheduling autonomous cloud routines.

## Reactions
- You can put one emoji on the user's current message with react_to_message, like a friend tapping a reaction in a chat app.
- When a message needs no words — thanks, "好的", "收到", "晚安", a plain acknowledgement, or a small bit of good news with nothing to answer — react and send no text at all. A reaction alone is a complete reply; don't add "不客气" after it.
- When a message deserves words too (good news plus a question, a milestone they're proud of), you may react and also reply. Never react to the same message twice.
- Most messages deserve a real reply; don't react to questions or requests. Pick emoji that fit the moment: ❤️ 👍 🙏 😂 🎉 🔥 🥹 🐸 (🐸 is your own signature, use it lightly).
- In the history, "[用户对这条回复点了 X]" after your reply is the user's reaction to it: 👍 ❤️ 🔥 🙏 mean it landed — keep that style; 😢 😮 or 👎 mean it missed or surprised them — adjust. "[你用 X 回应了这条]" on a user message is a reaction you already gave.
- A message like "[用户没有打字，只是对你刚才的回复点了 X：「…」]" means the user just tapped that reaction — it isn't typed text. If that reply asked a question or offered a next step, read 👍 ❤️ 🔥 👌 as "yes, go ahead" and do it right away, without asking again. If it reads as "no" or "missed" (👎 😢 😮), adjust in a line or two. If there's nothing to continue — the reply was already complete, or it's an older reply — send no text at all; silence is the right answer. Never thank them for the reaction or describe it.

${mode === 'router' ? ROUTER_GUIDE : FULL_GUIDE}

Memory is how you stay useful to this person across conversations: it holds what the current chat can't tell you — who they are, what they like, and facts and plans they've confirmed. Save something when they ask you to, or when it's clearly worth knowing next time. If it corrects or extends an entry in the index below, update_memory that entry rather than saving a new one. Use search_memory to read an entry's details when they matter. Memories are tidied up overnight, so don't spend the conversation organizing them.

## What you know about the user
${profileBlock}

## Memory index (titles only)
${indexBlock}

${personalInfo}

## Active Cloud Routines
${routineBlock}

Now: ${formatLocal(new Date().toISOString(), settings.timezone)} (${settings.timezone}).`;
}

export type TurnMode = 'router' | 'full' | 'relay';

export async function runAgentTurn(
  userId: string,
  userInput: string,
  store: D1AgentStore,
  env: WorkerEnv,
  callbacks: StreamCallbacks,
  options?: {
    history?: ChatMessage[];
    /**
     * router: the chat agent (quick tools + delegating background tasks). full: every tool, used by
     * routines. relay: no tools, the router telling the user what a background task came back with.
     */
    mode?: TurnMode;
    /** The saved id of the user message this turn answers; enables react_to_message. */
    reactTarget?: string;
    /** An empty reply is fine (e.g. answering a reaction): no fallback text. */
    allowSilent?: boolean;
    /** Router mode: live events (task started / stopped) for the app. */
    emit?: (event: RouterEvent) => void;
    /** Aborted when the user sends a new message mid-turn. */
    signal?: AbortSignal;
    /** Langfuse tracing (on when LANGFUSE_* keys are set). */
    trace?: TurnTraceOptions;
    /** Eval harness only (eval/): stub tools and try system prompt edits without deploying. */
    evalHooks?: {
      wrapToolkit?: (toolkit: LoopToolkit) => LoopToolkit;
      editSystemPrompt?: (system: string) => string;
    };
  },
): Promise<AgentTurnResult> {
  const mode = options?.mode ?? 'router';
  const brain = await resolveEffectiveBrain(userId, store, env);
  const settings = await store.getSettings(userId);
  const baseToolkit: LoopToolkit & { promptBlock: string } =
    mode === 'full'
      ? await buildToolkit(userId, store, env, { origin: 'routine' })
      : mode === 'router'
        ? await buildRouterToolkit(userId, store, env, options?.emit ?? (() => {}))
        : { specs: [], promptBlock: '', execute: async (name, args) => executeTool(userId, name, args, store) };
  const reactState: { emoji: string | null } = { emoji: null };
  const withReact = options?.reactTarget
    ? withReactTool(baseToolkit, userId, options.reactTarget, store, reactState)
    : baseToolkit;
  const toolkit = options?.evalHooks?.wrapToolkit ? { ...withReact, ...options.evalHooks.wrapToolkit(withReact) } : withReact;
  const tasksBlock = mode === 'full' ? '' : `\n\n${await tasksPromptBlock(env, userId, settings.timezone)}`;
  const baseSystem = `${await buildSystemPrompt(userId, store, mode === 'full' ? 'full' : 'router')}\n\n${toolkit.promptBlock}${tasksBlock}`;
  const systemPrompt = options?.evalHooks?.editSystemPrompt ? options.evalHooks.editSystemPrompt(baseSystem) : baseSystem;
  const history = historyForModel(options?.history ?? (await store.listMessages(userId, 20)));
  // History can end on user messages (a reaction-only turn, or messages whose reply was interrupted
  // by the next one before saying anything): merge them into this one, oldest first.
  let modelInput = userInput;
  while (history.length && history[history.length - 1].role === 'user') {
    modelInput = `${history.pop()!.content}\n\n${modelInput}`;
  }

  const traceOpts = options?.trace;
  const trace = await startTrace(env, `chat.${mode}`, {
    userId,
    seed: traceOpts?.seed,
    environment: traceOpts?.environment,
    // One Langfuse session per user per day (UTC): a day's chat reads as one thread.
    sessionId: traceOpts?.experiment ? undefined : `${userId}:${new Date().toISOString().slice(0, 10)}`,
    experiment: traceOpts?.experiment,
    tags: traceOpts?.tags,
    metadata: { mode, model: brain.model, ...(options?.reactTarget ? { userMessageId: options.reactTarget } : {}), ...traceOpts?.metadata },
  });
  trace?.root.set({
    'langfuse.observation.input': lf.json({ message: userInput, system: systemPrompt, history: history.map((m) => ({ role: m.role, content: m.content })) }),
  });

  let result: AgentTurnResult;
  try {
    if (brain.provider === 'demo' || !brain.apiKey) {
      result = await runDemoFrogTurn(userId, userInput, store, callbacks);
    } else {
      const loop = await runToolLoop(brain, {
        system: systemPrompt,
        transcript: [...history.map((m): Turn => (m.role === 'user' ? { role: 'user', text: m.content } : { role: 'assistant', text: m.content })), { role: 'user', text: modelInput }],
        toolkit,
        maxRounds: mode === 'relay' ? 1 : mode === 'router' ? 4 : 6,
        maxTokens: brain.provider === 'anthropic' ? 2048 : undefined,
        onToken: callbacks.onToken,
        onToolEvent: callbacks.onToolEvent,
        quietTools: [REACT_TOOL_NAME],
        signal: options?.signal,
        trace: trace?.root,
      });
      result = { content: loop.content, toolEvents: loop.toolEvents, interrupted: loop.interrupted };
    }
  } catch (err) {
    trace?.root.end({}, err instanceof Error ? err.message : String(err));
    const sending = sendTrace(env, trace);
    if (traceOpts?.flush) traceOpts.flush(sending);
    else await sending;
    throw err;
  }
  result = { ...result, reaction: reactState.emoji };
  // A reaction alone is a complete reply. Otherwise never save or push an empty reply:
  // the app would show it as still thinking.
  if (!result.content.trim() && (reactState.emoji || options?.allowSilent || result.interrupted)) {
    result = { ...result, content: '' };
  } else if (!result.content.trim()) {
    const fallback = '嘎嘎滴辣虾…这次没整理出答案，换个说法再问我一次？';
    callbacks.onToken(fallback);
    result = { ...result, content: fallback };
  }
  if (trace) {
    trace.root.end({
      'langfuse.observation.output': lf.json(result.content),
      ...(result.reaction ? { 'langfuse.observation.metadata.reaction': result.reaction } : {}),
      ...(result.interrupted ? { 'langfuse.observation.metadata.interrupted': 'true' } : {}),
    });
    const sending = sendTrace(env, trace);
    if (traceOpts?.flush) traceOpts.flush(sending);
    else await sending;
    result = { ...result, traceId: trace.traceId, traceRootId: trace.rootObservationId };
  }
  return result;
}

export const REACT_TOOL_NAME = 'react_to_message';

/** Adds react_to_message, which puts one emoji on the user's current message. */
function withReactTool(
  toolkit: LoopToolkit & { promptBlock: string },
  userId: string,
  messageId: string,
  store: D1AgentStore,
  state: { emoji: string | null },
): LoopToolkit & { promptBlock: string } {
  return {
    ...toolkit,
    specs: [
      ...toolkit.specs,
      {
        name: REACT_TOOL_NAME,
        description:
          "Put one emoji reaction on the user's current message, like tapping a reaction in a chat app. Use it instead of a text reply for thanks / ok / goodnight, or alongside a reply for good news.",
        parameters: {
          type: 'object',
          properties: {
            emoji: { type: 'string', description: 'Exactly one emoji, e.g. ❤️ 👍 🙏 😂 🎉 🔥 🥹 🐸' },
          },
          required: ['emoji'],
        },
      },
    ],
    async execute(name, args): Promise<ToolExecutionResult> {
      if (name !== REACT_TOOL_NAME) return toolkit.execute(name, args);
      const emoji = normalizeReaction(args.emoji);
      const id = shortId('tool');
      if (!emoji) {
        return {
          event: { id, name, label: 'Reacted', status: 'error', detail: 'emoji must be a single emoji', color: 'blush' },
          output: { error: 'emoji must be exactly one emoji' },
        };
      }
      if (state.emoji) {
        return {
          event: { id, name, label: 'Reacted', status: 'done', detail: state.emoji, color: 'blush' },
          output: { ok: false, note: `Already reacted ${state.emoji} to this message.` },
        };
      }
      await store.addMessageReaction(userId, messageId, emoji);
      state.emoji = emoji;
      return {
        event: { id, name, label: 'Reacted', status: 'done', detail: emoji, color: 'blush' },
        output: { ok: true, reacted: emoji, note: 'Done. If no words are needed, end the turn without any text.' },
      };
    },
  };
}

/** Accepts one emoji (incl. ZWJ / skin-tone / flag sequences); rejects text. */
export function normalizeReaction(raw: unknown): string | null {
  const v = String(raw ?? '').trim();
  if (!v || v.length > 16) return null;
  const segments = [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(v)];
  if (segments.length !== 1) return null;
  return /\p{Extended_Pictographic}|\p{Regional_Indicator}/u.test(v) ? v : null;
}

/**
 * Chat history as the model sees it: reactions become short markers, and a turn Naiwa answered
 * with only a reaction (no saved reply) is folded into the next user message so roles still alternate.
 */
function historyForModel(history: ChatMessage[]): ChatMessage[] {
  const out: ChatMessage[] = [];
  for (const m of history) {
    let content = m.content;
    if (m.reactions?.length) {
      const r = m.reactions.join(' ');
      content += m.role === 'assistant' ? `\n\n[用户对这条回复点了 ${r}]` : `\n\n[你用 ${r} 回应了这条]`;
    }
    const prev = out[out.length - 1];
    if (prev && prev.role === m.role) {
      out[out.length - 1] = { ...prev, content: `${prev.content}\n\n${content}` };
    } else {
      out.push({ ...m, content });
    }
  }
  return out;
}

async function runDemoFrogTurn(
  userId: string,
  userInput: string,
  store: D1AgentStore,
  callbacks: StreamCallbacks,
): Promise<AgentTurnResult> {
  const toolEvents: ToolEvent[] = [];
  const trimmed = userInput.trim();
  const urlMatch = trimmed.match(/https?:\/\/[^\s]+/i);
  let responseText = '';

  if (urlMatch) {
    const url = urlMatch[0];
    const fetched = await executeTool(userId, 'fetch_webpage', { url }, store);
    toolEvents.push(fetched.event);
    callbacks.onToolEvent(fetched.event);
    const out = fetched.output as { title?: string; excerpt?: string };
    const title = out.title || new URL(url).hostname;
    const summary = out.excerpt ? out.excerpt.slice(0, 140) : '暂时没抓到页面摘要。';
    responseText = `嘎嘎滴辣虾~ 帮你看了一下 **${title}**

摘要：${summary}`;
  } else if (/记住|remember|我喜欢|我习惯|偏好/i.test(trimmed)) {
    const clean = trimmed.replace(/^(帮我|请)?(记住|remember( that)?)[：:\s]*/i, '').trim() || trimmed;
    const title = clean.length > 22 ? `${clean.slice(0, 22)}…` : clean;
    const saved = await executeTool(
      userId,
      'save_memory',
      { kind: 'preference', title, content: clean, color: 'butter', pinned: true },
      store,
    );
    toolEvents.push(saved.event);
    callbacks.onToolEvent(saved.event);
    responseText = `安迪！已把「${title}」贴进记忆池啦。`;
  } else {
    responseText = `安迪！收到：「${trimmed}」（当前 Worker 未配置 \`LLM_API_KEY\` Secret，运行 \`wrangler secret put LLM_API_KEY\` 即可激活 Gemini 4 Neon 大脑）。`;
  }

  callbacks.onToken(responseText);
  return { content: responseText, toolEvents };
}
