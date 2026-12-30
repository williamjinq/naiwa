import type { Lang } from './i18n';
export interface WorkerEnv {
  DB: D1Database;
  /** One chat router per user (Durable Object): serializes turns, relays task results, live events. */
  ROUTER: DurableObjectNamespace<import('./agent/router').UserRouter>;
  /** Background task workers (Cloudflare Workflows), one instance per task. */
  TASK_WORKFLOW: Workflow<import('./agent/taskWorkflow').TaskParams>;
  /** Self service binding to TaskRunner: task model calls and tool runs, each in a fresh invocation. */
  TASK_RUNNER?: import('./agent/taskWorkflow').TaskRunnerRpc;
  /** Thinking level for task workers (router uses LLM_THINKING_LEVEL). Defaults to high. */
  TASK_THINKING_LEVEL?: string;
  /** Token budget per background task (input + output over all rounds). Default 2,000,000. */
  TASK_TOKEN_BUDGET?: string;
  LLM_PROVIDER?: string;
  LLM_BASE_URL?: string;
  LLM_MODEL?: string;
  LLM_API_KEY?: string;
  /** Gemini 4 thinking level: low | medium | high | xhigh (minimal is rejected). Defaults to low. */
  LLM_THINKING_LEVEL?: string;
  /** OpenAI-compatible endpoints: reasoning_effort (low | high | …), or off for DeepSeek's non-thinking mode. Unset: not sent. */
  LLM_REASONING_EFFORT?: string;
  AGENT_NAME?: string;
  TZ?: string;
  APPLE_BUNDLE_ID?: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  /** Doubao 语音 (火山引擎) API key for hold-to-talk Seed-ASR. */
  DOUBAO_SPEECH_API_KEY?: string;
  /** APNs auth key (.p8) for Naiwa's push notifications. */
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_PRIVATE_KEY?: string;
  /** Encrypts connector OAuth tokens at rest (any random string, 32+ chars). */
  CONNECTOR_SECRET?: string;
  /** Google Calendar connector reuses GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET. */
  /** Outlook (Microsoft Graph) connector: an Entra ID app registration. */
  MS_CLIENT_ID?: string;
  MS_CLIENT_SECRET?: string;
  /** Gmail through Composio's managed (CASA-verified) Google app. */
  COMPOSIO_API_KEY?: string;
  COMPOSIO_GMAIL_AUTH_CONFIG_ID?: string;
  /** Optional: pin Notion to a specific Composio auth config (otherwise the managed one is used). */
  COMPOSIO_NOTION_AUTH_CONFIG_ID?: string;
  /** Set when running on a Mac (../mac): its loopback bridge for shell, files and Chrome (computer/). */
  MAC_BRIDGE_URL?: string;
  /** The workspace folder on that Mac, for the prompt. */
  MAC_WORKSPACE?: string;
  /** Shared with the Mac host process: opens /internal/session and signs calls to the bridge. */
  NAIWA_HOST_KEY?: string;
  /** Langfuse tracing (observability/langfuse.ts): off unless both keys are set. */
  LANGFUSE_PUBLIC_KEY?: string;
  LANGFUSE_SECRET_KEY?: string;
  /** Default https://cloud.langfuse.com (EU); US: https://us.cloud.langfuse.com. */
  LANGFUSE_BASE_URL?: string;
  /** production (default) | eval. */
  LANGFUSE_ENVIRONMENT?: string;
  /** Shared workspace files (R2). */
  WORKSPACE?: R2Bucket;
}

export type StickerColor = 'butter' | 'blush' | 'mint' | 'sky' | 'lilac' | 'peach';
export type MemoryKind = 'preference' | 'fact' | 'person' | 'place' | 'habit' | 'note';
export type LLMProvider = 'cloud' | 'gemini' | 'openai' | 'anthropic' | 'demo';

export interface UserProfile {
  id: string;
  email: string;
  displayName: string;
  createdAt: string;
}

export interface MemoryCard {
  id: string;
  kind: MemoryKind;
  title: string;
  content: string;
  color: StickerColor;
  pinned: boolean;
  createdAt: string;
  updatedAt: string;
}

export interface Routine {
  id: string;
  userId?: string;
  name: string;
  prompt: string;
  intervalMinutes: number;
  /** One-time task: runs once at nextRunAt, then disables itself. */
  runOnce: boolean;
  scheduleLabel: string;
  nextRunAt: string;
  lastRunAt: string | null;
  lastOutput: string | null;
  enabled: boolean;
  emoji: string;
  color: StickerColor;
  createdAt: string;
  /** What the user is waiting for. Its runs stay quiet until it's there. */
  watch: string | null;
}

/** What one run of a routine found: written by the run itself, never by a later one. */
export interface RoutineCheck {
  at: string;
  outcome: 'hit' | 'miss' | 'failed';
  /** A few words, e.g. 没有余票; may be empty when it failed. */
  result: string;
}

export interface RoutineRun {
  id: string;
  routineId: string;
  routineName: string;
  emoji: string;
  status: 'running' | 'completed' | 'failed';
  summary: string;
  output: string;
  startedAt: string;
  finishedAt: string | null;
  check?: RoutineCheck | null;
}

export interface ToolEvent {
  id: string;
  name: string;
  label: string;
  status: 'running' | 'done' | 'error' | 'awaiting';
  detail: string;
  color: StickerColor;
  /** status 'awaiting': the pending action the user approves or denies in the app. */
  actionId?: string;
  /** The background task this event started or reports on; the app shows it as a task card. */
  taskId?: string;
  /** A workspace file this event made or delivers; the app shows it as an attachment. */
  file?: FileRef;
  /** suggest_connector: the connector kind the app offers to connect (shown as a connect card). */
  connector?: string;
  /** The space this event made or changed; the app shows it as a card that opens it. */
  space?: SpaceRef;
  /** recommend: what to do, why, and the saved items behind it; the app shows it as a card that opens up. */
  suggestion?: { picks: SuggestionPick[] };
}

/** One thing to do. The first pick of a card is the main one. */
export interface SuggestionPick {
  title: string;
  when: string;
  line: string;
  why: string;
  /** The less obvious choice. */
  offbeat?: boolean;
  /** The saved items it comes from, as saved. */
  saved: Array<{ title: string; url?: string }>;
  /** A web page found for it. */
  source?: { title: string; url: string };
}

/** A space, as attached to a message. */
export interface SpaceRef {
  id: string;
  title: string;
  symbol: string;
  color: StickerColor;
}

/** A file in the user's workspace, as attached to a message. */
export interface FileRef {
  path: string;
  size: number;
  mime: string;
}

export interface ChatMessage {
  id: string;
  role: 'user' | 'assistant';
  content: string;
  toolEvents: ToolEvent[];
  createdAt: string;
  /** Emoji reactions, in the order added. On an assistant message: the user's; on a user message: Naiwa's. */
  reactions: string[];
  /** Photos on a user message: app-relative URLs (/api/chat/images/<messageId>-<n>.jpg). Absent when none. */
  images?: string[];
  /** Documents on a user message (metadata only; their text is in the bucket, see chatFiles.ts). Absent when none. */
  files?: ChatFile[];
}

/** A document the user sent in chat: its name, type and how many characters of text were kept. */
export interface ChatFile {
  name: string;
  mime: string;
  chars: number;
}

export interface AgentSettings {
  provider: LLMProvider;
  baseUrl: string;
  model: string;
  apiKey: string;
  personaName: string;
  timezone: string;
  /** The app's language; the user's phone sets it. */
  language: Lang;
}

export interface PublicAgentSettings extends Omit<AgentSettings, 'apiKey'> {
  hasApiKey: boolean;
  apiKeyHint: string;
  /** provider|host the saved key was entered for ('' when none): it's only ever sent there. */
  apiKeyFor: string;
  cloudBrainReady: boolean;
}
