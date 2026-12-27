-- name: DetectDeadInstanceSession :exec
-- Makes the server probe this session's client, so the session of an instance
-- whose host vanished, and any lock it holds, goes within about 30 s rather
-- than the two hours of the system default. Ignored over a Unix socket, where
-- the kernel closes the connection with the process.
SELECT set_config('tcp_keepalives_idle', '15', false),
       set_config('tcp_keepalives_interval', '5', false),
       set_config('tcp_keepalives_count', '3', false);

-- name: TryLockInstanceID :one
-- Takes the session lock on an instance id (#5625), scoped to this schema, and
-- says whether it was free. It must run on a connection the caller keeps.
SELECT pg_try_advisory_lock(
    hashtextextended(current_schema() || ':instance-id:' || CAST(sqlc.arg(instance_id) AS TEXT), 0)
) AS locked;
