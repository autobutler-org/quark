package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image/color"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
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

	reg, internalFS := testkit.NewMemRegistry(t)
	if err := internalFS.Write(ctx, "photos/online.jpg", bytes.NewReader([]byte("ok")), vfs.WriteOptions{}); err != nil {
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
	reg, fsys := testkit.NewMemRegistry(t)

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
	w := h.do(http.MethodPost, "/api/v1/photos/known-hashes", string(body))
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
	over := h.do(http.MethodPost, "/api/v1/photos/known-hashes", huge)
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
	if w := h.do(http.MethodPut, "/api/v1/photos/backup-devices/"+phone, reportBody); w.Code != http.StatusNoContent {
		t.Fatalf("PUT status = %d: %s", w.Code, w.Body.String())
	}

	// Delete one uploaded photo row on the Quark after the phone's report.
	if err := h.database.Queries.DeletePhotoBackupUploadsUnder(context.Background(), db.DeletePhotoBackupUploadsUnderParams{
		DeviceSerial: "",
		RelPath:      "shared/sub/b.jpg",
	}); err != nil {
		t.Fatal(err)
	}

	w := h.do(http.MethodGet, "/api/v1/photos/backup-devices", "")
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
			if got := h.do(http.MethodPut, "/api/v1/photos/backup-devices/"+phone, tc.body).Code; got != tc.code {
				t.Errorf("PUT %s = %d, want %d", name, got, tc.code)
			}
		})
	}

	// Keep unused import check happy on os/filepath by verifying disk file exists.
	if _, err := os.Stat(filepath.Join(h.filesDir, "shared", "a.jpg")); err != nil {
		t.Fatal(err)
	}
}

func sha256Bytes(b []byte) string {
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}

func (h photoHarness) checkKnownHashes(t *testing.T, hashes ...string) struct {
	Known         []string `json:"known"`
	Unavailable   []string `json:"unavailable"`
	IndexComplete bool     `json:"indexComplete"`
	HashEpoch     int64    `json:"hashEpoch"`
} {
	t.Helper()
	body, err := json.Marshal(map[string]any{"hashes": append([]string{}, hashes...)})
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v1/photos/known-hashes", string(body))
	if w.Code != http.StatusOK {
		t.Fatalf("known-hashes = %d: %s", w.Code, w.Body.String())
	}
	var out struct {
		Known         []string `json:"known"`
		Unavailable   []string `json:"unavailable"`
		IndexComplete bool     `json:"indexComplete"`
		HashEpoch     int64    `json:"hashEpoch"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode known-hashes %s: %v", w.Body.String(), err)
	}
	return out
}

func TestBackupStatus_EditAndRevertPreserveOriginalHashAndBumpEpoch(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		t.Fatal(err)
	}

	origHash := h.fileSHA(t, "shared/a.jpg")
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     h.database.Queries,
		FS:          fsys,
		RelPath:     "shared/a.jpg",
		ContentHash: origHash,
	}); err != nil {
		t.Fatal(err)
	}
	before := h.checkKnownHashes(t, origHash)
	if !reflect.DeepEqual(before.Known, []string{origHash}) {
		t.Fatalf("before edit known = %v, want [%s]", before.Known, origHash)
	}

	// First replace edit: preserves original_content_hash, updates content_hash, bumps epoch.
	edit1Bytes := testkit.SolidJPEG(t, 8, 8, color.RGBA{R: 220, G: 40, B: 40, A: 255})
	edit1Hash := sha256Bytes(edit1Bytes)
	if w, _ := h.saveEdit("shared/a.jpg", "replace", "", edit1Bytes); w.Code != http.StatusOK {
		t.Fatalf("first edit = %d: %s", w.Code, w.Body.String())
	}
	after1 := h.checkKnownHashes(t, origHash, edit1Hash)
	if !reflect.DeepEqual(after1.Known, []string{origHash, edit1Hash}) {
		t.Errorf("after edit 1 known = %v, want [%s %s]", after1.Known, origHash, edit1Hash)
	}
	if after1.HashEpoch <= before.HashEpoch {
		t.Errorf("epoch after edit 1 = %d, want > %d", after1.HashEpoch, before.HashEpoch)
	}

	// Second replace edit: keeps the FIRST original_content_hash intact.
	edit2Bytes := testkit.SolidJPEG(t, 8, 8, color.RGBA{R: 40, G: 200, B: 60, A: 255})
	edit2Hash := sha256Bytes(edit2Bytes)
	if w, _ := h.saveEdit("shared/a.jpg", "replace", "", edit2Bytes); w.Code != http.StatusOK {
		t.Fatalf("second edit = %d: %s", w.Code, w.Body.String())
	}
	after2 := h.checkKnownHashes(t, origHash, edit1Hash, edit2Hash)
	if !reflect.DeepEqual(after2.Known, []string{origHash, edit2Hash}) {
		t.Errorf("after edit 2 known = %v, want [%s %s]", after2.Known, origHash, edit2Hash)
	}
	if after2.HashEpoch <= after1.HashEpoch {
		t.Errorf("epoch after edit 2 = %d, want > %d", after2.HashEpoch, after1.HashEpoch)
	}

	// Revert edit: original stays known, edited hash is dropped, epoch bumps.
	w := h.do(http.MethodPost, "/api/v1/photos/edit/revert", `{"relPath":"shared/a.jpg"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("revert = %d: %s", w.Code, w.Body.String())
	}
	afterRevert := h.checkKnownHashes(t, origHash, edit2Hash)
	if !reflect.DeepEqual(afterRevert.Known, []string{origHash}) {
		t.Errorf("after revert known = %v, want [%s]", afterRevert.Known, origHash)
	}
	if afterRevert.HashEpoch <= after2.HashEpoch {
		t.Errorf("epoch after revert = %d, want > %d", afterRevert.HashEpoch, after2.HashEpoch)
	}
}

func TestBackupStatus_SynchronousDeleteAndRestoreReindex(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	ctx := context.Background()
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		t.Fatal(err)
	}

	origHash := h.fileSHA(t, "shared/a.jpg")
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     h.database.Queries,
		FS:          fsys,
		RelPath:     "shared/a.jpg",
		ContentHash: origHash,
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.recordUploads(t, "shared/a.jpg"); got != 1 {
		t.Fatalf("recorded = %d, want 1", got)
	}
	if w := h.do(http.MethodPut, "/api/v1/photos/backup-devices/"+phone,
		`{"platform":"ios","label":"Phone","backupEnabled":true,"library":{"access":"full","count":1,"safeCount":1,"pendingCount":0}}`,
	); w.Code != http.StatusNoContent {
		t.Fatalf("PUT report = %d: %s", w.Code, w.Body.String())
	}
	before := h.checkKnownHashes(t, origHash)

	// Trash synchronously; pass Background wg only for test cleanup of unrelated
	// async tables, while asserting hash and backup rows drop BEFORE wg.Wait().
	var bg sync.WaitGroup
	t.Cleanup(bg.Wait)
	trashed, trashErr := trash.Trash(trash.TrashParams{
		Device: trash.Device{Ctx: ctx, Registry: h.deps.VFSRegistry},
		Paths:  []string{"shared/a.jpg"},
	})
	if err := trash.FinishDelete(trash.FinishDeleteParams{
		Background: &bg,
		Database:   h.database,
		EventBus:   h.deps.EventBus,
		FilePaths:  []string{"shared/a.jpg"},
		Trashed:    trashed,
		TrashErr:   trashErr,
	}); err != nil {
		t.Fatal(err)
	}

	afterTrash := h.checkKnownHashes(t, origHash)
	if len(afterTrash.Known) != 0 {
		t.Errorf("known immediately after FinishDelete = %v, want empty", afterTrash.Known)
	}
	if afterTrash.HashEpoch <= before.HashEpoch {
		t.Errorf("epoch after delete = %d, want > %d", afterTrash.HashEpoch, before.HashEpoch)
	}
	w := h.do(http.MethodGet, "/api/v1/photos/backup-devices", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET backup-devices = %d: %s", w.Code, w.Body.String())
	}
	var devResp struct {
		Devices []struct {
			PhotoCount         int64 `json:"photoCount"`
			DeletedSinceReport int64 `json:"deletedSinceReport"`
		} `json:"devices"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &devResp); err != nil {
		t.Fatal(err)
	}
	if len(devResp.Devices) != 1 || devResp.Devices[0].PhotoCount != 0 || devResp.Devices[0].DeletedSinceReport != 1 {
		t.Errorf("after delete devices = %+v, want photoCount=0 deletedSinceReport=1", devResp.Devices)
	}

	// Restore from Trash: immediately re-indexes content_hash and bumps epoch.
	if _, err := trash.Restore(trash.RestoreParams{
		Device:   trash.Device{Ctx: ctx, Registry: h.deps.VFSRegistry},
		Items:    []vfs.TrashRef{{TrashName: trashed.Trashed[0].TrashName}},
		Database: h.database,
		EventBus: h.deps.EventBus,
	}); err != nil {
		t.Fatal(err)
	}
	afterRestore := h.checkKnownHashes(t, origHash)
	if !reflect.DeepEqual(afterRestore.Known, []string{origHash}) {
		t.Errorf("known immediately after restore = %v, want [%s]", afterRestore.Known, origHash)
	}
	if afterRestore.HashEpoch <= afterTrash.HashEpoch {
		t.Errorf("epoch after restore = %d, want > %d", afterRestore.HashEpoch, afterTrash.HashEpoch)
	}
}

func TestBackupStatus_MoveAndDuplicateMergePreserveStatus(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	ctx := context.Background()
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		t.Fatal(err)
	}

	origHash := h.fileSHA(t, "shared/a.jpg")
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     h.database.Queries,
		FS:          fsys,
		RelPath:     "shared/a.jpg",
		ContentHash: origHash,
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.recordUploads(t, "shared/a.jpg"); got != 1 {
		t.Fatalf("recorded = %d, want 1", got)
	}
	if w := h.do(http.MethodPut, "/api/v1/photos/backup-devices/"+phone,
		`{"platform":"ios","label":"Phone","backupEnabled":true,"library":{"access":"full","count":1,"safeCount":1,"pendingCount":0}}`,
	); w.Code != http.StatusNoContent {
		t.Fatalf("PUT report = %d", w.Code)
	}

	// Move file: hash and backup upload provenance both follow without rescan.
	if err := files.MoveFile(files.MoveFileParams{
		Ctx:         ctx,
		Registry:    h.deps.VFSRegistry,
		EventBus:    eventbus.New(),
		Database:    h.database,
		OldFilePath: "shared/a.jpg",
		NewFilePath: "shared/sub/renamed.jpg",
	}); err != nil {
		t.Fatal(err)
	}
	afterMove := h.checkKnownHashes(t, origHash)
	if !reflect.DeepEqual(afterMove.Known, []string{origHash}) {
		t.Errorf("known after move = %v, want [%s]", afterMove.Known, origHash)
	}

	// Create exact duplicate copy and merge renamed.jpg into dup.jpg.
	raw, err := os.ReadFile(filepath.Join(h.filesDir, "shared", "sub", "renamed.jpg"))
	if err != nil {
		t.Fatal(err)
	}
	testkit.WriteFile(t, h.filesDir, "shared/dup.jpg", raw)
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx:         ctx,
		Queries:     h.database.Queries,
		FS:          fsys,
		RelPath:     "shared/dup.jpg",
		ContentHash: origHash,
	}); err != nil {
		t.Fatal(err)
	}
	var bg sync.WaitGroup
	t.Cleanup(bg.Wait)
	if err := photos.MergeDuplicate(photos.MergeDuplicateParams{
		Ctx:        ctx,
		Background: &bg,
		Registry:   h.deps.VFSRegistry,
		EventBus:   h.deps.EventBus,
		Database:   h.database,
		KeepPath:   "shared/dup.jpg",
		DeletePath: "shared/sub/renamed.jpg",
		TrashedBy:  h.userID,
		ReadableBy: func(userID int64, serial, relPath string) (bool, error) {
			return true, nil
		},
	}); err != nil {
		t.Fatal(err)
	}

	afterMerge := h.checkKnownHashes(t, origHash)
	if !reflect.DeepEqual(afterMerge.Known, []string{origHash}) {
		t.Errorf("known after exact duplicate merge = %v, want [%s]", afterMerge.Known, origHash)
	}
	devices, err := photos.ListBackupDevices(photos.ListBackupDevicesParams{
		Ctx:      ctx,
		Queries:  h.database.Queries,
		UserID:   h.userID,
		Registry: h.deps.VFSRegistry,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(devices) != 1 || devices[0].PhotoCount != 1 || devices[0].DeletedSinceReport != 0 {
		t.Errorf("after exact duplicate merge devices = %+v, want photoCount=1 deletedSinceReport=0", devices)
	}
}

func TestBackupStatus_PerLibrarySummaryPersonalSharedLibraryAndSharedAlbum(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		t.Fatal(err)
	}

	alice := testkit.CreateUser(t, h.database, "alice")
	carol := testkit.CreateUser(t, h.database, "carol")

	// Set up household group "Family" with shared library for Alice and Bob.
	group, err := h.database.Queries.CreateGroup(ctx, "Family")
	if err != nil {
		t.Fatal(err)
	}
	if err := settingsutil.NewStore(h.database.Queries).SetSharedLibraryGroup(group.ID); err != nil {
		t.Fatal(err)
	}

	// Write and index photos across personal, shared library, and Bob's album.
	for _, rel := range []string{
		"alice/p1.jpg",
		"alice/p2.jpg",
		"groups/Family/Shared library/s1.jpg",
		"bob/vac1.jpg",
		"bob/secret.jpg",
	} {
		h.writeJPEG(t, rel)
		if err := photos.StoreContentHash(photos.StoreContentHashParams{
			Ctx:         ctx,
			Queries:     h.database.Queries,
			FS:          fsys,
			RelPath:     rel,
			ContentHash: h.fileSHA(t, rel),
		}); err != nil {
			t.Fatal(err)
		}
	}

	// Grant Alice read/write on her personal folder and the shared library folder.
	for _, grant := range []struct {
		userID int64
		path   string
		level  accessutil.Level
	}{
		{alice.ID, "alice", accessutil.Write},
		{alice.ID, "groups/Family/Shared library", accessutil.Write},
		{h.userID, "bob", accessutil.Write},
		{carol.ID, "carol", accessutil.Write},
	} {
		testkit.GrantPathAccess(t, h.database, grant.userID, grant.path, grant.level)
	}

	// Bob creates a shared album "Vacation" with one public photo and one private photo, shared with Alice.
	album, err := h.database.Queries.CreateAlbum(ctx, db.CreateAlbumParams{
		Name:   "Vacation",
		UserID: h.userID,
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"bob/vac1.jpg", "bob/secret.jpg"} {
		if _, err := h.database.Queries.AddPhotoToAlbum(ctx, db.AddPhotoToAlbumParams{
			AlbumID: album.ID,
			RelPath: rel,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx:     ctx,
		Queries: h.database.Queries,
		UserID:  h.userID,
		State:   visibilityutil.StatePrivate,
		Marked:  true,
		Photos:  []visibilityutil.Photo{{RelPath: "bob/secret.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.UpsertAlbumShare(ctx, db.UpsertAlbumShareParams{
		AlbumID:  album.ID,
		UserID:   alice.ID,
		Role:     "viewer",
		SharedBy: sql.NullInt64{Int64: h.userID, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}

	// Query as Alice: sees Personal (2), Shared library (1), and Vacation (1, excluding Bob's private photo).
	*h.principal = accessutil.Principal{UserID: alice.ID}
	w := h.do(http.MethodGet, "/api/v1/photos/backup-devices", "")
	if w.Code != http.StatusOK {
		t.Fatalf("alice GET backup-devices = %d: %s", w.Code, w.Body.String())
	}
	var aliceResp struct {
		Library *photos.BackupLibrarySummary `json:"library"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &aliceResp); err != nil {
		t.Fatal(err)
	}
	if aliceResp.Library == nil {
		t.Fatal("alice library summary is nil")
	}
	if !aliceResp.Library.SharedLibraryEnabled || aliceResp.Library.SharedLibraryItems != 1 || aliceResp.Library.TotalItems != 3 {
		t.Errorf("alice library totals = %+v, want sharedEnabled=true shared=1 total=3", aliceResp.Library)
	}
	wantBuckets := []photos.BackupLibraryBucket{
		{ID: "personal", Name: "Personal library", Kind: "personal", ItemCount: 2},
		{ID: "shared_library", Name: "Shared library", Kind: "shared_library", ItemCount: 1},
		{ID: fmt.Sprintf("album:%d", album.ID), Name: "Vacation", Kind: "shared_album", ItemCount: 1, OwnerUsername: "bob"},
	}
	if !reflect.DeepEqual(aliceResp.Library.Libraries, wantBuckets) {
		t.Errorf("alice libraries = %+v, want %+v", aliceResp.Library.Libraries, wantBuckets)
	}

	// Query as Carol: sees only her empty Personal library, never Family or Vacation.
	*h.principal = accessutil.Principal{UserID: carol.ID}
	cw := h.do(http.MethodGet, "/api/v1/photos/backup-devices", "")
	if cw.Code != http.StatusOK {
		t.Fatalf("carol GET backup-devices = %d: %s", cw.Code, cw.Body.String())
	}
	var carolResp struct {
		Library *photos.BackupLibrarySummary `json:"library"`
	}
	if err := json.Unmarshal(cw.Body.Bytes(), &carolResp); err != nil {
		t.Fatal(err)
	}
	if carolResp.Library == nil || carolResp.Library.SharedLibraryEnabled || carolResp.Library.TotalItems != 0 || len(carolResp.Library.Libraries) != 1 {
		t.Errorf("carol library leaked another account's libraries: %+v", carolResp.Library)
	}
}

// Verifies that an account cannot learn whether another account holds a photo
// by probing POST /api/v1/photos/known-hashes (online files, edited originals,
// unplugged USB drives, trashed files, revoked shares) or /backup-devices.
func TestBackupStatus_HashProbingCannotLearnAnotherAccountsPhotos(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	fsys, err := vfs.FilesFS(h.deps.VFSRegistry, "")
	if err != nil {
		t.Fatal(err)
	}

	alice := testkit.CreateUser(t, h.database, "alice")
	bob := testkit.CreateUser(t, h.database, "bob_probe")

	for _, grant := range []struct {
		userID int64
		path   string
		level  accessutil.Level
	}{
		{alice.ID, "alice", accessutil.Write},
		{alice.ID, "shared", accessutil.Write},
		{bob.ID, "bob_probe", accessutil.Write},
		{bob.ID, "shared", accessutil.Read},
	} {
		testkit.GrantPathAccess(t, h.database, grant.userID, grant.path, grant.level)
	}

	// 1. Alice's private photo on built-in storage (distinct bytes).
	writeDistinctJPEG := func(rel string, c color.RGBA) string {
		data := testkit.SolidJPEG(t, 8, 8, c)
		testkit.WriteFile(t, h.filesDir, rel, data)
		return sha256Bytes(data)
	}
	aliceSecretHash := writeDistinctJPEG("alice/secret.jpg", color.RGBA{R: 200, G: 10, B: 10, A: 255})
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: h.database.Queries, FS: fsys, RelPath: "alice/secret.jpg", ContentHash: aliceSecretHash,
	}); err != nil {
		t.Fatal(err)
	}

	// 2. Alice's edited photo with preserved original_content_hash + .quark-originals/.
	aliceOrigHash := writeDistinctJPEG("alice/edited.jpg", color.RGBA{R: 10, G: 200, B: 10, A: 255})
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: h.database.Queries, FS: fsys, RelPath: "alice/edited.jpg", ContentHash: aliceOrigHash,
	}); err != nil {
		t.Fatal(err)
	}
	*h.principal = accessutil.Principal{UserID: alice.ID}
	editedBytes := testkit.SolidJPEG(t, 8, 8, color.RGBA{R: 10, G: 20, B: 220, A: 255})
	aliceEditedHash := sha256Bytes(editedBytes)
	if w, _ := h.saveEdit("alice/edited.jpg", "replace", "", editedBytes); w.Code != http.StatusOK {
		t.Fatalf("alice edit = %d: %s", w.Code, w.Body.String())
	}

	// 3. Alice's photo on an unplugged USB drive.
	aliceUSBHash := hashOf("alice-offline-usb")
	if err := h.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		DeviceSerial: "USB-ALICE",
		RelPath:      "alice/usb.jpg",
		ContentHash:  sql.NullString{String: aliceUSBHash, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		UserID:       sql.NullInt64{Int64: alice.ID, Valid: true},
		DeviceSerial: "USB-ALICE",
		RelPath:      "alice",
		Level:        accessutil.Write.String(),
	}); err != nil {
		t.Fatal(err)
	}

	// 4. Shared photo readable by both Alice and Bob initially.
	sharedHash := h.fileSHA(t, "shared/a.jpg")
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: h.database.Queries, FS: fsys, RelPath: "shared/a.jpg", ContentHash: sharedHash,
	}); err != nil {
		t.Fatal(err)
	}

	// 5. Alice registers her phone pointing at USB-ALICE.
	if w := h.do(http.MethodPut, "/api/v1/photos/backup-devices/"+phone,
		`{"platform":"ios","label":"Alice Phone","backupEnabled":true,"targetSerial":"USB-ALICE","library":{"access":"full","count":3,"safeCount":3,"pendingCount":0}}`,
	); w.Code != http.StatusNoContent {
		t.Fatalf("alice PUT backup-device = %d: %s", w.Code, w.Body.String())
	}

	// Sanity check: Alice sees all of her own hashes (online + original + unavailable USB).
	aliceRes := h.checkKnownHashes(t, aliceSecretHash, aliceOrigHash, aliceEditedHash, aliceUSBHash, sharedHash)
	if !reflect.DeepEqual(aliceRes.Known, []string{aliceSecretHash, aliceOrigHash, aliceEditedHash, sharedHash}) {
		t.Fatalf("alice known = %v", aliceRes.Known)
	}
	if !reflect.DeepEqual(aliceRes.Unavailable, []string{aliceUSBHash}) {
		t.Fatalf("alice unavailable = %v, want [%s]", aliceRes.Unavailable, aliceUSBHash)
	}

	// Probe as Bob: cannot learn about Alice's private, edited, original, or offline USB hashes.
	*h.principal = accessutil.Principal{UserID: bob.ID}
	unknownHash := hashOf("never-existed-anywhere")
	bobRes := h.checkKnownHashes(t, aliceSecretHash, aliceOrigHash, aliceEditedHash, aliceUSBHash, unknownHash, sharedHash)
	if !reflect.DeepEqual(bobRes.Known, []string{sharedHash}) {
		t.Errorf("bob probe known = %v, want only [%s]", bobRes.Known, sharedHash)
	}
	if len(bobRes.Unavailable) != 0 {
		t.Errorf("bob probe leaked unavailable USB hashes = %v, want empty", bobRes.Unavailable)
	}

	// Probing only Alice's unreadable hashes is indistinguishable from probing a nonexistent hash.
	probeAlice := h.checkKnownHashes(t, aliceSecretHash, aliceOrigHash, aliceEditedHash, aliceUSBHash)
	probeUnknown := h.checkKnownHashes(t, unknownHash)
	if len(probeAlice.Known) != 0 || len(probeAlice.Unavailable) != 0 ||
		len(probeUnknown.Known) != 0 || len(probeUnknown.Unavailable) != 0 {
		t.Errorf("unreadable probe differed from unknown probe: alice=%+v unknown=%+v", probeAlice, probeUnknown)
	}

	// Revoke Bob's access to shared/: probing sharedHash now returns empty.
	if _, err := h.database.Queries.DeleteUserPathAccess(ctx, db.DeleteUserPathAccessParams{
		UserID:  sql.NullInt64{Int64: bob.ID, Valid: true},
		RelPath: "shared",
	}); err != nil {
		t.Fatal(err)
	}
	bobAfterRevoke := h.checkKnownHashes(t, sharedHash)
	if len(bobAfterRevoke.Known) != 0 {
		t.Errorf("bob still learned revoked shared hash: %v", bobAfterRevoke.Known)
	}

	// Bob cannot view, delete, or overwrite Alice's backup device or learn about USB-ALICE.
	w := h.do(http.MethodGet, "/api/v1/photos/backup-devices", "")
	if w.Code != http.StatusOK {
		t.Fatalf("bob GET backup-devices = %d", w.Code)
	}
	var bobList struct {
		Library *photos.BackupLibrarySummary `json:"library"`
		Devices []any                        `json:"devices"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &bobList); err != nil {
		t.Fatal(err)
	}
	if len(bobList.Devices) != 0 || (bobList.Library != nil && len(bobList.Library.OfflineDrives) != 0) {
		t.Errorf("bob backup-devices leaked Alice's devices or drives: %+v", bobList)
	}
	if dw := h.do(http.MethodDelete, "/api/v1/photos/backup-devices/"+phone, ""); dw.Code != http.StatusNotFound {
		t.Errorf("bob DELETE Alice's client_id = %d, want 404", dw.Code)
	}
}

// countingDB counts the statements sent to the database and remembers the
// last multi-row query so tests can inspect its execution plan.
type countingDB struct {
	db.DBTX
	statements    int
	lastQuery     string
	lastQueryArgs []any
}

func (c *countingDB) ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error) {
	c.statements++
	return c.DBTX.ExecContext(ctx, query, args...)
}

func (c *countingDB) QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error) {
	c.statements++
	c.lastQuery = query
	c.lastQueryArgs = args
	return c.DBTX.QueryContext(ctx, query, args...)
}

func (c *countingDB) QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row {
	c.statements++
	return c.DBTX.QueryRowContext(ctx, query, args...)
}

// backupPlanSharedPages matches the top-level shared buffer counts in an
// EXPLAIN (BUFFERS) plan.
var backupPlanSharedPages = regexp.MustCompile(`Buffers: shared(?: hit=(\d+))?(?: read=(\d+))?`)

func explainBackupHashBatch(ctx context.Context, t *testing.T, conn db.DBTX, query string, args []any) (string, int) {
	t.Helper()
	if query == "" {
		t.Fatal("CheckBackupHashes ran no multi-row lookup query")
	}
	// Legitimate raw SQL exception in a test: EXPLAIN wraps the exact sqlc query
	// that CheckBackupHashes executed so index usage is verified on the 100k table.
	rows, err := conn.QueryContext(ctx, "EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) "+query, args...)
	if err != nil {
		t.Fatalf("explain backup hash lookup: %v", err)
	}
	defer rows.Close()

	var plan strings.Builder
	for rows.Next() {
		var line string
		if err := rows.Scan(&line); err != nil {
			t.Fatalf("scan explain row: %v", err)
		}
		plan.WriteString(line + "\n")
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("iterate explain rows: %v", err)
	}

	text := plan.String()
	counts := backupPlanSharedPages.FindStringSubmatch(text)
	if counts == nil {
		t.Fatalf("no shared buffer counts in plan:\n%s", text)
	}
	hit, _ := strconv.Atoi(counts[1])
	read, _ := strconv.Atoi(counts[2])
	return text, hit + read
}

// Verifies that checking a 100,000-hash library in bounded batches of
// MaxKnownHashes (1,000) reads the hash epoch and looks up all of a batch's
// hashes in one statement each using both photo_hashes B-tree indexes without
// sequential scans (docs/design/phone-backup-status.md, #5803, #6039).
func TestCheckBackupHashes_100000HashesInTwoStatementsPerBatch(t *testing.T) {
	const totalHashes = 100000
	ctx := context.Background()
	database := dbtest.NewDB(t)

	// Populate 100,000 indexed rows in one set-based PostgreSQL INSERT so setup
	// stays sub-second while exercising real B-tree indexes on photo_hashes.
	// Every tenth row carries an original_content_hash from before an edit so
	// both idx_photo_hashes_content_hash and idx_photo_hashes_original_content_hash
	// are populated and verified.
	// cspell:ignore lpad
	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO photo_hashes (device_serial, rel_path, content_hash, original_content_hash, file_size)
		SELECT
			'',
			'library/img_' || g || '.jpg',
			lpad(to_hex(CASE WHEN g % 10 = 0 THEN 1000000 + g ELSE g END), 64, '0'),
			CASE WHEN g % 10 = 0 THEN lpad(to_hex(g), 64, '0') END,
			1024
		FROM generate_series(1, $1) AS g
	`, totalHashes); err != nil {
		t.Fatalf("seed %d photo_hashes rows: %v", totalHashes, err)
	}
	if _, err := database.Db.ExecContext(ctx, `ANALYZE photo_hashes`); err != nil {
		t.Fatalf("analyze photo_hashes: %v", err)
	}

	allHashes := make([]string, totalHashes)
	for i := range totalHashes {
		allHashes[i] = fmt.Sprintf("%064x", i+1)
	}

	stat := func(serial, relPath string, needOriginal bool) photos.FileStat {
		return photos.FileStat{
			Presence:    photos.FilePresent,
			HasMetadata: true,
			Size:        1024,
			HasOriginal: needOriginal,
		}
	}

	counted := &countingDB{DBTX: database.Db}
	queries := db.New(counted)
	totalKnown := 0
	batches := 0
	for offset := 0; offset < len(allHashes); offset += photos.MaxKnownHashes {
		end := min(offset+photos.MaxKnownHashes, len(allHashes))
		res, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
			Ctx:     ctx,
			Queries: queries,
			Hashes:  allHashes[offset:end],
			Access:  systemAccess(t),
			Stat:    stat,
		})
		if err != nil {
			t.Fatalf("batch %d failed: %v", batches, err)
		}
		totalKnown += len(res.Known)
		batches++
	}

	if batches != totalHashes/photos.MaxKnownHashes {
		t.Errorf("batches = %d, want %d", batches, totalHashes/photos.MaxKnownHashes)
	}
	if totalKnown != totalHashes {
		t.Errorf("totalKnown = %d, want %d", totalKnown, totalHashes)
	}
	if want := 2 * batches; counted.statements != want {
		t.Errorf("%d batches ran %d statements, want %d", batches, counted.statements, want)
	}

	// A 1,000-hash batch over 100,000 rows reads ~45 shared buffer pages via the
	// two B-tree indexes, compared with thousands of pages for a sequential scan.
	const maxBatchPages = 500
	plan, pages := explainBackupHashBatch(ctx, t, database.Db, counted.lastQuery, counted.lastQueryArgs)
	t.Logf("1,000-hash batch EXPLAIN read %d shared buffer pages", pages)
	if strings.Contains(plan, "Seq Scan on photo_hashes") {
		t.Errorf("unexpected sequential scan on 100k photo_hashes:\n%s", plan)
	}
	for _, index := range []string{"idx_photo_hashes_content_hash", "idx_photo_hashes_original_content_hash"} {
		if !strings.Contains(plan, index) {
			t.Errorf("expected plan to use %s, got:\n%s", index, plan)
		}
	}
	if pages > maxBatchPages {
		t.Errorf("1,000-hash batch read %d pages, more than %d:\n%s", pages, maxBatchPages, plan)
	}
}
