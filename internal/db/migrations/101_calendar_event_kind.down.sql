-- Drops the event kind marker; birthdays and anniversaries stay as all-day
-- yearly events.
ALTER TABLE calendar_events
    DROP COLUMN kind;
