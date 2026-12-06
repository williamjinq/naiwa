-- Sub-tasks (a worker splitting its task) and routine runs executed as tasks.
ALTER TABLE tasks ADD COLUMN parent_id TEXT;
ALTER TABLE tasks ADD COLUMN routine_id TEXT;
ALTER TABLE tasks ADD COLUMN run_id TEXT;
CREATE INDEX IF NOT EXISTS idx_tasks_parent ON tasks(parent_id);
