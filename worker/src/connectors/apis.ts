/**
 * Thin REST calls for Google Calendar and Microsoft Graph (Outlook mail + calendar).
 * Events are normalized to one shape so the agent can merge calendars from several sources.
 */
import { proxyFetch, type ProxyAuth } from './composio';

export interface CalendarEvent {
  source: string;
  title: string;
  start: string;
  end: string | null;
  allDay: boolean;
  location?: string;
  notes?: string;
  id?: string;
}

/** A bearer token we hold, or a Composio connected account whose token Composio attaches. */
export type Auth = string | ProxyAuth;

async function api<T>(url: string, auth: Auth, init: RequestInit = {}): Promise<T> {
  if (typeof auth !== 'string') {
    const { status, data } = await proxyFetch(auth, url, {
      method: init.method,
      headers: init.headers as Record<string, string> | undefined,
      body: typeof init.body === 'string' ? init.body : undefined,
    });
    if (status >= 400) {
      const e = (data as { error?: { message?: string } | string } | null)?.error;
      const msg = typeof e === 'string' ? e : e?.message || JSON.stringify(data ?? '').slice(0, 200);
      throw new Error(`${new URL(url).hostname} ${status}: ${msg}`);
    }
    return (data ?? {}) as T;
  }
  const token = auth;
  const res = await fetch(url, {
    ...init,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: 'application/json',
      ...(init.body ? { 'Content-Type': 'application/json' } : {}),
      ...(init.headers as Record<string, string> | undefined),
    },
  });
  if (res.status === 202 || res.status === 204) return {} as T;
  const text = await res.text();
  if (!res.ok) {
    let msg = text.slice(0, 200);
    try {
      const j = JSON.parse(text) as { error?: { message?: string } | string };
      msg = typeof j.error === 'string' ? j.error : j.error?.message || msg;
    } catch {}
    throw new Error(`${new URL(url).hostname} ${res.status}: ${msg}`);
  }
  return (text ? JSON.parse(text) : {}) as T;
}

// Google Calendar -----------------------------------------------------------

export async function googleListEvents(
  auth: Auth,
  timeMin: string,
  timeMax: string,
  query?: string,
): Promise<CalendarEvent[]> {
  const url = new URL('https://www.googleapis.com/calendar/v3/calendars/primary/events');
  url.searchParams.set('timeMin', timeMin);
  url.searchParams.set('timeMax', timeMax);
  url.searchParams.set('singleEvents', 'true');
  url.searchParams.set('orderBy', 'startTime');
  url.searchParams.set('maxResults', '50');
  if (query) url.searchParams.set('q', query);
  const res = await api<{ items?: Array<Record<string, unknown>> }>(url.toString(), auth);
  return (res.items || [])
    .filter((e) => e.status !== 'cancelled')
    .map((e) => {
      const s = (e.start || {}) as { dateTime?: string; date?: string };
      const en = (e.end || {}) as { dateTime?: string; date?: string };
      return {
        source: 'Google Calendar',
        id: String(e.id),
        title: String(e.summary || '(no title)'),
        start: s.dateTime || s.date || '',
        end: en.dateTime || en.date || null,
        allDay: !s.dateTime,
        location: e.location ? String(e.location) : undefined,
        notes: e.description ? String(e.description).slice(0, 300) : undefined,
      };
    });
}

export async function googleCreateEvent(
  auth: Auth,
  ev: { title: string; startIso: string; endIso: string; location?: string; description?: string; timeZone: string },
): Promise<{ id: string; link?: string }> {
  const res = await api<{ id: string; htmlLink?: string }>(
    'https://www.googleapis.com/calendar/v3/calendars/primary/events', auth,
    {
      method: 'POST',
      body: JSON.stringify({
        summary: ev.title,
        location: ev.location,
        description: ev.description,
        start: { dateTime: ev.startIso, timeZone: ev.timeZone },
        end: { dateTime: ev.endIso, timeZone: ev.timeZone },
      }),
    },
  );
  return { id: res.id, link: res.htmlLink };
}

// Microsoft Graph -----------------------------------------------------------

const GRAPH = 'https://graph.microsoft.com/v1.0';

export async function outlookListEvents(auth: Auth, timeMin: string, timeMax: string, query?: string): Promise<CalendarEvent[]> {
  const url = new URL(`${GRAPH}/me/calendarView`);
  url.searchParams.set('startDateTime', timeMin);
  url.searchParams.set('endDateTime', timeMax);
  url.searchParams.set('$top', '50');
  url.searchParams.set('$orderby', 'start/dateTime');
  url.searchParams.set('$select', 'id,subject,start,end,isAllDay,location,bodyPreview,isCancelled');
  const res = await api<{ value?: Array<Record<string, unknown>> }>(url.toString(), auth, {
    headers: { Prefer: 'outlook.timezone="UTC"' },
  });
  const q = query?.toLowerCase();
  return (res.value || [])
    .filter((e) => !e.isCancelled)
    .map((e) => {
      const s = e.start as { dateTime: string };
      const en = e.end as { dateTime: string } | undefined;
      return {
        source: 'Outlook',
        id: String(e.id),
        title: String(e.subject || '(no title)'),
        start: `${s.dateTime.replace(/\.\d+$/, '')}Z`,
        end: en ? `${en.dateTime.replace(/\.\d+$/, '')}Z` : null,
        allDay: Boolean(e.isAllDay),
        location: (e.location as { displayName?: string } | undefined)?.displayName || undefined,
        notes: e.bodyPreview ? String(e.bodyPreview).slice(0, 300) : undefined,
      };
    })
    .filter((e) => !q || `${e.title} ${e.location ?? ''} ${e.notes ?? ''}`.toLowerCase().includes(q));
}

export async function outlookCreateEvent(
  auth: Auth,
  ev: { title: string; startIso: string; endIso: string; location?: string; description?: string },
): Promise<{ id: string; link?: string }> {
  const utc = (iso: string) => new Date(iso).toISOString().replace(/\.\d+Z$/, '');
  const res = await api<{ id: string; webLink?: string }>(`${GRAPH}/me/events`, auth, {
    method: 'POST',
    body: JSON.stringify({
      subject: ev.title,
      body: ev.description ? { contentType: 'text', content: ev.description } : undefined,
      start: { dateTime: utc(ev.startIso), timeZone: 'UTC' },
      end: { dateTime: utc(ev.endIso), timeZone: 'UTC' },
      location: ev.location ? { displayName: ev.location } : undefined,
    }),
  });
  return { id: res.id, link: res.webLink };
}

export async function outlookSearchMail(auth: Auth, query: string, max: number): Promise<unknown[]> {
  const url = new URL(`${GRAPH}/me/messages`);
  url.searchParams.set('$top', String(max));
  url.searchParams.set('$select', 'id,subject,from,receivedDateTime,bodyPreview,isRead');
  // $search can't be combined with $orderby; without a query, newest first.
  if (query) url.searchParams.set('$search', `"${query.replace(/"/g, '')}"`);
  else url.searchParams.set('$orderby', 'receivedDateTime desc');
  const res = await api<{ value?: Array<Record<string, unknown>> }>(url.toString(), auth);
  return (res.value || []).map((m) => ({
    id: m.id,
    from: (m.from as { emailAddress?: { name?: string; address?: string } } | undefined)?.emailAddress,
    subject: m.subject,
    date: m.receivedDateTime,
    snippet: String(m.bodyPreview || '').slice(0, 300),
    unread: m.isRead === false,
  }));
}

export async function outlookReadMail(auth: Auth, id: string): Promise<unknown> {
  const m = await api<Record<string, unknown>>(
    `${GRAPH}/me/messages/${encodeURIComponent(id)}?$select=subject,from,toRecipients,ccRecipients,receivedDateTime,body`, auth,
    { headers: { Prefer: 'outlook.body-content-type="text"' } },
  );
  const addr = (list: unknown) =>
    ((list as Array<{ emailAddress?: { address?: string } }>) || []).map((r) => r.emailAddress?.address).filter(Boolean);
  return {
    id,
    from: (m.from as { emailAddress?: unknown } | undefined)?.emailAddress,
    to: addr(m.toRecipients),
    cc: addr(m.ccRecipients),
    subject: m.subject,
    date: m.receivedDateTime,
    body: String((m.body as { content?: string } | undefined)?.content || '').slice(0, 8000),
  };
}

export async function outlookSendMail(
  auth: Auth,
  mail: { to: string[]; cc: string[]; subject: string; body: string },
): Promise<void> {
  const rcpt = (list: string[]) => list.map((address) => ({ emailAddress: { address } }));
  await api(`${GRAPH}/me/sendMail`, auth, {
    method: 'POST',
    body: JSON.stringify({
      message: {
        subject: mail.subject,
        body: { contentType: 'Text', content: mail.body },
        toRecipients: rcpt(mail.to),
        ccRecipients: rcpt(mail.cc),
      },
      saveToSentItems: true,
    }),
  });
}
