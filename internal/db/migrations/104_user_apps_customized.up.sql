-- An account follows the Quark-wide default apps unless an admin customized
-- it (#5132). user_app_grants still holds every account's apps, the default
-- copied in for an account that follows it, so a release that predates this
-- column keeps reading the same grants.
ALTER TABLE users ADD COLUMN apps_customized BOOLEAN NOT NULL DEFAULT FALSE;

-- Upgrading changes nobody's access. The default starts as every app, so an
-- account holding every app follows it; any other keeps its grants as its own.
UPDATE users SET apps_customized = TRUE
WHERE (
    SELECT COUNT(*)
    FROM user_app_grants AS g
    WHERE g.user_id = users.id
        AND g.app_id IN ('files', 'photos', 'calendar', 'docs', 'sheets', 'slides', 'books', 'chat', 'vault')
) < 9;
