CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  display_name TEXT NOT NULL,
  password_hash TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
  token TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS user_settings (
  user_id TEXT NOT NULL,
  key TEXT NOT NULL,
  value TEXT NOT NULL,
  PRIMARY KEY (user_id, key),
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS memories (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  content TEXT NOT NULL,
  color TEXT NOT NULL,
  pinned INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS routines (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  name TEXT NOT NULL,
  prompt TEXT NOT NULL,
  interval_minutes INTEGER NOT NULL,
  run_once INTEGER NOT NULL DEFAULT 0,
  schedule_label TEXT NOT NULL,
  next_run_at TEXT NOT NULL,
  last_run_at TEXT,
  last_output TEXT,
  enabled INTEGER NOT NULL DEFAULT 1,
  emoji TEXT NOT NULL,
  color TEXT NOT NULL,
  created_at TEXT NOT NULL,
  watch TEXT, -- what the user is waiting for; null: a briefing or a plain job
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS routine_runs (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  routine_id TEXT NOT NULL,
  routine_name TEXT NOT NULL,
  emoji TEXT NOT NULL,
  status TEXT NOT NULL,
  summary TEXT NOT NULL,
  output TEXT NOT NULL,
  started_at TEXT NOT NULL,
  finished_at TEXT,
  check_outcome TEXT, -- hit | miss | failed; null: this run wasn't waiting for anything
  check_result TEXT,  -- a few words; empty when a failed run left none
  check_key TEXT,     -- hit: the card it belongs to, shared while the same thing is still there
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS messages (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  role TEXT NOT NULL,
  content TEXT NOT NULL,
  tool_events TEXT NOT NULL,
  created_at TEXT NOT NULL,
  reaction TEXT, -- JSON array of emoji
  client_message_id TEXT, -- the app's own id for a message it sends: a resend is stored and answered once
  images TEXT, -- JSON array of /api/chat/images/<messageId>-<n>.jpg URLs
  files TEXT, -- JSON array of { name, mime, chars }; the text is in the bucket under chat-files/
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS oauth_identities (
  provider TEXT NOT NULL,
  provider_sub TEXT NOT NULL,
  user_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  PRIMARY KEY (provider, provider_sub),
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS oauth_states (
  state TEXT PRIMARY KEY,
  code_verifier TEXT NOT NULL,
  redirect_scheme TEXT NOT NULL,
  expires_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS push_devices (
  token TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  environment TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS connectors (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  status TEXT NOT NULL,
  label TEXT NOT NULL,
  config TEXT NOT NULL,
  secrets TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_connectors_user ON connectors(user_id, kind);

-- In-flight connector OAuth: which user/connector a callback belongs to, and its PKCE verifier.
CREATE TABLE IF NOT EXISTS connector_states (
  state TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  connector_id TEXT NOT NULL,
  code_verifier TEXT NOT NULL,
  expires_at TEXT NOT NULL
);

-- Write actions (send email, create event, MCP writes) wait here until the user approves them.
CREATE TABLE IF NOT EXISTS pending_actions (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  tool_key TEXT NOT NULL,
  label TEXT NOT NULL,
  summary TEXT NOT NULL,
  args TEXT NOT NULL,
  allow_always INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL,
  result TEXT,
  created_at TEXT NOT NULL,
  decided_at TEXT,
  task_id TEXT,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_actions_user ON pending_actions(user_id, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_push_devices_user ON push_devices(user_id);
CREATE INDEX IF NOT EXISTS idx_oauth_user ON oauth_identities(user_id);
CREATE INDEX IF NOT EXISTS idx_memories_user ON memories(user_id, pinned DESC, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_routines_user ON routines(user_id, enabled DESC, next_run_at ASC);
CREATE INDEX IF NOT EXISTS idx_runs_user ON routine_runs(user_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_runs_routine ON routine_runs(routine_id, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_messages_user ON messages(user_id, created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_client_id ON messages(user_id, client_message_id) WHERE client_message_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS tasks (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  title TEXT NOT NULL,
  brief TEXT NOT NULL,
  status TEXT NOT NULL,
  origin TEXT NOT NULL DEFAULT 'chat',
  progress_note TEXT,
  question TEXT,
  result_summary TEXT,
  result TEXT,
  error TEXT,
  created_at TEXT NOT NULL,
  started_at TEXT,
  finished_at TEXT,
  parent_id TEXT,
  routine_id TEXT,
  run_id TEXT,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_tasks_parent ON tasks(parent_id);
CREATE INDEX IF NOT EXISTS idx_tasks_user ON tasks(user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS task_steps (
  id TEXT PRIMARY KEY,
  task_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  name TEXT,
  label TEXT NOT NULL,
  status TEXT NOT NULL,
  detail TEXT NOT NULL,
  color TEXT,
  action_id TEXT,
  created_at TEXT NOT NULL,
  FOREIGN KEY (task_id) REFERENCES tasks(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_task_steps_task ON task_steps(task_id, created_at);

CREATE TABLE IF NOT EXISTS personal_info (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  type TEXT NOT NULL,
  label TEXT NOT NULL,
  data TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  expires_on TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_personal_info_user ON personal_info(user_id, type);

-- Every time an agent reads an entry: which one, and what for.
CREATE TABLE IF NOT EXISTS personal_info_reads (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  item_id TEXT NOT NULL,
  item_label TEXT NOT NULL,
  purpose TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_personal_info_reads_user ON personal_info_reads(user_id, created_at DESC);

-- Cloud computers for background tasks: one disposable E2B sandbox per task (all equal; none is the
-- "main" one). What has to outlive them lives here instead: logins (per-site, encrypted) and the
-- shared workspace index (file bodies in R2).
CREATE TABLE IF NOT EXISTS computer_sessions (
  task_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  sandbox_id TEXT,
  domain TEXT,
  -- E2B traffic token: the sandbox's ports are private (allowPublicTraffic: false).
  traffic_token TEXT,
  -- starting | active | takeover | closed
  status TEXT NOT NULL,
  takeover_reason TEXT,
  -- JSON: { site: hash } of the logins loaded at start, so only changed sites are written back.
  vault_hashes TEXT,
  created_at TEXT NOT NULL,
  last_used_at TEXT NOT NULL,
  closed_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_computer_sessions_user ON computer_sessions(user_id, status);

CREATE TABLE IF NOT EXISTS login_vault (
  user_id TEXT NOT NULL,
  site TEXT NOT NULL,
  -- AES-GCM (CONNECTOR_SECRET) of { cookies: [...], origins: [...] } for this site.
  state TEXT NOT NULL,
  hash TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  updated_by_task TEXT,
  PRIMARY KEY (user_id, site)
);

CREATE TABLE IF NOT EXISTS workspace_files (
  user_id TEXT NOT NULL,
  path TEXT NOT NULL,
  size INTEGER NOT NULL,
  sha TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  task_id TEXT,
  -- The chat message it was sent with (migration 013).
  message_id TEXT,
  PRIMARY KEY (user_id, path)
);
CREATE INDEX IF NOT EXISTS idx_workspace_files_task ON workspace_files(task_id);
CREATE INDEX IF NOT EXISTS idx_workspace_files_message ON workspace_files(message_id);

-- 空间: small apps the agent builds. html is the agent's page (rendered inside spaces/runtime.ts), data its JSON state.
CREATE TABLE IF NOT EXISTS spaces (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  title TEXT NOT NULL,
  symbol TEXT NOT NULL,
  color TEXT NOT NULL,
  summary TEXT NOT NULL DEFAULT '',
  html TEXT NOT NULL,
  data TEXT NOT NULL,
  rev INTEGER NOT NULL DEFAULT 1,
  task_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_spaces_user ON spaces(user_id, updated_at DESC);

-- 留意: things that need the user. Pending approvals and waiting tasks are not copied here (they have their own state).
CREATE TABLE IF NOT EXISTS notices (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  -- One row per real-world thing: noticing it again never brings back a card the user already handled.
  dedupe_key TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT NOT NULL DEFAULT '',
  weight TEXT NOT NULL DEFAULT 'fyi', -- urgent | fyi
  topic TEXT NOT NULL DEFAULT '',     -- short category; muting one tells the agent to stop raising it
  source TEXT NOT NULL DEFAULT '',    -- where it came from, in words
  action TEXT,                        -- JSON { label, kind: chat|url|space|task, value }
  due_at TEXT,
  task_id TEXT,
  status TEXT NOT NULL DEFAULT 'open', -- open | done | dismissed | muted
  created_at TEXT NOT NULL,
  decided_at TEXT,
  seen_at TEXT,                       -- an app first loaded it while open
  acted_at TEXT,                      -- the user last showed they want it; never set by an automatic close
  at_stake INTEGER NOT NULL DEFAULT 0, -- real loss if missed: never quieted, and ignoring it says nothing about its topic
  routine_id TEXT,                    -- the routine whose run raised it
  image TEXT,                         -- JSON { id, width, height } of a row in images
  UNIQUE (user_id, dedupe_key),
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_notices_user ON notices(user_id, status, created_at DESC);

-- 收藏: a copy of what the user saved on their phone (text and links, never photos). The phone replaces the whole set.
CREATE TABLE IF NOT EXISTS saved_items (
  user_id TEXT NOT NULL,
  id TEXT NOT NULL, -- short hash of the phone's id
  title TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  url TEXT,
  place TEXT,
  saved_at TEXT NOT NULL,
  PRIMARY KEY (user_id, id),
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

-- Pictures kept for the user (in spaces, on cards): photos they picked, and ones found on the web with their credit.
-- The bytes are in R2 under images/<user_id>/<id>. Only their owner can load them.
CREATE TABLE IF NOT EXISTS images (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  mime TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  bytes INTEGER NOT NULL,
  -- What it's for. 'space' ones are deleted once no space uses them; others stay until deleteImages.
  scope TEXT NOT NULL DEFAULT '',
  source_url TEXT, -- where the file came from, so the same picture isn't fetched twice
  credit TEXT,     -- JSON { title, author, licence, licenceUrl, page }
  created_at TEXT NOT NULL,
  unused_at TEXT,  -- when a sweep first found nothing using it
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_images_user ON images(user_id, source_url);
