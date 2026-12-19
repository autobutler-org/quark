package movetopostgres

import (
	"bytes"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

func TestPrintSummary_ReportsChecksumsRebuiltAndLegacySkippedTables(t *testing.T) {
	var out bytes.Buffer
	printSummary(&out, db.MoveToPostgresResult{
		Tables: []db.MovedTable{
			{Table: "users", Rows: 2, Checksum: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"},
			{Table: "file_content", Rows: 0, Rebuilt: true},
			{Table: "music_tracks", Rows: 0, Skipped: true},
			{Table: "user_app_grants", Rows: 18, Backfilled: true},
			{Table: "sessions", Rows: 3, Checksum: "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"},
			{Table: "photo_hashes", Rows: 4, Checksum: "0011223344556677001122334455667700112233445566770011223344556677", Upgraded: []string{"061_photo_location"}},
		},
		Elapsed: 1500 * time.Millisecond,
	})
	got := out.String()
	for _, want := range []string{
		"sha256:0123456789ab",
		"sha256:fedcba987654",
		"[rebuilt on startup]",
		"[not in legacy SQLite]",
		"Moved 9 rows in 3 tables in 1.5s; every copied table matches its row count and SHA-256 checksum in SQLite.",
		"file_content was left empty, not copied: the server rebuilds it from the files when it starts.",
		"music_tracks did not exist in the legacy SQLite database and used PostgreSQL defaults.",
		"18  [filled as on an upgrade]",
		"user_app_grants did not exist in the legacy SQLite database and was filled from its other tables, " +
			"as its migration fills it on an upgrade.",
		"sha256:001122334455  [then updated by 061_photo_location]",
		"photo_hashes was copied and verified, then updated by 061_photo_location as on an upgrade, " +
			"because the legacy SQLite database is older.",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("summary is missing %q:\n%s", want, got)
		}
	}
}
