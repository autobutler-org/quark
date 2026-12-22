-- The chat history 107 deleted does not come back.
ALTER TABLE chat_channel_pseudonyms DROP COLUMN kem_public_key;

ALTER TABLE user_chat_keys DROP COLUMN kem_public_key;
