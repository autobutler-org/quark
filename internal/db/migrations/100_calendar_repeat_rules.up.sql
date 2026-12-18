-- Calendar series can repeat yearly, every N periods (up to 99), weekly on
-- chosen weekdays, and monthly by weekday position (#4814). Existing rows keep
-- their rules: interval 1, no explicit weekdays, and monthly by day of month.
ALTER TABLE calendar_events
    DROP CONSTRAINT calendar_events_repeat_check;

ALTER TABLE calendar_events
    ADD CONSTRAINT calendar_events_repeat_check
    CHECK (repeat IN ('none', 'daily', 'weekly', 'monthly', 'yearly')),
    ADD COLUMN repeat_interval BIGINT NOT NULL DEFAULT 1
        CHECK (repeat_interval BETWEEN 1 AND 99 AND (repeat != 'none' OR repeat_interval = 1)),
    ADD COLUMN repeat_weekdays TEXT
        CHECK (repeat_weekdays IS NULL OR repeat = 'weekly'),
    ADD COLUMN repeat_monthly_by TEXT NOT NULL DEFAULT ''
        CHECK (repeat_monthly_by IN ('', 'weekday', 'last_weekday') AND (repeat = 'monthly' OR repeat_monthly_by = ''));
