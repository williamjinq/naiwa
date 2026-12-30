import { LANGUAGE_KEY, parseLang, ROUTINE_NOTE, tr, userLang, type Lang } from './i18n';
import { VERSION } from './version';
import { spacePlan } from './spacePlan';
import { Hono, type Context } from 'hono';
import { cors } from 'hono/cors';
import { streamSSE } from 'hono/streaming';
import { D1AgentStore, DREAM_LOG_KEY, LAST_DREAM_AT_KEY, MEMORY_PROFILE_KEY } from './d1Store';
import { dreamDueUsers, dreamForUser } from './dream';
import { normalizeReaction, resolveEffectiveBrain, type ResolvedBrain } from './llm';
import { BYO_PROVIDERS, defaultBaseUrl, isProvider, listModels, normalizeBaseUrl, testBrain, type ByoProvider } from './brainSettings';
import { generateRandomBase64Url, sha256Base64Url, verifyAppleIdentityToken } from './oauth';
import { pushToUser } from './push';
import { MAX_SAVED_BYTES, parseSaved, SavedStore } from './saved';
import { cleanFields, isPersonalInfoType, PersonalInfoStore } from './personalInfo';
import type { ChatTurnInput } from './agent/router';
import { cancelTask, messageTask, routerStub, startTask } from './agent/tasks';
import { TaskStore } from './agent/taskStore';
import { CONNECTOR_PUBLIC_PATHS, connectorRoutes } from './connectors/routes';
import { computerRoutes } from './computer/routes';
import { patrolDueUsers } from './notices/scan';
import { lastHit, watchBrief } from './notices/checks';
import { noticeTaskEnded } from './notices/tools';
import { noticeRoutes } from './notices/routes';
import { imageRoutes } from './imageRoutes';
import { sweepImages } from './images';
import { spaceRoutes } from './spaces/routes';
import { sweepComputers } from './computer/sessions';
import { turnErrorText } from './llm';
import { shortId } from './auth';
import { deleteAllChatImages, deleteChatImages, getChatImage, parseChatImages, storeChatImages, type ChatImage } from './chatImages';
import { deleteAllChatFiles, deleteChatFiles, parseChatFiles, storeChatFiles, type ChatFileUpload } from './chatFiles';
import type {
  ChatMessage,
  LLMProvider,
  MemoryKind,
  Routine,
  RoutineRun,
  StickerColor,
  UserProfile,
  WorkerEnv,
} from './types';

type AppEnv = {
  Bindings: WorkerEnv;
  Variables: {
    store: D1AgentStore;
    user: UserProfile;
    sessionToken: string;
    /** The app's language on this request, else the user's last one. */
    lang: Lang;
  };
};

const app = new Hono<AppEnv>();

app.use('*', cors());

// Anything that throws: a short human line for the app, the details only in the logs.
app.onError((err, c) => {
  console.error(`${c.req.method} ${new URL(c.req.url).pathname} failed`, err);
  const lang = c.get('lang') ?? parseLang(c.req.header('X-Naiwa-Language')) ?? 'zh';
  return c.json({ error: tr(lang, '奶蛙这边出了点问题，稍后再试一下', 'Something went wrong on Naiwa\'s side. Try again in a moment.') }, 500);
});

app.use('*', async (c, next) => {
  c.set('store', new D1AgentStore(c.env.DB, c.env));
  return next();
});

app.get('/health', (c) =>
  c.json({
    ok: true,
    service: 'naiwa-cf-worker',
    version: VERSION,
    model: c.env.LLM_MODEL || 'gemini-4-neon',
    time: new Date().toISOString(),
  }),
);

// For the Mac host process (../mac) only: its gateway never forwards /internal, and without the host key (any
// cloud deployment) these routes don't exist.
app.use('/internal/*', async (c, next) => {
  const key = c.env.NAIWA_HOST_KEY || '';
  const [given, want] = await Promise.all([sha256Base64Url(c.req.header('X-Naiwa-Key') || ''), sha256Base64Url(key)]);
  if (key.length < 32 || given !== want) return c.json({ error: 'Not found' }, 404);
  return next();
});

/** A session for this Mac's owner, once a phone has presented a valid pairing code. */
app.post('/internal/session', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as { name?: string };
  return c.json(await c.get('store').upsertOAuthUser({ provider: 'mac', providerSub: 'owner', email: 'owner@naiwa.local', displayName: body.name || null, language: parseLang(c.req.header('X-Naiwa-Language')) }));
});

app.post('/internal/tick', (c) => {
  c.executionCtx.waitUntil(everyMinute(Date.now(), c.env));
  return c.json({ ok: true });
});

// Public Auth Providers Discovery
app.get('/api/auth/providers', (c) =>
  c.json({
    apple: true,
    google: Boolean(c.env.GOOGLE_CLIENT_ID && c.env.GOOGLE_CLIENT_SECRET),
    email: true,
  }),
);

// Public Auth Routes (Email, Apple, Google)
app.post('/api/auth/register', async (c) => {
  const store = c.get('store');
  const body = (await c.req.json().catch(() => ({}))) as {
    email?: string;
    password?: string;
    displayName?: string;
  };
  const email = (body.email || '').trim();
  const password = body.password || '';
  if (!email || !email.includes('@')) {
    return c.json({ error: 'Please enter a valid email address.' }, 400);
  }
  if (password.length < 6) {
    return c.json({ error: 'Password must be at least 6 characters.' }, 400);
  }
  try {
    const result = await store.registerUser({ email, password, displayName: body.displayName, language: parseLang(c.req.header('X-Naiwa-Language')) });
    return c.json(result, 201);
  } catch (err) {
    if (err instanceof Error && err.message === 'EMAIL_EXISTS') {
      return c.json({ error: 'An account with this email already exists.' }, 409);
    }
    return c.json({ error: 'Registration failed.' }, 500);
  }
});

app.post('/api/auth/login', async (c) => {
  const store = c.get('store');
  const body = (await c.req.json().catch(() => ({}))) as { email?: string; password?: string };
  const email = (body.email || '').trim();
  const password = body.password || '';
  if (!email || !password) {
    return c.json({ error: 'Email and password are required.' }, 400);
  }
  const result = await store.authenticateUser(email, password);
  if (!result) {
    return c.json({ error: 'Incorrect email or password.' }, 401);
  }
  return c.json(result);
});

app.post('/api/auth/apple', async (c) => {
  const store = c.get('store');
  const body = (await c.req.json().catch(() => ({}))) as {
    identityToken?: string;
    fullName?: string;
    email?: string;
  };
  if (!body.identityToken) {
    return c.json({ error: 'Missing Apple identityToken.' }, 400);
  }
  try {
    const audience = (c.env.APPLE_BUNDLE_ID || '').trim();
    const claims = await verifyAppleIdentityToken(body.identityToken, audience);
    const result = await store.upsertOAuthUser({
      provider: 'apple',
      providerSub: claims.sub,
      email: claims.email || body.email || null,
      displayName: body.fullName || null,
      language: parseLang(c.req.header('X-Naiwa-Language')),
    });
    return c.json(result);
  } catch (err) {
    const message = err instanceof Error ? err.message : 'Apple sign-in verification failed.';
    return c.json({ error: message }, 401);
  }
});

app.get('/api/auth/google/start', async (c) => {
  const redirectScheme = c.req.query('scheme') || 'naiwa';
  const clientId = (c.env.GOOGLE_CLIENT_ID || '').trim();
  const clientSecret = (c.env.GOOGLE_CLIENT_SECRET || '').trim();

  if (!clientId || !clientSecret) {
    const errMsg = encodeURIComponent(
      'Google Sign-In needs GOOGLE_CLIENT_ID & GOOGLE_CLIENT_SECRET set on Cloudflare Worker.',
    );
    return c.redirect(`${redirectScheme}://auth?error=${errMsg}`);
  }

  const origin = new URL(c.req.url).origin;
  const redirectUri = `${origin}/api/auth/google/callback`;
  const state = generateRandomBase64Url(24);
  const codeVerifier = generateRandomBase64Url(32);
  const codeChallenge = await sha256Base64Url(codeVerifier);

  await c.get('store').createOAuthState(state, codeVerifier, redirectScheme);

  const authUrl = new URL('https://accounts.google.com/o/oauth2/v2/auth');
  authUrl.searchParams.set('client_id', clientId);
  authUrl.searchParams.set('redirect_uri', redirectUri);
  authUrl.searchParams.set('response_type', 'code');
  authUrl.searchParams.set('scope', 'openid email profile');
  authUrl.searchParams.set('state', state);
  authUrl.searchParams.set('code_challenge', codeChallenge);
  authUrl.searchParams.set('code_challenge_method', 'S256');
  authUrl.searchParams.set('prompt', 'select_account');

  return c.redirect(authUrl.toString());
});

app.get('/api/auth/google/callback', async (c) => {
  const store = c.get('store');
  const code = c.req.query('code') || '';
  const state = c.req.query('state') || '';
  const oauthError = c.req.query('error');

  const saved = state ? await store.consumeOAuthState(state) : null;
  const scheme = saved?.redirectScheme || 'naiwa';

  if (oauthError) {
    return c.redirect(`${scheme}://auth?error=${encodeURIComponent(oauthError)}`);
  }
  if (!code || !saved) {
    return c.redirect(`${scheme}://auth?error=${encodeURIComponent('Invalid or expired Google sign-in session.')}`);
  }

  try {
    const origin = new URL(c.req.url).origin;
    const redirectUri = `${origin}/api/auth/google/callback`;
    const tokenRes = await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({
        code,
        client_id: (c.env.GOOGLE_CLIENT_ID || '').trim(),
        client_secret: (c.env.GOOGLE_CLIENT_SECRET || '').trim(),
        redirect_uri: redirectUri,
        grant_type: 'authorization_code',
        code_verifier: saved.codeVerifier,
      }),
    });

    if (!tokenRes.ok) {
      const text = await tokenRes.text().catch(() => 'Token exchange failed');
      return c.redirect(`${scheme}://auth?error=${encodeURIComponent(text.slice(0, 120))}`);
    }

    const tokenJson = (await tokenRes.json()) as { access_token?: string };
    if (!tokenJson.access_token) {
      return c.redirect(`${scheme}://auth?error=${encodeURIComponent('Missing Google access token.')}`);
    }

    const userRes = await fetch('https://openidconnect.googleapis.com/v1/userinfo', {
      headers: { Authorization: `Bearer ${tokenJson.access_token}` },
    });
    if (!userRes.ok) {
      return c.redirect(`${scheme}://auth?error=${encodeURIComponent('Failed to load Google profile.')}`);
    }

    const profile = (await userRes.json()) as { sub?: string; email?: string; name?: string };
    if (!profile.sub) {
      return c.redirect(`${scheme}://auth?error=${encodeURIComponent('Google profile missing subject.')}`);
    }

    const auth = await store.upsertOAuthUser({
      provider: 'google',
      providerSub: profile.sub,
      email: profile.email || null,
      displayName: profile.name || null,
    });

    return c.redirect(`${scheme}://auth?token=${encodeURIComponent(auth.token)}`);
  } catch (err) {
    const msg = err instanceof Error ? err.message : 'Google sign-in failed.';
    return c.redirect(`${scheme}://auth?error=${encodeURIComponent(msg)}`);
  }
});

// Session Auth Middleware
const PUBLIC_AUTH_PATHS = new Set([
  '/api/auth/providers',
  '/api/auth/register',
  '/api/auth/login',
  '/api/auth/apple',
  '/api/auth/google/start',
  '/api/auth/google/callback',
  ...CONNECTOR_PUBLIC_PATHS,
]);

app.use('/api/*', async (c, next) => {
  if (PUBLIC_AUTH_PATHS.has(c.req.path)) {
    return next();
  }
  const header = c.req.header('Authorization') || '';
  const bearer = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
  const token = bearer || c.req.query('token') || '';
  if (!token) {
    return c.json({ error: 'Sign in required.' }, 401);
  }
  const user = await c.get('store').getUserBySessionToken(token);
  if (!user) {
    return c.json({ error: 'Session expired. Please sign in again.' }, 401);
  }
  c.set('user', user);
  c.set('sessionToken', token);
  // Kept for what happens without a request: background tasks, routines, pushes.
  const sent = parseLang(c.req.header('X-Naiwa-Language'));
  if (sent && sent !== (await c.get('store').getUserValue(user.id, LANGUAGE_KEY))) await c.get('store').setUserValue(user.id, LANGUAGE_KEY, sent);
  c.set('lang', sent ?? (await userLang(c.env.DB, user.id)));
  return next();
});

// Hold-to-talk: one short clip to text through Doubao Seed-ASR 2.0.
// The key is granted the streaming resource (volc.seedasr.sauc.duration), not the file "flash" one,
// so the whole clip is pushed through the bigmodel_nostream WebSocket and the final text is returned.
// https://www.volcengine.com/docs/6561/1354869
app.post('/api/voice/transcribe', async (c) => {
  const key = c.env.DOUBAO_SPEECH_API_KEY;
  if (!key) return c.json({ error: 'DOUBAO_SPEECH_API_KEY is not configured' }, 503);
  const body = (await c.req.json().catch(() => null)) as { audio?: string; format?: string } | null;
  if (!body?.audio || body.audio.length > 4_000_000 || body.format !== 'wav') {
    return c.json({ error: 'audio (base64 16 kHz mono 16-bit wav) is required' }, 400);
  }
  const started = Date.now();
  try {
    const text = await doubaoStreamASR(key, wavToPCM(base64ToBytes(body.audio)), c.get('user').id);
    return c.json({ text, ms: Date.now() - started });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return c.json({ error: `Transcription failed (${message})` }, 502);
  }
});

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** The samples of a RIFF/WAVE file (its `data` chunk); raw bytes are assumed to already be PCM. */
function wavToPCM(bytes: Uint8Array): Uint8Array {
  if (bytes.length < 12 || String.fromCharCode(...bytes.subarray(0, 4)) !== 'RIFF') return bytes;
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let i = 12;
  while (i + 8 <= bytes.length) {
    const id = String.fromCharCode(...bytes.subarray(i, i + 4));
    const size = view.getUint32(i + 4, true);
    if (id === 'data') return bytes.subarray(i + 8, Math.min(bytes.length, i + 8 + size));
    i += 8 + size + (size % 2);
  }
  return bytes.subarray(44);
}

/** One binary frame of Volcengine's v3 SAUC protocol: 4-byte header, 4-byte big-endian size, payload. */
function saucFrame(messageType: number, flags: number, serialization: number, payload: Uint8Array): ArrayBuffer {
  const out = new Uint8Array(8 + payload.length);
  out.set([0x11, (messageType << 4) | flags, serialization << 4, 0]);
  new DataView(out.buffer).setUint32(4, payload.length);
  out.set(payload, 8);
  return out.buffer;
}

async function doubaoStreamASR(key: string, pcm: Uint8Array, uid: string): Promise<string> {
  const res = await fetch('https://openspeech.bytedance.com/api/v3/sauc/bigmodel_nostream', {
    headers: {
      Upgrade: 'websocket',
      'X-Api-Key': key,
      'X-Api-Resource-Id': 'volc.seedasr.sauc.duration',
      'X-Api-Connect-Id': crypto.randomUUID(),
    },
  });
  const ws = res.webSocket;
  if (!ws) throw new Error(res.headers.get('x-api-message') ?? `HTTP ${res.status}`);
  ws.accept();

  return new Promise<string>((resolve, reject) => {
    let text = '';
    let settled = false;
    const done = (err?: Error) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      try { ws.close(1000, 'done'); } catch {}
      if (err) reject(err);
      else resolve(text.trim());
    };
    // The user is waiting with their finger off the button.
    const timer = setTimeout(() => done(text ? undefined : new Error('timeout')), 9_000);

    ws.addEventListener('message', (event) => {
      if (typeof event.data === 'string') return;
      const b = new Uint8Array(event.data as ArrayBuffer);
      const view = new DataView(b.buffer, b.byteOffset, b.byteLength);
      const type = b[1] >> 4;
      const flags = b[1] & 0x0f;
      if (type === 0x0f) {
        const size = view.getUint32(8);
        return done(new Error(`${view.getUint32(4)} ${new TextDecoder().decode(b.subarray(12, 12 + size))}`));
      }
      let i = 4;
      let sequence = 0;
      if (flags & 0x01) { sequence = view.getInt32(i); i += 4; }
      const size = view.getUint32(i);
      i += 4;
      try {
        const json = JSON.parse(new TextDecoder().decode(b.subarray(i, i + size))) as { result?: { text?: string } };
        if (typeof json.result?.text === 'string' && json.result.text) text = json.result.text;
      } catch {}
      if (flags & 0x02 || sequence < 0) done();
    });
    ws.addEventListener('close', () => done());
    ws.addEventListener('error', () => done(text ? undefined : new Error('websocket error')));

    const request = {
      user: { uid },
      audio: { format: 'pcm', rate: 16000, bits: 16, channel: 1 },
      request: { model_name: 'bigmodel', enable_itn: true, enable_punc: true },
    };
    ws.send(saucFrame(0b0001, 0, 0b0001, new TextEncoder().encode(JSON.stringify(request))));
    // 200 ms of 16 kHz 16-bit mono per packet; the last one is flagged so the final text comes back.
    const step = 6400;
    const count = Math.max(1, Math.ceil(pcm.length / step));
    for (let k = 0; k < count; k++) {
      ws.send(saucFrame(0b0010, k === count - 1 ? 0b0010 : 0, 0, pcm.subarray(k * step, (k + 1) * step)));
    }
  });
}

app.get('/api/auth/me', (c) => c.json({ user: c.get('user') }));

// Connectors (Google Calendar, Gmail via Composio, Outlook, remote MCP, iPhone data) and write approvals.
app.route('/api', connectorRoutes);
app.route('/api', computerRoutes);
app.route('/api', spaceRoutes);
app.route('/api', imageRoutes);
app.route('/api', noticeRoutes);

// Push notifications: the app registers its APNs token after sign-in and drops it before signing out.
app.post('/api/push/devices', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as { token?: string; environment?: string };
  const token = (body.token || '').trim();
  if (!/^[0-9a-fA-F]{32,200}$/.test(token)) {
    return c.json({ error: 'A hex APNs device token is required.' }, 400);
  }
  const environment = body.environment === 'sandbox' ? 'sandbox' : 'production';
  await c.get('store').savePushDevice(c.get('user').id, token.toLowerCase(), environment);
  return c.json({ ok: true });
});

app.delete('/api/push/devices/:token', async (c) => {
  await c.get('store').removePushDevice(c.req.param('token').toLowerCase(), c.get('user').id);
  return c.json({ ok: true });
});

app.post('/api/auth/logout', async (c) => {
  await c.get('store').revokeSession(c.get('sessionToken'));
  return c.json({ ok: true });
});

app.get('/api/bootstrap', async (c) => {
  const store = c.get('store');
  const user = c.get('user');
  const [settings, brain, memories, routines, runs, messages, memoryProfile, lastDreamAt, tasks] = await Promise.all([
    store.getPublicSettings(user.id),
    resolveEffectiveBrain(user.id, store, c.env),
    store.listMemories(user.id),
    store.listRoutines(user.id),
    store.listRoutineRuns(user.id, 20),
    store.listMessages(user.id, 60),
    store.getUserValue(user.id, MEMORY_PROFILE_KEY),
    store.getUserValue(user.id, LAST_DREAM_AT_KEY),
    new TaskStore(c.env.DB).list(user.id, 20),
  ]);

  return c.json({
    user,
    agent: {
      name: settings.personaName,
      status: 'awake',
      mode: settings.provider,
      effectiveProvider: brain.provider,
      serverTime: new Date().toISOString(),
      uptimeSeconds: 0,
    },
    settings,
    memories,
    memoryProfile,
    lastDreamAt,
    routines,
    runs,
    messages,
    tasks,
  });
});

// Non-streaming JSON Chat fallback (used if mobile network/proxy drops SSE)
app.post('/api/chat', async (c) => {
  const store = c.get('store');
  const user = c.get('user');
  const body = (await c.req.json().catch(() => ({}))) as { message?: string; clientMessageId?: string; images?: unknown; files?: unknown };
  const message = (body.message || '').trim();
  const parsed = parseChatImages(body.images);
  if ('error' in parsed) return c.json({ error: parsed.error }, 400);
  const parsedFiles = parseChatFiles(body.files);
  if ('error' in parsedFiles) return c.json({ error: parsedFiles.error }, 400);
  if (!message && !parsed.images.length && !parsedFiles.files.length) {
    return c.json({ error: 'message is required' }, 400);
  }
  let found: { message: ChatMessage; duplicate: boolean };
  if (body.clientMessageId || parsed.images.length || parsedFiles.files.length) {
    found = await addChatUserMessage(c.env, store, user.id, message, body.clientMessageId, parsed.images, parsedFiles.files);
  } else {
    // Older app builds send no id. If the stream already delivered this exact text moments ago, it's the
    // same message: don't answer it twice.
    const lastUser = (await store.listMessages(user.id, 6)).filter((m) => m.role === 'user').at(-1);
    found =
      lastUser && lastUser.content === message && Date.now() - Date.parse(lastUser.createdAt) < 90_000
        ? { message: lastUser, duplicate: true }
        : { message: await store.addMessage(user.id, { role: 'user', content: message }), duplicate: false };
  }
  const userMsg = found.message;
  try {
    // A resent message gets its saved reply, the reply in flight, or the turn run again.
    const outcome = await routerStub(c.env, user.id).chatOnce(user.id, { input: message, userMsg, retry: found.duplicate });
    const reactions = outcome.reaction ? [outcome.reaction] : [];
    return c.json({ userMessage: { ...userMsg, reactions }, message: outcome.message });
  } catch (err) {
    console.error('chat (non-streaming) failed', err);
    return c.json({ error: turnErrorText(err, c.get('lang')) }, 500);
  }
});

// Streaming Chat SSE
app.post('/api/chat/stream', async (c) => {
  const store = c.get('store');
  const user = c.get('user');
  const body = (await c.req.json().catch(() => ({}))) as {
    message?: string;
    /**
     * The user changed their reactions on one of Naiwa's replies: save `reactions` (the full list)
     * and let Naiwa respond to the newly `added` ones (or stay silent).
     */
    reaction?: {
      messageId?: string; reactions?: unknown; added?: unknown;
      /** The bubble of a split reply the emoji went on (index), and its text, so the turn is about that line. */
      part?: unknown; partText?: unknown;
    };
    /** The app's id for this message: a retried send with the same id is answered once. */
    clientMessageId?: string;
    /** Photos: up to 9 `data:image/*;base64,` URLs, each at most 2.5 MB decoded. The text may then be empty. */
    images?: unknown;
    /**
     * Documents: up to 3 `{ name, mime, text }` (text extracted on the phone; cut to 20,000 characters,
     * may be empty for a scanned PDF). The text may then be empty.
     */
    files?: unknown;
  };
  let message = (body.message || '').trim();
  let userMsg: ChatMessage | null = null;
  let retry = false;
  let history: ChatMessage[] = [];

  if (body.reaction) {
    const messageId = String(body.reaction.messageId || '');
    const reactions = normalizeReactionList(body.reaction.reactions);
    const added = (normalizeReactionList(body.reaction.added) ?? []).filter((e) => reactions?.includes(e));
    if (!messageId || !reactions || !added.length) {
      return c.json({ error: 'reaction needs messageId, reactions and at least one added emoji' }, 400);
    }
    if (!(await store.setMessageReactions(user.id, messageId, reactions, 'assistant'))) {
      return c.json({ error: 'message not found' }, 404);
    }
    const emoji = added.join(' ');
    history = await store.listMessages(user.id, 20);
    const target = history.find((m) => m.id === messageId);
    const isLatest = history.filter((m) => m.role === 'assistant').at(-1)?.id === messageId;
    message = reactionNotice(c.get('lang'), emoji, reactedLine(target?.content ?? '', body.reaction.part, body.reaction.partText), isLatest);
  } else {
    const parsed = parseChatImages(body.images);
    if ('error' in parsed) return c.json({ error: parsed.error }, 400);
    const parsedFiles = parseChatFiles(body.files);
    if ('error' in parsedFiles) return c.json({ error: parsedFiles.error }, 400);
    if (!message && !parsed.images.length && !parsedFiles.files.length) {
      return c.json({ error: 'message is required' }, 400);
    }
    const stored = await addChatUserMessage(c.env, store, user.id, message, body.clientMessageId, parsed.images, parsedFiles.files);
    userMsg = stored.message;
    // Sent before (重试, or a resend after a dropped connection): the router returns the saved reply,
    // waits on the turn in flight, or runs the turn again for this message (nothing new is stored).
    retry = stored.duplicate;
  }

  // The user's chat router (Durable Object) runs the turn after any turn in progress and streams it.
  const turn: ChatTurnInput = { input: message, userMsg, ...(retry ? { retry } : {}) };
  return routerStub(c.env, user.id).fetch('https://router/chat/stream', {
    method: 'POST',
    headers: { 'x-naiwa-user': user.id, 'Content-Type': 'application/json' },
    body: JSON.stringify(turn),
  });
});

/**
 * Saves a typed message once per clientMessageId (see addUserMessageOnce), with its photos and documents:
 * stored in R2 under the message's id first, then the row. A resend (duplicate) stores nothing new.
 */
async function addChatUserMessage(
  env: WorkerEnv,
  store: D1AgentStore,
  userId: string,
  text: string,
  clientMessageId: string | undefined,
  images: ChatImage[],
  files: ChatFileUpload[] = [],
): Promise<{ message: ChatMessage; duplicate: boolean }> {
  if (!images.length && !files.length) return store.addUserMessageOnce(userId, text, clientMessageId);
  const cid = (clientMessageId || '').trim().slice(0, 100);
  if (cid) {
    const existing = await store.messageByClientId(userId, cid);
    if (existing) return { message: existing, duplicate: true };
  }
  const id = shortId('msg');
  let urls: string[] = [];
  const dropStored = () => Promise.all([deleteChatImages(env, userId, urls), deleteChatFiles(env, userId, id, files.length)]);
  try {
    // urls is set as soon as the photos are in, so a failed file upload still removes them.
    const [, fileMeta] = await Promise.all([storeChatImages(env, userId, id, images).then((u) => (urls = u)), storeChatFiles(env, userId, id, files)]);
    const stored = await store.addUserMessageOnce(userId, text, clientMessageId, { id, images: urls, files: fileMeta });
    // A copy that raced this one was saved first: its photos and files are the ones kept.
    if (stored.duplicate) await dropStored();
    return stored;
  } catch (err) {
    await dropStored();
    throw err;
  }
}

// A photo the user sent in chat (ChatMessage.images). Only their own: looked up under their prefix.
app.get('/api/chat/images/:name', async (c) => {
  const obj = await getChatImage(c.env, c.get('user').id, c.req.param('name'));
  if (!obj) return c.json({ error: 'image not found' }, 404);
  return new Response(obj.body, {
    headers: {
      'Content-Type': obj.httpMetadata?.contentType || 'image/jpeg',
      'Content-Length': String(obj.size),
      // Never changes once sent; private because it sits behind the user's session.
      'Cache-Control': 'private, max-age=31536000, immutable',
      ETag: obj.httpEtag,
    },
  });
});

// Live events for the app (task progress, messages from background tasks) over a WebSocket.
app.get('/api/events', async (c) => {
  if (c.req.header('Upgrade')?.toLowerCase() !== 'websocket') return c.json({ error: 'expected a websocket upgrade' }, 426);
  const user = c.get('user');
  return routerStub(c.env, user.id).fetch('https://router/events', {
    headers: { 'x-naiwa-user': user.id, Upgrade: 'websocket' },
  });
});

// Background tasks
app.get('/api/tasks', async (c) => c.json({ tasks: await new TaskStore(c.env.DB).list(c.get('user').id, 50) }));

app.get('/api/tasks/:id', async (c) => {
  const tasks = new TaskStore(c.env.DB);
  const task = await tasks.get(c.get('user').id, c.req.param('id'));
  if (!task) return c.json({ error: 'Task not found' }, 404);
  const [steps, children] = await Promise.all([tasks.listSteps(task.id), tasks.listChildren(c.get('user').id, task.id)]);
  return c.json({ task, steps, children });
});

app.post('/api/tasks/:id/message', async (c) => {
  const user = c.get('user');
  const body = (await c.req.json().catch(() => ({}))) as { message?: string };
  const text = (body.message || '').trim();
  if (!text) return c.json({ error: 'message is required' }, 400);
  const sent = await messageTask(c.env, user.id, c.req.param('id'), text);
  if (!sent) return c.json({ error: 'That task is not running anymore.' }, 409);
  await routerStub(c.env, user.id).broadcast({ type: 'task_step', taskId: sent.task.id, step: sent.step });
  return c.json({ task: sent.task, step: sent.step });
});

app.post('/api/tasks/:id/cancel', async (c) => {
  const user = c.get('user');
  const task = await cancelTask(c.env, user.id, c.req.param('id'));
  if (!task) return c.json({ error: 'Task not found' }, 404);
  await routerStub(c.env, user.id).broadcast({ type: 'task', task });
  return c.json({ task });
});

/**
 * The text the reaction is about: the one bubble it went on when the app says which (its text, if it really is
 * part of the reply, else that blank-line paragraph), the whole reply otherwise.
 */
function reactedLine(content: string, part: unknown, partText: unknown): string {
  if (typeof partText === 'string') {
    const t = partText.trim();
    if (t && content.includes(t)) return t;
  }
  if (typeof part === 'number' && Number.isInteger(part) && part >= 0) {
    const paras = content.split(/\n\s*\n/).map((x) => x.trim()).filter(Boolean);
    if (paras.length > 1 && part < paras.length) return paras[part];
  }
  return content;
}

/** What the model sees when the user taps a reaction instead of typing. */
export function reactionNotice(lang: Lang, emoji: string, replyText: string, isLatest: boolean): string {
  const snippet = replyText.replace(/\s+/g, ' ').trim().slice(0, 80);
  const cut = `${snippet}${replyText.length > 80 ? '…' : ''}`;
  return tr(
    lang,
    `[用户没有打字，只是对${isLatest ? '你刚才的回复' : '你之前的一条回复'}点了 ${emoji}：「${cut}」]`,
    `[User didn't type, only tapped ${emoji} on ${isLatest ? 'your last reply' : 'an earlier reply of yours'}: "${cut}"]`,
  );
}

const MAX_REACTIONS = 8;

/** A list of distinct single emoji, or null if anything in it isn't one. */
function normalizeReactionList(raw: unknown): string[] | null {
  if (!Array.isArray(raw)) return null;
  const out: string[] = [];
  for (const item of raw) {
    const emoji = normalizeReaction(item);
    if (!emoji) return null;
    if (!out.includes(emoji)) out.push(emoji);
  }
  return out.slice(0, MAX_REACTIONS);
}

// The user's emoji reactions on one of Naiwa's replies (full list; empty clears). Silent: no agent turn.
app.put('/api/chat/messages/:id/reactions', async (c) => {
  const store = c.get('store');
  const user = c.get('user');
  const body = (await c.req.json().catch(() => ({}))) as { reactions?: unknown };
  const reactions = normalizeReactionList(body.reactions);
  if (!reactions) return c.json({ error: 'reactions must be a list of single emoji' }, 400);
  // Users react to Naiwa's replies; reactions on user messages belong to Naiwa.
  const found = await store.setMessageReactions(user.id, c.req.param('id'), reactions, 'assistant');
  if (!found) return c.json({ error: 'message not found' }, 404);
  return c.json({ ok: true, messageId: c.req.param('id'), reactions });
});

app.delete('/api/chat/history', async (c) => {
  const userId = c.get('user').id;
  await routerStub(c.env, userId).resetChat();
  await c.get('store').clearMessages(userId);
  await deleteAllChatImages(c.env, userId).catch((err) => console.error('clear chat images failed', err instanceof Error ? err.message : err));
  await deleteAllChatFiles(c.env, userId).catch((err) => console.error('clear chat files failed', err instanceof Error ? err.message : err));
  return c.json({ ok: true });
});

// Memories
app.get('/api/memories', async (c) => c.json({ memories: await c.get('store').listMemories(c.get('user').id) }));

app.post('/api/memories', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as {
    kind?: MemoryKind;
    title?: string;
    content?: string;
    color?: StickerColor;
    pinned?: boolean;
  };
  if (!body.title?.trim() || !body.content?.trim()) {
    return c.json({ error: 'title and content are required' }, 400);
  }
  const card = await c.get('store').addMemory(c.get('user').id, {
    kind: body.kind || 'note',
    title: body.title,
    content: body.content,
    color: body.color || 'butter',
    pinned: Boolean(body.pinned),
  });
  return c.json(card, 201);
});

app.patch('/api/memories/:id', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as {
    kind?: MemoryKind;
    title?: string;
    content?: string;
    pinned?: boolean;
  };
  const card = await c.get('store').updateMemory(c.get('user').id, c.req.param('id'), {
    kind: body.kind,
    title: body.title,
    content: body.content,
    pinned: typeof body.pinned === 'boolean' ? body.pinned : undefined,
  });
  return card ? c.json(card) : c.json({ error: 'not found' }, 404);
});

app.delete('/api/memories/:id', async (c) => {
  const ok = await c.get('store').deleteMemory(c.get('user').id, c.req.param('id'));
  return c.json({ ok }, ok ? 200 : 404);
});

// 收藏: the phone sends its whole set after a change and when it connects; this copy becomes that set.
app.put('/api/saved', async (c) => {
  const raw = Number(c.req.header('Content-Length')) > MAX_SAVED_BYTES ? null : await c.req.arrayBuffer();
  if (!raw || raw.byteLength > MAX_SAVED_BYTES) return c.json({ error: 'too much at once' }, 413);
  let items = null;
  try {
    items = await parseSaved(JSON.parse(new TextDecoder().decode(raw)));
  } catch {}
  if (!items) return c.json({ error: 'items must be a list of up to 500 { id, title, savedAt, note?, url?, place? }' }, 400);
  await new SavedStore(c.env.DB).replace(c.get('user').id, items);
  return c.json({ ok: true, count: items.length });
});

// 证件夹 (personal info): the app owner sees and edits full values; agents read through get_personal_info.
app.get('/api/personal-info', async (c) => {
  const pi = new PersonalInfoStore(c.env.DB, c.env);
  if (!pi.ready) return c.json({ items: [], reads: [], ready: false });
  const userId = c.get('user').id;
  const [items, reads] = await Promise.all([pi.list(userId), pi.listReads(userId, 30)]);
  return c.json({ items, reads, ready: true });
});

app.post('/api/personal-info', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as { type?: string; label?: string; fields?: Record<string, unknown> };
  if (!isPersonalInfoType(body.type)) return c.json({ error: 'unknown type' }, 400);
  const fields = cleanFields(body.type, body.fields);
  if (!Object.keys(fields).length) return c.json({ error: 'fields are empty' }, 400);
  try {
    const item = await new PersonalInfoStore(c.env.DB, c.env).create(c.get('user').id, { type: body.type, label: body.label, fields });
    return c.json(item, 201);
  } catch (err) {
    return c.json({ error: err instanceof Error ? err.message : String(err) }, 503);
  }
});

app.patch('/api/personal-info/:id', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as { label?: string; fields?: Record<string, unknown> };
  // The app sends the whole form, so fields it cleared are dropped rather than merged back.
  const item = await new PersonalInfoStore(c.env.DB, c.env).update(c.get('user').id, c.req.param('id'), {
    label: body.label,
    fields: body.fields,
    replace: Boolean(body.fields),
  });
  return item ? c.json(item) : c.json({ error: 'not found' }, 404);
});

app.delete('/api/personal-info/:id', async (c) => {
  const ok = await new PersonalInfoStore(c.env.DB, c.env).delete(c.get('user').id, c.req.param('id'));
  return c.json({ ok }, ok ? 200 : 404);
});

// Memory dreaming: run the overnight memory pass now for the signed-in user (manual trigger / debugging).
app.post('/api/memory/dream', async (c) => {
  try {
    return c.json(await dreamForUser(c.get('user').id, c.get('store'), c.env));
  } catch (err) {
    return c.json({ error: err instanceof Error ? err.message : String(err) }, 502);
  }
});

app.get('/api/memory/profile', async (c) => {
  const store = c.get('store');
  const userId = c.get('user').id;
  const [profile, lastDreamAt, log] = await Promise.all([
    store.getUserValue(userId, MEMORY_PROFILE_KEY),
    store.getUserValue(userId, LAST_DREAM_AT_KEY),
    store.getUserValue(userId, DREAM_LOG_KEY),
  ]);
  return c.json({ profile, lastDreamAt, lastDream: log ? JSON.parse(log) : null });
});

// Generate a preview only. Nothing is saved or executed on the server.
app.post('/api/spaces/preview', async (c) => {
  const body = await c.req.json<{ input?: string }>().catch(() => null);
  if (typeof body?.input !== 'string' || !body.input.trim() || body.input.length > 12000) {
    return c.json({ error: tr(c.get('lang'), '请提供不超过 12000 字的内容。', 'Give it some text, up to 12,000 characters.') }, 400);
  }
  const brain = await resolveEffectiveBrain(c.get('user').id, c.get('store'), c.env, 'chat');
  if (brain.provider === 'demo' || !brain.apiKey) return c.json({ error: tr(c.get('lang'), '请先配置模型，或使用本机整理。', 'Set up a model first.') }, 409);
  try {
    return c.json(await spacePlan(brain, body.input, c.get('lang')));
  } catch {
    return c.json({ error: tr(c.get('lang'), '暂时不能生成有效的空间，请重试或使用本机整理。', "Couldn't make a space out of that. Try again.") }, 502);
  }
});

// Routines
app.get('/api/routines', async (c) => c.json({ routines: await c.get('store').listRoutines(c.get('user').id) }));

app.post('/api/routines', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as {
    name?: string;
    prompt?: string;
    intervalMinutes?: number;
    scheduleLabel?: string;
    emoji?: string;
    color?: StickerColor;
    enabled?: boolean;
  };
  if (!body.name?.trim() || !body.prompt?.trim()) {
    return c.json({ error: 'name and prompt are required' }, 400);
  }
  const routine = await c.get('store').addRoutine(c.get('user').id, {
    name: body.name,
    prompt: body.prompt,
    intervalMinutes: body.intervalMinutes ?? 1440,
    scheduleLabel: body.scheduleLabel,
    emoji: body.emoji || '🐸',
    color: body.color || 'mint',
    enabled: body.enabled ?? true,
  });
  return c.json(routine, 201);
});

app.patch('/api/routines/:id', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as Record<string, unknown>;
  const updated = await c.get('store').updateRoutine(c.get('user').id, c.req.param('id'), {
    ...(typeof body.name === 'string' ? { name: body.name } : {}),
    ...(typeof body.prompt === 'string' ? { prompt: body.prompt } : {}),
    ...(typeof body.intervalMinutes === 'number' ? { intervalMinutes: body.intervalMinutes } : {}),
    ...(typeof body.scheduleLabel === 'string' ? { scheduleLabel: body.scheduleLabel } : {}),
    ...(typeof body.enabled === 'boolean' ? { enabled: body.enabled } : {}),
    ...(typeof body.emoji === 'string' ? { emoji: body.emoji } : {}),
    ...(typeof body.color === 'string' ? { color: body.color as StickerColor } : {}),
  });
  if (!updated) return c.json({ error: 'Routine not found' }, 404);
  return c.json(updated);
});

app.delete('/api/routines/:id', async (c) => {
  const ok = await c.get('store').deleteRoutine(c.get('user').id, c.req.param('id'));
  return c.json({ ok }, ok ? 200 : 404);
});

app.post('/api/routines/:id/run', async (c) => {
  const store = c.get('store');
  const user = c.get('user');
  const routine = await store.getRoutine(user.id, c.req.param('id'));
  if (!routine) return c.json({ error: 'Routine not found' }, 404);
  const run = await executeRoutine(user.id, routine, store, c.env);
  return c.json(run);
});

app.get('/api/runs', async (c) => c.json({ runs: await c.get('store').listRoutineRuns(c.get('user').id, 30) }));

// Settings
app.get('/api/settings', async (c) => c.json(await c.get('store').getPublicSettings(c.get('user').id)));

app.put('/api/settings', async (c) => {
  const body = (await c.req.json().catch(() => ({}))) as {
    provider?: LLMProvider;
    baseUrl?: string;
    model?: string;
    apiKey?: string;
    personaName?: string;
    timezone?: string;
  };
  if (body.provider !== undefined && !isProvider(body.provider)) return c.json({ error: 'Unknown provider.' }, 400);
  if (body.baseUrl !== undefined) {
    const baseUrl = body.baseUrl.trim() ? normalizeBaseUrl(body.baseUrl) : defaultBaseUrl(body.provider ?? 'openai');
    if (!baseUrl) return c.json({ error: tr(c.get('lang'), '服务地址要是 http(s):// 开头的网址。', "That server address isn't a full web address.") }, 400);
    body.baseUrl = baseUrl;
  }
  const updated = await c.get('store').updateSettings(c.get('user').id, body);
  return c.json(updated);
});

/**
 * 自带模型: the brain a settings form would make. The key is the one typed in, or the saved one
 * when it was entered for this same provider and host.
 */
async function draftBrain(c: Context<AppEnv>): Promise<ResolvedBrain | Response> {
  const body = (await c.req.json().catch(() => ({}))) as { provider?: string; baseUrl?: string; model?: string; apiKey?: string };
  if (!isProvider(body.provider) || !BYO_PROVIDERS.includes(body.provider as ByoProvider)) {
    return c.json({ error: tr(c.get('lang'), '选一个提供方：OpenAI 兼容、Anthropic 或 Gemini。', 'Pick a provider: OpenAI-compatible, Anthropic or Gemini.') }, 400);
  }
  const provider = body.provider as ByoProvider;
  const baseUrl = body.baseUrl?.trim() ? normalizeBaseUrl(body.baseUrl) : defaultBaseUrl(provider);
  if (!baseUrl) return c.json({ error: tr(c.get('lang'), '服务地址要是 http(s):// 开头的网址。', "That server address isn't a full web address.") }, 400);
  const apiKey = body.apiKey?.trim() || (await c.get('store').savedKeyFor(c.get('user').id, provider, baseUrl));
  if (!apiKey) return c.json({ error: tr(c.get('lang'), '先填 API Key。', 'Enter an API key first.') }, 400);
  return { provider, baseUrl, model: body.model?.trim() ?? '', apiKey };
}

app.post('/api/settings/test', async (c) => {
  const brain = await draftBrain(c);
  if (brain instanceof Response) return brain;
  if (!brain.model) return c.json({ error: tr(c.get('lang'), '先填模型名。', 'Enter a model name first.') }, 400);
  return c.json(await testBrain(brain, c.get('lang')));
});

app.post('/api/settings/models', async (c) => {
  const brain = await draftBrain(c);
  if (brain instanceof Response) return brain;
  try {
    return c.json({ models: await listModels(brain) });
  } catch (err) {
    return c.json({ models: [], error: err instanceof Error ? err.message : String(err) });
  }
});

function englishRoutineBrief(routine: Routine, watching: string | null): string {
  const label = routine.scheduleLabel;
  return `${routine.prompt}${ROUTINE_NOTE.en}, "${routine.name}". It runs by itself ${routine.runOnce ? 'once, at its time' : `on this schedule: ${label}`}. The user may not be around and can't be asked: settle anything unclear with the most sensible assumption. Write the result as a short note to the user, in English unless the request is in another language: what matters first; if there is nothing worth saying, one sentence is enough. ${
    routine.runOnce
      ? 'The result goes straight to the chat, so it needs no Heads-up card.'
      : watching ?? 'The result does not go to the chat. So when it needs the user to look or decide, put a card in Heads-up with add_notice: the title is the most pressing point, action is { kind: "task", value: "", label: "View report" }, and leave out key. A briefing the user asked for counts as needing a look; a watch on a price or on tickets only counts once the condition is met: no change, no card. For such a watch, record this run\'s result with report_check first (not for a briefing).'
  })`;
}

/**
 * A routine run is a background task: it gets a worker's full toolkit and budget, and its result goes
 * to Discover. Only one-time reminders are relayed into chat and pushed. The run row starts as running and is
 * completed by the task when it ends.
 */
async function executeRoutine(
  userId: string,
  routine: Routine,
  store: D1AgentStore,
  env: WorkerEnv,
): Promise<RoutineRun> {
  const startedAt = new Date().toISOString();
  const lang = await userLang(env.DB, userId);
  const run = await store.addRoutineRun(userId, {
    routineId: routine.id,
    routineName: routine.name,
    emoji: routine.emoji,
    status: 'running',
    summary: tr(lang, '进行中', 'Running'),
    output: '',
    startedAt,
    finishedAt: null,
  });
  const watching = routine.watch && !routine.runOnce ? watchBrief(lang, routine.watch, await lastHit(env.DB, routine.id)) : null;
  const brief = lang === 'en' ? englishRoutineBrief(routine, watching) : `${routine.prompt}${ROUTINE_NOTE.zh}「${routine.name}」，${routine.runOnce ? '到点自动运行一次' : `按「${routine.scheduleLabel}」自动运行`}。用户此刻不一定在线，不能提问：遇到不确定的按最合理的假设处理。结果写成给用户的简短通知：先说重点；如果没什么值得说的，一句话说明即可。${
    routine.runOnce
      ? '结果会直接发到聊天里，不用再放「留意」。'
      : watching ?? '结果不会发到聊天里，所以：这次的结果需要用户看一眼或做决定时，用 add_notice 放一张卡片到「留意」，标题写最要紧的那一条，action 用 { kind: "task", value: "", label: "看报告" }，不填 key。用户专门要的简报算需要看；盯价格、盯余票这类，只有条件满足了才算，没变化就不要放；这类先用 report_check 记下这次的结果（简报不用）。'
  }）`;
  const task = await startTask(env, userId, { title: routine.name, brief, origin: 'routine', routineId: routine.id, runId: run.id });
  if (task.status === 'failed') {
    const finishedAt = new Date().toISOString();
    const summary = `Failed: ${(task.error ?? '').slice(0, 60)}`;
    await store.updateRoutineRun(userId, run.id, { status: 'failed', summary, output: task.error ?? '', finishedAt });
    await store.updateRoutine(userId, routine.id, { lastRunAt: finishedAt, lastOutput: summary }).catch(() => {});
    await noticeTaskEnded(env, store, userId, task).catch(() => {});
    if (routine.runOnce) await pushToUser(store, env, userId, {
      title: routine.name,
      body: tr(lang, '这次定时任务没跑成，回来看看怎么回事。', "This one didn't run. Open Naiwa to see what happened."),
      threadId: 'routine',
      data: { kind: 'routine' },
    });
    return { ...run, status: 'failed', summary, output: task.error ?? '', finishedAt };
  }
  await routerStub(env, userId).broadcast({ type: 'task', task }).catch(() => {});
  return run;
}

/** Routines that are due, overnight memory, cleanup. Cloudflare's cron calls it, or the Mac host (/internal/tick). */
async function everyMinute(now: number, env: WorkerEnv): Promise<void> {
  const store = new D1AgentStore(env.DB, env);
  const minute = new Date(now).getUTCMinutes();
  await Promise.allSettled([
    ...(await store.listAllDueRoutines()).map(async (routine) => {
      if (await store.claimRoutine(routine)) await executeRoutine(routine.userId, routine, store, env);
    }),
    // One-time routines need every minute; dreaming only needs a look every 15.
    ...(minute % 15 === 0 ? [dreamDueUsers(store, env)] : []),
    patrolDueUsers(store, env),
    // Browser windows left open by tasks that ended without releasing them.
    ...(minute % 10 === 5 ? [sweepComputers(env)] : []),
    // Pictures no space uses any more.
    ...(minute === 40 ? [sweepImages(env)] : []),
  ]);
}

export { UserRouter } from './agent/router';
export { TaskRunner, TaskWorkflow } from './agent/taskWorkflow';

export default {
  fetch: app.fetch,
  scheduled(controller: ScheduledController, env: WorkerEnv, ctx: ExecutionContext): void {
    ctx.waitUntil(everyMinute(controller.scheduledTime, env));
  },
};
