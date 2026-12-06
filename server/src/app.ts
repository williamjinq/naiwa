import { Hono } from 'hono';
import { cors } from 'hono/cors';
import { streamSSE } from 'hono/streaming';
import type { AgentStore } from './db.js';
import type { CloudEventBus } from './events.js';
import { resolveEffectiveBrain, runAgentTurn } from './llm.js';
import type { CloudRoutineScheduler } from './scheduler.js';
import type {
  BootstrapPayload,
  LLMProvider,
  MemoryKind,
  StickerColor,
  UserProfile,
} from './types.js';

export interface AppDependencies {
  store: AgentStore;
  bus: CloudEventBus;
  scheduler: CloudRoutineScheduler;
}

type AppEnv = {
  Variables: {
    user: UserProfile;
    sessionToken: string;
  };
};

export function createApp(deps: AppDependencies): Hono<AppEnv> {
  const { store, bus, scheduler } = deps;
  const startedAt = Date.now();
  const app = new Hono<AppEnv>();

  app.use('*', cors());

  app.get('/health', (c) =>
    c.json({
      ok: true,
      service: 'naiwa-cloud-agent',
      version: '0.2.0',
      uptimeSeconds: Math.floor((Date.now() - startedAt) / 1000),
      time: new Date().toISOString(),
    }),
  );

  // Public Auth Routes
  app.post('/api/auth/register', async (c) => {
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
      const result = store.registerUser({
        email,
        password,
        displayName: body.displayName,
      });
      return c.json(result, 201);
    } catch (err) {
      if (err instanceof Error && err.message === 'EMAIL_EXISTS') {
        return c.json({ error: 'An account with this email already exists.' }, 409);
      }
      return c.json({ error: 'Registration failed.' }, 500);
    }
  });

  app.post('/api/auth/login', async (c) => {
    const body = (await c.req.json().catch(() => ({}))) as {
      email?: string;
      password?: string;
    };
    const email = (body.email || '').trim();
    const password = body.password || '';
    if (!email || !password) {
      return c.json({ error: 'Email and password are required.' }, 400);
    }
    const result = store.authenticateUser(email, password);
    if (!result) {
      return c.json({ error: 'Incorrect email or password.' }, 401);
    }
    return c.json(result);
  });

  // Require valid user session token for all other /api/* routes
  app.use('/api/*', async (c, next) => {
    if (c.req.path === '/api/auth/register' || c.req.path === '/api/auth/login') {
      return next();
    }
    const header = c.req.header('Authorization') || '';
    const bearer = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
    const token = bearer || c.req.query('token') || '';
    if (!token) {
      return c.json({ error: 'Sign in required.' }, 401);
    }
    const user = store.getUserBySessionToken(token);
    if (!user) {
      return c.json({ error: 'Session expired. Please sign in again.' }, 401);
    }
    c.set('user', user);
    c.set('sessionToken', token);
    return next();
  });

  app.get('/api/auth/me', (c) => c.json({ user: c.get('user') }));

  app.post('/api/auth/logout', (c) => {
    store.revokeSession(c.get('sessionToken'));
    return c.json({ ok: true });
  });

  // Bootstrap
  app.get('/api/bootstrap', (c) => {
    const user = c.get('user');
    const settings = store.getPublicSettings(user.id);
    const brain = resolveEffectiveBrain(user.id, store);
    const payload: BootstrapPayload = {
      user,
      agent: {
        name: settings.personaName,
        status: 'awake',
        mode: settings.provider,
        effectiveProvider: brain.provider,
        serverTime: new Date().toISOString(),
        uptimeSeconds: Math.floor((Date.now() - startedAt) / 1000),
      },
      settings,
      memories: store.listMemories(user.id),
      routines: store.listRoutines(user.id),
      runs: store.listRoutineRuns(user.id, 20),
      messages: store.listMessages(user.id, 60),
    };
    return c.json(payload);
  });

  // Streaming Chat with Tool Loop
  app.post('/api/chat/stream', async (c) => {
    const user = c.get('user');
    const body = (await c.req.json().catch(() => ({}))) as { message?: string };
    const message = (body.message || '').trim();
    if (!message) {
      return c.json({ error: 'message is required' }, 400);
    }

    const history = store.listMessages(user.id, 20);
    const userMsg = store.addMessage(user.id, { role: 'user', content: message });

    return streamSSE(c, async (stream) => {
      await stream.writeSSE({
        event: 'user_message',
        data: JSON.stringify(userMsg),
      });

      try {
        const result = await runAgentTurn(
          user.id,
          message,
          store,
          bus,
          {
            onToken: (chunk) => {
              void stream.writeSSE({
                event: 'token',
                data: JSON.stringify({ chunk }),
              });
            },
            onToolEvent: (toolEvent) => {
              void stream.writeSSE({
                event: 'tool',
                data: JSON.stringify(toolEvent),
              });
            },
          },
          { history },
        );

        const assistantMsg = store.addMessage(user.id, {
          role: 'assistant',
          content: result.content,
          toolEvents: result.toolEvents,
        });

        await stream.writeSSE({
          event: 'done',
          data: JSON.stringify({ message: assistantMsg }),
        });
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        await stream.writeSSE({
          event: 'error',
          data: JSON.stringify({ error: msg }),
        });
      }
    });
  });

  app.delete('/api/chat/history', (c) => {
    store.clearMessages(c.get('user').id);
    return c.json({ ok: true });
  });

  // Memories
  app.get('/api/memories', (c) => c.json({ memories: store.listMemories(c.get('user').id) }));

  app.post('/api/memories', async (c) => {
    const user = c.get('user');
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
    const card = store.addMemory(user.id, {
      kind: body.kind || 'note',
      title: body.title,
      content: body.content,
      color: body.color || 'butter',
      pinned: Boolean(body.pinned),
    });
    bus.emit(user.id, 'memory_added', card);
    return c.json(card, 201);
  });

  app.delete('/api/memories/:id', (c) => {
    const ok = store.deleteMemory(c.get('user').id, c.req.param('id'));
    return c.json({ ok }, ok ? 200 : 404);
  });

  // Routines
  app.get('/api/routines', (c) => c.json({ routines: store.listRoutines(c.get('user').id) }));

  app.post('/api/routines', async (c) => {
    const user = c.get('user');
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
    const routine = store.addRoutine(user.id, {
      name: body.name,
      prompt: body.prompt,
      intervalMinutes: body.intervalMinutes ?? 1440,
      scheduleLabel: body.scheduleLabel,
      emoji: body.emoji || '🐸',
      color: body.color || 'mint',
      enabled: body.enabled ?? true,
    });
    bus.emit(user.id, 'routine_updated', routine);
    return c.json(routine, 201);
  });

  app.patch('/api/routines/:id', async (c) => {
    const user = c.get('user');
    const body = (await c.req.json().catch(() => ({}))) as Record<string, unknown>;
    const updated = store.updateRoutine(user.id, c.req.param('id'), {
      ...(typeof body.name === 'string' ? { name: body.name } : {}),
      ...(typeof body.prompt === 'string' ? { prompt: body.prompt } : {}),
      ...(typeof body.intervalMinutes === 'number' ? { intervalMinutes: body.intervalMinutes } : {}),
      ...(typeof body.scheduleLabel === 'string' ? { scheduleLabel: body.scheduleLabel } : {}),
      ...(typeof body.enabled === 'boolean' ? { enabled: body.enabled } : {}),
      ...(typeof body.emoji === 'string' ? { emoji: body.emoji } : {}),
      ...(typeof body.color === 'string' ? { color: body.color as StickerColor } : {}),
    });
    if (!updated) return c.json({ error: 'Routine not found' }, 404);
    bus.emit(user.id, 'routine_updated', updated);
    return c.json(updated);
  });

  app.delete('/api/routines/:id', (c) => {
    const ok = store.deleteRoutine(c.get('user').id, c.req.param('id'));
    return c.json({ ok }, ok ? 200 : 404);
  });

  app.post('/api/routines/:id/run', async (c) => {
    const run = await scheduler.executeRoutineById(c.get('user').id, c.req.param('id'));
    if (!run) return c.json({ error: 'Routine not found' }, 404);
    return c.json(run);
  });

  app.get('/api/runs', (c) => c.json({ runs: store.listRoutineRuns(c.get('user').id, 30) }));

  // Settings
  app.get('/api/settings', (c) => c.json(store.getPublicSettings(c.get('user').id)));

  app.put('/api/settings', async (c) => {
    const body = (await c.req.json().catch(() => ({}))) as {
      provider?: LLMProvider;
      baseUrl?: string;
      model?: string;
      apiKey?: string;
      personaName?: string;
      timezone?: string;
    };
    const updated = store.updateSettings(c.get('user').id, body);
    return c.json(updated);
  });

  // Live Cloud Event Stream (scoped strictly to authenticated user)
  app.get('/api/events', (c) => {
    const user = c.get('user');
    return streamSSE(c, async (stream) => {
      const unsubscribe = bus.subscribe((event) => {
        if (event.userId !== user.id) return;
        void stream.writeSSE({
          event: event.type,
          data: JSON.stringify(event),
        });
      });

      const heartbeat = setInterval(() => {
        void stream.writeSSE({
          event: 'ping',
          data: JSON.stringify({ timestamp: new Date().toISOString() }),
        });
      }, 20_000);

      stream.onAbort(() => {
        clearInterval(heartbeat);
        unsubscribe();
      });

      await new Promise(() => {});
    });
  });

  return app;
}
