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
