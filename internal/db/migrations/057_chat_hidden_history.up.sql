-- A channel can hide its earlier messages from new members (#4426).
-- hide_history is 0 for a channel whose new members read its whole history,
-- what every channel did before, and 1 for one whose new members read only
-- what is sent from when they joined. A direct message never sets it.
--
-- chat_channel_joins is, while hide_history is set, the first key version
-- each member may hold: an account is pending only for versions from
-- first_version on. A member with no row joined since the last key version
-- was made, so the key has to rotate before they get one. Rows are written
-- when hiding is turned on (first_version 1, for everyone already in) and
-- when a key version is made (that version, for every member without one),
-- and dropped then for accounts no longer in. Turning hiding off drops them
-- all.
ALTER TABLE chat_channels ADD COLUMN hide_history INTEGER NOT NULL DEFAULT 0;

CREATE TABLE chat_channel_joins (
    channel_id    INTEGER NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
    user_id       INTEGER NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    first_version INTEGER NOT NULL,
    PRIMARY KEY (channel_id, user_id)
);
