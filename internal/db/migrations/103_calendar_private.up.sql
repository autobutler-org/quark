-- Private calendar events (#4840): an event marked private exists only for its
-- owner (created_by). Every read and write path filters private events out for
-- any other account, admins included. Deleting the owner leaves created_by NULL
-- (from 032_baseline's ON DELETE SET NULL), which keeps a private event hidden
-- from everyone rather than exposing it.
ALTER TABLE calendar_events ADD COLUMN private BOOLEAN NOT NULL DEFAULT FALSE;
