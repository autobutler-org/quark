-- Albums that fill themselves (#3568). An ordinary album, one the account
-- picks photos into, can also carry an auto-add rule: photos that arrive
-- matching it are put in the album as items, the same pointers a hand-picked
-- photo gets, so no file is copied or moved. auto_add is the JSON
-- pkg/util/autoaddutil reads, NULL for an album without a rule.
-- auto_add_paused keeps the rule but stops it adding.
ALTER TABLE photo_albums ADD COLUMN auto_add TEXT;
ALTER TABLE photo_albums ADD COLUMN auto_add_paused BOOLEAN NOT NULL DEFAULT 0;

-- auto_added marks the items the rule put in, which is the log the owner
-- reads. A photo taken out of such an album is a photo_album_exclusions row,
-- so the rule does not put it back.
ALTER TABLE photo_album_items ADD COLUMN auto_added BOOLEAN NOT NULL DEFAULT 0;
