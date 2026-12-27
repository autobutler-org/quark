package auth_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

const (
	deleteAccountUser     = "testuser"
	deleteAccountPassword = "TestPassword123!"
)

// newDeleteAccountEngine builds a gin engine wired to a real on-disk database
// carrying the real migration set, with HOME redirected at a temporary
// directory so storageutil.GetDataDir resolves inside the test sandbox rather
// than at the developer's actual data directory. It returns the engine, the
// database handle, and the files directory the handler will delete.
func newDeleteAccountEngine(t *testing.T) (*gin.Engine, *sql.DB, string) {
	t.Helper()
	engine, sqlDB, filesDir, _ := newDeleteAccountEngineWithDeps(t)
	return engine, sqlDB, filesDir
}

func newDeleteAccountSetup(t *testing.T) (*db.DatabaseSqlc, string) {
	t.Helper()

	// Redirected before GetDataDir is called anywhere below: every platform
	// branch of GetDataDirForDevice derives from os.UserHomeDir.
	t.Setenv("HOME", t.TempDir())

	database := dbtest.NewDB(t)
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{
		Database: database, Files: vfstest.NewMemVFS("files"),
		Username: deleteAccountUser,
		AuthKey:  dbtest.AuthKey(deleteAccountPassword), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}

	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatalf("GetFilesDir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(filesDir, "keep.txt"), []byte("data"), 0644); err != nil {
		t.Fatalf("seed file: %v", err)
	}
	return database, filesDir
}

func newDeleteAccountEngineOverDB(database *db.DatabaseSqlc) (*gin.Engine, auth.Deps) {
	deps := auth.Deps{
		AuthRateLimiter: ratelimitutil.New(),
		Database:        database,
		Settings:        settingsutil.NewStore(database.Queries),
	}
	engine := testkit.NewTestEngine(
		// Production's requireAuth sets "username" and nothing else.
		testkit.WithUser(0, deleteAccountUser),
		testkit.WithRouter(auth.NewRouter(deps)),
	)
	return engine, deps
}

// newDeleteAccountEngineWithDeps is newDeleteAccountEngine, also returning the
// router dependencies so a test can reach the shared rate limiter.
func newDeleteAccountEngineWithDeps(t *testing.T) (*gin.Engine, *sql.DB, string, auth.Deps) {
	t.Helper()
	database, filesDir := newDeleteAccountSetup(t)
	engine, deps := newDeleteAccountEngineOverDB(database)
	return engine, database.Db, filesDir, deps
}

// deleteAccountRequest sends the caller's correct password.
func deleteAccountRequest(engine *gin.Engine, query string) *httptest.ResponseRecorder {
	return deleteAccountRequestWithBody(engine, query, `{"password":"`+dbtest.AuthKey(deleteAccountPassword)+`"}`)
}

// deleteAccountRequestWithBody sends body as the JSON request body, so a test
// can send a wrong password or none.
func deleteAccountRequestWithBody(engine *gin.Engine, query, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodDelete, "/api/v1/auth/account?"+query, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	return w
}

// decodeDeleted reads the {"deleted": {...}} envelope a successful call returns.
func decodeDeleted(t *testing.T, w *httptest.ResponseRecorder) (bool, bool, bool) {
	t.Helper()
	_, database, files, devices := decodeDeletedAspects(t, w)
	return database, files, devices
}

// decodeDeletedAspects reads all four aspects out of the envelope.
func decodeDeletedAspects(t *testing.T, w *httptest.ResponseRecorder) (bool, bool, bool, bool) {
	t.Helper()
	var body struct {
		Deleted struct {
			Account  bool `json:"account"`
			Database bool `json:"database"`
			Files    bool `json:"files"`
			Devices  bool `json:"devices"`
		} `json:"deleted"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
	}
	return body.Deleted.Account, body.Deleted.Database, body.Deleted.Files, body.Deleted.Devices
}

// sessionCount reports how many session rows survive. sessions.user_id declares
// ON DELETE CASCADE but SQLite enforces foreign keys only under PRAGMA
// foreign_keys, which nothing here sets, so this asserts the explicit session
// revocation did the work the cascade does not.
func sessionCount(t *testing.T, sqlDB *sql.DB) int {
	t.Helper()
	var count int
	if err := sqlDB.QueryRow(`SELECT count(*) FROM sessions`).Scan(&count); err != nil {
		t.Fatalf("count sessions: %v", err)
	}
	return count
}

func userCount(t *testing.T, sqlDB *sql.DB) int {
	t.Helper()
	var count int
	if err := sqlDB.QueryRow(`SELECT count(*) FROM users`).Scan(&count); err != nil {
		t.Fatalf("count users: %v", err)
	}
	return count
}

// TestDeleteAccount_ValidationAndRefusals verifies every refused request
// (missing aspect, missing/wrong/raw password, password in URL, rate limit,
// and non-boolean query flags) against one shared database, giving each test
// case its own rate limiter so attempts never spill across cases.
func TestDeleteAccount_ValidationAndRefusals(t *testing.T) {
	database, filesDir := newDeleteAccountSetup(t)
	sqlDB := database.Db
	beforeSessions := sessionCount(t, sqlDB)

	assertUntouched := func(t *testing.T) {
		t.Helper()
		if _, err := os.Stat(filepath.Join(filesDir, "keep.txt")); err != nil {
			t.Errorf("stored files should be untouched: %v", err)
		}
		if userCount(t, sqlDB) != 1 {
			t.Error("the account must survive a refused request")
		}
		if sessionCount(t, sqlDB) != beforeSessions {
			t.Error("a refused request signed the caller out")
		}
	}

	t.Run("no aspect selected", func(t *testing.T) {
		engine, _ := newDeleteAccountEngineOverDB(database)
		for _, query := range []string{
			"",
			"database=false&files=false",
			"database=false&files=false&devices=false",
			"account=false&database=false&files=false&devices=false",
		} {
			w := deleteAccountRequest(engine, query)
			if w.Code != http.StatusBadRequest {
				t.Errorf("query %q: expected 400, got %d: %s", query, w.Code, w.Body.String())
			}
		}
		assertUntouched(t)
	})

	// Holding a session is not consent (#2346). Wrong keys return 403 and raw
	// passwords return 426 (#2430).
	for _, query := range []string{"account=true", "database=true&files=true", "devices=true"} {
		for _, tc := range []struct {
			body string
			want int
		}{
			{"", http.StatusBadRequest},
			{`{}`, http.StatusBadRequest},
			{`{"password":""}`, http.StatusBadRequest},
			{`{"password":"` + dbtest.AuthKey("not-the-password") + `"}`, http.StatusForbidden},
			{`{"password":"` + dbtest.AuthKey("OtherPassword123!") + `"}`, http.StatusForbidden},
			{`{"password":"` + deleteAccountPassword + `"}`, http.StatusUpgradeRequired},
		} {
			t.Run("password/"+query+" "+tc.body, func(t *testing.T) {
				engine, _ := newDeleteAccountEngineOverDB(database)
				w := deleteAccountRequestWithBody(engine, query, tc.body)
				if w.Code != tc.want {
					t.Fatalf("expected %d, got %d: %s", tc.want, w.Code, w.Body.String())
				}
				if want := map[int]error{
					http.StatusForbidden:       authutil.ErrIncorrectPassword,
					http.StatusUpgradeRequired: authutil.ErrAppTooOld,
				}[tc.want]; want != nil {
					if got := decodeBody(t, w)["error"]; got != want.Error() {
						t.Errorf("error = %v, want %q", got, want.Error())
					}
				}
				assertUntouched(t)
			})
		}
	}

	t.Run("password never read from query", func(t *testing.T) {
		engine, _ := newDeleteAccountEngineOverDB(database)
		w := deleteAccountRequestWithBody(engine, "account=true&password="+deleteAccountPassword, "")
		if w.Code != http.StatusBadRequest {
			t.Fatalf("expected 400, got %d: %s", w.Code, w.Body.String())
		}
		assertUntouched(t)
	})

	t.Run("rate limited", func(t *testing.T) {
		engine, deps := newDeleteAccountEngineOverDB(database)
		// Spend the whole allowance of httptest.NewRequest's address, 192.0.2.1.
		if !deps.AuthRateLimiter.AllowN("192.0.2.1", ratelimitutil.DefaultBurst) {
			t.Fatal("could not spend the allowance")
		}
		w := deleteAccountRequest(engine, "account=true&files=true")
		if w.Code != http.StatusTooManyRequests {
			t.Fatalf("expected 429, got %d: %s", w.Code, w.Body.String())
		}
		assertUntouched(t)
	})

	for _, tc := range []struct {
		name  string
		query string
	}{
		{"non-boolean files", "files=not-a-bool"},
		{"non-boolean devices", "devices=sure"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			engine, _ := newDeleteAccountEngineOverDB(database)
			w := deleteAccountRequest(engine, tc.query)
			if w.Code != http.StatusBadRequest {
				t.Fatalf("expected 400, got %d: %s", w.Code, w.Body.String())
			}
			assertUntouched(t)
		})
	}
}

// TestDeleteAccount_DevicesAndFiles checks devices-only leaves local files and
// the database intact, then files-only removes files, revokes sessions,
// clears filesRetained, and stays idempotent when repeated.
func TestDeleteAccount_DevicesAndFiles(t *testing.T) {
	engine, sqlDB, filesDir := newDeleteAccountEngine(t)

	w := deleteAccountRequest(engine, "devices=true")
	if w.Code != http.StatusOK {
		t.Fatalf("devices-only: expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if dbDel, filesDel, devDel := decodeDeleted(t, w); dbDel || filesDel || !devDel {
		t.Errorf("devices-only: got database=%v files=%v devices=%v", dbDel, filesDel, devDel)
	}
	if _, err := os.Stat(filepath.Join(filesDir, "keep.txt")); err != nil {
		t.Errorf("local files must survive a devices-only reset: %v", err)
	}
	if userCount(t, sqlDB) != 1 {
		t.Error("database must survive a devices-only reset")
	}
	if _, err := sqlDB.Exec(`INSERT INTO sessions (token, user_id, expires_at) SELECT 'tok-files', id, CURRENT_TIMESTAMP + INTERVAL '1 day' FROM users WHERE username = $1`, deleteAccountUser); err != nil {
		t.Fatalf("seed session: %v", err)
	}
	if sessionCount(t, sqlDB) == 0 {
		t.Fatal("setup should have created a session to revoke")
	}

	w = deleteAccountRequest(engine, "files=true")
	if w.Code != http.StatusOK {
		t.Fatalf("files-only: expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if dbDel, filesDel, devDel := decodeDeleted(t, w); dbDel || !filesDel || devDel {
		t.Errorf("files-only: got database=%v files=%v devices=%v", dbDel, filesDel, devDel)
	}
	if decodeFilesRetained(t, w) {
		t.Error("filesRetained = true, want false for files=true")
	}
	if _, err := os.Stat(filesDir); !os.IsNotExist(err) {
		t.Errorf("files directory should be gone, stat returned %v", err)
	}
	if userCount(t, sqlDB) != 1 {
		t.Error("database should have survived a files-only delete")
	}
	if after := sessionCount(t, sqlDB); after != 0 {
		t.Errorf("expected all sessions revoked, %d remain", after)
	}

	second := deleteAccountRequest(engine, "files=true")
	if second.Code != http.StatusOK {
		t.Fatalf("repeat files-only: expected 200, got %d: %s", second.Code, second.Body.String())
	}
	if _, err := os.Stat(filesDir); !os.IsNotExist(err) {
		t.Errorf("files directory should still be gone, stat returned %v", err)
	}
}

// TestDeleteAccount_AccountOnlyLifecycle verifies account=true removes the
// caller, sessions, and profile picture while keeping the schema, files, and
// other avatars, returns to setup, and rejects a repeat with 401.
func TestDeleteAccount_AccountOnlyLifecycle(t *testing.T) {
	engine, sqlDB, filesDir := newDeleteAccountEngine(t)
	var id int64
	if err := sqlDB.QueryRow(`SELECT id FROM users WHERE username = $1`, deleteAccountUser).Scan(&id); err != nil {
		t.Fatal(err)
	}
	ownAvatar, otherAvatar := seedAvatar(t, id), seedAvatar(t, id+100)

	w := deleteAccountRequest(engine, "account=true")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if accDel, dbDel, filesDel, devDel := decodeDeletedAspects(t, w); !accDel || dbDel || filesDel || devDel {
		t.Errorf("expected account=true only, got account=%v database=%v files=%v devices=%v",
			accDel, dbDel, filesDel, devDel)
	}
	if !decodeFilesRetained(t, w) {
		t.Error("filesRetained = false, want true for account=true")
	}
	if userCount(t, sqlDB) != 0 {
		t.Error("the caller's user row should be gone")
	}
	if sessionCount(t, sqlDB) != 0 {
		t.Error("the caller's sessions should be gone")
	}
	if _, err := os.Stat(filepath.Join(filesDir, "keep.txt")); err != nil {
		t.Errorf("stored files should have survived an account-only delete: %v", err)
	}
	if _, err := sqlDB.Exec(`SELECT 1 FROM users LIMIT 1`); err != nil {
		t.Errorf("users table should still exist after an account-only delete: %v", err)
	}
	if _, err := os.Stat(ownAvatar); !os.IsNotExist(err) {
		t.Errorf("the deleted account's picture is still there (stat err %v)", err)
	}
	if _, err := os.Stat(otherAvatar); err != nil {
		t.Errorf("another account's picture went too: %v", err)
	}

	conn, err := sqlDB.Conn(context.Background())
	if err != nil {
		t.Fatalf("get connection: %v", err)
	}
	defer conn.Close()
	complete, err := authutil.IsSetupComplete(context.Background(), db.New(conn))
	if err != nil {
		t.Fatalf("IsSetupComplete: %v", err)
	}
	if complete {
		t.Error("setup should report incomplete once the last account is gone")
	}

	if repeat := deleteAccountRequest(engine, "account=true"); repeat.Code != http.StatusUnauthorized {
		t.Fatalf("second call: expected 401, got %d: %s", repeat.Code, repeat.Body.String())
	}
	if userCount(t, sqlDB) != 0 {
		t.Error("no user rows should remain")
	}
}

// TestDeleteAccount_AccountLeavesOtherUsersAndSettings verifies deleting one
// account leaves another admin's row and settings intact while dropping the
// deleted account's own settings (#1909, #2740).
func TestDeleteAccount_AccountLeavesOtherUsersAndSettings(t *testing.T) {
	engine, sqlDB, _ := newDeleteAccountEngine(t)
	own, other := seedUserSettings(t, sqlDB)
	if userCount(t, sqlDB) != 2 {
		t.Fatalf("expected 2 users before the delete, got %d", userCount(t, sqlDB))
	}

	w := deleteAccountRequest(engine, "account=true")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if userCount(t, sqlDB) != 1 {
		t.Fatalf("expected only the other user to remain, got %d rows", userCount(t, sqlDB))
	}
	survivor, err := db.New(sqlDB).GetUserByID(context.Background(), other)
	if err != nil {
		t.Fatalf("the other user's row should have survived: %v", err)
	}
	if survivor.Username != "settings-other" {
		t.Errorf("expected settings-other to survive, found %q", survivor.Username)
	}
	if n := userSettingsRows(t, sqlDB, own); n != 0 {
		t.Error("the deleted account's settings are still there")
	}
	if n := userSettingsRows(t, sqlDB, other); n != 1 {
		t.Error("another account's settings went too")
	}
}

// TestDeleteAccount_DatabaseOnlyReset verifies database=true re-migrates the
// schema, keeps stored files, and wipes all avatars, emoji, and user settings.
func TestDeleteAccount_DatabaseOnlyReset(t *testing.T) {
	engine, sqlDB, filesDir := newDeleteAccountEngine(t)
	other := seedAvatar(t, 99)
	emoji := chat.EmojiDir(storageutil.GetDataDir())
	if err := os.MkdirAll(emoji, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(emoji, "our-dog.png"), []byte("picture"), 0o644); err != nil {
		t.Fatal(err)
	}
	seedUserSettings(t, sqlDB)

	w := deleteAccountRequest(engine, "database=true")
	if w.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
	}
	if dbDel, filesDel, devDel := decodeDeleted(t, w); !dbDel || filesDel || devDel {
		t.Errorf("expected database=true only, got database=%v files=%v devices=%v", dbDel, filesDel, devDel)
	}
	if !decodeFilesRetained(t, w) {
		t.Error("filesRetained = false, want true for database=true")
	}
	if userCount(t, sqlDB) != 0 {
		t.Error("users should be gone after a database reset")
	}
	var sessions int
	if err := sqlDB.QueryRow(`SELECT count(*) FROM sessions`).Scan(&sessions); err != nil {
		t.Errorf("schema should have been re-migrated: %v", err)
	}
	if _, err := os.Stat(filepath.Join(filesDir, "keep.txt")); err != nil {
		t.Errorf("files should have survived a database-only delete: %v", err)
	}
	if _, err := os.Stat(other); !os.IsNotExist(err) {
		t.Errorf("a picture outlived the reset (stat err %v)", err)
	}
	if _, err := os.Stat(emoji); !os.IsNotExist(err) {
		t.Errorf("the emoji outlived the reset (stat err %v)", err)
	}
	if n := userSettingsRows(t, sqlDB, 0); n != 0 {
		t.Errorf("%d settings rows outlived the reset", n)
	}
}

// TestDeleteAccount_CombinedAspects covers combined delete queries and their
// filesRetained disclosures.
func TestDeleteAccount_CombinedAspects(t *testing.T) {
	for _, tc := range []struct {
		query         string
		wantAccount   bool
		wantDatabase  bool
		wantFiles     bool
		wantRetained  bool
		wantFilesGone bool
	}{
		{"database=true&files=true", false, true, true, false, true},
		{"account=true&database=true", true, true, false, true, false},
		{"account=true&files=true", true, false, true, false, true},
	} {
		t.Run(tc.query, func(t *testing.T) {
			engine, sqlDB, filesDir := newDeleteAccountEngine(t)
			w := deleteAccountRequest(engine, tc.query)
			if w.Code != http.StatusOK {
				t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
			}
			accDel, dbDel, filesDel, devDel := decodeDeletedAspects(t, w)
			if accDel != tc.wantAccount || dbDel != tc.wantDatabase || filesDel != tc.wantFiles || devDel {
				t.Errorf("deleted = (%v,%v,%v,%v), want (%v,%v,%v,false)",
					accDel, dbDel, filesDel, devDel, tc.wantAccount, tc.wantDatabase, tc.wantFiles)
			}
			if got := decodeFilesRetained(t, w); got != tc.wantRetained {
				t.Errorf("filesRetained = %v, want %v", got, tc.wantRetained)
			}
			if userCount(t, sqlDB) != 0 {
				t.Error("users should be gone")
			}
			_, err := os.Stat(filepath.Join(filesDir, "keep.txt"))
			if tc.wantFilesGone && !os.IsNotExist(err) {
				t.Errorf("files should be gone, stat returned %v", err)
			}
			if !tc.wantFilesGone && err != nil {
				t.Errorf("files should still be on disk: %v", err)
			}
		})
	}
}

// decodeFilesRetained reads the top-level flag warning that stored files
// outlived the account or database that were deleted.
func decodeFilesRetained(t *testing.T, w *httptest.ResponseRecorder) bool {
	t.Helper()
	var body struct {
		FilesRetained bool `json:"filesRetained"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatalf("unmarshal: %v\nbody: %s", err, w.Body.String())
	}
	return body.FilesRetained
}

// seedAvatar writes a stored picture for userID straight into the data
// directory and returns its path.
func seedAvatar(t *testing.T, userID int64) string {
	t.Helper()
	dir := avatarutil.Dir(storageutil.GetDataDir())
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, fmt.Sprintf("%d.jpg", userID))
	if err := os.WriteFile(path, []byte("picture"), 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

// seedUserSettings gives the test account, and a second admin it makes,
// settings of their own, and returns both ids.
func seedUserSettings(t *testing.T, sqlDB *sql.DB) (own, other int64) {
	t.Helper()
	queries := db.New(sqlDB)
	ctx := context.Background()
	user, err := queries.GetUserByUsername(ctx, deleteAccountUser)
	if err != nil {
		t.Fatal(err)
	}
	second, err := queries.CreateUser(ctx, db.CreateUserParams{Username: "settings-other", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	// An admin, so the test account is not the last one and may delete itself.
	if err := queries.SetUserAdmin(ctx, db.SetUserAdminParams{IsAdmin: 1, Username: second.Username}); err != nil {
		t.Fatal(err)
	}
	for _, userID := range []int64{user.ID, second.ID} {
		if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
			Queries: queries, UserID: userID, Settings: usersettingsutil.Settings{ThemeColor: "teal"},
		}); err != nil {
			t.Fatal(err)
		}
	}
	return user.ID, second.ID
}

// userSettingsRows counts the settings rows of one account, or of every
// account when userID is 0.
func userSettingsRows(t *testing.T, sqlDB *sql.DB, userID int64) int {
	t.Helper()
	var n int
	var err error
	if userID == 0 {
		err = sqlDB.QueryRow(`SELECT COUNT(*) FROM user_settings`).Scan(&n)
	} else {
		err = sqlDB.QueryRow(`SELECT COUNT(*) FROM user_settings WHERE user_id = $1`, userID).Scan(&n)
	}
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// TestDeleteAccount_WhatEachAspectTakesFromTheDisk: a reset leaves nothing of
// what was chosen beside the files directory (#5636), nor touches what was not.
func TestDeleteAccount_WhatEachAspectTakesFromTheDisk(t *testing.T) {
	const backupKey = "restic.key"
	fileTraces := []string{"trash/20260101-photo.jpg", "cache/thumbnails/entry", "state/cache/comics/entry"}
	databaseTraces := []string{"gdrive-tokens/tok-1.json", "chat-attachments/1/file"}

	for _, tc := range []struct {
		query string
		gone  [][]string
	}{
		{query: "account=true"},
		{query: "files=true", gone: [][]string{fileTraces}},
		{query: "database=true", gone: [][]string{databaseTraces}},
		{query: "database=true&files=true", gone: [][]string{fileTraces, databaseTraces}},
	} {
		t.Run(tc.query, func(t *testing.T) {
			engine, _, filesDir := newDeleteAccountEngine(t)
			dataDir := filepath.Dir(filesDir)
			t.Setenv(storageutil.StateDirEnvVar, filepath.Join(dataDir, "state"))
			all := slices.Concat(fileTraces, databaseTraces, []string{backupKey})
			for _, name := range all {
				p := filepath.Join(dataDir, filepath.FromSlash(name))
				if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(p, []byte("private"), 0o600); err != nil {
					t.Fatal(err)
				}
			}

			if w := deleteAccountRequest(engine, tc.query); w.Code != http.StatusOK {
				t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
			}
			gone := slices.Concat(tc.gone...)
			for _, name := range all {
				_, err := os.Stat(filepath.Join(dataDir, filepath.FromSlash(name)))
				if want := slices.Contains(gone, name); os.IsNotExist(err) != want {
					t.Errorf("%s: removed = %v, want %v", name, os.IsNotExist(err), want)
				}
			}
		})
	}
}

// TestDeleteAccount_LastAdminRules drives account=true from the only active
// admin (#1909): refused with 409 while another account remains, touching
// nothing, not even the caller's session; accepted when only a pending request
// remains, which goes too and returns the Quark to setup.
func TestDeleteAccount_LastAdminRules(t *testing.T) {
	addOther := func(t *testing.T, queries db.Querier, status string) {
		t.Helper()
		ctx := context.Background()
		hash := dbtest.BcryptHash(t, "OtherPassword123!")
		if _, err := queries.CreateUser(ctx, db.CreateUserParams{Username: "other-user", PasswordHash: hash, RecoveryPhraseHash: hash}); err != nil {
			t.Fatal(err)
		}
		if status != authutil.StatusActive {
			if _, err := queries.SetUserStatus(ctx, db.SetUserStatusParams{Username: "other-user", FromStatus: authutil.StatusActive, ToStatus: status}); err != nil {
				t.Fatal(err)
			}
		}
	}

	t.Run("another account remains", func(t *testing.T) {
		engine, sqlDB, _ := newDeleteAccountEngine(t)
		addOther(t, db.New(sqlDB), authutil.StatusActive)
		before := sessionCount(t, sqlDB)

		w := deleteAccountRequest(engine, "account=true")
		if w.Code != http.StatusConflict {
			t.Fatalf("expected 409, got %d: %s", w.Code, w.Body.String())
		}
		if got := decodeBody(t, w)["error"]; got != authutil.ErrLastAdmin.Error() {
			t.Errorf("error = %v, want %q", got, authutil.ErrLastAdmin.Error())
		}
		if userCount(t, sqlDB) != 2 {
			t.Error("a refused delete removed an account")
		}
		if sessionCount(t, sqlDB) != before {
			t.Error("a refused delete signed the caller out")
		}
	})

	t.Run("only a pending request remains", func(t *testing.T) {
		engine, sqlDB, _ := newDeleteAccountEngine(t)
		addOther(t, db.New(sqlDB), authutil.StatusPending)

		w := deleteAccountRequest(engine, "account=true")
		if w.Code != http.StatusOK {
			t.Fatalf("expected 200, got %d: %s", w.Code, w.Body.String())
		}
		if userCount(t, sqlDB) != 0 {
			t.Errorf("expected no accounts left, got %d", userCount(t, sqlDB))
		}
		if !decodeFilesRetained(t, w) {
			t.Error("filesRetained should be true: the files outlived the last account")
		}
	})
}
