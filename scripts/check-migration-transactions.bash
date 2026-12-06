#!/usr/bin/env bash

# Fails when a migration can commit on its own.
#
# golang-migrate writes the dirty flag, runs the migration, then clears the
# flag, in three transactions. Startup replays a dirty migration to see which
# of those commits landed (internal/db/dirty_repair.go). That is only sound
# when the migration body is one transaction: applied whole, or not at all.
# A COMMIT, a ROLLBACK, a BEGIN of its own, a VACUUM, an ATTACH, or
# PRAGMA writable_schema breaks that.
#
# 044_millisecond_timestamps rewrites sqlite_master, which is how SQLite
# changes a column default. It is already shipped. A new file may not do it.

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	cat <<'USAGE'
Usage: scripts/check-migration-transactions.bash

Checks every migration under internal/db/migrations and
internal/db/migrations_postgres. Exits 0 when each file stays inside the
transaction golang-migrate wraps it in. Exits 1 and names the file otherwise.
USAGE
	exit 0
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 - "$root" <<'PY'
import os
import sys

root = sys.argv[1]
dirs = [
    os.path.join(root, "internal/db/migrations"),
    os.path.join(root, "internal/db/migrations_postgres"),
]
allowed_pragma = {
    "internal/db/migrations/044_millisecond_timestamps.up.sql",
    "internal/db/migrations/044_millisecond_timestamps.down.sql",
}
begin_modes = {"TRANSACTION", "DEFERRED", "IMMEDIATE", "EXCLUSIVE", "WORK"}
forbidden = {"COMMIT", "ROLLBACK", "VACUUM", "ATTACH", "DETACH"}


def strip_dollar(sql: str) -> str:
    """Drop dollar-quoted bodies. A plpgsql BEGIN is not a transaction."""
    out = []
    i = 0
    while i < len(sql):
        if sql[i] == "$":
            j = i + 1
            while j < len(sql) and (sql[j] == "_" or "A" <= sql[j] <= "Z" or "a" <= sql[j] <= "z" or "0" <= sql[j] <= "9"):
                j += 1
            if j < len(sql) and sql[j] == "$":
                tag = sql[i : j + 1]
                end = sql.find(tag, j + 1)
                if end != -1:
                    i = end + len(tag)
                    continue
        out.append(sql[i])
        i += 1
    return "".join(out)


def scan(sql: str) -> str | None:
    """Return the offending statement, or None when the file is one transaction.

    Strings and comments are not statements. Dollar-quoted function bodies
    are removed first. Statements split on semicolons, so a trigger's BEGIN
    stays inside the CREATE TRIGGER statement and is not a transaction.
    """
    sql = strip_dollar(sql)
    statements = []
    current = []
    i = 0
    in_line = False
    in_block = False
    in_string = False
    while i < len(sql):
        ch = sql[i]
        nxt = sql[i + 1] if i + 1 < len(sql) else ""
        if in_line:
            if ch == "\n":
                in_line = False
                current.append(ch)
            i += 1
            continue
        if in_block:
            if ch == "*" and nxt == "/":
                in_block = False
                i += 2
                continue
            i += 1
            continue
        if in_string:
            current.append(ch)
            if ch == "'" and nxt == "'":
                current.append(nxt)
                i += 2
                continue
            if ch == "'":
                in_string = False
            i += 1
            continue
        if ch == "-" and nxt == "-":
            in_line = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block = True
            i += 2
            continue
        if ch == "'":
            in_string = True
            current.append(ch)
            i += 1
            continue
        if ch == ";":
            statements.append("".join(current))
            current = []
            i += 1
            continue
        current.append(ch)
        i += 1
    statements.append("".join(current))

    for statement in statements:
        words = statement.split()
        if not words:
            continue
        first = words[0].upper()
        if first == "BEGIN":
            rest = [word.upper() for word in words[1:]]
            if not rest or (len(rest) == 1 and rest[0] in begin_modes):
                return statement.strip()
        if first in forbidden:
            return statement.strip()
        if first == "PRAGMA" and "writable_schema" in statement.lower():
            return statement.strip()
    return None


def self_test() -> None:
    cases = {
        "BEGIN;": True,
        "BEGIN IMMEDIATE;": True,
        "COMMIT;": True,
        "ROLLBACK;": True,
        "VACUUM;": True,
        "ATTACH DATABASE other AS o;": True,
        "PRAGMA writable_schema = ON;": True,
        "CREATE TRIGGER tr AFTER UPDATE ON t\nBEGIN\n    DELETE FROM t;\nEND;": False,
        "CREATE FUNCTION f() RETURNS void AS $$\nBEGIN\n    DELETE FROM t;\nEND;\n$$;": False,
        "CREATE TABLE t (id INTEGER);": False,
    }
    failed = False
    for sql, bad in cases.items():
        found = scan(sql) is not None
        if found != bad:
            print(f"self-test failed for {sql!r}: flagged {found}, want {bad}", file=sys.stderr)
            failed = True
    if failed:
        sys.exit(2)


def main() -> None:
    self_test()
    violations = 0
    for directory in dirs:
        _dir, _sub, names = next(os.walk(directory))
        for name in sorted(names):
            if not name.endswith(".sql"):
                continue
            path = os.path.join(directory, name)
            rel = path[len(root) + 1 :].replace(os.sep, "/")
            sql = open(path, encoding="utf-8").read()
            found = scan(sql)
            if found is None:
                continue
            if "writable_schema" in found.lower() and rel in allowed_pragma:
                continue
            print(f"{rel}: a migration must stay inside one transaction: {found}")
            violations += 1
    if violations:
        print(
            f"\n{violations} migration(s) commit on their own. "
            "See scripts/check-migration-transactions.bash --help.",
            file=sys.stderr,
        )
        sys.exit(1)
    print("Migration transactions OK")


main()
PY
