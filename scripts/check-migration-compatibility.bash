#!/usr/bin/env bash

# Fails when a new .up.sql migration contains a destructive schema change
# (DROP TABLE, DROP COLUMN, RENAME COLUMN, or RENAME TO) without an explicit
# `-- compatible-with-previous-release: <reason>` comment.
#
# During a rolling upgrade (#2970), release N serves against the schema migrated
# by release N+1. Follow expand-contract: add the new table/column in one
# release, backfill and switch reads/writes, then remove or rename the old
# object in a later release with the compatibility comment explaining why the
# previous release no longer references it.

set -euo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
	cat <<'USAGE'
Usage: scripts/check-migration-compatibility.bash [BASE_REF]

Checks newly added .up.sql migrations under internal/db/migrations/ against
BASE_REF (default: $MIGRATION_BASE_REF, then origin/main).

Fails if any new .up.sql file contains DROP TABLE, DROP COLUMN, RENAME COLUMN,
or RENAME TO unless the file carries a comment of the form:

  -- compatible-with-previous-release: <reason>

Historical migrations already present on BASE_REF are skipped. Untracked files
count so a local run catches an incompatible migration before commit.
USAGE
	exit 0
fi

BASE_REF="${1:-${MIGRATION_BASE_REF:-origin/main}}"
MIGRATIONS_DIR="internal/db/migrations"
LEGACY_POSTGRES_DIR="internal/db/migrations_postgres"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

if ! git rev-parse --verify --quiet "${BASE_REF}^{commit}" >/dev/null; then
	echo "error: base ref '${BASE_REF}' does not resolve to a commit."
	echo "  Fetch it (git fetch origin main) or pass another ref as the first argument."
	exit 1
fi

BASE_MIGRATIONS_DIR="${MIGRATIONS_DIR}"
if [[ -n "$(git ls-tree -r --name-only "${BASE_REF}" -- "${LEGACY_POSTGRES_DIR}")" ]]; then
	BASE_MIGRATIONS_DIR="${LEGACY_POSTGRES_DIR}"
fi

declare -A base_names=()
while IFS= read -r path; do
	[[ -n "${path}" ]] || continue
	base_names["$(basename "${path}")"]=1
done < <(git ls-tree -r --name-only "${BASE_REF}" -- "${BASE_MIGRATIONS_DIR}")

added=()
while IFS= read -r path; do
	[[ -n "${path}" && -e "${path}" ]] || continue
	name="$(basename "${path}")"
	[[ "${name}" == *.up.sql ]] || continue
	if [[ -z "${base_names[${name}]:-}" ]]; then
		added+=("${path}")
	fi
done < <(git ls-files --cached --others --exclude-standard -- "${MIGRATIONS_DIR}" | sort)

python3 - ${added[@]+"${added[@]}"} <<'PY'
import re
import sys

OVERRIDE_RE = re.compile(r"(?m)^[ \t]*--[ \t]*compatible-with-previous-release:[ \t]*\S+")
DESTRUCTIVE_PATTERNS = [
    ("DROP TABLE", re.compile(r"\bDROP\s+TABLE\b", re.IGNORECASE)),
    ("DROP COLUMN", re.compile(r"\bDROP\s+COLUMN\b", re.IGNORECASE)),
    ("RENAME COLUMN", re.compile(r"\bRENAME\s+COLUMN\b", re.IGNORECASE)),
    ("RENAME TO", re.compile(r"\bRENAME\s+TO\b", re.IGNORECASE)),
]


def strip_sql_non_code(sql: str) -> str:
    """Remove comments, string literals, and dollar-quoted blocks."""
    out = []
    i = 0
    n = len(sql)
    while i < n:
        ch = sql[i]
        nxt = sql[i + 1] if i + 1 < n else ""
        # Line comment
        if ch == "-" and nxt == "-":
            i += 2
            while i < n and sql[i] != "\n":
                i += 1
            out.append(" ")
            continue
        # Block comment
        if ch == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (sql[i] == "*" and sql[i + 1] == "/"):
                i += 1
            i = i + 2 if i + 1 < n else n
            out.append(" ")
            continue
        # Single-quoted string literal
        if ch == "'":
            i += 1
            while i < n:
                if sql[i] == "'" and i + 1 < n and sql[i + 1] == "'":
                    i += 2
                    continue
                if sql[i] == "'":
                    i += 1
                    break
                i += 1
            out.append(" ")
            continue
        # Dollar-quoted body ($tag$...$tag$)
        if ch == "$":
            j = i + 1
            while j < n and (
                sql[j] == "_"
                or "A" <= sql[j] <= "Z"
                or "a" <= sql[j] <= "z"
                or "0" <= sql[j] <= "9"
            ):
                j += 1
            if j < n and sql[j] == "$":
                tag = sql[i : j + 1]
                end = sql.find(tag, j + 1)
                if end != -1:
                    i = end + len(tag)
                    out.append(" ")
                    continue
        out.append(ch)
        i += 1
    return "".join(out)


def find_destructive(sql: str) -> list[str]:
    """Return destructive clauses found in sql, or empty list when safe or documented."""
    if OVERRIDE_RE.search(sql):
        return []
    code = strip_sql_non_code(sql)
    hits = []
    for label, pattern in DESTRUCTIVE_PATTERNS:
        if pattern.search(code):
            hits.append(label)
    return hits


def self_test() -> None:
    cases = {
        "ALTER TABLE users ADD COLUMN nickname TEXT;": [],
        "DROP TABLE legacy_items;": ["DROP TABLE"],
        "DROP TABLE IF EXISTS legacy_items;": ["DROP TABLE"],
        "ALTER TABLE users DROP COLUMN old_col;": ["DROP COLUMN"],
        "ALTER TABLE users RENAME COLUMN a TO b;": ["RENAME COLUMN"],
        "ALTER TABLE old_name RENAME TO new_name;": ["RENAME TO"],
        "-- DROP TABLE legacy_items;\nALTER TABLE users ADD COLUMN x TEXT;": [],
        "/* DROP COLUMN old */ SELECT 1;": [],
        "INSERT INTO notes VALUES ('DROP TABLE foo');": [],
        "-- compatible-with-previous-release: old_col unused since v0.70\nALTER TABLE users DROP COLUMN old_col;": [],
        "-- compatible-with-previous-release:   \nDROP TABLE legacy_items;": ["DROP TABLE"],
    }
    failed = False
    for sql, want in cases.items():
        got = find_destructive(sql)
        if got != want:
            print(f"self-test failed for {sql!r}: got {got}, want {want}", file=sys.stderr)
            failed = True
    if failed:
        sys.exit(2)


def main() -> None:
    self_test()
    files = sys.argv[1:]
    violations = 0
    for path in files:
        with open(path, encoding="utf-8") as fh:
            sql = fh.read()
        hits = find_destructive(sql)
        if not hits:
            continue
        joined = ", ".join(hits)
        print(
            f"{path}: destructive schema change ({joined}) breaks rolling upgrades from the previous release; "
            "use expand-contract or add `-- compatible-with-previous-release: <reason>`"
        )
        violations += 1
    if violations:
        print(
            f"\n{violations} incompatible migration(s). See scripts/check-migration-compatibility.bash --help.",
            file=sys.stderr,
        )
        sys.exit(1)
    print("Migration compatibility OK")


main()
PY
