-- Files Naiwa makes show up in chat: the message a workspace file was sent with, so the app can
-- list every attachment and jump back to where it was sent.
ALTER TABLE workspace_files ADD COLUMN message_id TEXT;
CREATE INDEX IF NOT EXISTS idx_workspace_files_message ON workspace_files(message_id);
