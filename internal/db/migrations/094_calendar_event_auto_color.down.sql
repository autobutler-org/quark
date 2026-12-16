-- Automatic events take the color their creator chose, or the first color
-- when the creator never chose one or is gone.
UPDATE calendar_events AS e
SET
    color_index = COALESCE(
        (
            SELECT
                CAST(CAST(s.settings AS JSONB) ->> 'calendarColor' AS BIGINT)
            FROM
                user_settings AS s
            WHERE
                s.user_id = e.created_by
        ),
        0
    )
WHERE
    e.color_index IS NULL;

ALTER TABLE calendar_events
    ALTER COLUMN color_index SET DEFAULT 0,
    ALTER COLUMN color_index SET NOT NULL;
