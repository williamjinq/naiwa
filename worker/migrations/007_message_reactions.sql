-- One emoji reaction per message. On assistant messages it is the user's reaction (feedback);
-- on user messages it is Naiwa's (the react_to_message tool), sometimes instead of a text reply.
ALTER TABLE messages ADD COLUMN reaction TEXT;
