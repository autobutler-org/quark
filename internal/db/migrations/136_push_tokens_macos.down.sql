DELETE FROM push_tokens WHERE platform = 'macos';
ALTER TABLE push_tokens DROP CONSTRAINT push_tokens_platform_check;
ALTER TABLE push_tokens ADD CONSTRAINT push_tokens_platform_check CHECK (platform IN ('ios'));
