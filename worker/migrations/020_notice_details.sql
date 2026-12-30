-- 留意 cards can carry a picture and the last few checks of the routine they came from (worker/src/notices/checks.ts).
ALTER TABLE routines ADD COLUMN watch TEXT;             -- what the user is waiting for; null: a briefing or a plain job
ALTER TABLE routine_runs ADD COLUMN check_outcome TEXT; -- hit | miss | failed; null: this run wasn't waiting for anything
ALTER TABLE routine_runs ADD COLUMN check_result TEXT;  -- a few words; empty when a failed run left none
ALTER TABLE routine_runs ADD COLUMN check_key TEXT;     -- hit: the card it belongs to, shared while the same thing is still there
CREATE INDEX IF NOT EXISTS idx_runs_routine ON routine_runs(routine_id, started_at DESC);
ALTER TABLE notices ADD COLUMN routine_id TEXT;
ALTER TABLE notices ADD COLUMN image TEXT;              -- JSON { id, width, height } of a row in images
