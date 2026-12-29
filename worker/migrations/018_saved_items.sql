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
