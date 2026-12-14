import { DurableObject } from 'cloudflare:workers';
import { shortId } from '../auth';
import { D1AgentStore } from '../d1Store';
import { REACT_TOOL_NAME, runAgentTurn } from '../llm';
import { filesForTasks, linkFilesToMessage } from '../computer/sessions';
import { catchphraseSound, pushChatFailure, pushChatReply, pushPreview, pushToUser } from '../push';
import type { ChatMessage, ToolEvent, WorkerEnv } from '../types';
import type { RouterEvent } from './tasks';
import { TaskStore } from './taskStore';

/** What a chat turn answers: a typed message (saved already), or a reaction tap (no user message). */
export interface ChatTurnInput {
  input: string;
  userMsg: ChatMessage | null;
}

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
    return this.enqueue(async () => {
      // A newer message came in while this one waited: that turn answers both.
      if (seq !== this.chatSeq) return { message: null, reaction: null };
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
        const result = await runAgentTurn(
          userId,
          turn.input,
          store,
          this.env,
          sink,
          // A reaction turn has no user message to react to, and Naiwa may stay silent.
          turn.userMsg
            ? { history, mode: 'router', reactTarget: turn.userMsg.id, emit: (ev) => void this.broadcast(ev), signal: abort.signal, trace: { seed: turn.userMsg.id, flush: (p) => this.ctx.waitUntil(p) } }
            : { history, mode: 'router', allowSilent: true, emit: (ev) => void this.broadcast(ev), signal: abort.signal, trace: { tags: ['reaction-turn'], flush: (p) => this.ctx.waitUntil(p) } },
        );
        const reaction = result.reaction ?? null;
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
  }

  private chatStream(userId: string, turn: ChatTurnInput): Response {
    const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
    const writer = writable.getWriter();
    const encoder = new TextEncoder();
    let chain: Promise<void> = Promise.resolve();
    const write = (text: string) => {
      chain = chain.then(() => writer.write(encoder.encode(text))).catch(() => {});
    };
    const send = (event: string, data: unknown) => write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);

    if (turn.userMsg) send('user_message', turn.userMsg);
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
      .catch((err) => send('error', { error: err instanceof Error ? err.message : String(err) }))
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

  /** Non-streaming fallback for when a proxy drops SSE. */
  async chatOnce(userId: string, turn: ChatTurnInput): Promise<{ message: ChatMessage | null; reaction: string | null }> {
    return this.runTurn(userId, turn, { onToken: () => {}, onToolEvent: () => {} });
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
      const what = task.origin === 'routine' ? `定时任务「${task.title}」` : `「${task.title}」`;
      const input =
        kind === 'done'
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
            ? `「${task.title}」弄好了：${task.resultSummary ?? ''}`
            : kind === 'failed'
              ? `「${task.title}」这次没做成，换个说法再让我试试？`
              : `「${task.title}」想问你：${task.question ?? ''}`;
      }

      const card: ToolEvent = {
        id: shortId('tool'),
        name: 'task_result',
        label: kind === 'done' ? 'Task done' : kind === 'failed' ? 'Task failed' : 'Task question',
        status: kind === 'failed' ? 'error' : 'done',
        detail: (kind === 'question' ? task.question : kind === 'done' ? task.resultSummary : task.error) ?? task.title,
        color: kind === 'failed' ? 'blush' : 'sky',
        taskId,
      };
      // What the task (and its sub-tasks) made rides along as attachments.
      const files =
        kind === 'done'
          ? (await filesForTasks(this.env, userId, [taskId, ...(await new TaskStore(this.env.DB).listChildren(userId, taskId)).map((t) => t.id)])).slice(0, 8)
          : [];
      const attachments: ToolEvent[] = files.map((f) => ({
        id: shortId('tool'),
        name: 'task_file',
        label: 'File',
        status: 'done',
        detail: f.path,
        color: 'mint',
        file: { path: f.path, size: f.size, mime: f.mime },
      }));
      const message = await store.addMessage(userId, { role: 'assistant', content, toolEvents: [card, ...attachments], createdAt: startedAt });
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
