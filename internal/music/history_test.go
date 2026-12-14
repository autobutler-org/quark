package music_test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// userOnUSB creates an account granted read on paths on usbSerial and returns
// both its user ID and loaded Access.
func userOnUSB(t *testing.T, database *db.DatabaseSqlc, username string, paths ...string) (int64, accessutil.Access) {
	t.Helper()
	ctx := context.Background()
	mountPoint := t.TempDir()
	if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}
	user := testkit.CreateUser(t, database, username)
	for _, p := range paths {
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			DeviceSerial: usbSerial,
			RelPath:      p,
			UserID:       sql.NullInt64{Int64: user.ID, Valid: true},
			Level:        accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Principal: accessutil.Principal{UserID: user.ID},
		Storage:   storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: usbSerial}),
	})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID, loaded.Access
}

func historyTitles(entries []music.HistoryEntry) []string {
	out := make([]string, 0, len(entries))
	for _, e := range entries {
		out = append(out, e.Track.Title)
	}
	return out
}

func TestRecordPlayAndListHistory_SortsAndCounts(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	userID, access := userOnUSB(t, database, "listener", "shared")

	t0 := time.Date(2026, 5, 1, 10, 0, 0, 0, time.UTC)
	record := func(rel string, at time.Time) {
		t.Helper()
		if err := music.RecordPlay(music.RecordPlayParams{
			Ctx:      ctx,
			DB:       database.Db,
			UserID:   userID,
			Serial:   usbSerial,
			RelPath:  rel,
			PlayedAt: at,
		}); err != nil {
			t.Fatalf("RecordPlay(%q): %v", rel, err)
		}
	}

	// Play Alpha twice (earlier), Beta three times (oldest last play), Gamma once (most recent).
	record("shared/mixed/1.flac", t0.Add(time.Minute))
	record("shared/mixed/1.flac", t0.Add(3*time.Minute))
	record("shared/mixed/2.flac", t0)
	record("shared/mixed/2.flac", t0.Add(time.Minute))
	record("shared/mixed/2.flac", t0.Add(2*time.Minute))
	// Out-of-order older timestamp must not move lastPlayedAt backwards.
	record("shared/solo/1.flac", t0.Add(5*time.Minute))
	record("shared/solo/1.flac", t0.Add(time.Minute))

	recent, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		UserID: userID,
		Sort:   music.HistorySortRecent,
	})
	if err != nil {
		t.Fatal(err)
	}
	// Gamma (count 2, t0+5m), Alpha (count 2, t0+3m), Beta (count 3, t0+2m)
	if got, want := historyTitles(recent.Tracks), []string{"Gamma", "Alpha", "Beta"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("recent titles = %v, want %v", got, want)
	}
	if !recent.Tracks[0].LastPlayedAt.Equal(t0.Add(5 * time.Minute)) {
		t.Errorf("Gamma lastPlayedAt = %v, want %v", recent.Tracks[0].LastPlayedAt, t0.Add(5*time.Minute))
	}

	most, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		UserID: userID,
		Sort:   music.HistorySortMost,
	})
	if err != nil {
		t.Fatal(err)
	}
	// Beta (3), Gamma (2, t0+5m), Alpha (2, t0+3m) — tie broken by recency.
	if got, want := historyTitles(most.Tracks), []string{"Beta", "Gamma", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("most titles = %v, want %v", got, want)
	}
	wantCounts := []int64{3, 2, 2}
	gotCounts := []int64{most.Tracks[0].PlayCount, most.Tracks[1].PlayCount, most.Tracks[2].PlayCount}
	if !reflect.DeepEqual(gotCounts, wantCounts) {
		t.Errorf("most counts = %v, want %v", gotCounts, wantCounts)
	}

	// Empty sort defaults to recent; limit caps result length.
	defaultRecent, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		Limit:  2,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(defaultRecent.Tracks), []string{"Gamma", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("limited recent = %v, want %v", got, want)
	}

	if _, err := music.ListHistory(music.ListHistoryParams{
		Ctx:    ctx,
		DB:     database.Db,
		Access: access,
		Sort:   "bogus",
	}); !errors.Is(err, music.ErrInvalidHistorySort) {
		t.Errorf("bogus sort err = %v, want ErrInvalidHistorySort", err)
	}

	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  userID,
		RelPath: "/",
	}); !errors.Is(err, music.ErrInvalidPlay) {
		t.Errorf("empty canonical path err = %v, want ErrInvalidPlay", err)
	}
}

func TestRecordPlayAndListHistory_PerUserAndAccessFiltered(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	aliceID, aliceAccess := userOnUSB(t, database, "alice", "shared", "private")
	bobID, bobAccess := userOnUSB(t, database, "bob", "shared")

	t0 := time.Date(2026, 5, 1, 12, 0, 0, 0, time.UTC)
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: aliceID, Serial: usbSerial, RelPath: "shared/mixed/1.flac", PlayedAt: t0,
	}); err != nil {
		t.Fatal(err)
	}
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: aliceID, Serial: usbSerial, RelPath: "private/secret/1.flac", PlayedAt: t0.Add(time.Minute),
	}); err != nil {
		t.Fatal(err)
	}
	// Bob previously played a private track before his access was revoked.
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: bobID, Serial: usbSerial, RelPath: "private/secret/1.flac", PlayedAt: t0.Add(2 * time.Minute),
	}); err != nil {
		t.Fatal(err)
	}

	bobHistory, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: bobAccess, UserID: bobID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(bobHistory.Tracks) != 0 {
		t.Errorf("bob sees %+v, want empty (alice's shared play is isolated and private track is unreadable)", bobHistory.Tracks)
	}

	aliceHistory, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: aliceAccess, UserID: aliceID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(aliceHistory.Tracks), []string{"Epsilon", "Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("alice titles = %v, want %v", got, want)
	}

	// Deleting a track from the music_tracks index omits it from history.
	if err := music.DeletePath(music.DeletePathParams{
		Ctx: ctx, DB: database.Db, Serial: usbSerial, RelPath: "private/secret/1.flac",
	}); err != nil {
		t.Fatal(err)
	}
	afterDelete, err := music.ListHistory(music.ListHistoryParams{
		Ctx: ctx, DB: database.Db, Access: aliceAccess, UserID: aliceID,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := historyTitles(afterDelete.Tracks), []string{"Alpha"}; !reflect.DeepEqual(got, want) {
		t.Errorf("alice titles after delete = %v, want %v", got, want)
	}
}
