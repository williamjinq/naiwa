-- The app's own id for each message it sends (clientMessageId). A retried send with the same id is the
-- same message: it is stored once and answered once.
ALTER TABLE messages ADD COLUMN client_message_id TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS idx_messages_client_id ON messages(user_id, client_message_id) WHERE client_message_id IS NOT NULL;
-- Photos: a JSON array of app-relative URLs (/api/chat/images/<messageId>-<n>.jpg, bytes in the WORKSPACE
-- bucket under chat-images/<userId>/). NULL when none.
ALTER TABLE messages ADD COLUMN images TEXT;
-- Documents: a JSON array of { name, mime, chars } (each file's text is in the WORKSPACE bucket at
-- chat-files/<userId>/<messageId>-<n>.txt). NULL when none.
ALTER TABLE messages ADD COLUMN files TEXT;
