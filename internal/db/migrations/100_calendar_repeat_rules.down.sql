-- Rolling back drops the extended repeat columns: daily, weekly and monthly
-- series fall back to interval 1 on the start's weekday or day of month.
-- Yearly series cannot stay under the old repeat CHECK, so they become
-- one-off events on their first date rather than being deleted; their
-- repeat_until and excluded_starts are cleared to satisfy the table CHECKs.
UPDATE calendar_events
SET
    repeat = 'none',
    repeat_until = NULL,
    excluded_starts = NULL,
    repeat_interval = 1,
    repeat_weekdays = NULL,
    repeat_monthly_by = ''
WHERE
    repeat = 'yearly';

ALTER TABLE calendar_events
    DROP COLUMN repeat_monthly_by,
    DROP COLUMN repeat_weekdays,
    DROP COLUMN repeat_interval,
    DROP CONSTRAINT calendar_events_repeat_check;

ALTER TABLE calendar_events
    ADD CONSTRAINT calendar_events_repeat_check
    CHECK (repeat IN ('none', 'daily', 'weekly', 'monthly'));
