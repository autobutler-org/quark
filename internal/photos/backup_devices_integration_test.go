package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

const phone = "phone-3569"

type backupDeviceJSON struct {
	ID            string     `json:"id"`
	Platform      string     `json:"platform"`
	PhotoCount    int64      `json:"photoCount"`
	LastUploadAt  *time.Time `json:"lastUploadAt"`
	NewestTakenAt *time.Time `json:"newestTakenAt"`
	Library       *struct {
		Count     int64      `json:"count"`
		NewestAt  *time.Time `json:"newestAt"`
		CheckedAt *time.Time `json:"checkedAt"`
	} `json:"library"`
}

func (h photoHarness) backupDevices(t *testing.T) []backupDeviceJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/backup-devices", "")
	if w.Code != http.StatusOK {
		t.Fatalf("backup-devices = %d: %s", w.Code, w.Body.String())
	}
	var decoded struct {
		Devices []backupDeviceJSON `json:"devices"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	if decoded.Devices == nil {
		t.Fatalf("devices is null, want a list: %s", w.Body.String())
	}
	return decoded.Devices
}

// recordUploads says the phone copied the photos at paths and returns how
// many the Quark recorded.
func (h photoHarness) recordUploads(t *testing.T, paths ...string) int {
	t.Helper()
	body, err := json.Marshal(map[string]any{"platform": "ios", "relPaths": append([]string{}, paths...)})
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v0/photos/backup-devices/"+phone+"/uploads", string(body))
	if w.Code != http.StatusOK {
		t.Fatalf("record uploads = %d: %s", w.Code, w.Body.String())
	}
	var decoded struct {
		Recorded int `json:"recorded"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	return decoded.Recorded
}

// asUser makes the harness act as its account rather than the system.
func (h photoHarness) asUser(t *testing.T, readable ...string) {
	t.Helper()
	*h.principal = accessutil.Principal{UserID: h.userID}
	for _, rel := range readable {
		h.grant(t, rel, accessutil.Read)
	}
}

// The backup record counts what is on the Quark, not what a device claims
// (#3569): a path with no photo, one in the trash, and one the account cannot
// read are left out, and naming a photo twice counts it once.
func TestBackupDevices_RecordsOnlyPhotosTheQuarkHolds(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	if got := h.backupDevices(t); len(got) != 0 {
		t.Fatalf("devices before any report = %+v, want none", got)
	}

	before := time.Now().Add(-time.Second)
	got := h.recordUploads(t, "shared/a.jpg", "/shared/sub/b.jpg", "shared/missing.jpg", "private/c.jpg", ".trash/x/a.jpg")
	if got != 2 {
		t.Errorf("recorded = %d, want 2 (shared/a.jpg and shared/sub/b.jpg)", got)
	}
	if got := h.recordUploads(t, "shared/a.jpg"); got != 1 {
		t.Errorf("recorded again = %d, want 1", got)
	}

	devices := h.backupDevices(t)
	if len(devices) != 1 {
		t.Fatalf("devices = %+v, want one", devices)
	}
	d := devices[0]
	if d.ID != phone || d.Platform != "ios" || d.PhotoCount != 2 {
		t.Errorf("device = %+v, want %s on ios with 2 photos", d, phone)
	}
	if d.LastUploadAt == nil || d.LastUploadAt.Before(before) {
		t.Errorf("lastUploadAt = %v, want a time after %v", d.LastUploadAt, before)
	}
	if d.NewestTakenAt != nil {
		t.Errorf("newestTakenAt = %v, want none before any capture date is read", d.NewestTakenAt)
	}
	if d.Library != nil {
		t.Errorf("library = %+v, want none: the phone never reported one", d.Library)
	}

	// The newest capture date is the library index's, for the copied photos
	// only: private/c.jpg is newer and was never recorded.
	for rel, taken := range map[string]string{
		"shared/a.jpg": "2024-05-01T10:00:00Z", "shared/sub/b.jpg": "2025-07-04T18:30:00Z", "private/c.jpg": "2026-01-01T00:00:00Z",
	} {
		at, err := time.Parse(time.RFC3339, taken)
		if err != nil {
			t.Fatal(err)
		}
		if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath: rel, TakenAt: sql.NullTime{Time: at, Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	d = h.backupDevices(t)[0]
	if want := time.Date(2025, 7, 4, 18, 30, 0, 0, time.UTC); d.NewestTakenAt == nil || !d.NewestTakenAt.Equal(want) {
		t.Errorf("newestTakenAt = %v, want %v", d.NewestTakenAt, want)
	}
}

// A report that names nothing the Quark holds does not move the last copy
// time: the device copied nothing.
func TestBackupDevices_AReportOfNothingIsNotACopy(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	if got := h.recordUploads(t, "shared/missing.jpg"); got != 0 {
		t.Errorf("recorded = %d, want 0", got)
	}
	devices := h.backupDevices(t)
	if len(devices) != 1 || devices[0].LastUploadAt != nil || devices[0].PhotoCount != 0 {
		t.Errorf("devices = %+v, want the phone with nothing copied", devices)
	}
}

// What a phone says its library holds is stored as said, and a later report
// with no library, from a phone that lost access, clears it.
func TestBackupDevices_StoresAndClearsTheLibraryReport(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t)
	put := func(body string) int {
		return h.do(http.MethodPut, "/api/v0/photos/backup-devices/"+phone, body).Code
	}

	if code := put(`{"platform":"android","library":{"count":1240,"newestAt":"2026-11-30T09:15:00+01:00"}}`); code != http.StatusNoContent {
		t.Fatalf("library report = %d, want %d", code, http.StatusNoContent)
	}
	d := h.backupDevices(t)[0]
	want := time.Date(2026, 11, 30, 8, 15, 0, 0, time.UTC)
	if d.Platform != "android" || d.Library == nil || d.Library.Count != 1240 ||
		d.Library.NewestAt == nil || !d.Library.NewestAt.Equal(want) || d.Library.CheckedAt == nil {
		t.Errorf("device = %+v library = %+v, want android with 1240 photos, newest %v", d, d.Library, want)
	}

	if code := put(`{"platform":"android","library":{"count":0}}`); code != http.StatusNoContent {
		t.Fatalf("empty library report = %d", code)
	}
	if d := h.backupDevices(t)[0]; d.Library == nil || d.Library.Count != 0 || d.Library.NewestAt != nil {
		t.Errorf("library = %+v, want an empty library with no newest date", d.Library)
	}

	if code := put(`{"platform":"android"}`); code != http.StatusNoContent {
		t.Fatalf("report with no library = %d", code)
	}
	if d := h.backupDevices(t)[0]; d.Library != nil {
		t.Errorf("library = %+v, want none after the phone said it cannot read it", d.Library)
	}
}

// Each account sees and forgets only its own devices.
func TestBackupDevices_BelongToTheirAccount(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	h.recordUploads(t, "shared/a.jpg")

	other, err := h.database.Queries.CreateUser(context.Background(), db.CreateUserParams{
		Username: "eve", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}
	*h.principal = accessutil.Principal{UserID: other.ID}
	if got := h.backupDevices(t); len(got) != 0 {
		t.Errorf("another account's devices = %+v, want none", got)
	}
	if w := h.do(http.MethodDelete, "/api/v0/photos/backup-devices/"+phone, ""); w.Code != http.StatusNotFound {
		t.Errorf("forgetting another account's device = %d, want %d", w.Code, http.StatusNotFound)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	if got := h.backupDevices(t); len(got) != 1 {
		t.Fatalf("devices = %+v, want the phone still there", got)
	}
	if w := h.do(http.MethodDelete, "/api/v0/photos/backup-devices/"+phone, ""); w.Code != http.StatusNoContent {
		t.Errorf("forget = %d, want %d: %s", w.Code, http.StatusNoContent, w.Body.String())
	}
	if got := h.backupDevices(t); len(got) != 0 {
		t.Errorf("devices after forgetting = %+v, want none", got)
	}
}

func TestBackupDevices_RejectsABadRequest(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t)
	tooMany, err := json.Marshal(map[string]any{"platform": "ios", "relPaths": make([]string, 1001)})
	if err != nil {
		t.Fatal(err)
	}
	for name, c := range map[string]struct{ method, path, body string }{
		"short device id":      {http.MethodPut, "/api/v0/photos/backup-devices/short", `{"platform":"ios"}`},
		"device id with a dot": {http.MethodPut, "/api/v0/photos/backup-devices/phone.3569", `{"platform":"ios"}`},
		"long device id":       {http.MethodPut, "/api/v0/photos/backup-devices/" + strings.Repeat("a", 65), `{"platform":"ios"}`},
		"unknown platform":     {http.MethodPut, "/api/v0/photos/backup-devices/" + phone, `{"platform":"toaster"}`},
		"no platform":          {http.MethodPut, "/api/v0/photos/backup-devices/" + phone, `{}`},
		"negative count":       {http.MethodPut, "/api/v0/photos/backup-devices/" + phone, `{"platform":"ios","library":{"count":-1}}`},
		"not json":             {http.MethodPut, "/api/v0/photos/backup-devices/" + phone, `library`},
		"no paths":             {http.MethodPost, "/api/v0/photos/backup-devices/" + phone + "/uploads", `{"platform":"ios"}`},
		"more than 1000 paths": {http.MethodPost, "/api/v0/photos/backup-devices/" + phone + "/uploads", string(tooMany)},
	} {
		t.Run(name, func(t *testing.T) {
			if w := h.do(c.method, c.path, c.body); w.Code != http.StatusBadRequest {
				t.Errorf("returned %d, want %d: %s", w.Code, http.StatusBadRequest, w.Body.String())
			}
		})
	}
	if got := h.backupDevices(t); len(got) != 0 {
		t.Errorf("devices after only bad requests = %+v, want none", got)
	}
}

// A photo a phone copies for the first time is recorded as imported for the
// account, which puts it in their To-Do (#978). One the record already held
// before, as for a photo copied before To-Do existed, is not.
func TestBackupDevices_RecordsFirstCopiesAsImported(t *testing.T) {
	h := newPhotoHarness(t)
	h.asUser(t, "shared")
	h.recordUploads(t, "shared/a.jpg")
	devices, err := h.database.Queries.ListPhotoBackupDevices(context.Background(), h.userID)
	if err != nil || len(devices) != 1 {
		t.Fatalf("devices = %v, %v, want one", devices, err)
	}
	// Recorded straight into the backup table, as an upgrade finds it.
	if _, err := h.database.Queries.AddPhotoBackupUpload(context.Background(), db.AddPhotoBackupUploadParams{
		BackupDeviceID: devices[0].ID, RelPath: "shared/sub/b.jpg",
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.recordUploads(t, "shared/a.jpg", "shared/sub/b.jpg"); got != 2 {
		t.Fatalf("recorded = %d, want 2", got)
	}

	rows, err := h.database.Queries.ListPhotoImportsSince(context.Background(), db.ListPhotoImportsSinceParams{UserID: h.userID})
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 1 || rows[0].RelPath != "shared/a.jpg" {
		t.Errorf("imports = %+v, want only shared/a.jpg", rows)
	}
}
