-- Who a calendar event is for (#4833). The event names zero or more accounts
-- in calendar_event_people, or the whole household with for_household, which
-- also covers accounts made later. An event naming nobody counts as its
-- creator's. Naming someone is a label and a filter, not a permission.
-- Deleting an account removes it from every event and leaves the events.
ALTER TABLE calendar_events ADD COLUMN for_household BOOLEAN NOT NULL DEFAULT FALSE;

CREATE TABLE calendar_event_people (
    event_id BIGINT NOT NULL REFERENCES calendar_events (id) ON DELETE CASCADE,
    user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    PRIMARY KEY (event_id, user_id)
);

CREATE INDEX idx_calendar_event_people_user ON calendar_event_people (user_id);
