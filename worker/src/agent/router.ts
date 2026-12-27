import { tr, userLang } from '../i18n';
import { DurableObject } from 'cloudflare:workers';
import { shortId } from '../auth';
import { loadChatImages } from '../chatImages';
import { loadChatFiles, type TurnFile } from '../chatFiles';
import { D1AgentStore } from '../d1Store';
import { REACT_TOOL_NAME, runAgentTurn, turnErrorText, turnFallback } from '../llm';
import { filesForTasks, linkFilesToMessage } from '../computer/sessions';
import { catchphraseSound, pushChatFailure, pushChatReply, pushPreview, pushToUser } from '../push';
import type { ChatMessage, ToolEvent, WorkerEnv } from '../types';
import type { RouterEvent } from './tasks';
import { spaceCards } from '../spaces/tools';
import { TaskStore, type AgentTask } from './taskStore';

/** What a chat turn answers: a typed message (saved already), or a reaction tap (no user message). */
export interface ChatTurnInput {
  input: string;
  userMsg: ChatMessage | null;
  /**
   * The app sent this (already saved) message again: return its saved reply, or wait for the turn
   * still answering it, or run the turn again when the first attempt died without a reply.
   */
  retry?: boolean;
}

/** A retry waits this long for the first attempt still answering it (under the app's 60 s turn cap). */
const RETRY_WAIT_MS = 45_000;

/** Photos shown to the model in one turn (the message's own, and any on messages it answers together with). */
const MAX_TURN_PHOTOS = 8;
/** Documents whose text one turn reads (same rule as photos; 3 per message, ≤ 20,000 characters each). */
const MAX_TURN_FILES = 6;

interface TurnSink {
  onToken: (chunk: string) => void;
  onToolEvent: (event: ToolEvent) => void;
}

/**
 * The chat agent, one per user. Turns run one at a time. A new message interrupts the reply in
 * progress (keeping whatever it had said) and skips older turns still waiting; the new turn sees
 * every message the user sent in its history, and answers them as one. Background tasks report back here and get relayed in Naiwa's
 * voice, and the app keeps a WebSocket open for live task progress and new messages.
 */
export class UserRouter extends DurableObject<WorkerEnv> {
  private queue: Promise<unknown> = Promise.resolve();
  /** Bumped by every typed message; a chat turn that isn't the latest one stops or never starts. */
  private chatSeq = 0;
  /** Aborts the chat turn that's running, if any. */
  private chatAbort: AbortController | null = null;
  /** Bumped when the chat is cleared: a turn that started before it never saves into the fresh chat. */
  private epoch = 0;
  /** Turns in flight (queued or running), by the user message they answer. */
  private inFlight = new Map<string, Promise<{ message: ChatMessage | null; reaction: string | null }>>();

  constructor(ctx: DurableObjectState, env: WorkerEnv) {
    super(ctx, env);
    // Keepalive pings are answered without waking the object.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair('ping', 'pong'));
  }

  private enqueue<T>(fn: () => Promise<T>): Promise<T> {
    const run = this.queue.then(fn, fn);
    this.queue = run.catch(() => {});
    return run;
  }

  private get store(): D1AgentStore {
    return new D1AgentStore(this.env.DB, this.env);
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const userId = request.headers.get('x-naiwa-user') || '';
    if (!userId) return new Response('missing user', { status: 400 });

    if (url.pathname === '/events') {
      if (request.headers.get('Upgrade')?.toLowerCase() !== 'websocket') return new Response('expected websocket', { status: 426 });
      const pair = new WebSocketPair();
      this.ctx.acceptWebSocket(pair[1]);
      return new Response(null, { status: 101, webSocket: pair[0] });
    }
    if (url.pathname === '/chat/stream' && request.method === 'POST') {
      return this.chatStream(userId, (await request.json()) as ChatTurnInput);
    }
    return new Response('not found', { status: 404 });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (message === 'ping') ws.send('pong');
  }

  async webSocketClose(ws: WebSocket, code: number): Promise<void> {
    try {
      ws.close(code === 1005 || code === 1006 ? 1000 : code);
    } catch {}
  }

  /** Sends a live event to every open app connection. */
  async broadcast(event: RouterEvent): Promise<void> {
    const data = JSON.stringify(event);
    for (const ws of this.ctx.getWebSockets()) {
      try {
        ws.send(data);
      } catch {}
    }
  }

  // Chat ----------------------------------------------------------------------

  /** One chat turn, after any turn already in progress. Saves and pushes the reply. */
  private runTurn(userId: string, turn: ChatTurnInput, sink: TurnSink): Promise<{ message: ChatMessage | null; reaction: string | null }> {
    const queuedAt = new Date().toISOString();
    if (turn.userMsg) {
      this.chatSeq += 1;
      this.chatAbort?.abort();
    }
    const seq = this.chatSeq;
    const epoch = this.epoch;
    const run = this.enqueue(async () => {
      // A newer message came in while this one waited: that turn answers both.
      if (seq !== this.chatSeq || epoch !== this.epoch) return { message: null, reaction: null };
      const abort = new AbortController();
      this.chatAbort = abort;
      const startedAt = new Date().toISOString();
      const store = this.store;
      try {
        // History as of this message: replies to earlier messages, but not this message itself nor
        // anything the user sent after it (those are later turns, still queued).
        const cutoff = turn.userMsg?.createdAt ?? queuedAt;
        const history = (await store.listMessages(userId, 30))
          .filter((m) => m.id !== turn.userMsg?.id && !(m.role === 'user' && m.createdAt > cutoff))
          .slice(-20);
        const [photos, docs] = turn.userMsg
          ? await Promise.all([this.turnPhotos(userId, turn.userMsg, history), this.turnFiles(userId, turn.userMsg, history)])
          : [null, null];
        const result = await runAgentTurn(
          userId,
          turn.input,
          store,
          this.env,
          sink,
          // A reaction turn has no user message to react to, and Naiwa may stay silent.
          turn.userMsg
            ? { history, mode: 'router', ...(photos?.images.length ? photos : {}), ...(docs?.files.length ? docs : {}), reactTarget: turn.userMsg.id, emit: (ev) => void this.broadcast(ev), signal: abort.signal, trace: { seed: turn.userMsg.id, flush: (p) => this.ctx.waitUntil(p) } }
            : { history, mode: 'router', allowSilent: true, emit: (ev) => void this.broadcast(ev), signal: abort.signal, trace: { tags: ['reaction-turn'], flush: (p) => this.ctx.waitUntil(p) } },
        );
        const reaction = result.reaction ?? null;
        // The chat was cleared while this turn ran: drop it.
        if (epoch !== this.epoch) return { message: null, reaction: null };
        // A reaction-only (or silent) turn has no reply to save or push.
        if (!result.content.trim()) return { message: null, reaction };
        // An interrupted reply keeps what it had said (the user saw it, and the next turn should too),
        // but isn't pushed: the user is right here typing. It's saved after the message that cut it
        // off, so it's dated when it started to stay above that message.
        const message = await store.addMessage(userId, {
          role: 'assistant',
          content: result.content,
          toolEvents: result.toolEvents.filter((t) => t.name !== REACT_TOOL_NAME),
          ...(result.interrupted ? { createdAt: startedAt } : {}),
        });
        await this.linkAttachments(userId, message);
        if (!result.interrupted) await pushChatReply(store, this.env, userId, message);
        return { message, reaction };
      } catch (err) {
        if (!abort.signal.aborted) await pushChatFailure(store, this.env, userId);
        throw err;
      } finally {
        if (this.chatAbort === abort) this.chatAbort = null;
      }
    });
    const msgId = turn.userMsg?.id;
    if (msgId) {
      this.inFlight.set(msgId, run);
      const clear = () => {
        if (this.inFlight.get(msgId) === run) this.inFlight.delete(msgId);
      };
      run.then(clear, clear);
    }
    return run;
  }

  /**
   * A resent message (same clientMessageId): its saved reply if there is one; else the turn already
   * answering it, waited on for up to RETRY_WAIT_MS; else null, meaning the turn has to run again.
   * `timedOut` is set when the wait ran out (or the earlier turn ended with nothing to show).
   */
  private async settledRetry(userId: string, userMsg: ChatMessage): Promise<{ message: ChatMessage | null; reaction: string | null; timedOut?: boolean } | null> {
    const saved = await this.store.replyTo(userId, userMsg);
    if (saved) return { message: saved, reaction: null };
    const running = this.inFlight.get(userMsg.id);
    if (!running) return null;
    let timer: ReturnType<typeof setTimeout> | null = null;
    const outcome = await Promise.race([
      running.catch(() => null),
      new Promise<'timeout'>((r) => (timer = setTimeout(() => r('timeout'), RETRY_WAIT_MS))),
    ]);
    if (timer) clearTimeout(timer);
    if (outcome === 'timeout' || !outcome) return { message: null, reaction: null, timedOut: true };
    if (outcome.message || outcome.reaction) return outcome;
    // The earlier turn was cut off (a newer message, a reset): whatever got saved, or nothing to show.
    const late = await this.store.replyTo(userId, userMsg);
    return late ? { message: late, reaction: null } : { message: null, reaction: null, timedOut: true };
  }

  private chatStream(userId: string, turn: ChatTurnInput): Response {
    if (turn.retry && turn.userMsg) {
      const userMsg = turn.userMsg;
      return this.retryStream(userId, turn, userMsg);
    }
    return this.liveStream(userId, turn);
  }

  /** SSE for a resent message: its reply (saved, or from the turn in flight), or the turn run again. */
  private retryStream(userId: string, turn: ChatTurnInput, userMsg: ChatMessage): Response {
    const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
    const writer = writable.getWriter();
    const enc = new TextEncoder();
    const send = (event: string, data: unknown) => writer.write(enc.encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`)).catch(() => {});
    const done = (async () => {
      let rerun: Response | null = null;
      await send('user_message', userMsg);
      const beat = setInterval(() => writer.write(enc.encode(': ping\n\n')).catch(() => {}), 3000);
      try {
        const settled = await this.settledRetry(userId, userMsg);
        if (!settled) {
          rerun = this.liveStream(userId, { ...turn, retry: false }, false);
        } else if (settled.timedOut) {
          // Never `done` with no reply here: the app would drop the bubble. An error keeps 重试.
          await send('error', { error: turnFallback(await userLang(this.env.DB, userId)) });
        } else {
          if (settled.reaction) await send('reaction', { messageId: userMsg.id, emoji: settled.reaction });
          if (settled.message?.content) await send('token', { chunk: settled.message.content });
          await send('done', { message: settled.message });
        }
      } catch (err) {
        console.error(`chat retry failed: ${err instanceof Error ? err.message : String(err)}`);
        await send('error', { error: turnFallback(await userLang(this.env.DB, userId)) });
      } finally {
        clearInterval(beat);
      }
      if (rerun?.body) {
        // The turn runs again: its events follow the user_message already sent.
        writer.releaseLock();
        await rerun.body.pipeTo(writable).catch(() => {});
        return;
      }
      await writer.close().catch(() => {});
    })();
    this.ctx.waitUntil(done);
    return new Response(readable, { headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' } });
  }

  private liveStream(userId: string, turn: ChatTurnInput, announce = true): Response {
    const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
    const writer = writable.getWriter();
    const encoder = new TextEncoder();
    let chain: Promise<void> = Promise.resolve();
    const write = (text: string) => {
      chain = chain.then(() => writer.write(encoder.encode(text))).catch(() => {});
    };
    const send = (event: string, data: unknown) => write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);

    if (turn.userMsg && announce) send('user_message', turn.userMsg);
    // Keeps the connection alive across mobile networks while queued or waiting on the model.
    const heartbeat = setInterval(() => write(': ping\n\n'), 3000);

    // The turn outlives the connection: if the user leaves mid-turn, the reply is saved and pushed.
    const done = this.runTurn(userId, turn, {
      onToken: (chunk) => send('token', { chunk }),
      onToolEvent: (event) => {
        if (event.name === REACT_TOOL_NAME) {
          // Pops the emoji onto the user's bubble right away, before any text streams in.
          if (event.status === 'done' && turn.userMsg) send('reaction', { messageId: turn.userMsg.id, emoji: event.detail });
          return;
        }
        send('tool', event);
      },
    })
      .then(({ message }) => send('done', { message }))
      .catch(async (err) => {
        // The app shows this text in the chat: never the raw error.
        console.error(`chat turn failed: ${err instanceof Error ? err.message : String(err)}`);
        send('error', { error: turnErrorText(err, await userLang(this.env.DB, userId).catch(() => 'zh' as const)) });
      })
      .finally(async () => {
        clearInterval(heartbeat);
        await chain;
        await writer.close().catch(() => {});
      });
    this.ctx.waitUntil(done);

    return new Response(readable, {
      headers: { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache', Connection: 'keep-alive' },
    });
  }

  /** The user cleared the chat: stop the reply in flight and drop queued turns, so nothing lands in the fresh one. */
  async resetChat(): Promise<void> {
    this.epoch += 1;
    this.chatSeq += 1;
    this.chatAbort?.abort();
    this.chatAbort = null;
  }

  /** Non-streaming fallback for when a proxy drops SSE. */
  async chatOnce(userId: string, turn: ChatTurnInput): Promise<{ message: ChatMessage | null; reaction: string | null }> {
    if (turn.retry && turn.userMsg) {
      const settled = await this.settledRetry(userId, turn.userMsg);
      if (settled?.timedOut) throw new Error('retried turn still has no reply');
      if (settled) return settled;
    }
    return this.runTurn(userId, { ...turn, retry: false }, { onToken: () => {}, onToolEvent: () => {} });
  }

  /**
   * The photos this turn shows the model: the message's own, plus those on earlier messages it answers
   * together with (sent after the last reply). Loaded from R2 as data URLs; at most MAX_TURN_PHOTOS, newest kept.
   */
  private async turnPhotos(userId: string, userMsg: ChatMessage, history: ChatMessage[]): Promise<{ images: string[]; imageMessageIds: string[] } | null> {
    const unanswered: ChatMessage[] = [];
    for (let i = history.length - 1; i >= 0 && history[i].role === 'user'; i--) unanswered.unshift(history[i]);
    const withImages = [...unanswered, userMsg].filter((m) => m.images?.length);
    if (!withImages.length) return null;
    const urls = withImages.flatMap((m) => m.images ?? []).slice(-MAX_TURN_PHOTOS);
    try {
      const images = await loadChatImages(this.env, userId, urls);
      return { images, imageMessageIds: withImages.map((m) => m.id) };
    } catch (err) {
      console.error('load chat images failed', err instanceof Error ? err.message : err);
      return null;
    }
  }

  /**
   * The documents this turn reads: on the message itself and on earlier messages it answers together with,
   * like turnPhotos. Their text is reloaded from R2 (so a retried turn reads it too); at most MAX_TURN_FILES, newest kept.
   */
  private async turnFiles(userId: string, userMsg: ChatMessage, history: ChatMessage[]): Promise<{ files: TurnFile[]; fileMessageIds: string[] } | null> {
    const unanswered: ChatMessage[] = [];
    for (let i = history.length - 1; i >= 0 && history[i].role === 'user'; i--) unanswered.unshift(history[i]);
    const withFiles = [...unanswered, userMsg].filter((m) => m.files?.length);
    if (!withFiles.length) return null;
    try {
      const files = (await loadChatFiles(this.env, userId, withFiles)).slice(-MAX_TURN_FILES);
      return { files, fileMessageIds: withFiles.map((m) => m.id) };
    } catch (err) {
      console.error('load chat files failed', err instanceof Error ? err.message : err);
      return null;
    }
  }

  /** Remembers which message delivered each attached file, so the app can jump back to it. */
  private async linkAttachments(userId: string, message: ChatMessage): Promise<void> {
    const paths = message.toolEvents.filter((e) => e.file && e.status === 'done').map((e) => e.file!.path);
    try {
      await linkFilesToMessage(this.env, userId, [...new Set(paths)], message.id);
    } catch (err) {
      console.error('link attachments failed', err instanceof Error ? err.message : err);
    }
  }

  // Task relay ----------------------------------------------------------------

  /**
   * A background task finished, failed, or has a question: the router tells the user in its own
   * voice (one short no-tools turn), with a task card attached, and pushes it.
   */
  async relayTask(userId: string, taskId: string, kind: 'done' | 'failed' | 'question'): Promise<void> {
    await this.enqueue(async () => {
      // The relay is timestamped when it starts, not when its reply is saved: a message the user
      // sends while it's being written then sorts after it, with its own answer right below it.
      const startedAt = new Date().toISOString();
      const store = this.store;
      const task = await new TaskStore(this.env.DB).get(userId, taskId);
      if (!task) return;
      // Recurring routine reports are read in Discover, not chat. One-time reminders and questions still come here.
      if (kind !== 'question' && task.origin === 'routine' && task.routineId && !(await store.getRoutine(userId, task.routineId))?.runOnce) return;
      const lang = await userLang(this.env.DB, userId);
      const t = (zh: string, en: string) => tr(lang, zh, en);
      const what = task.origin === 'routine' ? `定时任务「${task.title}」` : `「${task.title}」`;
      const input = lang === 'en'
        ? englishRelay(task, kind)
        : kind === 'done'
          ? `[后台任务回报] ${what}做完了${task.origin === 'routine' ? '（用户没在等，这是到点自动跑的，开头点明是哪个定时任务）' : ''}。\n结论：${task.resultSummary ?? ''}\n\n完整报告：\n${(task.result ?? '').slice(0, 6000)}\n\n用你的口吻把结果发给用户。如果报告本身就是用户要拿来用的东西（计划、行程、简报、清单、推荐、草稿），直接把它的内容发出来：时间、地点、名字、数字都写上，按聊天气泡格式，需要时用短列表，砍掉铺垫和用户不会照着做的细节。不要只说“整理好了一份 X”而不给内容。接上刚才的聊天：用户正在做的事、已经定下的计划，回报要跟它对上，重复的部分一句带过，有冲突就直说哪个该改，别像没聊过一样。只有长篇调研或分析，才只说最重要的结论（1–3 句），其余留在任务卡片里。`
          : kind === 'failed'
            ? `[后台任务回报] ${what}没做成：${(task.error ?? '未知错误').slice(0, 300)}\n用一两句告诉用户，并说可以怎么办（比如换个说法再让你做）。`
            : `[后台任务回报] 「${task.title}」需要问用户一个问题：${task.question ?? ''}\n用你的口吻把问题转达给用户，一两句，让用户直接回复你。`;

      let content: string;
      try {
        const history = (await store.listMessages(userId, 30)).filter((m) => !(m.role === 'user' && m.createdAt > startedAt)).slice(-20);
        content = (await runAgentTurn(userId, input, store, this.env, { onToken: () => {}, onToolEvent: () => {} }, { history, mode: 'relay', trace: { tags: [`task-${kind}`], metadata: { taskId }, flush: (p) => this.ctx.waitUntil(p) } })).content;
      } catch (err) {
        console.error('relay failed', taskId, err instanceof Error ? err.message : err);
        content =
          kind === 'done'
            ? t(`「${task.title}」弄好了：${task.resultSummary ?? ''}`, `"${task.title}" is done: ${task.resultSummary ?? ''}`)
            : kind === 'failed'
              ? t(`「${task.title}」这次没做成，换个说法再让我试试？`, `"${task.title}" didn't work out this time. Put it another way and I'll try again?`)
              : t(`「${task.title}」想问你：${task.question ?? ''}`, `"${task.title}" has a question: ${task.question ?? ''}`);
      }

      const card: ToolEvent = {
        id: shortId('tool'),
        name: 'task_result',
        label: kind === 'done' ? t('任务完成', 'Task done') : kind === 'failed' ? t('任务没做成', "Task didn't work") : t('任务有个问题', 'Task has a question'),
        status: kind === 'failed' ? 'error' : 'done',
        detail: (kind === 'question' ? task.question : kind === 'done' ? task.resultSummary : task.error) ?? task.title,
        color: kind === 'failed' ? 'blush' : 'sky',
        taskId,
      };
      // What the task (and its sub-tasks) made rides along as attachments.
      const family = [taskId, ...(await new TaskStore(this.env.DB).listChildren(userId, taskId)).map((t) => t.id)];
      const spaces = kind === 'done' ? await spaceCards(this.env, userId, family) : [];
      const files =
        kind === 'done'
          ? (await filesForTasks(this.env, userId, family)).slice(0, 8)
          : [];
      const attachments: ToolEvent[] = files.map((f) => ({
        id: shortId('tool'),
        name: 'task_file',
        label: t('文件', 'File'),
        status: 'done',
        detail: f.path,
        color: 'mint',
        file: { path: f.path, size: f.size, mime: f.mime },
      }));
      const message = await store.addMessage(userId, { role: 'assistant', content, toolEvents: [card, ...spaces, ...attachments], createdAt: startedAt });
      await this.linkAttachments(userId, message);
      await this.broadcast({ type: 'message', message });
      const { personaName } = await store.getPublicSettings(userId);
      await pushToUser(store, this.env, userId, {
        title: personaName || 'Naiwa',
        body: pushPreview(content) || task.title,
        threadId: 'chat',
        sound: catchphraseSound(content),
        data: { kind: 'chat', messageId: message.id, taskId },
      });
    });
  }
}

/** What the chat agent is told when a task reports back, for a user whose app is in English. */
function englishRelay(task: AgentTask, kind: 'done' | 'failed' | 'question'): string {
  const what = task.origin === 'routine' ? `the routine "${task.title}"` : `"${task.title}"`;
  if (kind === 'question') {
    return `[Background task report] "${task.title}" needs to ask the user something: ${task.question ?? ''}\nPass the question on in your own voice, in one or two sentences, so the user can simply answer you.`;
  }
  if (kind === 'failed') {
    return `[Background task report] ${what} didn't work: ${(task.error ?? 'unknown error').slice(0, 300)}\nTell the user in a sentence or two, and what they could do about it (such as asking in other words).`;
  }
  return `[Background task report] ${what} is done${task.origin === 'routine' ? ' (the user was not waiting: it ran by itself at its time, so open by saying which routine this is)' : ''}.\nConclusion: ${task.resultSummary ?? ''}\n\nFull report:\n${(task.result ?? '').slice(0, 6000)}\n\nSend the user the result in your own voice, in English unless they write to you in another language. If the report is itself the thing they asked for (a plan, an itinerary, a briefing, a list, recommendations, a draft), send its content: times, places, names and numbers included, as chat bubbles, with a short list where it helps, minus the build-up and any detail they wouldn't act on. Don't just say "I put together an X" without giving it. Pick up from the conversation: the report has to fit what they are doing and what is already decided; pass over what they know in half a sentence, say plainly what should change if something conflicts, and don't sound as if you had never talked. Only for long research or analysis, give just the main conclusions (1 to 3 sentences) and leave the rest in the task card.`;
}
