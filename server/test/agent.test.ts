import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { createApp } from '../src/app.js';
import { AgentStore } from '../src/db.js';
import { CloudEventBus } from '../src/events.js';
import { CloudRoutineScheduler } from '../src/scheduler.js';

function makeTestApp() {
  const store = new AgentStore({ dbPath: ':memory:' });
  const bus = new CloudEventBus();
  const scheduler = new CloudRoutineScheduler(store, bus, 60_000);
  const app = createApp({ store, bus, scheduler });
  return { app, store, bus, scheduler };
}

async function register(app: ReturnType<typeof createApp>, email: string, password: string, displayName: string) {
  const res = await app.request('/api/auth/register', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email, password, displayName }),
  });
  assert.equal(res.status, 201);
  return (await res.json()) as { token: string; user: { id: string; email: string; displayName: string } };
}

describe('Naiwa Cloud Multi-User Personal Agent API', () => {
  it('supports register, login, me, logout, and rejects unauthenticated requests', async () => {
    const { app, store } = makeTestApp();
    try {
      const unauth = await app.request('/api/bootstrap');
      assert.equal(unauth.status, 401);

      const reg = await register(app, 'alice@naiwa.dev', 'secret123', 'Alice');
      assert.ok(reg.token.startsWith('mf_'));
      assert.equal(reg.user.displayName, 'Alice');

      // Duplicate registration rejected
      const dup = await app.request('/api/auth/register', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'alice@naiwa.dev', password: 'secret123' }),
      });
      assert.equal(dup.status, 409);

      // Login succeeds
      const loginRes = await app.request('/api/auth/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'ALICE@naiwa.dev', password: 'secret123' }),
      });
      assert.equal(loginRes.status, 200);
      const login = (await loginRes.json()) as { token: string; user: { id: string } };
      assert.equal(login.user.id, reg.user.id);

      // Logout revokes token
      const logoutRes = await app.request('/api/auth/logout', {
        method: 'POST',
        headers: { Authorization: `Bearer ${login.token}` },
      });
      assert.equal(logoutRes.status, 200);

      const afterLogout = await app.request('/api/auth/me', {
        headers: { Authorization: `Bearer ${login.token}` },
      });
      assert.equal(afterLogout.status, 401);
    } finally {
      store.close();
    }
  });

  it('strictly isolates data between users and seeds each new user', async () => {
    const { app, store } = makeTestApp();
    try {
      const alice = await register(app, 'alice@pond.app', 'pass1234', 'Alice');
      const bob = await register(app, 'bob@pond.app', 'pass1234', 'Bob');

      const memRes = await app.request('/api/memories', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${alice.token}`,
        },
        body: JSON.stringify({
          kind: 'preference',
          title: 'Alice secret coffee',
          content: 'Hojicha latte only',
          color: 'mint',
        }),
      });
      assert.equal(memRes.status, 201);
      const aliceMem = (await memRes.json()) as { id: string };

      const bobBootRes = await app.request('/api/bootstrap', {
        headers: { Authorization: `Bearer ${bob.token}` },
      });
      assert.equal(bobBootRes.status, 200);
      const bobBoot = (await bobBootRes.json()) as {
        user: { displayName: string };
        memories: Array<{ id: string; title: string }>;
      };
      assert.equal(bobBoot.user.displayName, 'Bob');
      assert.ok(bobBoot.memories.every((m) => m.id !== aliceMem.id));

      // Bob cannot delete Alice's memory
      const bobDel = await app.request(`/api/memories/${aliceMem.id}`, {
        method: 'DELETE',
        headers: { Authorization: `Bearer ${bob.token}` },
      });
      assert.equal(bobDel.status, 404);
    } finally {
      store.close();
    }
  });

  it('streams SSE chat and executes save_memory tool for the authenticated user', async () => {
    const { app, store } = makeTestApp();
    try {
      const alice = await register(app, 'chat@pond.app', 'pass1234', 'ChatFrog');
      const beforeCount = store.listMemories(alice.user.id).length;

      const res = await app.request('/api/chat/stream', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${alice.token}`,
        },
        body: JSON.stringify({ message: '记住我喜欢晚上九点泡洋甘菊茶' }),
      });

      assert.equal(res.status, 200);
      const body = await res.text();
      assert.match(body, /event: user_message/);
      assert.match(body, /event: tool/);
      assert.match(body, /Saved to Memory/);
      assert.match(body, /event: token/);
      assert.match(body, /event: done/);

      const afterCount = store.listMemories(alice.user.id).length;
      assert.equal(afterCount, beforeCount + 1);
    } finally {
      store.close();
    }
  });

  it('creates and executes a cloud routine and masks user BYOK API keys', async () => {
    const { app, store } = makeTestApp();
    try {
      const user = await register(app, 'routine@pond.app', 'pass1234', 'Frog');

      const createRes = await app.request('/api/routines', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${user.token}`,
        },
        body: JSON.stringify({
          name: '午后伸展提醒',
          prompt: '提醒我站起来喝水并整理下午任务',
          intervalMinutes: 120,
          emoji: '💧',
          color: 'sky',
        }),
      });
      assert.equal(createRes.status, 201);
      const routine = (await createRes.json()) as { id: string };

      const runRes = await app.request(`/api/routines/${routine.id}/run`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${user.token}` },
      });
      assert.equal(runRes.status, 200);
      const run = (await runRes.json()) as { status: string; routineId: string };
      assert.equal(run.status, 'completed');
      assert.equal(run.routineId, routine.id);

      const settingsRes = await app.request('/api/settings', {
        method: 'PUT',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${user.token}`,
        },
        body: JSON.stringify({
          provider: 'openai',
          model: 'gpt-4o-mini',
          apiKey: 'sk-test-1234567890abcdef',
        }),
      });
      assert.equal(settingsRes.status, 200);
      const settings = (await settingsRes.json()) as { hasApiKey: boolean; apiKeyHint: string; apiKey?: string };
      assert.equal(settings.hasApiKey, true);
      assert.equal(settings.apiKeyHint, 'sk-t••••cdef');
      assert.equal(settings.apiKey, undefined);
    } finally {
      store.close();
    }
  });
});
