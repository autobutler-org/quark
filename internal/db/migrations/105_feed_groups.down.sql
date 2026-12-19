-- A published feed keeps its user_id, so dropping these leaves it as the
-- publisher's personal subscription with its entries.
DROP VIEW feed_viewers;
DROP TABLE feed_hides;
DROP TABLE feed_groups;
