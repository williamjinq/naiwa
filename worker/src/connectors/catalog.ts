import type { WorkerEnv } from '../types';
import { COMPOSIO_APPS, type AppCategory } from './apps';
import { composioConfigured } from './composio';
import { googleConfigured, outlookConfigured } from './oauth';

/**
 * Every app a user can connect with one tap (OAuth), for the Connectors list, the connect route
 * and suggest_connector. MCP servers and iPhone data are set up differently and aren't listed.
 */
export interface CatalogEntry {
  kind: string;
  name: string;
  blurb: string;
  blurbEn: string;
  category: AppCategory | 'mail' | 'calendar';
  useFor: string;
  /** The four original apps have hand-written tools; the app shows them in their own section. */
  builtin: boolean;
}

const BUILTIN: CatalogEntry[] = [
  { kind: 'gmail', name: 'Gmail', blurb: '查邮件、读邮件、帮你写信发信', blurbEn: 'Search and read mail, write and send it for you', category: 'mail', useFor: "reading, searching and sending the user's Gmail", builtin: true },
  { kind: 'outlook', name: 'Outlook', blurb: 'Outlook 邮件和日历', blurbEn: 'Outlook mail and calendar', category: 'mail', useFor: "the user's Outlook mail and calendar", builtin: true },
  { kind: 'google_calendar', name: 'Google Calendar', blurb: '查日程、帮你建日程', blurbEn: 'See your schedule and add events', category: 'calendar', useFor: "the user's Google Calendar events", builtin: true },
  { kind: 'notion', name: 'Notion', blurb: '搜索和阅读页面、写入 Notion', blurbEn: 'Search and read pages, write to Notion', category: 'notes', useFor: "the user's Notion pages and databases", builtin: true },
];

export const CONNECTOR_CATALOG: CatalogEntry[] = [
  ...BUILTIN,
  ...COMPOSIO_APPS.map((a) => ({ kind: a.kind, name: a.name, blurb: a.blurb, blurbEn: a.blurbEn, category: a.category, useFor: a.useFor, builtin: false })),
];

export const CATALOG_BY_KIND: Record<string, CatalogEntry> = Object.fromEntries(CONNECTOR_CATALOG.map((e) => [e.kind, e]));

/** Which kinds this server can connect right now. */
export function connectorAvailability(env: WorkerEnv): Record<string, boolean> {
  const composio = composioConfigured(env);
  return {
    google_calendar: composio || googleConfigured(env),
    gmail: composio,
    outlook: composio || outlookConfigured(env),
    notion: composio,
    mcp: true,
    ...Object.fromEntries(COMPOSIO_APPS.map((a) => [a.kind, composio])),
  };
}

export function connectorName(kind: string): string {
  return CATALOG_BY_KIND[kind]?.name ?? kind;
}

/** User value: { [kind]: ISO time the user said "not now" to a suggestion card }. */
export const SUGGEST_DISMISSED_KEY = 'connector_suggest_dismissed';
/** How long "not now" keeps an app out of suggestions. */
export const SUGGEST_SNOOZE_MS = 7 * 86_400_000;
