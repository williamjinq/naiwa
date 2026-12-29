-- 留意 learns from being ignored (worker/src/notices/attention.ts).
ALTER TABLE notices ADD COLUMN seen_at TEXT;
ALTER TABLE notices ADD COLUMN acted_at TEXT;
ALTER TABLE notices ADD COLUMN at_stake INTEGER NOT NULL DEFAULT 0;
-- Who closed an old card wasn't recorded: count every one as the user's, so nothing is quieted by mistake.
UPDATE notices SET acted_at = decided_at WHERE status = 'done';
UPDATE notices SET at_stake = 1 WHERE dedupe_key LIKE 'doc:%'
  OR (dedupe_key NOT LIKE 'reminder:%' AND julianday(due_at) - julianday(created_at) <= 3);
