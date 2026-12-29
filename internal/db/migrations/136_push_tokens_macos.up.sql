-- The Mac app takes chat alerts while it is closed, as the iPhone app does (#5901).
ALTER TABLE push_tokens DROP CONSTRAINT push_tokens_platform_check;
ALTER TABLE push_tokens ADD CONSTRAINT push_tokens_platform_check CHECK (platform IN ('ios', 'macos'));
