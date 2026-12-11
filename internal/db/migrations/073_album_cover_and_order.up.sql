-- An album's cover photo and its custom order (#4194). Both are how an album
-- looks, not what it holds.
--
-- cover_item_id points at one of the album's own photo_album_items rows. No
-- foreign key: SQLite cannot drop a column that carries one, and a row that is
-- gone (the photo deleted or taken out of the album) leaves an id no item of
-- the album has, which reads as no cover chosen. A moved photo keeps its row,
-- so the cover follows it.
ALTER TABLE photo_albums ADD COLUMN cover_item_id INTEGER;

-- sort_position is an item's place in its album's custom order, smallest first.
-- NULL for a photo never placed, which sorts after every placed one, so a
-- photo added to an album goes at the end.
ALTER TABLE photo_album_items ADD COLUMN sort_position INTEGER;
