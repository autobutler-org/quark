-- Key grants are sealed under X-Wing, the X25519 + ML-KEM-768 hybrid KEM, so a
-- copy of the database can't be opened later by a quantum computer (#5244).
-- Each account, and each pseudonym in an anonymous channel, publishes an X-Wing
-- public key beside its X25519 and Ed25519 keys. An account without one gets it
-- from the app the next time it unlocks its chat identity.
ALTER TABLE user_chat_keys ADD COLUMN kem_public_key BYTEA;

ALTER TABLE chat_channel_pseudonyms ADD COLUMN kem_public_key BYTEA;

-- The app derives a pseudonym's keys from the identity, so it publishes them
-- again, with the KEM key this time, once they are cleared.
UPDATE chat_channel_pseudonyms SET box_public_key = NULL, sign_public_key = NULL;

-- Existing chats are not kept. Every channel key was handed out as an 80-byte
-- crypto_box_seal grant, which new clients neither read nor write, so every key
-- version goes. The foreign keys take the grants with them, and every message
-- under those keys with its reactions, poll, attachments, saves and thread
-- read markers. Channels, direct messages and their members stay, and the first
-- member to open one starts its key again at version 1. SQL can't remove the
-- attachment ciphertext already on disk, which nothing can open now: the
-- server's daily orphan sweep (chat.SweepOrphanAttachmentFiles) removes each
-- file once no row names it.
DELETE FROM chat_channel_keys;

DELETE FROM chat_attachments;

DELETE FROM chat_channel_events WHERE kind = 'key_created';

-- A channel that hides its history from new members kept each member's first
-- key version. Everyone in it now starts at the new version 1.
UPDATE chat_channel_joins SET first_version = 1;
