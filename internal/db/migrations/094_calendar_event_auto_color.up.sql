-- An event's color may be left to its people (#4838): an empty color_index is
-- Automatic, the color of the one person the event is for, or the household's
-- neutral color when it is for several or everyone. Each account keeps its
-- color as calendarColor in user_settings. Events stored before this keep the
-- color they had.
ALTER TABLE calendar_events
    ALTER COLUMN color_index DROP NOT NULL,
    ALTER COLUMN color_index DROP DEFAULT;
