CREATE TABLE user_app_grants (
    user_id BIGINT NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    app_id  TEXT NOT NULL,
    PRIMARY KEY (user_id, app_id)
);

-- Grant every grantable app to every existing account so upgrading never
-- locks anyone out (#4116).
INSERT INTO user_app_grants (user_id, app_id)
SELECT u.id, a.app_id
FROM users AS u
CROSS JOIN (
    VALUES
        ('files'),
        ('photos'),
        ('calendar'),
        ('docs'),
        ('sheets'),
        ('slides'),
        ('books'),
        ('chat'),
        ('vault')
) AS a(app_id)
ON CONFLICT DO NOTHING;
