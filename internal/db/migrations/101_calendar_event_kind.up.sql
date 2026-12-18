-- Marks birthday and anniversary events (#4820) so the short form and the
-- occurrence age/year label know what an event is without guessing from its
-- title. Existing rows are ordinary events ('').
ALTER TABLE calendar_events
    ADD COLUMN kind TEXT NOT NULL DEFAULT ''
        CHECK (kind IN ('', 'birthday', 'anniversary'));
