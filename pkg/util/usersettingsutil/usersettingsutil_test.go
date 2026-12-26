package usersettingsutil_test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// addUser makes an account, which a user_settings row needs, and returns its
// id.
func addUser(t *testing.T, queries db.Querier, username string) int64 {
	t.Helper()
	user, err := queries.CreateUser(context.Background(), db.CreateUserParams{Username: username, PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatalf("CreateUser(%s): %v", username, err)
	}
	return user.ID
}

func save(t *testing.T, queries db.Querier, userID int64, settings usersettingsutil.Settings) {
	t.Helper()
	saved, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{Queries: queries, UserID: userID, Settings: settings})
	if err != nil || !reflect.DeepEqual(saved.Settings, settings) {
		t.Fatalf("Save(%d, %+v) = %+v, %v", userID, settings, saved, err)
	}
}

func load(t *testing.T, queries db.Querier, userID int64) usersettingsutil.Settings {
	t.Helper()
	got, err := usersettingsutil.Load(context.Background(), usersettingsutil.LoadParams{Queries: queries, UserID: userID})
	if err != nil {
		t.Fatalf("Load(%d): %v", userID, err)
	}
	return got.Settings
}

// stored returns an account's row as it sits in the table, and whether it has
// one.
func stored(t *testing.T, queries db.Querier, userID int64) (string, bool) {
	t.Helper()
	row, err := queries.GetUserSettings(context.Background(), userID)
	if errors.Is(err, sql.ErrNoRows) {
		return "", false
	}
	if err != nil {
		t.Fatal(err)
	}
	return row, true
}

// writeLegacy writes one file of the legacy user-settings directory.
func writeLegacy(t *testing.T, dataDir, name, content string) {
	t.Helper()
	dir := filepath.Join(dataDir, "user-settings")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

// TestSaveLoad_RoundTripPerAccount checks an account with no row reads as the
// zero settings, that a save is read back, that two accounts' settings are
// separate, and that clearing an override is a save like any other.
func TestSaveLoad_RoundTripPerAccount(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	first, second := addUser(t, queries, "first"), addUser(t, queries, "second")
	if got := load(t, queries, first); !reflect.DeepEqual(got, usersettingsutil.Settings{}) {
		t.Fatalf("Load with no row = %+v; want zero settings", got)
	}

	themeColors := map[int64]string{first: "teal", second: "#0ea5e9"}
	for id, themeColor := range themeColors {
		save(t, queries, id, usersettingsutil.Settings{ThemeColor: themeColor})
	}
	for id, themeColor := range themeColors {
		if got := load(t, queries, id); got.ThemeColor != themeColor {
			t.Errorf("Load(%d) = %+v; want theme color %q", id, got, themeColor)
		}
	}

	save(t, queries, first, usersettingsutil.Settings{})
	if got := load(t, queries, first); got.ThemeColor != "" {
		t.Errorf("theme color after clearing = %q", got.ThemeColor)
	}
}

// TestLoad_IgnoresUnknownFields checks a row a newer build wrote, with a
// field this one does not have, still loads.
func TestLoad_IgnoresUnknownFields(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	if err := queries.SetUserSettings(context.Background(), db.SetUserSettingsParams{UserID: id, Settings: `{"themeColor":"teal","fontSize":12}`}); err != nil {
		t.Fatal(err)
	}
	if got := load(t, queries, id); got.ThemeColor != "teal" {
		t.Errorf("Load = %+v; want theme color teal", got)
	}
}

// TestSave_RefusesInvalidThemeColor checks a malformed theme color is ErrInvalid and
// leaves the stored settings alone.
func TestSave_RefusesInvalidThemeColor(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries: queries, UserID: id, Settings: usersettingsutil.Settings{ThemeColor: "#0EA5E9"},
	}); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("Save with an uppercase color = %v, want ErrInvalid", err)
	}
	if row, ok := stored(t, queries, id); ok {
		t.Errorf("a refused save stored %s", row)
	}
}

// TestDisabledNotifications_RoundTrip checks the notification types an account
// turned off are stored and read back, that a save without them turns every
// type back on, and that an account that chose none stores no such field.
func TestDisabledNotifications_RoundTrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	disabled := []usersettingsutil.NotificationType{usersettingsutil.NotificationTypeBackupStale, usersettingsutil.NotificationTypeBackupDue}
	save(t, queries, id, usersettingsutil.Settings{ThemeColor: "teal", DisabledNotifications: disabled})
	if got := load(t, queries, id); !reflect.DeepEqual(got.DisabledNotifications, disabled) || got.ThemeColor != "teal" {
		t.Fatalf("Load = %+v; want %v disabled and theme color teal", got, disabled)
	}

	save(t, queries, id, usersettingsutil.Settings{ThemeColor: "teal"})
	if got := load(t, queries, id); len(got.DisabledNotifications) != 0 {
		t.Errorf("Load after a save without them = %+v; want every type on", got)
	}
	if row, _ := stored(t, queries, id); strings.Contains(row, "disabledNotifications") {
		t.Errorf("the stored settings carry an empty disabledNotifications: %s", row)
	}
}

// TestSave_RefusesInvalidNotificationTypes checks an unknown or repeated
// notification type is ErrInvalid and stores nothing.
func TestSave_RefusesInvalidNotificationTypes(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	for name, disabled := range map[string][]usersettingsutil.NotificationType{
		"unknown":  {"backup_complete"},
		"empty":    {""},
		"repeated": {usersettingsutil.NotificationTypeBackupDue, usersettingsutil.NotificationTypeBackupDue},
	} {
		if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
			Queries: queries, UserID: id, Settings: usersettingsutil.Settings{DisabledNotifications: disabled},
		}); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: Save = %v, want ErrInvalid", name, err)
		}
		if row, ok := stored(t, queries, id); ok {
			t.Errorf("%s: a refused save stored %s", name, row)
		}
	}
}

// TestDecode_DisabledNotifications checks a body may list known notification
// types once each, and that anything else is ErrInvalid.
func TestDecode_DisabledNotifications(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       []usersettingsutil.NotificationType
		valid      bool
	}{
		{"one type", `{"disabledNotifications":["backup_due"]}`, []usersettingsutil.NotificationType{usersettingsutil.NotificationTypeBackupDue}, true},
		{
			"every type", `{"themeColor":"teal","disabledNotifications":["backup_due","backup_stale"]}`,
			[]usersettingsutil.NotificationType{usersettingsutil.NotificationTypeBackupDue, usersettingsutil.NotificationTypeBackupStale}, true,
		},
		{"empty list", `{"disabledNotifications":[]}`, []usersettingsutil.NotificationType{}, true},
		{"null", `{"disabledNotifications":null}`, nil, true},
		{"unknown type", `{"disabledNotifications":["backup_complete"]}`, nil, false},
		{"repeated type", `{"disabledNotifications":["backup_due","backup_due"]}`, nil, false},
		{"not a list", `{"disabledNotifications":"backup_due"}`, nil, false},
		{"not strings", `{"disabledNotifications":[1]}`, nil, false},
	} {
		got, err := usersettingsutil.Decode(strings.NewReader(tc.body))
		if tc.valid && (err != nil || !reflect.DeepEqual(got.DisabledNotifications, tc.want)) {
			t.Errorf("%s: Decode = %+v, %v; want %v disabled", tc.name, got, err, tc.want)
		}
		if !tc.valid && !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: Decode = %+v, %v; want ErrInvalid", tc.name, got, err)
		}
	}
}

// TestDecode checks a body is one JSON object of known fields with a
// well-formed theme color, and that anything else is ErrInvalid.
func TestDecode(t *testing.T) {
	for _, tc := range []struct {
		name, body, want string
		valid            bool
	}{
		{"preset", `{"themeColor":"teal"}`, "teal", true},
		{"custom", `{"themeColor":"#0ea5e9"}`, "#0ea5e9", true},
		{"empty theme color", `{"themeColor":""}`, "", true},
		{"no theme color", `{}`, "", true},
		{"unknown field", `{"themeColor":"teal","theme":"dark"}`, "", false},
		{"only an unknown field", `{"userId":2}`, "", false},
		{"malformed theme color", `{"themeColor":"Teal"}`, "", false},
		{"wrong type", `{"themeColor":7}`, "", false},
		{"not an object", `"teal"`, "", false},
		{"two values", `{"themeColor":"teal"}{"themeColor":"red"}`, "", false},
		{"not JSON", `themeColor=teal`, "", false},
		{"empty body", ``, "", false},
	} {
		got, err := usersettingsutil.Decode(strings.NewReader(tc.body))
		if tc.valid && (err != nil || got.ThemeColor != tc.want) {
			t.Errorf("%s: Decode = %+v, %v; want theme color %q", tc.name, got, err, tc.want)
		}
		if !tc.valid && !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: Decode = %+v, %v; want ErrInvalid", tc.name, got, err)
		}
	}
}

// TestDeleteUser_TakesItsSettings checks an account's settings go with the
// account and nobody else's do, so an id SQLite hands out again starts with
// none (#2740). The foreign key does it; nothing calls a remove.
func TestDeleteUser_TakesItsSettings(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	first, second := addUser(t, queries, "first"), addUser(t, queries, "second")
	for _, id := range []int64{first, second} {
		save(t, queries, id, usersettingsutil.Settings{ThemeColor: "teal"})
	}
	if err := queries.DeleteUser(context.Background(), first); err != nil {
		t.Fatal(err)
	}
	if row, ok := stored(t, queries, first); ok {
		t.Errorf("the deleted account still has settings: %s", row)
	}
	if got := load(t, queries, second); got.ThemeColor != "teal" {
		t.Error("deleting one account took another's settings")
	}
}

// TestImport_MovesTheFilesIntoTheDatabase checks each legacy file lands on its
// account, that settings already in the database win, that a file for an
// account that is gone, a damaged file and an oversized one are skipped
// without failing the rest, that the directory is renamed, and that importing
// again adds nothing.
func TestImport_MovesTheFilesIntoTheDatabase(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	fromFile, alreadySaved, damaged, oversized := addUser(t, queries, "a"), addUser(t, queries, "b"), addUser(t, queries, "c"), addUser(t, queries, "d")
	const gone int64 = 9999
	dataDir := t.TempDir()
	name := func(id int64) string { return strconv.FormatInt(id, 10) + ".json" }
	writeLegacy(t, dataDir, name(fromFile), `{"themeColor":"teal","disabledNotifications":["backup_due"],"fontSize":12}`)
	writeLegacy(t, dataDir, name(alreadySaved), `{"themeColor":"teal"}`)
	writeLegacy(t, dataDir, name(gone), `{"themeColor":"teal"}`)
	writeLegacy(t, dataDir, name(damaged), `{not json`)
	writeLegacy(t, dataDir, name(oversized), `{"themeColor":"`+strings.Repeat("a", int(usersettingsutil.MaxRequestBytes))+`"}`)
	writeLegacy(t, dataDir, "notes.txt", "not a settings file")
	save(t, queries, alreadySaved, usersettingsutil.Settings{ThemeColor: "#112233"})

	runImport := func() int {
		t.Helper()
		result, err := usersettingsutil.Import(context.Background(), usersettingsutil.ImportParams{Queries: queries, DataDir: dataDir})
		if err != nil {
			t.Fatalf("Import: %v", err)
		}
		return result.Files
	}
	if n := runImport(); n != 3 {
		t.Errorf("Import read %d files, want 3", n)
	}

	want := usersettingsutil.Settings{ThemeColor: "teal", DisabledNotifications: []usersettingsutil.NotificationType{usersettingsutil.NotificationTypeBackupDue}}
	if got := load(t, queries, fromFile); !reflect.DeepEqual(got, want) {
		t.Errorf("imported settings = %+v, want %+v", got, want)
	}
	if got := load(t, queries, alreadySaved); got.ThemeColor != "#112233" {
		t.Errorf("Import replaced settings already in the database with %+v", got)
	}
	for label, id := range map[string]int64{"gone": gone, "damaged": damaged, "oversized": oversized} {
		if row, ok := stored(t, queries, id); ok {
			t.Errorf("the %s file was imported as %s", label, row)
		}
	}
	dir := filepath.Join(dataDir, "user-settings")
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Errorf("the legacy directory is still there (stat err %v)", err)
	}
	if _, err := os.Stat(dir + ".imported"); err != nil {
		t.Errorf("the legacy directory was not renamed: %v", err)
	}

	if n := runImport(); n != 0 {
		t.Errorf("a second Import read %d files, want 0", n)
	}
	if got := load(t, queries, fromFile); !reflect.DeepEqual(got, want) {
		t.Errorf("settings after a second Import = %+v, want %+v", got, want)
	}
}

// TestImport_NoDirectoryIsNothingToDo checks a Quark with no legacy directory
// imports nothing and is not an error.
func TestImport_NoDirectoryIsNothingToDo(t *testing.T) {
	result, err := usersettingsutil.Import(context.Background(), usersettingsutil.ImportParams{Queries: dbtest.NewDB(t).Queries, DataDir: t.TempDir()})
	if err != nil || result.Files != 0 {
		t.Errorf("Import with no directory = %+v, %v", result, err)
	}
}

// TestSave_TwoInstancesShareSettings checks settings saved through one handle
// on a database are loaded through another, as two server instances on one
// database would, and that the later save wins on both.
func TestSave_TwoInstancesShareSettings(t *testing.T) {
	firstDB, secondDB := dbtest.NewDBPair(t)
	first, second := firstDB.Queries, secondDB.Queries
	id := addUser(t, first, "first")

	save(t, first, id, usersettingsutil.Settings{ThemeColor: "teal"})
	if got := load(t, second, id); got.ThemeColor != "teal" {
		t.Errorf("the second instance loads %+v, want theme color teal", got)
	}
	save(t, second, id, usersettingsutil.Settings{ThemeColor: "#112233"})
	if got := load(t, first, id); got.ThemeColor != "#112233" {
		t.Errorf("the first instance loads %+v, want theme color #112233", got)
	}
}

func ptr[T any](v T) *T { return &v }

// TestAppSettings_RoundTrip checks theme mode, refresh interval, the two
// document choices, the photo download format and the two download choices
// are stored and read back, including the zero values, and
// that an account that never chose them stores none of the fields.
func TestAppSettings_RoundTrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	for _, settings := range []usersettingsutil.Settings{
		{ThemeMode: ptr("dark"), RefreshIntervalSeconds: ptr(30), DocumentAutoSave: ptr(true), DocumentDarkPage: ptr(true), PhotoDownloadFormat: ptr("compatible"), RemoveDownloadLocation: ptr(true), RemoveDownloadCamera: ptr(true)},
		{ThemeMode: ptr("system"), RefreshIntervalSeconds: ptr(0), DocumentAutoSave: ptr(false), DocumentDarkPage: ptr(false), PhotoDownloadFormat: ptr("original"), RemoveDownloadLocation: ptr(false), RemoveDownloadCamera: ptr(false)},
		{ThemeMode: ptr("light"), RefreshIntervalSeconds: ptr(usersettingsutil.MaxRefreshIntervalSeconds)},
	} {
		save(t, queries, id, settings)
		if got := load(t, queries, id); !reflect.DeepEqual(got, settings) {
			t.Errorf("Load = %+v, want %+v", got, settings)
		}
	}
	save(t, queries, id, usersettingsutil.Settings{ThemeColor: "teal"})
	row, _ := stored(t, queries, id)
	for _, field := range []string{"themeMode", "refreshIntervalSeconds", "documentAutoSave", "documentDarkPage", "photoDownloadFormat", "removeDownloadLocation", "removeDownloadCamera"} {
		if strings.Contains(row, field) {
			t.Errorf("settings that never chose %s store it: %s", field, row)
		}
	}
}

// TestAppSettings_RefusesOutOfRange checks an unknown theme mode, an unknown
// photo download format and a refresh interval outside 0 through 3600 are ErrInvalid from Decode and from Save,
// and that Save stores nothing.
func TestAppSettings_RefusesOutOfRange(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "first")
	for _, tc := range []struct {
		body     string
		settings usersettingsutil.Settings
	}{
		{`{"themeMode":"dim"}`, usersettingsutil.Settings{ThemeMode: ptr("dim")}},
		{`{"themeMode":""}`, usersettingsutil.Settings{ThemeMode: ptr("")}},
		{`{"themeMode":"Dark"}`, usersettingsutil.Settings{ThemeMode: ptr("Dark")}},
		{`{"photoDownloadFormat":"jpeg"}`, usersettingsutil.Settings{PhotoDownloadFormat: ptr("jpeg")}},
		{`{"photoDownloadFormat":""}`, usersettingsutil.Settings{PhotoDownloadFormat: ptr("")}},
		{`{"refreshIntervalSeconds":-1}`, usersettingsutil.Settings{RefreshIntervalSeconds: ptr(-1)}},
		{`{"refreshIntervalSeconds":3601}`, usersettingsutil.Settings{RefreshIntervalSeconds: ptr(3601)}},
		{`{"calendarColor":-1}`, usersettingsutil.Settings{CalendarColor: ptr(-1)}},
		{`{"calendarColor":6}`, usersettingsutil.Settings{CalendarColor: ptr(6)}},
	} {
		if got, err := usersettingsutil.Decode(strings.NewReader(tc.body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Decode(%s) = %+v, %v; want ErrInvalid", tc.body, got, err)
		}
		if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{Queries: queries, UserID: id, Settings: tc.settings}); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Save(%s) = %v, want ErrInvalid", tc.body, err)
		}
		if row, ok := stored(t, queries, id); ok {
			t.Errorf("a refused save of %s stored %s", tc.body, row)
		}
	}
	for _, body := range []string{`{"documentAutoSave":"yes"}`, `{"refreshIntervalSeconds":1.5}`} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Decode(%s) = %v, want ErrInvalid", body, err)
		}
	}
}

func copySettings(t *testing.T, queries db.Querier, from, to int64) bool {
	t.Helper()
	result, err := usersettingsutil.Copy(context.Background(), usersettingsutil.CopyParams{Queries: queries, FromUserID: from, ToUserID: to})
	if err != nil {
		t.Fatalf("Copy(%d, %d): %v", from, to, err)
	}
	return result.Copied
}

// TestCopy_StartsFromTheAdmins checks a new account gets the admin's settings,
// that a later save by the admin does not reach it, and that the copy can be
// changed without touching the admin's.
func TestCopy_StartsFromTheAdmins(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	adminSettings := usersettingsutil.Settings{ThemeColor: "teal", ThemeMode: ptr("dark"), RefreshIntervalSeconds: ptr(60), DocumentAutoSave: ptr(false)}
	save(t, queries, admin, adminSettings)

	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got := load(t, queries, member); !reflect.DeepEqual(got, adminSettings) {
		t.Fatalf("copied settings = %+v, want %+v", got, adminSettings)
	}

	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("light")})
	if got := load(t, queries, member); !reflect.DeepEqual(got, adminSettings) {
		t.Errorf("the admin's later save reached the copy: %+v", got)
	}
}

// TestCopy_LeavesOutTheCalendarColor checks a new account does not start
// with the admin's calendar color: it takes its own from the order accounts
// were made (#4838).
func TestCopy_LeavesOutTheCalendarColor(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), CalendarColor: ptr(3)})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}

// TestCopy_LeavesOutRemindEveryone checks a new account is not reminded of
// everyone's events because the admin it was started from is (#4857).
func TestCopy_LeavesOutRemindEveryone(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), CalendarRemindEveryone: true})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}

// TestCopy_LeavesOutPhotoLocations checks a new account does not start with
// its photo locations on because the admin it was started from turned theirs
// on: each person opts in for themselves (#3572).
func TestCopy_LeavesOutPhotoLocations(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), PhotoMapEnabled: ptr(true)})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}

// TestCopy_NoSourceRow checks an admin who chose nothing leaves the new
// account with no row, so it keeps following the Quark.
func TestCopy_NoSourceRow(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	if copySettings(t, queries, admin, member) {
		t.Error("Copy from an account with no settings reported a copy")
	}
	if row, ok := stored(t, queries, member); ok {
		t.Errorf("the new account got settings: %s", row)
	}
}

// TestCopy_KeepsTheTargetsOwn checks Copy never replaces settings the target
// already has.
func TestCopy_KeepsTheTargetsOwn(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark")})
	own := usersettingsutil.Settings{ThemeMode: ptr("light")}
	save(t, queries, member, own)
	if copySettings(t, queries, admin, member) {
		t.Error("Copy over existing settings reported a copy")
	}
	if got := load(t, queries, member); !reflect.DeepEqual(got, own) {
		t.Errorf("Copy replaced the target's settings with %+v", got)
	}
}

// TestPhotoFolders_RoundTrip: an account's photo folders are decoded with
// their paths cleaned, stored, and read back; a malformed list is refused
// (#4172).
func TestPhotoFolders_RoundTrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "alice")
	got, err := usersettingsutil.Decode(strings.NewReader(
		`{"photoFolders":{"mode":"include","folders":[{"serial":"","path":"/Camera/"},{"serial":"USB-1","path":"Camera"}]}}`))
	if err != nil {
		t.Fatal(err)
	}
	save(t, queries, id, got)
	folders := load(t, queries, id).PhotoFolders
	want := []usersettingsutil.FolderRule{{Path: "Camera"}, {Serial: "USB-1", Path: "Camera"}}
	if folders == nil || folders.Mode != usersettingsutil.FolderModeInclude || !slices.Equal(folders.Folders, want) {
		t.Errorf("photo folders = %+v, want include %v", folders, want)
	}

	for _, body := range []string{
		`{"photoFolders":{"mode":"some"}}`,
		`{"photoFolders":{"folders":[{"path":"Camera"},{"path":"/Camera"}]}}`,
		`{"photoFolders":{"folders":[{"path":"Camera","color":"red"}]}}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Decode(%s) = %v, want ErrInvalid", body, err)
		}
	}
}

// TestLookBackSettings: the look-back is on until an account turns it off,
// and its dismissals are short keys, capped (#3497).
func TestLookBackSettings(t *testing.T) {
	if !(usersettingsutil.Settings{}).ShowsLookBack() {
		t.Error("an account that never chose should see the look-back")
	}
	off := false
	if (usersettingsutil.Settings{LookBackEnabled: &off}).ShowsLookBack() {
		t.Error("an account that turned it off should not")
	}
	key := usersettingsutil.LookBackKey("", "/Camera/a.jpg")
	if key != usersettingsutil.LookBackKey("", "Camera/a.jpg") || key == usersettingsutil.LookBackKey("usb1", "Camera/a.jpg") {
		t.Errorf("a key should follow the canonical path and the device: %q", key)
	}
	if err := (usersettingsutil.Settings{LookBackDismissed: []string{key}}).Validate(); err != nil {
		t.Errorf("a key LookBackKey wrote: %v", err)
	}
	for _, bad := range []string{"Camera/a.jpg", "ABCDEF0123456789", "0123"} {
		if err := (usersettingsutil.Settings{LookBackDismissed: []string{bad}}).Validate(); err == nil {
			t.Errorf("%q should be refused", bad)
		}
	}
	tooMany := make([]string, usersettingsutil.MaxLookBackDismissed+1)
	for i := range tooMany {
		tooMany[i] = key
	}
	if err := (usersettingsutil.Settings{LookBackDismissed: tooMany}).Validate(); err == nil {
		t.Error("more than MaxLookBackDismissed should be refused")
	}
}

// TestReadingHistorySettings checks reading history is on until an account
// turns it off, round-trips through Decode/Save/Load, and is left out by Copy
// (#4917).
func TestReadingHistorySettings(t *testing.T) {
	if !(usersettingsutil.Settings{}).KeepsReadingHistory() {
		t.Error("an account that never chose should keep reading history")
	}
	off, on := false, true
	if (usersettingsutil.Settings{ReadingHistoryEnabled: &off}).KeepsReadingHistory() {
		t.Error("an account that turned reading history off should not keep it")
	}
	if !(usersettingsutil.Settings{ReadingHistoryEnabled: &on}).KeepsReadingHistory() {
		t.Error("an account that turned reading history on should keep it")
	}

	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	decoded, err := usersettingsutil.Decode(strings.NewReader(`{"themeMode":"dark","readingHistoryEnabled":false}`))
	if err != nil {
		t.Fatal(err)
	}
	if decoded.KeepsReadingHistory() {
		t.Error("decoded readingHistoryEnabled=false reported KeepsReadingHistory() == true")
	}
	save(t, queries, admin, decoded)
	if got := load(t, queries, admin); got.KeepsReadingHistory() {
		t.Errorf("loaded settings = %+v, want KeepsReadingHistory() == false", got)
	}
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) || !got.KeepsReadingHistory() {
		t.Errorf("copied settings = %+v, want %+v with KeepsReadingHistory() == true", got, want)
	}
}

// TestReadingGoalsSettings checks daily and yearly reading goals start off,
// accept 1..MaxReadingDailyGoalMinutes and 1..MaxReadingYearlyGoalBooks, clear
// back to omitted on nil/unset, refuse out-of-range or mistyped values, and
// are left out by Copy (#4919).
func TestReadingGoalsSettings(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")

	for _, settings := range []usersettingsutil.Settings{
		{ReadingDailyGoalMinutes: ptr(1), ReadingYearlyGoalBooks: ptr(1)},
		{ReadingDailyGoalMinutes: ptr(30), ReadingYearlyGoalBooks: ptr(12)},
		{
			ReadingDailyGoalMinutes: ptr(usersettingsutil.MaxReadingDailyGoalMinutes),
			ReadingYearlyGoalBooks:  ptr(usersettingsutil.MaxReadingYearlyGoalBooks),
		},
	} {
		save(t, queries, admin, settings)
		if got := load(t, queries, admin); !reflect.DeepEqual(got, settings) {
			t.Errorf("Load = %+v, want %+v", got, settings)
		}
	}

	// Clearing via null or omission removes the stored fields.
	for _, body := range []string{
		`{"themeMode":"dark"}`,
		`{"themeMode":"dark","readingDailyGoalMinutes":null,"readingYearlyGoalBooks":null}`,
	} {
		decoded, err := usersettingsutil.Decode(strings.NewReader(body))
		if err != nil {
			t.Fatalf("Decode(%s): %v", body, err)
		}
		if decoded.ReadingDailyGoalMinutes != nil || decoded.ReadingYearlyGoalBooks != nil {
			t.Errorf("Decode(%s) = %+v, want nil goals", body, decoded)
		}
		save(t, queries, admin, decoded)
		row, _ := stored(t, queries, admin)
		for _, field := range []string{"readingDailyGoalMinutes", "readingYearlyGoalBooks"} {
			if strings.Contains(row, field) {
				t.Errorf("cleared settings still store %s: %s", field, row)
			}
		}
	}

	// Copy leaves out both goals while keeping other settings.
	save(t, queries, admin, usersettingsutil.Settings{
		ThemeMode:               ptr("dark"),
		ReadingDailyGoalMinutes: ptr(25),
		ReadingYearlyGoalBooks:  ptr(24),
	})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}

	// Out-of-range and mistyped values are refused by Decode and Save.
	fresh := addUser(t, queries, "fresh")
	for _, tc := range []struct {
		body     string
		settings usersettingsutil.Settings
	}{
		{`{"readingDailyGoalMinutes":0}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(0)}},
		{`{"readingDailyGoalMinutes":-15}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(-15)}},
		{`{"readingDailyGoalMinutes":1441}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(usersettingsutil.MaxReadingDailyGoalMinutes + 1)}},
		{`{"readingYearlyGoalBooks":0}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(0)}},
		{`{"readingYearlyGoalBooks":-3}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(-3)}},
		{`{"readingYearlyGoalBooks":1001}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(usersettingsutil.MaxReadingYearlyGoalBooks + 1)}},
	} {
		if got, err := usersettingsutil.Decode(strings.NewReader(tc.body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Decode(%s) = %+v, %v; want ErrInvalid", tc.body, got, err)
		}
		if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{Queries: queries, UserID: fresh, Settings: tc.settings}); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Save(%s) = %v, want ErrInvalid", tc.body, err)
		}
		if row, ok := stored(t, queries, fresh); ok {
			t.Errorf("a refused save of %s stored %s", tc.body, row)
		}
	}
	for _, body := range []string{
		`{"readingDailyGoalMinutes":15.5}`,
		`{"readingDailyGoalMinutes":"30"}`,
		`{"readingYearlyGoalBooks":12.5}`,
		`{"readingYearlyGoalBooks":"12"}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("Decode(%s) = %v, want ErrInvalid", body, err)
		}
	}
}
