UPDATE user_invitations
SET apps = (CAST(apps AS JSONB) - ARRAY['music', 'videos', 'feeds'])::TEXT
WHERE apps IS NOT NULL AND apps <> '';

UPDATE settings
SET value = (CAST(value AS JSONB) - ARRAY['music', 'videos', 'feeds'])::TEXT
WHERE key = 'default_apps';

DELETE FROM user_app_grants WHERE app_id IN ('music', 'videos', 'feeds');
