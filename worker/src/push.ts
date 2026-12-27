import { tr } from './i18n';
import type { D1AgentStore } from './d1Store';
import type { ChatMessage, WorkerEnv } from './types';

/**
 * APNs pushes for every new Naiwa message (chat replies, routine postcards).
 * The app hides them while it's in the foreground, so the server can push unconditionally:
 * a user who sent a message and switched away still gets the reply.
 *
 * Secrets: APNS_KEY_ID, APNS_TEAM_ID, APNS_PRIVATE_KEY (contents of the .p8 key).
 */

export interface PushMessage {
  title: string;
  body: string;
  /** Groups notifications in Notification Center: 'chat' or 'routine'. */
  threadId: string;
  /** Extra custom keys delivered alongside `aps`. */
  data?: Record<string, string>;
  /** Sound file bundled in the app (see catchphraseSound); the system sound when omitted. */
  sound?: string;
}

/** Catchphrase → voice clips bundled in the iOS app (ios/Naiwa/Resources/Sounds). Keep in sync with CatchphraseVoice.swift. */
const CATCHPHRASE_SOUNDS: Array<{ phrase: string; files: string[] }> = [
  { phrase: '嘎嘎滴辣虾', files: ['naiwa_gaga.caf'] },
  { phrase: '安迪', files: ['naiwa_andy.caf'] },
];

/** A random clip for the catchphrase that appears last in `text`, if any. */
export function catchphraseSound(text: string): string | undefined {
  let best: { at: number; files: string[] } | undefined;
  for (const { phrase, files } of CATCHPHRASE_SOUNDS) {
    const at = text.lastIndexOf(phrase);
    if (at >= 0 && (!best || at > best.at)) best = { at, files };
  }
  return best ? best.files[Math.floor(Math.random() * best.files.length)] : undefined;
}

const PREVIEW_LIMIT = 140;

/** Plain-text preview of a markdown reply for a notification body. */
/** Drops the trailing tap-to-send choices block (or its unfinished start while streaming). */
export function stripChoices(markdown: string): string {
  return markdown.replace(/\s*<choices>[\s\S]*$/, '').trimEnd();
}

export function pushPreview(markdown: string): string {
  const text = stripChoices(markdown)
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/!\[[^\]]*\]\([^)]*\)/g, '')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/^\s{0,3}(#{1,6}|>|[-*+]|\d+\.)\s+/gm, '')
    .replace(/[*_`~]/g, '')
    .replace(/\s+/g, ' ')
    .trim();
  const chars = Array.from(text);
  return chars.length > PREVIEW_LIMIT ? `${chars.slice(0, PREVIEW_LIMIT).join('')}…` : text;
}

export function pushConfigured(env: WorkerEnv): boolean {
  return Boolean(env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_PRIVATE_KEY);
}

/** Sends `message` to every device the user is signed in on. Never throws. */
export async function pushToUser(store: D1AgentStore, env: WorkerEnv, userId: string, message: PushMessage): Promise<void> {
  if (!pushConfigured(env)) return;
  try {
    const devices = await store.listPushDevices(userId);
    if (!devices.length) return;
    const jwt = await providerToken(env);
    const topic = (env.APPLE_BUNDLE_ID || '').trim();
    const payload = JSON.stringify({
      aps: {
        alert: { title: message.title, body: message.body },
        sound: message.sound || 'default',
        'thread-id': message.threadId,
      },
      ...(message.data ?? {}),
    });
    await Promise.all(
      devices.map(async (device) => {
        const host = device.environment === 'sandbox' ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
        const res = await fetch(`https://${host}/3/device/${device.token}`, {
          method: 'POST',
          headers: {
            authorization: `bearer ${jwt}`,
            'apns-topic': topic,
            'apns-push-type': 'alert',
            'apns-priority': '10',
            'content-type': 'application/json',
          },
          body: payload,
        }).catch((err) => {
          console.warn('APNs request failed', err);
          return null;
        });
        if (!res || res.ok) return;
        const reason = ((await res.json().catch(() => ({}))) as { reason?: string }).reason ?? '';
        // The app was deleted or the token belongs to the other APNs environment.
        if (res.status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered') {
          await store.removePushDevice(device.token);
        } else {
          console.warn(`APNs ${res.status} ${reason}`);
        }
      }),
    );
  } catch (err) {
    console.warn('push failed', err);
  }
}

// APNs accepts a provider token for up to an hour and rejects refreshing it more than every 20 minutes.
let cachedToken: { jwt: string; issuedAt: number } | null = null;

async function providerToken(env: WorkerEnv): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && now - cachedToken.issuedAt < 40 * 60) return cachedToken.jwt;

  const header = b64url(JSON.stringify({ alg: 'ES256', kid: env.APNS_KEY_ID }));
  const claims = b64url(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: now }));
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(env.APNS_PRIVATE_KEY || ''),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' },
    key,
    new TextEncoder().encode(`${header}.${claims}`),
  );
  const jwt = `${header}.${claims}.${b64url(new Uint8Array(signature))}`;
  cachedToken = { jwt, issuedAt: now };
  return jwt;
}

function pemToDer(pem: string): ArrayBuffer {
  const b64 = pem.replace(/-----[^-]+-----/g, '').replace(/\\n/g, '').replace(/\s+/g, '');
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out.buffer;
}

function b64url(input: string | Uint8Array): string {
  const bytes = typeof input === 'string' ? new TextEncoder().encode(input) : input;
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

// One voice for every chat push: titled with the agent's name, body is the reply itself.
export async function pushChatReply(store: D1AgentStore, env: WorkerEnv, userId: string, reply: ChatMessage): Promise<void> {
  const { personaName, language } = await store.getPublicSettings(userId);
  await pushToUser(store, env, userId, {
    title: personaName || 'Naiwa',
    body: pushPreview(reply.content) || tr(language, '回复好了，回来看看。', 'Your reply is ready.'),
    threadId: 'chat',
    sound: catchphraseSound(reply.content),
    data: { kind: 'chat', messageId: reply.id },
  });
}

export async function pushChatFailure(store: D1AgentStore, env: WorkerEnv, userId: string): Promise<void> {
  const { personaName, language } = await store.getPublicSettings(userId);
  await pushToUser(store, env, userId, {
    title: personaName || 'Naiwa',
    body: tr(language, '这条没回成，回来再发一次试试。', "I couldn't answer that one. Open the chat and send it again."),
    threadId: 'chat',
    data: { kind: 'chat' },
  });
}
