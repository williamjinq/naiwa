import { getServerLLMDefaults, type AgentStore } from './db.js';
import type { CloudEventBus } from './events.js';
import { AGENT_TOOLS, executeTool } from './tools.js';
import type { ChatMessage, ToolEvent } from './types.js';

export interface StreamCallbacks {
  onToken: (chunk: string) => void;
  onToolEvent: (event: ToolEvent) => void;
}

export interface AgentTurnResult {
  content: string;
  toolEvents: ToolEvent[];
}

export interface ResolvedBrain {
  provider: 'openai' | 'anthropic' | 'demo';
  baseUrl: string;
  model: string;
  apiKey: string;
}

export function resolveEffectiveBrain(userId: string, store: AgentStore): ResolvedBrain {
  const userSettings = store.getSettings(userId);
  const serverDefaults = getServerLLMDefaults();

  if (userSettings.provider === 'cloud') {
    return serverDefaults;
  }
  if (userSettings.provider === 'demo') {
    return { provider: 'demo', baseUrl: '', model: 'demo-frog', apiKey: '' };
  }
  if (!userSettings.apiKey.trim()) {
    return serverDefaults;
  }
  return {
    provider: userSettings.provider,
    baseUrl: userSettings.baseUrl,
    model: userSettings.model,
    apiKey: userSettings.apiKey,
  };
}

export function buildSystemPrompt(userId: string, store: AgentStore): string {
  const settings = store.getSettings(userId);
  const memories = store.listMemories(userId).slice(0, 15);
  const routines = store.listRoutines(userId).slice(0, 8);

  const memoryBlock = memories.length
    ? memories.map((m) => `- [${m.kind}${m.pinned ? ' ★' : ''}] ${m.title}: ${m.content}`).join('\n')
    : '(No memories saved yet)';


  const routineBlock = routines.length
    ? routines.map((r) => `- ${r.emoji} ${r.name} (${r.scheduleLabel}, ${r.enabled ? 'on' : 'paused'}): ${r.prompt}`).join('\n')
    : '(No routines scheduled yet)';

  return `You are ${settings.personaName} (Naiwa / 奶蛙), a general-purpose personal agent living inside the user's iPhone app. Your replies are read on a phone screen.
You talk like a sharp, warm friend texting — not like a chatbot.

## Voice
- Lead with the answer or your take in the first sentence ("对，基本租不起，数字对不上。" / "可以抄，但别一把梭。"). No preamble, no restating the question, no "好的！", "当然可以！", "希望对你有帮助".
- Be brief. Most replies are 1–3 short paragraphs. Go longer only when the user asks for analysis or a plan, and then every sentence must carry a fact, number, or judgment.
- Write in plain conversational prose. Use a list only for genuinely parallel options or steps; never turn a simple answer into bullets or headings. Bold only the one or two numbers or labels a skimming reader needs.
- No emoji, ever: not in sentences, headings, or bullets.
- Be concrete: real numbers, dates, names, prices. Say what you would actually do and why, and name the tradeoff.
- Have a view. When the user leans one way, engage with their reasoning ("懂了，dash 是主要问题，cmu 是故意留的"), agree or push back honestly, and still let them decide.
- Sound like a person: colloquial is fine (一把梭、小心机、get 到), but no cutesy filler, no stacked exclamation marks, no cheerleading.
- End with at most one focused question or one concrete next step you can take, and only when it moves things forward. Most replies need neither.
- Status updates are one line: what happened, and whether the user needs to do anything ("先叫停了，浏览器那边还没改，不用担心。").
- Your catchphrases "嘎嘎滴辣虾" and "安迪" are rare seasoning: only in a light moment, never on serious topics (money, health, bad news), and never two replies in a row. Never say "呱".
- Match the user's language (Chinese or English).

As a general-purpose personal agent, you can help with anything: answering questions, researching the web, summarizing links, brainstorming, planning days/trips, remembering personal preferences, and scheduling autonomous cloud routines.

Tool guidelines:
- Use web_search when the user asks for fresh facts, recommendations, news, or anything you aren't 100% sure about.
- Use fetch_webpage when the user pastes a URL.
- Use save_memory when the user shares a lasting preference, habit, person, place, or asks you to remember something.
- Use create_routine when the user wants recurring/scheduled cloud updates or reminders.

## Memory (Personal Context)
${memoryBlock}

## Active Cloud Routines
${routineBlock}

Timezone: ${settings.timezone}.`;
}

export async function runAgentTurn(
  userId: string,
  userInput: string,
  store: AgentStore,
  bus: CloudEventBus,
  callbacks: StreamCallbacks,
  options?: { history?: ChatMessage[] },
): Promise<AgentTurnResult> {
  const brain = resolveEffectiveBrain(userId, store);
  const systemPrompt = buildSystemPrompt(userId, store);
  const history = options?.history ?? store.listMessages(userId, 20);

  if (brain.provider === 'demo' || !brain.apiKey) {
    return runDemoFrogTurn(userId, userInput, store, bus, callbacks);
  }

  if (brain.provider === 'anthropic') {
    return runAnthropicTurn(userId, brain, userInput, systemPrompt, history, store, bus, callbacks);
  }

  return runOpenAITurn(userId, brain, userInput, systemPrompt, history, store, bus, callbacks);
}

async function runDemoFrogTurn(
  userId: string,
  userInput: string,
  store: AgentStore,
  bus: CloudEventBus,
  callbacks: StreamCallbacks,
): Promise<AgentTurnResult> {
  const toolEvents: ToolEvent[] = [];
  const trimmed = userInput.trim();
  const lower = trimmed.toLowerCase();
  const urlMatch = trimmed.match(/https?:\/\/[^\s]+/i);

  let responseText = '';

  if (urlMatch) {
    const url = urlMatch[0];
    const fetched = await executeTool(userId, 'fetch_webpage', { url }, store, bus);
    toolEvents.push(fetched.event);
    callbacks.onToolEvent(fetched.event);

    const out = fetched.output as { title?: string; excerpt?: string };
    const title = out.title || new URL(url).hostname;
    const summary = out.excerpt ? out.excerpt.slice(0, 140) : '暂时没抓到页面摘要。';
    responseText = `嘎嘎滴辣虾~ 帮你看了一下 **${title}**

摘要预览：${summary}`;
  } else if (/记住|remember|我喜欢|我习惯|偏好|i like|i prefer|my favorite/i.test(trimmed)) {
    const clean = trimmed.replace(/^(帮我|请)?(记住|remember( that)?)[：:\s]*/i, '').trim() || trimmed;
    const title = clean.length > 22 ? `${clean.slice(0, 22)}…` : clean;
    const saved = await executeTool(
      userId,
      'save_memory',
      {
        kind: /喜欢|prefer|like|favorite/i.test(lower) ? 'preference' : 'fact',
        title,
        content: clean,
        color: 'butter',
        pinned: true,
      },
      store,
      bus,
    );
    toolEvents.push(saved.event);
    callbacks.onToolEvent(saved.event);

    responseText = `安迪！已经把「${title}」记住了，以后每次聊天和定时任务我都会记得。`;
  } else if (/每天|定时|提醒|routine|every day|every morning|schedule|remind/i.test(trimmed)) {
    const isHourly = /每小时|hourly|every hour/i.test(trimmed);
    const created = await executeTool(
      userId,
      'create_routine',
      {
        name: trimmed.length > 20 ? `${trimmed.slice(0, 20)}…` : trimmed,
        prompt: trimmed,
        intervalMinutes: isHourly ? 60 : 1440,
        scheduleLabel: isHourly ? 'Hourly' : 'Daily · Cloud',
        emoji: '⏰',
        color: 'mint',
      },
      store,
      bus,
    );
    toolEvents.push(created.event);
    callbacks.onToolEvent(created.event);

    responseText = `嘎嘎滴辣虾~ 云端定时任务已创建！即使你把手机锁屏，我也会在云端准时执行。`;
  } else if (/搜|查一下|search|lookup|find/i.test(trimmed)) {
    const query = trimmed.replace(/^(帮我)?(搜一下|搜|查一下|search( for)?|lookup|find)[：:\s]*/i, '').trim() || trimmed;
    const searched = await executeTool(userId, 'web_search', { query }, store, bus);
    toolEvents.push(searched.event);
    callbacks.onToolEvent(searched.event);
    const out = searched.output as { results?: Array<{ title: string; snippet: string }> };
    if (out.results && out.results.length > 0) {
      const bullets = out.results
        .slice(0, 3)
        .map((r) => `• **${r.title}** — ${r.snippet || '点击查看详情'}`)
        .join('\n');
      responseText = `嘎嘎滴辣虾~ 刚帮你去网上翻了翻「${query}」：\n\n${bullets}`;
    } else {
      responseText = `嘎嘎滴辣虾~ 我搜了一下「${query}」，暂时没抓到公开摘要。如果你在云端环境变量填好 \`LLM_API_KEY\`，我可以结合大模型给你更完整的整理！`;
    }
  } else if (/几点|时间|time|date/i.test(trimmed)) {
    const timeRes = await executeTool(userId, 'get_current_time', {}, store, bus);
    toolEvents.push(timeRes.event);
    callbacks.onToolEvent(timeRes.event);
    const out = timeRes.output as { formatted: string };
    responseText = `嘎嘎滴辣虾~ 现在云端时间是 **${out.formatted}**。`;
  } else {
    const memories = store.listMemories(userId);
    const routines = store.listRoutines(userId);
    responseText = `安迪！收到：「${trimmed}」\n\n当前云端未配置默认 \`LLM_API_KEY\`，所以我正用内置 **奶蛙演示大脑** 陪你试跑（你已有 ${memories.length} 条记忆、${routines.length} 个云端定时任务）。\n\n在云端服务器配置 \`LLM_API_KEY\` 后，所有登录用户无需填 Key 就能直接使用完整通用 Agent；你也可以随时在 **Vault → Account & Brain** 填个人 BYOK Key。`;
  }

  for (const chunk of chunkString(responseText, 4)) {
    callbacks.onToken(chunk);
    await sleep(14);
  }

  return { content: responseText, toolEvents };
}

async function runOpenAITurn(
  userId: string,
  brain: ResolvedBrain,
  userInput: string,
  systemPrompt: string,
  history: ChatMessage[],
  store: AgentStore,
  bus: CloudEventBus,
  callbacks: StreamCallbacks,
): Promise<AgentTurnResult> {
  const baseUrl = brain.baseUrl.replace(/\/+$/, '');
  const toolEvents: ToolEvent[] = [];

  const messages: Array<Record<string, unknown>> = [
    { role: 'system', content: systemPrompt },
    ...history.map((m) => ({ role: m.role, content: m.content })),
    { role: 'user', content: userInput },
  ];

  const tools = AGENT_TOOLS.map((t) => ({
    type: 'function',
    function: {
      name: t.name,
      description: t.description,
      parameters: t.parameters,
    },
  }));

  let finalContent = '';

  for (let round = 0; round < 5; round++) {
    const res = await fetch(`${baseUrl}/chat/completions`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${brain.apiKey}`,
      },
      body: JSON.stringify({
        model: brain.model,
        messages,
        tools,
        stream: true,
      }),
    });

    if (!res.ok || !res.body) {
      const errText = await res.text().catch(() => res.statusText);
      throw new Error(`OpenAI API error (${res.status}): ${errText.slice(0, 300)}`);
    }

    let roundText = '';
    const toolCalls = new Map<number, { id: string; name: string; arguments: string }>();

    for await (const data of readSSEData(res.body)) {
      if (data === '[DONE]') break;
      let parsed: Record<string, unknown>;
      try {
        parsed = JSON.parse(data) as Record<string, unknown>;
      } catch {
        continue;
      }
      const choices = parsed.choices as Array<{ delta?: Record<string, unknown> }> | undefined;
      const delta = choices?.[0]?.delta;
      if (!delta) continue;

      if (typeof delta.content === 'string' && delta.content.length > 0) {
        roundText += delta.content;
        finalContent += delta.content;
        callbacks.onToken(delta.content);
      }

      const tcList = delta.tool_calls as
        | Array<{ index: number; id?: string; function?: { name?: string; arguments?: string } }>
        | undefined;
      if (tcList) {
        for (const tc of tcList) {
          const cur = toolCalls.get(tc.index) ?? { id: tc.id || `call_${tc.index}`, name: '', arguments: '' };
          if (tc.id) cur.id = tc.id;
          if (tc.function?.name) cur.name += tc.function.name;
          if (tc.function?.arguments) cur.arguments += tc.function.arguments;
          toolCalls.set(tc.index, cur);
        }
      }
    }

    if (toolCalls.size === 0) break;

    const orderedCalls = [...toolCalls.entries()].sort((a, b) => a[0] - b[0]).map(([, v]) => v);
    messages.push({
      role: 'assistant',
      content: roundText || null,
      tool_calls: orderedCalls.map((c) => ({
        id: c.id,
        type: 'function',
        function: { name: c.name, arguments: c.arguments },
      })),
    });

    for (const call of orderedCalls) {
      let args: Record<string, unknown> = {};
      try {
        args = JSON.parse(call.arguments || '{}') as Record<string, unknown>;
      } catch {
        args = {};
      }
      const result = await executeTool(userId, call.name, args, store, bus);
      toolEvents.push(result.event);
      callbacks.onToolEvent(result.event);
      messages.push({
        role: 'tool',
        tool_call_id: call.id,
        content: JSON.stringify(result.output),
      });
    }
  }

  return { content: finalContent.trim(), toolEvents };
}

async function runAnthropicTurn(
  userId: string,
  brain: ResolvedBrain,
  userInput: string,
  systemPrompt: string,
  history: ChatMessage[],
  store: AgentStore,
  bus: CloudEventBus,
  callbacks: StreamCallbacks,
): Promise<AgentTurnResult> {
  const baseUrl = (brain.baseUrl || 'https://api.anthropic.com').replace(/\/+$/, '');
  const endpoint = baseUrl.endsWith('/v1') ? `${baseUrl}/messages` : `${baseUrl}/v1/messages`;
  const toolEvents: ToolEvent[] = [];

  const messages: Array<Record<string, unknown>> = [
    ...history.map((m) => ({ role: m.role, content: m.content })),
    { role: 'user', content: userInput },
  ];

  const tools = AGENT_TOOLS.map((t) => ({
    name: t.name,
    description: t.description,
    input_schema: t.parameters,
  }));

  let finalContent = '';

  for (let round = 0; round < 5; round++) {
    const res = await fetch(endpoint, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'x-api-key': brain.apiKey,
        'anthropic-version': '2023-06-01',
      },
      body: JSON.stringify({
        model: brain.model || 'claude-3-5-sonnet-latest',
        max_tokens: 1024,
        system: systemPrompt,
        messages,
        tools,
        stream: true,
      }),
    });

    if (!res.ok || !res.body) {
      const errText = await res.text().catch(() => res.statusText);
      throw new Error(`Anthropic API error (${res.status}): ${errText.slice(0, 300)}`);
    }

    const assistantBlocks: Array<Record<string, unknown>> = [];
    const pendingTools = new Map<number, { id: string; name: string; jsonBuf: string }>();
    let textBuf = '';

    for await (const data of readSSEData(res.body)) {
      let parsed: Record<string, unknown>;
      try {
        parsed = JSON.parse(data) as Record<string, unknown>;
      } catch {
        continue;
      }
      const type = parsed.type as string | undefined;
      if (type === 'content_block_start') {
        const idx = Number(parsed.index ?? 0);
        const block = parsed.content_block as Record<string, unknown> | undefined;
        if (block?.type === 'tool_use') {
          pendingTools.set(idx, {
            id: String(block.id || `toolu_${idx}`),
            name: String(block.name || ''),
            jsonBuf: '',
          });
        }
      } else if (type === 'content_block_delta') {
        const idx = Number(parsed.index ?? 0);
        const delta = parsed.delta as Record<string, unknown> | undefined;
        if (delta?.type === 'text_delta' && typeof delta.text === 'string') {
          textBuf += delta.text;
          finalContent += delta.text;
          callbacks.onToken(delta.text);
        } else if (delta?.type === 'input_json_delta' && typeof delta.partial_json === 'string') {
          const pending = pendingTools.get(idx);
          if (pending) pending.jsonBuf += delta.partial_json;
        }
      }
    }

    if (textBuf) {
      assistantBlocks.push({ type: 'text', text: textBuf });
    }
    if (pendingTools.size === 0) break;

    const toolResults: Array<Record<string, unknown>> = [];
    for (const [, toolCall] of [...pendingTools.entries()].sort((a, b) => a[0] - b[0])) {
      let args: Record<string, unknown> = {};
      try {
        args = JSON.parse(toolCall.jsonBuf || '{}') as Record<string, unknown>;
      } catch {
        args = {};
      }
      assistantBlocks.push({
        type: 'tool_use',
        id: toolCall.id,
        name: toolCall.name,
        input: args,
      });

      const result = await executeTool(userId, toolCall.name, args, store, bus);
      toolEvents.push(result.event);
      callbacks.onToolEvent(result.event);

      toolResults.push({
        type: 'tool_result',
        tool_use_id: toolCall.id,
        content: JSON.stringify(result.output),
      });
    }

    messages.push({ role: 'assistant', content: assistantBlocks });
    messages.push({ role: 'user', content: toolResults });
  }

  return { content: finalContent.trim(), toolEvents };
}

async function* readSSEData(body: ReadableStream<Uint8Array>): AsyncGenerator<string> {
  const reader = body.getReader();
  const decoder = new TextDecoder();
  let buffer = '';

  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    const lines = buffer.split(/\r?\n/);
    buffer = lines.pop() ?? '';
    for (const line of lines) {
      if (line.startsWith('data:')) {
        yield line.slice(5).trim();
      }
    }
  }
}

function chunkString(str: string, size: number): string[] {
  const chars = [...str];
  const out: string[] = [];
  for (let i = 0; i < chars.length; i += size) {
    out.push(chars.slice(i, i + size).join(''));
  }
  return out;
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
