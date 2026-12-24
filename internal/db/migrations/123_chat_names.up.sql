-- Chat nicknames and labels (#5386), both chosen by the account they are for
-- and both plain text, like usernames.
--
-- A nickname has its own table, not a file or a user setting, because no two
-- accounts may hold the same one: name_key is the nickname folded by the
-- server (compatibility-normalized, lowercase), so the uniqueness does not
-- depend on the database's locale.
CREATE TABLE chat_nicknames (
    user_id  BIGINT PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    nickname TEXT NOT NULL,
    name_key TEXT NOT NULL UNIQUE
);

-- A label is one account's in one channel. It is not a column of
-- chat_channel_members because an account a group reaches has no row there.
CREATE TABLE chat_channel_labels (
    channel_id BIGINT NOT NULL REFERENCES chat_channels (id) ON DELETE CASCADE,
    user_id    BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    label      TEXT NOT NULL,
    PRIMARY KEY (channel_id, user_id)
);
