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

// addUser makes an account, which a user_settings row needs, and returns its id.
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

func ptr[T any](v T) *T { return &v }

func copySettings(t *testing.T, queries db.Querier, from, to int64) bool {
	t.Helper()
	result, err := usersettingsutil.Copy(context.Background(), usersettingsutil.CopyParams{Queries: queries, FromUserID: from, ToUserID: to})
	if err != nil {
		t.Fatalf("Copy(%d, %d): %v", from, to, err)
	}
	return result.Copied
}

// TestSettings_SaveLoadAndValidation covers round-tripping, unknown fields,
// invalid saves, account deletion cascade, photo folders, reading history, and
// reading goals against one shared DB using distinct accounts per test case.
func TestSettings_SaveLoadAndValidation(t *testing.T) {
	queries := dbtest.NewDB(t).Queries

	t.Run("round-trip per account", func(t *testing.T) {
		first, second := addUser(t, queries, "rt-first"), addUser(t, queries, "rt-second")
		if got := load(t, queries, first); !reflect.DeepEqual(got, usersettingsutil.Settings{}) {
			t.Fatalf("Load with no row = %+v; want zero settings", got)
		}
		for id, themeColor := range map[int64]string{first: "teal", second: "#0ea5e9"} {
			save(t, queries, id, usersettingsutil.Settings{ThemeColor: themeColor})
			if got := load(t, queries, id); got.ThemeColor != themeColor {
				t.Errorf("Load(%d) = %+v; want theme color %q", id, got, themeColor)
			}
		}
		save(t, queries, first, usersettingsutil.Settings{})
		if got := load(t, queries, first); got.ThemeColor != "" {
			t.Errorf("theme color after clearing = %q", got.ThemeColor)
		}
	})

	t.Run("ignores unknown fields", func(t *testing.T) {
		id := addUser(t, queries, "unknown-fields")
		if err := queries.SetUserSettings(context.Background(), db.SetUserSettingsParams{UserID: id, Settings: `{"themeColor":"teal","fontSize":12}`}); err != nil {
			t.Fatal(err)
		}
		if got := load(t, queries, id); got.ThemeColor != "teal" {
			t.Errorf("Load = %+v; want theme color teal", got)
		}
	})

	t.Run("disabled notifications round-trip", func(t *testing.T) {
		id := addUser(t, queries, "notification-rt")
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
	})

	t.Run("refuses invalid settings", func(t *testing.T) {
		id := addUser(t, queries, "invalid-save")
		cases := []struct {
			name     string
			body     string
			settings usersettingsutil.Settings
		}{
			{"uppercase theme color", "", usersettingsutil.Settings{ThemeColor: "#0EA5E9"}},
			{"unknown notification type", "", usersettingsutil.Settings{DisabledNotifications: []usersettingsutil.NotificationType{"backup_complete"}}},
			{"empty notification type", "", usersettingsutil.Settings{DisabledNotifications: []usersettingsutil.NotificationType{""}}},
			{"repeated notification type", "", usersettingsutil.Settings{DisabledNotifications: []usersettingsutil.NotificationType{usersettingsutil.NotificationTypeBackupDue, usersettingsutil.NotificationTypeBackupDue}}},
			{"themeMode dim", `{"themeMode":"dim"}`, usersettingsutil.Settings{ThemeMode: ptr("dim")}},
			{"themeMode empty", `{"themeMode":""}`, usersettingsutil.Settings{ThemeMode: ptr("")}},
			{"themeMode Dark", `{"themeMode":"Dark"}`, usersettingsutil.Settings{ThemeMode: ptr("Dark")}},
			{"photoDownloadFormat jpeg", `{"photoDownloadFormat":"jpeg"}`, usersettingsutil.Settings{PhotoDownloadFormat: ptr("jpeg")}},
			{"photoDownloadFormat empty", `{"photoDownloadFormat":""}`, usersettingsutil.Settings{PhotoDownloadFormat: ptr("")}},
			{"refreshIntervalSeconds -1", `{"refreshIntervalSeconds":-1}`, usersettingsutil.Settings{RefreshIntervalSeconds: ptr(-1)}},
			{"refreshIntervalSeconds 3601", `{"refreshIntervalSeconds":3601}`, usersettingsutil.Settings{RefreshIntervalSeconds: ptr(3601)}},
			{"calendarColor -1", `{"calendarColor":-1}`, usersettingsutil.Settings{CalendarColor: ptr(-1)}},
			{"calendarColor 6", `{"calendarColor":6}`, usersettingsutil.Settings{CalendarColor: ptr(6)}},
			{"readingDailyGoalMinutes 0", `{"readingDailyGoalMinutes":0}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(0)}},
			{"readingDailyGoalMinutes -15", `{"readingDailyGoalMinutes":-15}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(-15)}},
			{"readingDailyGoalMinutes over max", `{"readingDailyGoalMinutes":1441}`, usersettingsutil.Settings{ReadingDailyGoalMinutes: ptr(usersettingsutil.MaxReadingDailyGoalMinutes + 1)}},
			{"readingYearlyGoalBooks 0", `{"readingYearlyGoalBooks":0}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(0)}},
			{"readingYearlyGoalBooks -3", `{"readingYearlyGoalBooks":-3}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(-3)}},
			{"readingYearlyGoalBooks over max", `{"readingYearlyGoalBooks":1001}`, usersettingsutil.Settings{ReadingYearlyGoalBooks: ptr(usersettingsutil.MaxReadingYearlyGoalBooks + 1)}},
		}
		for _, tc := range cases {
			if tc.body != "" {
				if got, err := usersettingsutil.Decode(strings.NewReader(tc.body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
					t.Errorf("%s: Decode(%s) = %+v, %v; want ErrInvalid", tc.name, tc.body, got, err)
				}
			}
			if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
				Queries: queries, UserID: id, Settings: tc.settings,
			}); !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("%s: Save = %v, want ErrInvalid", tc.name, err)
			}
			if row, ok := stored(t, queries, id); ok {
				t.Errorf("%s: a refused save stored %s", tc.name, row)
			}
		}
		for _, body := range []string{
			`{"documentAutoSave":"yes"}`,
			`{"refreshIntervalSeconds":1.5}`,
			`{"readingDailyGoalMinutes":15.5}`,
			`{"readingDailyGoalMinutes":"30"}`,
			`{"readingYearlyGoalBooks":12.5}`,
			`{"readingYearlyGoalBooks":"12"}`,
		} {
			if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("Decode(%s) = %v, want ErrInvalid", body, err)
			}
		}
	})

	t.Run("delete user cascades settings", func(t *testing.T) {
		first, second := addUser(t, queries, "del-first"), addUser(t, queries, "del-second")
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
	})

	t.Run("app settings round-trip", func(t *testing.T) {
		id := addUser(t, queries, "app-rt")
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
	})

	t.Run("photo folders round-trip", func(t *testing.T) {
		id := addUser(t, queries, "photo-folders")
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
	})

	t.Run("reading history", func(t *testing.T) {
		admin, member := addUser(t, queries, "rh-admin"), addUser(t, queries, "rh-member")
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
	})

	t.Run("reading goals", func(t *testing.T) {
		admin, member := addUser(t, queries, "rg-admin"), addUser(t, queries, "rg-member")
		for _, settings := range []usersettingsutil.Settings{
			{ReadingDailyGoalMinutes: ptr(1), ReadingYearlyGoalBooks: ptr(1)},
			{ReadingDailyGoalMinutes: ptr(30), ReadingYearlyGoalBooks: ptr(12)},
			{ReadingDailyGoalMinutes: ptr(usersettingsutil.MaxReadingDailyGoalMinutes), ReadingYearlyGoalBooks: ptr(usersettingsutil.MaxReadingYearlyGoalBooks)},
		} {
			save(t, queries, admin, settings)
			if got := load(t, queries, admin); !reflect.DeepEqual(got, settings) {
				t.Errorf("Load = %+v, want %+v", got, settings)
			}
		}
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
		save(t, queries, admin, usersettingsutil.Settings{
			ThemeMode: ptr("dark"), ReadingDailyGoalMinutes: ptr(25), ReadingYearlyGoalBooks: ptr(24),
		})
		if !copySettings(t, queries, admin, member) {
			t.Fatal("Copy reported nothing copied")
		}
		if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
			t.Errorf("copied settings = %+v, want %+v", got, want)
		}
	})
}

func TestCopy(t *testing.T) {
	queries := dbtest.NewDB(t).Queries

	t.Run("starts from the admins", func(t *testing.T) {
		admin, member := addUser(t, queries, "copy-start-a"), addUser(t, queries, "copy-start-m")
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
	})

	for _, tc := range []struct {
		name string
		src  usersettingsutil.Settings
		want usersettingsutil.Settings
	}{
		{"leaves out calendar color", usersettingsutil.Settings{ThemeMode: ptr("dark"), CalendarColor: ptr(3)}, usersettingsutil.Settings{ThemeMode: ptr("dark")}},
		{"leaves out remind everyone", usersettingsutil.Settings{ThemeMode: ptr("dark"), CalendarRemindEveryone: true}, usersettingsutil.Settings{ThemeMode: ptr("dark")}},
		{"leaves out photo locations", usersettingsutil.Settings{ThemeMode: ptr("dark"), PhotoMapEnabled: ptr(true)}, usersettingsutil.Settings{ThemeMode: ptr("dark")}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			admin, member := addUser(t, queries, "src-"+tc.name), addUser(t, queries, "dst-"+tc.name)
			save(t, queries, admin, tc.src)
			if !copySettings(t, queries, admin, member) {
				t.Fatal("Copy reported nothing copied")
			}
			if got := load(t, queries, member); !reflect.DeepEqual(got, tc.want) {
				t.Errorf("copied settings = %+v, want %+v", got, tc.want)
			}
		})
	}

	t.Run("no source row", func(t *testing.T) {
		admin, member := addUser(t, queries, "no-src-a"), addUser(t, queries, "no-src-m")
		if copySettings(t, queries, admin, member) {
			t.Error("Copy from an account with no settings reported a copy")
		}
		if row, ok := stored(t, queries, member); ok {
			t.Errorf("the new account got settings: %s", row)
		}
	})

	t.Run("keeps the targets own", func(t *testing.T) {
		admin, member := addUser(t, queries, "keep-a"), addUser(t, queries, "keep-m")
		save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark")})
		own := usersettingsutil.Settings{ThemeMode: ptr("light")}
		save(t, queries, member, own)
		if copySettings(t, queries, admin, member) {
			t.Error("Copy over existing settings reported a copy")
		}
		if got := load(t, queries, member); !reflect.DeepEqual(got, own) {
			t.Errorf("Copy replaced the target's settings with %+v", got)
		}
	})
}

func TestImport(t *testing.T) {
	queries := dbtest.NewDB(t).Queries

	t.Run("no directory is nothing to do", func(t *testing.T) {
		result, err := usersettingsutil.Import(context.Background(), usersettingsutil.ImportParams{Queries: queries, DataDir: t.TempDir()})
		if err != nil || result.Files != 0 {
			t.Errorf("Import with no directory = %+v, %v", result, err)
		}
	})

	t.Run("moves the files into the database", func(t *testing.T) {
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
	})
}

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

func TestDecode_DisabledNotifications(t *testing.T) {
	t.Parallel()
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

func TestDecode(t *testing.T) {
	t.Parallel()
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

func TestLookBackSettings(t *testing.T) {
	t.Parallel()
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
	if !(usersettingsutil.Settings{}).KeepsReadingHistory() {
		t.Error("an account that never chose should keep reading history")
	}
	on := true
	if (usersettingsutil.Settings{ReadingHistoryEnabled: &off}).KeepsReadingHistory() {
		t.Error("an account that turned reading history off should not keep it")
	}
	if !(usersettingsutil.Settings{ReadingHistoryEnabled: &on}).KeepsReadingHistory() {
		t.Error("an account that turned reading history on should keep it")
	}
}
