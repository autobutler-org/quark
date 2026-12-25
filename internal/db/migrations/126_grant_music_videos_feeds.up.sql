-- Music, Videos and Feeds become grantable apps (#5325). They were already in
-- every menu, shown by other apps' grants: Music with Files, Videos with Files
-- or Photos, Feeds with any app. Each account is granted what it could already
-- open, customized or not, so upgrading changes nobody's menu.
INSERT INTO user_app_grants (user_id, app_id)
SELECT user_id, 'music' FROM user_app_grants WHERE app_id = 'files'
UNION
SELECT user_id, 'videos' FROM user_app_grants WHERE app_id IN ('files', 'photos')
UNION
SELECT user_id, 'feeds' FROM user_app_grants
ON CONFLICT DO NOTHING;

-- A stored default grows by the same rule, so the accounts following it hold
-- exactly it. No row means every app, which now includes these.
UPDATE settings
SET value = (
    CAST(value AS JSONB)
    || CASE WHEN CAST(value AS JSONB) ? 'files' THEN '["music"]'::JSONB ELSE '[]'::JSONB END
    || CASE WHEN CAST(value AS JSONB) ?| ARRAY['files', 'photos'] THEN '["videos"]'::JSONB ELSE '[]'::JSONB END
    || '["feeds"]'::JSONB
)::TEXT
WHERE key = 'default_apps' AND CAST(value AS JSONB) <> '[]'::JSONB;

-- So does the list a pending invitation grants once accepted.
UPDATE user_invitations
SET apps = (
    CAST(apps AS JSONB)
    || CASE WHEN CAST(apps AS JSONB) ? 'files' THEN '["music"]'::JSONB ELSE '[]'::JSONB END
    || CASE WHEN CAST(apps AS JSONB) ?| ARRAY['files', 'photos'] THEN '["videos"]'::JSONB ELSE '[]'::JSONB END
    || '["feeds"]'::JSONB
)::TEXT
WHERE apps IS NOT NULL AND apps <> '' AND CAST(apps AS JSONB) <> '[]'::JSONB;
