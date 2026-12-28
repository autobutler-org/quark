package db_test

import (
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// A batch of hashes is looked up through both hash indexes rather than by
// reading the whole table, and finds a photo by its current hash as well as one
// by its hash from before an edit (#5805).
func TestListPhotosByContentHashes(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	database := dbtest.NewDB(t)

	// Large enough that PostgreSQL prefers the indexes. Every tenth photo was
	// edited, so its original hash is n and its current one 1000000 + n.
	// cspell:ignore lpad
	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO photo_hashes (device_serial, rel_path, content_hash, original_content_hash)
		SELECT
			'',
			n || '.jpg',
			lpad(CAST(CASE WHEN n % 10 = 0 THEN 1000000 + n ELSE n END AS TEXT), 64, '0'),
			CASE WHEN n % 10 = 0 THEN lpad(CAST(n AS TEXT), 64, '0') END
		FROM generate_series(1, 50000) AS n`); err != nil {
		t.Fatalf("seed photo_hashes: %v", err)
	}
	if _, err := database.Db.ExecContext(ctx, `ANALYZE photo_hashes`); err != nil {
		t.Fatalf("analyze: %v", err)
	}

	hash := func(n int) string { return fmt.Sprintf("%064d", n) }
	// 7 is a current hash, 20 one from before an edit, and 9000000 unknown.
	hashes := db.MarshalStringList([]string{hash(20), hash(7), hash(9000000)})

	photos, err := database.Queries.ListPhotosByContentHashes(ctx, hashes)
	if err != nil {
		t.Fatal(err)
	}
	var paths []string
	for _, photo := range photos {
		paths = append(paths, photo.RelPath)
	}
	if want := []string{"7.jpg", "20.jpg"}; !slices.Equal(paths, want) {
		t.Errorf("found %q, want %q", paths, want)
	}

	rows, err := database.Db.QueryContext(ctx, "EXPLAIN "+db.ListPhotosByContentHashesSQL, hashes)
	if err != nil {
		t.Fatalf("explain: %v", err)
	}
	defer rows.Close()
	var plan strings.Builder
	for rows.Next() {
		var line string
		if err := rows.Scan(&line); err != nil {
			t.Fatal(err)
		}
		plan.WriteString(line + "\n")
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	for _, index := range []string{"idx_photo_hashes_content_hash", "idx_photo_hashes_original_content_hash"} {
		if !strings.Contains(plan.String(), index) {
			t.Errorf("the plan does not use %s:\n%s", index, plan.String())
		}
	}
}
