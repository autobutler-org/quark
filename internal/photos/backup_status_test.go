package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func TestCheckBackupHashes_OfflineDriveKeptAsUnavailable(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)

	onlineHash := contentHash("online-photo")
	offlineHash := contentHash("offline-usb-photo")
	missingHash := contentHash("missing-online-photo")

	for _, row := range []struct {
		serial, rel, hash string
	}{
		{"", "photos/online.jpg", onlineHash},
		{"USB-FAMILY", "photos/usb.jpg", offlineHash},
		{"", "photos/missing.jpg", missingHash},
	} {
		if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			DeviceSerial: row.serial,
			RelPath:      row.rel,
			ContentHash:  sql.NullString{String: row.hash, Valid: true},
		}); err != nil {
			t.Fatal(err)
		}
	}

	internalFS := vfstest.NewMemVFS("files")
	if err := internalFS.Write(ctx, "photos/online.jpg", bytes.NewReader([]byte("ok")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, internalFS); err != nil {
		t.Fatal(err)
	}

	res, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:     ctx,
		Queries: database.Queries,
		Hashes:  []string{onlineHash, offlineHash, missingHash},
		Access:  systemAccess(t),
		Stat:    photos.StatIn(ctx, reg),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(res.Known, []string{onlineHash}) {
		t.Errorf("Known = %v, want [%s]", res.Known, onlineHash)
	}
	if !reflect.DeepEqual(res.Unavailable, []string{offlineHash}) {
		t.Errorf("Unavailable = %v, want [%s]", res.Unavailable, offlineHash)
	}
	if !res.IndexComplete {
		t.Errorf("IndexComplete = false, want true")
	}

	// Missing online file was purged; offline USB row was preserved.
	goneRows, err := database.Queries.ListPhotosByContentHash(ctx, sql.NullString{String: missingHash, Valid: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(goneRows) != 0 {
		t.Errorf("missing online file kept %d hash row(s), want 0", len(goneRows))
	}
	usbRows, err := database.Queries.ListPhotosByContentHash(ctx, sql.NullString{String: offlineHash, Valid: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(usbRows) != 1 {
		t.Fatalf("offline USB drive lost its hash row: got %d, want 1", len(usbRows))
	}

	// Plugging the USB drive back in immediately moves offlineHash to Known.
	usbFS := vfstest.NewMemVFS(vfs.FilesNamespace("USB-FAMILY"))
	if err := usbFS.Write(ctx, "photos/usb.jpg", bytes.NewReader([]byte("usb")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("USB-FAMILY")}, usbFS); err != nil {
		t.Fatal(err)
	}
	reconnected, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:     ctx,
		Queries: database.Queries,
		Hashes:  []string{offlineHash},
		Access:  systemAccess(t),
		Stat:    photos.StatIn(ctx, reg),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(reconnected.Known, []string{offlineHash}) || len(reconnected.Unavailable) != 0 {
		t.Errorf("reconnected = %+v, want known=[%s] unavailable=[]", reconnected, offlineHash)
	}
}

func TestCheckBackupHashes_DetectsOutOfBandOverwriteAndHonorsOriginalHash(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	fsys := vfstest.NewMemVFS("files")
	reg := vfs.NewRegistry()
	if err := reg.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}

	// 1. Out-of-band size overwrite invalidates the cached hash.
	tamperedHash := contentHash("original-bytes")
	if err := fsys.Write(ctx, "photos/tampered.jpg", bytes.NewReader([]byte("original-bytes")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     database.Queries,
		FS:          fsys,
		RelPath:     "photos/tampered.jpg",
		ContentHash: tamperedHash,
	}); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, "photos/tampered.jpg", bytes.NewReader([]byte("overwritten-with-different-length")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}

	res, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:     ctx,
		Queries: database.Queries,
		Hashes:  []string{tamperedHash},
		Access:  systemAccess(t),
		Stat:    photos.StatIn(ctx, reg),
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Known) != 0 {
		t.Errorf("tampered file still reported known: %v", res.Known)
	}
	if res.HashEpoch < 1 {
		t.Errorf("HashEpoch = %d, want >= 1 after StoreContentHash", res.HashEpoch)
	}

	// 2. Edited photo with original_content_hash matches only while .quark-originals/ exists.
	origHash := contentHash("phone-original")
	editedHash := contentHash("quark-edited")
	if err := fsys.Write(ctx, "photos/edited.jpg", bytes.NewReader([]byte("quark-edited")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, photos.OriginalPath("photos/edited.jpg"), bytes.NewReader([]byte("phone-original")), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	info, err := fsys.Stat(ctx, "photos/edited.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		RelPath:             "photos/edited.jpg",
		ContentHash:         sql.NullString{String: editedHash, Valid: true},
		OriginalContentHash: sql.NullString{String: origHash, Valid: true},
		FileSize:            sql.NullInt64{Int64: info.Size, Valid: true},
		FileMtime:           sql.NullTime{Time: info.ModTime.UTC(), Valid: true},
	}); err != nil {
		t.Fatal(err)
	}

	withOrig, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:     ctx,
		Queries: database.Queries,
		Hashes:  []string{origHash, editedHash},
		Access:  systemAccess(t),
		Stat:    photos.StatIn(ctx, reg),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(withOrig.Known, []string{origHash, editedHash}) {
		t.Errorf("with .quark-originals known = %v, want [%s %s]", withOrig.Known, origHash, editedHash)
	}

	// Remove the kept original: editedHash still matches, origHash does not.
	if err := fsys.Delete(ctx, photos.OriginalPath("photos/edited.jpg"), vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	withoutOrig, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:     ctx,
		Queries: database.Queries,
		Hashes:  []string{origHash, editedHash},
		Access:  systemAccess(t),
		Stat:    photos.StatIn(ctx, reg),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(withoutOrig.Known, []string{editedHash}) {
		t.Errorf("without .quark-originals known = %v, want [%s]", withoutOrig.Known, editedHash)
	}
}

func TestCheckBackupHashes_ReportsIndexCompleteFromControl(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	ctrl := photos.NewIndexControl()

	if _, err := photos.PauseIndex(photos.PauseIndexParams{Control: ctrl}); err != nil {
		t.Fatal(err)
	}
	pausedRes, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:        ctx,
		Queries:    database.Queries,
		Access:     systemAccess(t),
		PhotoIndex: ctrl,
	})
	if err != nil {
		t.Fatal(err)
	}
	if pausedRes.IndexComplete {
		t.Errorf("IndexComplete = true while paused, want false")
	}

	if _, err := photos.ResumeIndex(photos.ResumeIndexParams{Control: ctrl}); err != nil {
		t.Fatal(err)
	}
	idleRes, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx:        ctx,
		Queries:    database.Queries,
		Access:     systemAccess(t),
		PhotoIndex: ctrl,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !idleRes.IndexComplete {
		t.Errorf("IndexComplete = false when idle, want true")
	}
}

func TestKnownHashesEndpoint_AdditiveFieldsAndBoundedBody(t *testing.T) {
	h := newPhotoHarness(t)
	sharedHash := hashOf("shared-photo")
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         context.Background(),
		Queries:     h.database.Queries,
		RelPath:     "shared/a.jpg",
		ContentHash: sharedHash,
	}); err != nil {
		t.Fatal(err)
	}
	offlineHash := hashOf("usb-photo")
	if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
		DeviceSerial: "USB-UNPLUGGED",
		RelPath:      "shared/usb.jpg",
		ContentHash:  sql.NullString{String: offlineHash, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}

	body, err := json.Marshal(map[string]any{"hashes": []string{sharedHash, offlineHash}})
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v0/photos/known-hashes", string(body))
	if w.Code != http.StatusOK {
		t.Fatalf("known-hashes = %d: %s", w.Code, w.Body.String())
	}
	var decoded struct {
		Known         []string `json:"known"`
		Unavailable   []string `json:"unavailable"`
		IndexComplete bool     `json:"indexComplete"`
		HashEpoch     int64    `json:"hashEpoch"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	if !reflect.DeepEqual(decoded.Known, []string{sharedHash}) {
		t.Errorf("known = %v, want [%s]", decoded.Known, sharedHash)
	}
	if !reflect.DeepEqual(decoded.Unavailable, []string{offlineHash}) {
		t.Errorf("unavailable = %v, want [%s]", decoded.Unavailable, offlineHash)
	}
	if !decoded.IndexComplete {
		t.Errorf("indexComplete = false, want true")
	}
	if decoded.HashEpoch < 1 {
		t.Errorf("hashEpoch = %d, want >= 1", decoded.HashEpoch)
	}

	// Oversized JSON body is rejected with 413 before buffering arbitrarily.
	huge := `{"hashes":["` + strings.Repeat("a", int(photos.MaxKnownHashesBodyBytes)+1024) + `"]}`
	over := h.do(http.MethodPost, "/api/v0/photos/known-hashes", huge)
	if over.Code != http.StatusRequestEntityTooLarge {
		t.Errorf("oversized body = %d, want %d: %s", over.Code, http.StatusRequestEntityTooLarge, over.Body.String())
	}
}

func TestBackupDevicesEndpoint_PerPhoneStatusAndRemoteDeletion(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")

	// Record two uploaded photos from the phone first.
	if got := h.recordUploads(t, "shared/a.jpg", "shared/sub/b.jpg"); got != 2 {
		t.Fatalf("recorded = %d, want 2", got)
	}

	// Phone publishes its reconciled status snapshot.
	reportBody := `{
		"platform": "ios",
		"label": "Mom's iPhone",
		"backupEnabled": true,
		"targetSerial": "USB-FAMILY",
		"lastFinishedAt": "2026-12-24T01:00:00Z",
		"library": {
			"access": "full",
			"count": 4250,
			"safeCount": 4212,
			"pendingCount": 38,
			"failedCount": 0,
			"waitingICloudCount": 0,
			"removedOnQuarkCount": 0,
			"newestAt": "2026-12-24T01:30:00Z",
			"newestSafeAt": "2026-12-24T00:55:00Z"
		}
	}`
	if w := h.do(http.MethodPut, "/api/v0/photos/backup-devices/"+phone, reportBody); w.Code != http.StatusNoContent {
		t.Fatalf("PUT status = %d: %s", w.Code, w.Body.String())
	}

	// Delete one uploaded photo row on the Quark after the phone's report.
	if err := h.database.Queries.DeletePhotoBackupUploadsUnder(context.Background(), db.DeletePhotoBackupUploadsUnderParams{
		DeviceSerial: "",
		RelPath:      "shared/sub/b.jpg",
	}); err != nil {
		t.Fatal(err)
	}

	w := h.do(http.MethodGet, "/api/v0/photos/backup-devices", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET backup-devices = %d: %s", w.Code, w.Body.String())
	}
	var resp struct {
		Library *photos.BackupLibrarySummary `json:"library"`
		Devices []struct {
			ID                 string     `json:"id"`
			Label              string     `json:"label"`
			Platform           string     `json:"platform"`
			BackupEnabled      bool       `json:"backupEnabled"`
			TargetSerial       string     `json:"targetSerial"`
			TargetDriveOnline  bool       `json:"targetDriveOnline"`
			PhotoCount         int64      `json:"photoCount"`
			DeletedSinceReport int64      `json:"deletedSinceReport"`
			LastFinishedAt     *time.Time `json:"lastFinishedAt"`
			Library            *struct {
				Access              string     `json:"access"`
				Count               int64      `json:"count"`
				SafeCount           *int64     `json:"safeCount"`
				PendingCount        *int64     `json:"pendingCount"`
				FailedCount         *int64     `json:"failedCount"`
				WaitingICloudCount  *int64     `json:"waitingICloudCount"`
				RemovedOnQuarkCount *int64     `json:"removedOnQuarkCount"`
				NewestSafeAt        *time.Time `json:"newestSafeAt"`
			} `json:"library"`
		} `json:"devices"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	if resp.Library == nil || !resp.Library.IndexComplete || !reflect.DeepEqual(resp.Library.OfflineDrives, []string{"USB-FAMILY"}) {
		t.Errorf("library summary = %+v, want indexComplete=true offlineDrives=[USB-FAMILY]", resp.Library)
	}
	if len(resp.Devices) != 1 {
		t.Fatalf("devices = %+v, want 1", resp.Devices)
	}
	d := resp.Devices[0]
	if d.Label != "Mom's iPhone" || !d.BackupEnabled || d.TargetSerial != "USB-FAMILY" || d.TargetDriveOnline {
		t.Errorf("device metadata = %+v", d)
	}
	if d.PhotoCount != 1 || d.DeletedSinceReport != 1 {
		t.Errorf("photoCount=%d deletedSinceReport=%d, want 1 and 1", d.PhotoCount, d.DeletedSinceReport)
	}
	if d.Library == nil || d.Library.Access != "full" ||
		d.Library.SafeCount == nil || *d.Library.SafeCount != 4212 ||
		d.Library.PendingCount == nil || *d.Library.PendingCount != 38 {
		t.Errorf("device library = %+v, want full/4212/38", d.Library)
	}

	// Reject invalid access, negative safeCount, and oversized body.
	for name, tc := range map[string]struct {
		body string
		code int
	}{
		"bad access":     {`{"platform":"ios","library":{"access":"partial","count":1}}`, http.StatusBadRequest},
		"negative safe":  {`{"platform":"ios","library":{"count":1,"safeCount":-1}}`, http.StatusBadRequest},
		"oversized body": {`{"platform":"ios","label":"` + strings.Repeat("x", int(photos.MaxBackupDeviceBodyBytes)+1024) + `"}`, http.StatusRequestEntityTooLarge},
	} {
		t.Run(name, func(t *testing.T) {
			if got := h.do(http.MethodPut, "/api/v0/photos/backup-devices/"+phone, tc.body).Code; got != tc.code {
				t.Errorf("PUT %s = %d, want %d", name, got, tc.code)
			}
		})
	}

	// Keep unused import check happy on os/filepath by verifying disk file exists.
	if _, err := os.Stat(filepath.Join(h.filesDir, "shared", "a.jpg")); err != nil {
		t.Fatal(err)
	}
}
