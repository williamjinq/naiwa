-- The default morning brief builds on what the user is already planning (read_chat) instead of a
-- fresh generic plan. Only rows still on the old default prompt; edited routines are left alone.
UPDATE routines
SET prompt = 'Brief me for today. First read today''s chat (read_chat) and check my calendar: if I''m already planning or doing something today, build on that plan (timing, weather, what to book or bring, anything that changed) instead of making a new one. Otherwise use my pinned memories for a calm 3-bullet plan.'
WHERE name = 'Morning Lilypad Brief'
  AND prompt = 'Check my pinned memories and write a calm 3-bullet plan for today.';
