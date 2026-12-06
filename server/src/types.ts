export type StickerColor = 'butter' | 'blush' | 'mint' | 'sky' | 'lilac' | 'peach';

export type MemoryKind = 'preference' | 'fact' | 'person' | 'place' | 'habit' | 'note';

export interface UserProfile {
  id: string;
  email: string;
  displayName: string;
  createdAt: string;
}

export interface AuthResponse {
  token: string;
  user: UserProfile;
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
  scheduleLabel: string;
  nextRunAt: string;
  lastRunAt: string | null;
  lastOutput: string | null;
  enabled: boolean;
  emoji: string;
  color: StickerColor;
  createdAt: string;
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
}

export interface ToolEvent {
  id: string;
  name: string;
  label: string;
  status: 'running' | 'done' | 'error';
  detail: string;
  color: StickerColor;
}

export interface ChatMessage {
  id: string;
  role: 'user' | 'assistant';
  content: string;
  toolEvents: ToolEvent[];
  createdAt: string;
}

export type LLMProvider = 'cloud' | 'demo' | 'openai' | 'anthropic';

export interface AgentSettings {
  provider: LLMProvider;
  baseUrl: string;
  model: string;
  apiKey: string;
  personaName: string;
  timezone: string;
}

export interface PublicAgentSettings extends Omit<AgentSettings, 'apiKey'> {
  hasApiKey: boolean;
  apiKeyHint: string;
  cloudBrainReady: boolean;
}

export interface BootstrapPayload {
  user: UserProfile;
  agent: {
    name: string;
    status: 'awake' | 'thinking';
    mode: LLMProvider;
    effectiveProvider: 'openai' | 'anthropic' | 'demo';
    serverTime: string;
    uptimeSeconds: number;
  };
  settings: PublicAgentSettings;
  memories: MemoryCard[];
  routines: Routine[];
  runs: RoutineRun[];
  messages: ChatMessage[];
}

export interface CloudEvent {
  userId: string;
  type: 'memory_added' | 'routine_updated' | 'routine_run' | 'ping';
  payload: unknown;
  timestamp: string;
}
