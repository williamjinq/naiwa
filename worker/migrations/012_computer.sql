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
  PRIMARY KEY (user_id, path)
);
CREATE INDEX IF NOT EXISTS idx_workspace_files_task ON workspace_files(task_id);
