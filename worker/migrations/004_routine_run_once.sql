-- One-time tasks ("at 9:00 tomorrow, check …"): run once at next_run_at, then disable.
ALTER TABLE routines ADD COLUMN run_once INTEGER NOT NULL DEFAULT 0;
