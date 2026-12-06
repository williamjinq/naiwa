-- messages.reaction now holds a JSON array of emoji (several reactions per message).
UPDATE messages SET reaction = json_array(reaction) WHERE reaction IS NOT NULL AND reaction NOT LIKE '[%';
