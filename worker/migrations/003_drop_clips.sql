-- The Sticker Board (clips) is gone: Naiwa is a single chat screen now.
DROP INDEX IF EXISTS idx_clips_user;
DROP TABLE IF EXISTS clips;

-- Seeded routine prompts still mentioned saved clips.
UPDATE routines
SET prompt = 'Check my pinned memories and write a calm 3-bullet plan for today.'
WHERE prompt = 'Check my pinned memories and saved clips, and write a calm 3-bullet plan for today.';
