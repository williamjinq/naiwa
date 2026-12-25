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
  UNIQUE (user_id, dedupe_key),
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_notices_user ON notices(user_id, status, created_at DESC);
