-- Drop cache rows that earlier scans indexed from backup runs (#4372). All
-- three tables are derived caches, and the indexers now skip backups/.
DELETE FROM music_tracks
WHERE
    rel_path = 'backups'
    OR rel_path LIKE 'backups/%'
    OR rel_path = '/backups'
    OR rel_path LIKE '/backups/%';

DELETE FROM file_content
WHERE
    rel_path = 'backups'
    OR rel_path LIKE 'backups/%'
    OR rel_path = '/backups'
    OR rel_path LIKE '/backups/%';

DELETE FROM photo_hashes
WHERE
    rel_path = 'backups'
    OR rel_path LIKE 'backups/%'
    OR rel_path = '/backups'
    OR rel_path LIKE '/backups/%';
