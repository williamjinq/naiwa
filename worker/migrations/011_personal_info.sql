-- 证件夹: structured personal info (passport, ID, licences, loyalty numbers, addresses).
-- `data` is AES-GCM encrypted JSON of the fields; `summary` is a non-sensitive one-liner for prompts.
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
