-- Folders published as websites (#1754): each is served without a sign-in at
-- /sites/<slug>/. This is in the database because a row has to follow its
-- folder when it moves and go when it is deleted, in the same transaction as
-- the folder's path_access rows, and a marker file inside the folder would let
-- anyone who can write to it publish it.
CREATE TABLE published_folders (
    slug TEXT PRIMARY KEY,
    device_serial TEXT NOT NULL,
    rel_path TEXT NOT NULL,
    UNIQUE (device_serial, rel_path)
);
