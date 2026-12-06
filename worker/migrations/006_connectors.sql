-- Connectors: third-party accounts Naiwa can read from / act in (Google Calendar, Gmail via Composio,
-- Outlook, remote MCP servers). Tokens live only in `secrets`, AES-GCM encrypted with CONNECTOR_SECRET.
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
  FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_actions_user ON pending_actions(user_id, created_at DESC);
