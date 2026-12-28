package authutil_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// statusKey and statusRecoveryKey are the auth key and recovery key every
// mkStatusUser account has.
var statusKey, statusRecoveryKey = authKeyOf(5), authKeyOf(6)

// mkStatusUser creates an account with statusKey and statusRecoveryKey, then
// moves it to status.
func mkStatusUser(t *testing.T, q db.Querier, name, status string) {
	t.Helper()
	ctx := context.Background()
	keyHash, err := authutil.HashKey(statusKey)
	if err != nil {
		t.Fatal(err)
	}
	recoveryHash, err := authutil.HashKey(statusRecoveryKey)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.CreateUser(ctx, db.CreateUserParams{Username: name, AuthKeyHash: keyHash, RecoveryKeyHash: recoveryHash}); err != nil {
		t.Fatalf("create %s: %v", name, err)
	}
	setStatus(t, q, name, authutil.StatusActive, status)
}

func setStatus(t *testing.T, q db.Querier, name, from, to string) {
	t.Helper()
	if from == to {
		return
	}
	n, err := q.SetUserStatus(context.Background(), db.SetUserStatusParams{Username: name, FromStatus: from, ToStatus: to})
	if err != nil || n != 1 {
		t.Fatalf("set %s %s -> %s: rows=%d err=%v", name, from, to, n, err)
	}
}

// TestLogin_RefusesByStatusAfterPassword checks a pending or disabled account
// with the right password gets its own error, and with a wrong one gets the
// same "invalid credentials" as a stranger, so the status leaks nothing.
func TestLogin_RefusesByStatusAfterPassword(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkStatusUser(t, q, "waiting", authutil.StatusPending)
	mkStatusUser(t, q, "off", authutil.StatusDisabled)
	mkStatusUser(t, q, "on", authutil.StatusActive)

	for _, tc := range []struct {
		user string
		want error
	}{
		{"waiting", authutil.ErrAccountPending},
		{"off", authutil.ErrAccountDisabled},
	} {
		if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: tc.user, AuthKey: statusKey}); !errors.Is(err, tc.want) {
			t.Errorf("login %s with the right password = %v, want %v", tc.user, err, tc.want)
		}
		_, err := authutil.Login(ctx, q, authutil.LoginParams{Username: tc.user, AuthKey: authKeyOf(0)})
		if err == nil || err.Error() != "invalid credentials" {
			t.Errorf("login %s with a wrong password = %v, want invalid credentials", tc.user, err)
		}
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "on", AuthKey: statusKey}); err != nil {
		t.Errorf("active account login: %v", err)
	}
}

// TestSessionsAndBasicAuth_RefuseInactive checks a session issued while the
// account was active stops working once it is disabled, and basic auth refuses
// it too. The app's status call then sees an anonymous caller.
func TestSessionsAndBasicAuth_RefuseInactive(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkStatusUser(t, q, "bob", authutil.StatusActive)
	login, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: statusKey})
	if err != nil {
		t.Fatal(err)
	}
	setStatus(t, q, "bob", authutil.StatusActive, authutil.StatusDisabled)

	if _, _, err := authutil.ValidateSession(ctx, q, login.SessionToken); err == nil {
		t.Error("a disabled account's session still validates")
	}
	if _, _, err := authutil.ValidateBasicAuth(ctx, q, "bob", statusKey); !errors.Is(err, authutil.ErrAccountDisabled) {
		t.Errorf("basic auth for a disabled account = %v, want ErrAccountDisabled", err)
	}
	status, err := authutil.GetAuthStatus(ctx, q, authutil.GetAuthStatusParams{SessionToken: login.SessionToken})
	if err != nil {
		t.Fatal(err)
	}
	if status.Authenticated {
		t.Error("auth status treats a disabled account's session as signed in")
	}

	setStatus(t, q, "bob", authutil.StatusDisabled, authutil.StatusActive)
	if _, _, err := authutil.ValidateSession(ctx, q, login.SessionToken); err != nil {
		t.Errorf("re-enabled account's unexpired session: %v", err)
	}
}

// TestRecover_RefusesPending checks the right phrase for a pending account is
// refused with ErrAccountPending and changes nothing.
func TestRecover_RefusesPending(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkStatusUser(t, q, "waiting", authutil.StatusPending)

	_, err := authutil.Recover(ctx, database, authutil.RecoverParams{Username: "waiting", RecoveryKey: statusRecoveryKey, NewAuthKey: authKeyOf(0), SaltSecret: saltSecret})
	if !errors.Is(err, authutil.ErrAccountPending) {
		t.Fatalf("recover pending = %v, want ErrAccountPending", err)
	}
	setStatus(t, q, "waiting", authutil.StatusPending, authutil.StatusActive)
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "waiting", AuthKey: statusKey}); err != nil {
		t.Errorf("the refused recover changed the password: %v", err)
	}
}

// TestDemoteFromAdmin_CountsOnlyActiveAdmins checks a disabled admin does not
// stand in for the last active one.
func TestDemoteFromAdmin_CountsOnlyActiveAdmins(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkUser(t, q, "boss", true)
	mkUser(t, q, "sleeping", true)
	setStatus(t, q, "sleeping", authutil.StatusActive, authutil.StatusDisabled)

	if err := authutil.DemoteFromAdmin(ctx, database, "boss"); !errors.Is(err, authutil.ErrLastAdmin) {
		t.Errorf("demote the only active admin = %v, want ErrLastAdmin", err)
	}
}

// TestPromoteToAdmin_OnlyActive checks a pending or disabled account cannot be
// promoted, and neither can a username with no account.
func TestPromoteToAdmin_OnlyActive(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	mkStatusUser(t, q, "waiting", authutil.StatusPending)
	mkStatusUser(t, q, "off", authutil.StatusDisabled)

	for _, name := range []string{"waiting", "off", "nobody"} {
		if err := authutil.PromoteToAdmin(ctx, q, name); !errors.Is(err, authutil.ErrUserNotFound) {
			t.Errorf("promote %s = %v, want ErrUserNotFound", name, err)
		}
	}
	count, err := q.CountActiveAdmins(ctx)
	if err != nil || count != 0 {
		t.Errorf("active admins = %d (err %v), want 0", count, err)
	}
}

// TestSetup_ValidatesUsername checks the username rule for new accounts. It
// names a folder and a URL segment, so traversal, slashes and a leading dot are
// out.
func TestSetup_ValidatesUsername(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"", "Admin", "../x", "a/b", ".trash", "-dash", "has space", strings.Repeat("a", 33)} {
		t.Run(name, func(t *testing.T) {
			database := newTestDB(t)
			_, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: name, AuthKey: dbtest.AuthKey("long-enough"), SaltSecret: dbtest.SaltSecret})
			if !errors.Is(err, authutil.ErrInvalidUsername) {
				t.Errorf("Setup(%q) = %v, want ErrInvalidUsername", name, err)
			}
		})
	}
	for _, name := range []string{"admin", "j.doe", "a_b-c", "7", strings.Repeat("a", 32)} {
		t.Run(name, func(t *testing.T) {
			database := newTestDB(t)
			if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"), Username: name, AuthKey: dbtest.AuthKey("long-enough"), SaltSecret: dbtest.SaltSecret}); err != nil {
				t.Errorf("Setup(%q): %v", name, err)
			}
		})
	}
}

type internalDevice struct{ mountPoint string }

func (d internalDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: d.mountPoint, IsInternal: true}}, nil
}

// createUserFixture is a set-up Quark with one internal device whose files
// namespace the created folders land in. filesDir is that namespace's
// directory on disk, for a test to look at or put something in the way.
type createUserFixture struct {
	database *db.DatabaseSqlc
	storage  *storageutil.StorageService
	files    vfs.VFS
	filesDir string
}

func newCreateUserFixture(t *testing.T) createUserFixture {
	t.Helper()
	return newCreateUserFixtureWith(t, nil)
}

// newCreateUserFixtureWith runs beforeSetup on the files directory before the
// founder is set up, so a test can put something there first.
func newCreateUserFixtureWith(t *testing.T, beforeSetup func(filesDir string)) createUserFixture {
	t.Helper()
	mountPoint := t.TempDir()
	if err := os.MkdirAll(filepath.Join(mountPoint, "quark", "data", "files"), 0o755); err != nil {
		t.Fatal(err)
	}
	storage := storageutil.NewStorageService(internalDevice{mountPoint: mountPoint})
	devices, err := storage.GetManagedDevices()
	if err != nil || len(devices) != 1 {
		t.Fatalf("GetManagedDevices = %v, %v", devices, err)
	}
	if beforeSetup != nil {
		beforeSetup(devices[0].FilesDir)
	}
	database := dbtest.NewDB(t)
	files := vfs.NewStorageServiceVFS(storage, vfs.FilesNamespace(""))
	setupFounder(t, database, files)
	return createUserFixture{database: database, storage: storage, files: files, filesDir: devices[0].FilesDir}
}

func (f createUserFixture) create(username string) (authutil.CreateUserResult, error) {
	return authutil.CreateUser(context.Background(), authutil.CreateUserParams{
		Database: f.database,
		Username: username,
		AuthKey:  dbtest.AuthKey("initial-password"), SaltSecret: dbtest.SaltSecret,
		Files: f.files,
	})
}

func (f createUserFixture) userCount(t *testing.T) int {
	t.Helper()
	var count int
	if err := f.database.Db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&count); err != nil {
		t.Fatal(err)
	}
	return count
}

// TestCreateUser_RecoveryKeyFromFirstLogin checks an admin-created account is
// active with no recovery credential, cannot recover until its client gives it
// a recovery key, is told so at every sign-in until then, and is handed no
// phrase by the Quark (#2430).
func TestCreateUser_RecoveryKeyFromFirstLogin(t *testing.T) {
	t.Parallel()
	f := newCreateUserFixture(t)
	ctx := context.Background()
	q := f.database.Queries

	result, err := f.create("bob")
	if err != nil {
		t.Fatalf("CreateUser: %v", err)
	}
	user, err := q.GetUserByID(ctx, result.UserID)
	if err != nil {
		t.Fatal(err)
	}
	if user.Status != authutil.StatusActive || user.IsAdmin != 0 || user.RecoveryPhraseHash != "" || user.RecoveryKeyHash != "" {
		t.Errorf("created account status=%q admin=%d, want active, non-admin, no recovery credential", user.Status, user.IsAdmin)
	}
	if result.FolderPath != "users/bob" {
		t.Errorf("FolderPath = %q, want users/bob", result.FolderPath)
	}

	recoverBob := func() error {
		_, err := authutil.Recover(ctx, f.database, authutil.RecoverParams{Username: "bob", RecoveryKey: dbtest.AuthKey("bob-phrase"), NewAuthKey: dbtest.AuthKey("another-password"), SaltSecret: dbtest.SaltSecret})
		return err
	}
	if err := recoverBob(); err == nil || err.Error() != "invalid recovery phrase" {
		t.Errorf("recover before a recovery key = %v, want invalid recovery phrase", err)
	}
	for range 2 {
		login, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("initial-password")})
		if err != nil || !login.LegacyRecovery {
			t.Fatalf("login before a recovery key = %+v, %v; want legacyRecovery", login, err)
		}
	}
	if _, err := authutil.SetRecoveryKey(ctx, f.database, authutil.SetRecoveryKeyParams{UserID: result.UserID, RecoveryKey: dbtest.AuthKey("bob-phrase")}); err != nil {
		t.Fatal(err)
	}
	if err := recoverBob(); err != nil {
		t.Errorf("recover with the key: %v", err)
	}
}

// TestCreateUser_PrivateFolder checks the home is made at users/<username> and
// owned by the new account through the access layer, and nobody else's. A
// top-level folder of the same name is a different namespace now (#2016), so it
// neither blocks the account nor becomes readable.
func TestCreateUser_PrivateFolder(t *testing.T) {
	t.Parallel()
	f := newCreateUserFixture(t)
	ctx := context.Background()

	if err := os.Mkdir(filepath.Join(f.filesDir, "bob"), 0o755); err != nil {
		t.Fatal(err)
	}

	result, err := f.create("bob")
	if err != nil {
		t.Fatalf("CreateUser with a top-level folder of the same name: %v", err)
	}
	if result.FolderPath != "users/bob" {
		t.Errorf("FolderPath = %q, want users/bob", result.FolderPath)
	}
	if info, err := os.Stat(filepath.Join(f.filesDir, "users", "bob")); err != nil || !info.IsDir() {
		t.Fatalf("private folder: %v", err)
	}
	loaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  f.database,
		Storage:   f.storage,
		Principal: accessutil.Principal{UserID: result.UserID},
	})
	if err != nil {
		t.Fatal(err)
	}
	if check := loaded.Access.Check("", "users/bob/notes.txt", accessutil.Owner); !check.Allowed {
		t.Errorf("new account's access to its home = %+v, want owner", check)
	}
	if check := loaded.Access.Check("", "bob", accessutil.Read); check.Readable {
		t.Error("new account can read the top-level folder that shares its name")
	}
	if check := loaded.Access.Check("", "users/carol", accessutil.Read); check.Readable {
		t.Error("new account can read another account's home")
	}
	// Each home is the only grant it carries: users/ itself gets none, and
	// breadcrumb visibility is what shows the path to someone granted beneath
	// it. The founder's home is there too, because every account gets one.
	var granted string
	if err := f.database.Db.QueryRow(`SELECT STRING_AGG(rel_path, ',' ORDER BY rel_path) FROM path_access`).Scan(&granted); err != nil {
		t.Fatal(err)
	}
	if granted != "users/admin,users/bob" {
		t.Errorf("path_access holds %q, want only the two homes", granted)
	}
}

// TestCreateUser_RefusalsLeaveNothing checks a taken name, an invalid name
// and a reserved name are refused with no account row.
func TestCreateUser_RefusalsLeaveNothing(t *testing.T) {
	t.Parallel()
	f := newCreateUserFixture(t)
	before := f.userCount(t)

	if _, err := f.create("admin"); !errors.Is(err, authutil.ErrUsernameTaken) {
		t.Errorf("taken name = %v, want ErrUsernameTaken", err)
	}
	for _, name := range []string{"../x", "a/b", ".trash"} {
		if _, err := f.create(name); !errors.Is(err, authutil.ErrInvalidUsername) {
			t.Errorf("create %q = %v, want ErrInvalidUsername", name, err)
		}
	}
	// @everyone mentions every member of a chat channel (#4293).
	if _, err := f.create("everyone"); !errors.Is(err, authutil.ErrReservedUsername) {
		t.Errorf("create everyone = %v, want ErrReservedUsername", err)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(f.filesDir), "x")); !os.IsNotExist(err) {
		t.Errorf("../x made a folder outside the files directory: %v", err)
	}
	if after := f.userCount(t); after != before {
		t.Errorf("refusals left %d account rows, want %d", after, before)
	}
	// Only the founder's own home, made when the Quark was set up.
	var granted string
	if err := f.database.Db.QueryRow(`SELECT STRING_AGG(rel_path, ',' ORDER BY rel_path) FROM path_access`).Scan(&granted); err != nil {
		t.Fatal(err)
	}
	if granted != "users/admin" {
		t.Errorf("refusals left path_access holding %q, want only users/admin", granted)
	}
}

func userID(t *testing.T, q db.Querier, name string) int64 {
	t.Helper()
	user, err := q.GetUserByUsername(context.Background(), name)
	if err != nil {
		t.Fatalf("look up %s: %v", name, err)
	}
	return user.ID
}

// TestDisableUser_EndsSessionsAndKeepsOwnership checks turning an account off
// ends its sessions and refuses its sign-in, leaves everyone else signed in,
// keeps its access rows, and that turning it back on restores sign-in.
func TestDisableUser_EndsSessionsAndKeepsOwnership(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkStatusUser(t, q, "bob", authutil.StatusActive)
	adminID, bobID := userID(t, q, "admin"), userID(t, q, "bob")

	bobLogin, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: statusKey})
	if err != nil {
		t.Fatal(err)
	}
	adminLogin, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "admin", AuthKey: dbtest.AuthKey("admin-password")})
	if err != nil {
		t.Fatal(err)
	}
	if err := q.SetUserPathAccess(ctx, db.SetUserPathAccessParams{RelPath: "bob", UserID: sql.NullInt64{Int64: bobID, Valid: true}, Level: "owner"}); err != nil {
		t.Fatal(err)
	}

	if _, err := authutil.DisableUser(ctx, authutil.DisableUserParams{Database: database, ActorUserID: adminID, Username: "bob"}); err != nil {
		t.Fatalf("DisableUser: %v", err)
	}
	if sessions, _ := q.ListActiveSessionsForUser(ctx, bobID); len(sessions) != 0 {
		t.Errorf("disabled account kept %d sessions", len(sessions))
	}
	if _, _, err := authutil.ValidateSession(ctx, q, bobLogin.SessionToken); err == nil {
		t.Error("disabled account's session still validates")
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: statusKey}); !errors.Is(err, authutil.ErrAccountDisabled) {
		t.Errorf("login after disable = %v, want ErrAccountDisabled", err)
	}
	if _, _, err := authutil.ValidateSession(ctx, q, adminLogin.SessionToken); err != nil {
		t.Errorf("the admin's session ended too: %v", err)
	}
	user, err := q.GetUserByID(ctx, bobID)
	if err != nil {
		t.Errorf("look up disabled account: %v", err)
	} else if user.Status != authutil.StatusDisabled {
		t.Errorf("disabled account status = %s, want disabled", user.Status)
	}
	rows, err := q.ListPathAccessForUser(ctx, sql.NullInt64{Int64: bobID, Valid: true})
	if err != nil || len(rows) != 1 {
		t.Errorf("disabled account's access rows = %v, %v; want its owner row kept", rows, err)
	}
	if _, err := authutil.DisableUser(ctx, authutil.DisableUserParams{Database: database, ActorUserID: adminID, Username: "bob"}); !errors.Is(err, authutil.ErrUserNotFound) {
		t.Errorf("disable twice = %v, want ErrUserNotFound", err)
	}

	if _, err := authutil.EnableUser(ctx, q, authutil.EnableUserParams{Username: "bob"}); err != nil {
		t.Fatalf("EnableUser: %v", err)
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: statusKey}); err != nil {
		t.Errorf("login after enable: %v", err)
	}
	if _, err := authutil.EnableUser(ctx, q, authutil.EnableUserParams{Username: "bob"}); !errors.Is(err, authutil.ErrUserNotFound) {
		t.Errorf("enable an active account = %v, want ErrUserNotFound", err)
	}
	if _, err := q.GetUserByID(ctx, 9999); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("missing account lookup = %v, want ErrNoRows", err)
	}
}

// TestDisableUser_Refusals checks an admin cannot turn off their own account,
// an account that is not active cannot be turned off, and the only active
// admin cannot be turned off until a second one exists.
func TestDisableUser_Refusals(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkStatusUser(t, q, "member", authutil.StatusActive)
	mkStatusUser(t, q, "waiting", authutil.StatusPending)
	adminID, memberID := userID(t, q, "admin"), userID(t, q, "member")
	disable := func(actor int64, username string) error {
		_, err := authutil.DisableUser(ctx, authutil.DisableUserParams{Database: database, ActorUserID: actor, Username: username})
		return err
	}

	if err := disable(adminID, "admin"); !errors.Is(err, authutil.ErrSelfAction) {
		t.Errorf("disable self = %v, want ErrSelfAction", err)
	}
	for _, name := range []string{"nobody", "waiting"} {
		if err := disable(adminID, name); !errors.Is(err, authutil.ErrUserNotFound) {
			t.Errorf("disable %s = %v, want ErrUserNotFound", name, err)
		}
	}
	if err := disable(memberID, "admin"); !errors.Is(err, authutil.ErrLastAdmin) {
		t.Errorf("disable the only active admin = %v, want ErrLastAdmin", err)
	}
	user, err := q.GetUserByID(ctx, adminID)
	if err != nil || user.Status != authutil.StatusActive {
		t.Fatal("a refused disable turned the admin off")
	}

	mkUser(t, q, "deputy", true)
	if err := disable(memberID, "admin"); err != nil {
		t.Errorf("disable an admin with another active admin: %v", err)
	}
}

func grantRow(t *testing.T, q db.Querier, userID int64, rel, level string) {
	t.Helper()
	if err := q.SetUserPathAccess(context.Background(), db.SetUserPathAccessParams{
		RelPath: rel, UserID: sql.NullInt64{Int64: userID, Valid: true}, Level: level,
	}); err != nil {
		t.Fatalf("grant %s %s: %v", rel, level, err)
	}
}

// levels maps each path a user has a direct row on to that row's level.
func levels(t *testing.T, database *db.DatabaseSqlc, userID int64) map[string]string {
	t.Helper()
	rows, err := database.Db.Query(`SELECT rel_path, level FROM path_access WHERE user_id = $1`, userID)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	got := map[string]string{}
	for rows.Next() {
		var rel, level string
		if err := rows.Scan(&rel, &level); err != nil {
			t.Fatal(err)
		}
		got[rel] = level
	}
	return got
}

func count(t *testing.T, database *db.DatabaseSqlc, query string, args ...any) int {
	t.Helper()
	var n int
	if err := database.Db.QueryRow(query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// TestDeleteUser_ReassignsOwnerRowsToActor checks an admin's delete hands every
// owned path to that admin, including one in the trash and one the admin
// already had a row on, and drops the account's other rows, group memberships,
// sessions, vault and row.
func TestDeleteUser_ReassignsOwnerRowsToActor(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkStatusUser(t, q, "bob", authutil.StatusActive)
	adminID, bobID := userID(t, q, "admin"), userID(t, q, "bob")

	grantRow(t, q, bobID, "bob", "owner")
	grantRow(t, q, bobID, ".trash/20260914-1/report.txt", "owner")
	grantRow(t, q, bobID, "shared", "owner")
	grantRow(t, q, adminID, "shared", "read")
	grantRow(t, q, bobID, "family", "read")
	grantRow(t, q, bobID, "projects", "write")
	if _, err := database.Db.Exec(`INSERT INTO groups (name) VALUES ('kids')`); err != nil {
		t.Fatal(err)
	}
	if _, err := database.Db.Exec(`INSERT INTO group_members (group_id, user_id) SELECT id, $1 FROM groups WHERE name = 'kids'`, bobID); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: statusKey}); err != nil {
		t.Fatal(err)
	}
	if _, err := q.CreateVaultKey(ctx, db.CreateVaultKeyParams{UserID: bobID, WrappedByPassword: []byte{1}, SaltPw: []byte{2}, KdfParams: "{}"}); err != nil {
		t.Fatal(err)
	}
	if _, err := q.CreateVaultItem(ctx, db.CreateVaultItemParams{UserID: bobID, Ciphertext: []byte{3}, Nonce: []byte{4}, FormatVersion: 1}); err != nil {
		t.Fatal(err)
	}

	result, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, ActorUserID: adminID, Username: "bob"})
	if err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	if result.HeirUserID != adminID || result.OwnerRowsReassigned != 3 || result.SetupReset {
		t.Errorf("result = %+v, want heir %d, 3 reassigned, no reset", result, adminID)
	}
	// The admin's own home is in there as well, because setup gives every
	// account one (#1908); the other three are what they inherited from bob.
	want := map[string]string{"bob": "owner", ".trash/20260914-1/report.txt": "owner", "shared": "owner", "users/admin": "owner"}
	got := levels(t, database, adminID)
	if len(got) != len(want) {
		t.Errorf("admin's rows = %v, want %v", got, want)
	}
	for rel, level := range want {
		if got[rel] != level {
			t.Errorf("admin's %s = %q, want %q", rel, got[rel], level)
		}
	}
	for what, query := range map[string]string{
		"access rows":       `SELECT COUNT(*) FROM path_access WHERE user_id = $1`,
		"group memberships": `SELECT COUNT(*) FROM group_members WHERE user_id = $1`,
		"sessions":          `SELECT COUNT(*) FROM sessions WHERE user_id = $1`,
		"account row":       `SELECT COUNT(*) FROM users WHERE id = $1`,
		"vault keys":        `SELECT COUNT(*) FROM vault_keys WHERE user_id = $1`,
		"vault items":       `SELECT COUNT(*) FROM vault_items WHERE user_id = $1`,
	} {
		if n := count(t, database, query, bobID); n != 0 {
			t.Errorf("deleted account left %d %s", n, what)
		}
	}
}

// TestDeleteUser_SelfServiceHeirIsOldestActiveAdmin checks an account deleting
// itself hands its paths to the longest-standing admin that is still active,
// skipping one that is turned off.
func TestDeleteUser_SelfServiceHeirIsOldestActiveAdmin(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkUser(t, q, "deputy", true)
	mkStatusUser(t, q, "bob", authutil.StatusActive)
	setStatus(t, q, "admin", authutil.StatusActive, authutil.StatusDisabled)
	deputyID, bobID := userID(t, q, "deputy"), userID(t, q, "bob")
	grantRow(t, q, bobID, "bob", "owner")

	result, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "bob"})
	if err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	if result.HeirUserID != deputyID || result.OwnerRowsReassigned != 1 {
		t.Errorf("result = %+v, want heir deputy (%d) with 1 row", result, deputyID)
	}
	if got := levels(t, database, deputyID); got["bob"] != "owner" {
		t.Errorf("deputy's rows = %v, want owner of bob", got)
	}
}

// TestDeleteUser_LastAdminRules checks the only active admin deleting
// themselves: refused while an active or disabled account remains, and allowed
// when only pending requests remain, which go too and return the Quark to
// setup.
func TestDeleteUser_LastAdminRules(t *testing.T) {
	t.Parallel()
	for _, other := range []string{authutil.StatusActive, authutil.StatusDisabled} {
		t.Run("with an "+other+" account", func(t *testing.T) {
			database := dbtest.NewDB(t)
			q := database.Queries
			setupFounder(t, database, vfstest.NewMemVFS("files"))
			mkStatusUser(t, q, "member", other)

			_, err := authutil.DeleteUser(context.Background(), authutil.DeleteUserParams{Database: database, Username: "admin"})
			if !errors.Is(err, authutil.ErrLastAdmin) {
				t.Fatalf("DeleteUser = %v, want ErrLastAdmin", err)
			}
			if n := count(t, database, `SELECT COUNT(*) FROM users`); n != 2 {
				t.Errorf("refused delete left %d accounts, want 2", n)
			}
		})
	}

	t.Run("with only pending requests", func(t *testing.T) {
		database := dbtest.NewDB(t)
		q := database.Queries
		ctx := context.Background()
		setupFounder(t, database, vfstest.NewMemVFS("files"))
		mkStatusUser(t, q, "asker", authutil.StatusPending)

		result, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, Username: "admin"})
		if err != nil {
			t.Fatalf("DeleteUser: %v", err)
		}
		if !result.SetupReset || result.HeirUserID != 0 {
			t.Errorf("result = %+v, want a setup reset with no heir", result)
		}
		if complete, _ := authutil.IsSetupComplete(ctx, q); complete {
			t.Error("the Quark did not return to setup")
		}
	})

	t.Run("with a second active admin", func(t *testing.T) {
		database := dbtest.NewDB(t)
		q := database.Queries
		setupFounder(t, database, vfstest.NewMemVFS("files"))
		mkUser(t, q, "deputy", true)

		result, err := authutil.DeleteUser(context.Background(), authutil.DeleteUserParams{Database: database, Username: "admin"})
		if err != nil {
			t.Fatalf("DeleteUser: %v", err)
		}
		if result.HeirUserID != userID(t, q, "deputy") || result.SetupReset {
			t.Errorf("result = %+v, want deputy as heir and no reset", result)
		}
	})
}

// TestDeleteUser_AdminRefusals checks an admin cannot delete their own account
// through the admin path, and an unknown username is ErrUserNotFound.
func TestDeleteUser_AdminRefusals(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkUser(t, q, "deputy", true)
	adminID := userID(t, q, "admin")

	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, ActorUserID: adminID, Username: "admin"}); !errors.Is(err, authutil.ErrSelfAction) {
		t.Errorf("delete self = %v, want ErrSelfAction", err)
	}
	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, ActorUserID: adminID, Username: "nobody"}); !errors.Is(err, authutil.ErrUserNotFound) {
		t.Errorf("delete unknown = %v, want ErrUserNotFound", err)
	}
}

// TestDeleteUser_HandsPublishedFeedsToActor checks deleting the admin who
// published a feed to a group keeps the feed, its groups, its entries and
// every other account's state on it, hands the row to the admin doing the
// delete, and still removes the deleted admin's personal feeds. When the heir
// subscribes to the same address the delete is refused and changes nothing.
func TestDeleteUser_HandsPublishedFeedsToActor(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))
	mkStatusUser(t, q, "bob", authutil.StatusActive)
	mkStatusUser(t, q, "carol", authutil.StatusActive)
	for _, name := range []string{"bob", "carol"} {
		if err := authutil.PromoteToAdmin(ctx, q, name); err != nil {
			t.Fatal(err)
		}
	}
	adminID, bobID, carolID := userID(t, q, "admin"), userID(t, q, "bob"), userID(t, q, "carol")
	family, err := q.CreateGroup(ctx, "family")
	if err != nil {
		t.Fatal(err)
	}

	published, err := q.CreateFeed(ctx, db.CreateFeedParams{UserID: bobID, Url: "https://203.0.113.5/town.xml"})
	if err != nil {
		t.Fatal(err)
	}
	if n, err := q.AddFeedGroups(ctx, db.AddFeedGroupsParams{FeedID: published.ID, GroupIds: fmt.Sprintf("[%d]", family.ID)}); err != nil || n != 1 {
		t.Fatalf("AddFeedGroups = %d %v", n, err)
	}
	personal, err := q.CreateFeed(ctx, db.CreateFeedParams{UserID: bobID, Url: "https://203.0.113.5/own.xml"})
	if err != nil {
		t.Fatal(err)
	}
	entryID, err := q.InsertFeedEntryIfAbsent(ctx, db.InsertFeedEntryIfAbsentParams{FeedID: published.ID, Guid: "g1"})
	if err != nil {
		t.Fatal(err)
	}
	if err := q.UpsertFeedEntryStarred(ctx, db.UpsertFeedEntryStarredParams{UserID: carolID, EntryID: entryID, Starred: true}); err != nil {
		t.Fatal(err)
	}

	// Carol subscribes to the address herself: deleting bob as carol would
	// give her two rows for it, so it is refused.
	if _, err := q.CreateFeed(ctx, db.CreateFeedParams{UserID: carolID, Url: "https://203.0.113.5/town.xml"}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, ActorUserID: carolID, Username: "bob"}); !errors.Is(err, authutil.ErrPublishedFeedConflict) {
		t.Fatalf("DeleteUser by carol = %v, want ErrPublishedFeedConflict", err)
	}
	if n := count(t, database, `SELECT COUNT(*) FROM users WHERE id = $1`, bobID); n != 1 {
		t.Fatal("a refused delete removed bob")
	}

	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: database, ActorUserID: adminID, Username: "bob"}); err != nil {
		t.Fatalf("DeleteUser: %v", err)
	}
	if n := count(t, database, `SELECT COUNT(*) FROM feeds AS f JOIN feed_groups AS fg ON fg.feed_id = f.id WHERE f.id = $1 AND f.user_id = $2 AND fg.group_id = $3`, published.ID, adminID, family.ID); n != 1 {
		t.Errorf("published feed not handed to the admin with its group (%d rows)", n)
	}
	if n := count(t, database, `SELECT COUNT(*) FROM feeds WHERE id = $1`, personal.ID); n != 0 {
		t.Errorf("deleted admin's personal feed survived")
	}
	if n := count(t, database, `SELECT COUNT(*) FROM feed_entry_states WHERE user_id = $1 AND entry_id = $2 AND starred`, carolID, entryID); n != 1 {
		t.Errorf("carol's state on the published entry was lost")
	}
}

// deleteAccountFixture is a self-contained appliance on disk: a real database
// carrying the real migration set, a data directory with files and a mount
// point under it, and one external device data directory standing in for an
// attached drive.
type deleteAccountFixture struct {
	database      *db.DatabaseSqlc
	userID        int64
	dataDir       string
	filesDir      string
	mountsDir     string
	deviceDataDir string
}

func newDeleteAccountFixture(t *testing.T) deleteAccountFixture {
	t.Helper()

	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	filesDir := filepath.Join(dataDir, "files")
	mountsDir := filepath.Join(dataDir, "mounts")
	// Stands in for <mount>/quark/data on an attached drive.
	deviceDataDir := filepath.Join(root, "external", "quark", "data")

	for _, dir := range []string{filesDir, mountsDir, deviceDataDir} {
		if err := os.MkdirAll(dir, 0755); err != nil {
			t.Fatalf("mkdir %s: %v", dir, err)
		}
	}
	for _, file := range []string{
		filepath.Join(filesDir, "local.txt"),
		filepath.Join(deviceDataDir, "on-device.txt"),
	} {
		if err := os.WriteFile(file, []byte("data"), 0644); err != nil {
			t.Fatalf("write %s: %v", file, err)
		}
	}

	database := dbtest.NewDB(t)

	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{Database: database, Files: vfstest.NewMemVFS("files"),
		Username: "testuser",
		AuthKey:  dbtest.AuthKey("TestPassword123!"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("Setup: %v", err)
	}
	user, err := database.Queries.GetUserByUsername(context.Background(), "testuser")
	if err != nil {
		t.Fatalf("GetUserByUsername: %v", err)
	}

	return deleteAccountFixture{
		database:      database,
		userID:        user.ID,
		dataDir:       dataDir,
		filesDir:      filesDir,
		mountsDir:     mountsDir,
		deviceDataDir: deviceDataDir,
	}
}

func (f deleteAccountFixture) params() authutil.DeleteAccountParams {
	return authutil.DeleteAccountParams{
		Database:       f.database,
		Queries:        f.database.Queries,
		DataDir:        f.dataDir,
		DeviceDataDirs: []string{f.deviceDataDir},
		Username:       "testuser",
		UserID:         f.userID,
	}
}

func assertExists(t *testing.T, path, why string) {
	t.Helper()
	if _, err := os.Stat(path); err != nil {
		t.Errorf("%s: %v", why, err)
	}
}

func assertGone(t *testing.T, path, why string) {
	t.Helper()
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Errorf("%s: stat returned %v", why, err)
	}
}

// TestDeleteAccount_LeavesDevicesAloneWithoutOptIn is the safety property the
// devices parameter exists for: a database-and-files reset must not reach
// external device data, however much it wipes locally.
func TestDeleteAccount_LeavesDevicesAloneWithoutOptIn(t *testing.T) {
	t.Parallel()
	fixture := newDeleteAccountFixture(t)
	params := fixture.params()
	params.DeleteDatabase = true
	params.DeleteFiles = true

	result, err := authutil.DeleteAccount(context.Background(), params)
	if err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}
	if result.DevicesDeleted {
		t.Error("DevicesDeleted should be false when devices was not selected")
	}
	if !result.FilesDeleted {
		t.Error("FilesDeleted should be true when files was selected")
	}

	assertGone(t, fixture.filesDir, "local files should be gone")
	assertExists(t, filepath.Join(fixture.deviceDataDir, "on-device.txt"),
		"external device data must survive a reset that did not opt into devices")
}

// TestDeleteAccount_DevicesOptInRemovesDeviceData verifies devices=true reaches
// the Quark data directory on an attached drive.
func TestDeleteAccount_DevicesOptInRemovesDeviceData(t *testing.T) {
	t.Parallel()
	fixture := newDeleteAccountFixture(t)
	params := fixture.params()
	params.DeleteDevices = true

	result, err := authutil.DeleteAccount(context.Background(), params)
	if err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}
	if !result.DevicesDeleted {
		t.Error("expected DevicesDeleted=true")
	}

	assertGone(t, fixture.deviceDataDir, "device data directory should be gone")
	// devices alone: the appliance's own files are not in scope.
	assertExists(t, filepath.Join(fixture.filesDir, "local.txt"),
		"local files must survive a devices-only reset")
}

// TestDeleteAccount_DevicesOptInSparesTheRestOfTheDrive verifies the reset stops
// at the Quark subtree: a user's own files elsewhere on the drive are not ours
// to delete.
func TestDeleteAccount_DevicesOptInSparesTheRestOfTheDrive(t *testing.T) {
	t.Parallel()
	fixture := newDeleteAccountFixture(t)
	// <mount>/holiday-photos, a sibling of <mount>/quark.
	mountRoot := filepath.Dir(filepath.Dir(fixture.deviceDataDir))
	unrelated := filepath.Join(mountRoot, "holiday-photos")
	if err := os.MkdirAll(unrelated, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(unrelated, "beach.jpg"), []byte("photo"), 0644); err != nil {
		t.Fatalf("write: %v", err)
	}

	params := fixture.params()
	params.DeleteDevices = true
	if _, err := authutil.DeleteAccount(context.Background(), params); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}

	assertGone(t, fixture.deviceDataDir, "device data directory should be gone")
	assertExists(t, filepath.Join(unrelated, "beach.jpg"),
		"non-Quark files on the drive must survive")
}

// TestDeleteAccount_DoesNotRecurseIntoMountPoints verifies a populated mount
// target survives a files reset. Recursing into it would delete through a live
// mount into the user's external drive.
func TestDeleteAccount_DoesNotRecurseIntoMountPoints(t *testing.T) {
	t.Parallel()
	fixture := newDeleteAccountFixture(t)

	// A populated mount target stands in for a mounted drive: os.Remove refuses
	// a non-empty directory exactly as it refuses a mount point.
	mounted := filepath.Join(fixture.mountsDir, "SERIAL123")
	if err := os.MkdirAll(mounted, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(mounted, "drive-contents.txt"), []byte("data"), 0644); err != nil {
		t.Fatalf("write: %v", err)
	}
	stale := filepath.Join(fixture.mountsDir, "SERIAL456")
	if err := os.MkdirAll(stale, 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}

	params := fixture.params()
	params.DeleteFiles = true
	if _, err := authutil.DeleteAccount(context.Background(), params); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}

	assertExists(t, filepath.Join(mounted, "drive-contents.txt"),
		"a populated mount target must not be recursed into")
	assertGone(t, stale, "an empty mount target should be pruned")
}

// TestDeleteAccount_NoAspectSelected verifies the guard is on the service, not
// only the handler.
func TestDeleteAccount_NoAspectSelected(t *testing.T) {
	t.Parallel()
	fixture := newDeleteAccountFixture(t)

	if _, err := authutil.DeleteAccount(context.Background(), fixture.params()); err == nil {
		t.Fatal("expected an error when no aspect is selected")
	}
	assertExists(t, filepath.Join(fixture.filesDir, "local.txt"), "nothing should have been touched")
	assertExists(t, filepath.Join(fixture.deviceDataDir, "on-device.txt"), "nothing should have been touched")
}

// TestDeleteAccount_ResetIssuesANewInstallID is how the other instances
// serving this install learn it was reset (#3085): every factory-reset aspect
// has to change the install id they watch, and deleting one account must not.
func TestDeleteAccount_ResetIssuesANewInstallID(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name      string
		configure func(p *authutil.DeleteAccountParams)
		wantNewID bool
	}{
		{"database", func(p *authutil.DeleteAccountParams) { p.DeleteDatabase = true }, true},
		{"files", func(p *authutil.DeleteAccountParams) { p.DeleteFiles = true }, true},
		{"devices", func(p *authutil.DeleteAccountParams) { p.DeleteDevices = true }, true},
		{"account", func(p *authutil.DeleteAccountParams) { p.DeleteAccount = true }, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newDeleteAccountFixture(t)
			before, err := f.database.Queries.GetInstallID(context.Background())
			if err != nil {
				t.Fatalf("GetInstallID: %v", err)
			}
			params := f.params()
			tc.configure(&params)
			if _, err := authutil.DeleteAccount(context.Background(), params); err != nil {
				t.Fatalf("DeleteAccount: %v", err)
			}
			after, err := f.database.Queries.GetInstallID(context.Background())
			if err != nil {
				t.Fatalf("GetInstallID after: %v", err)
			}
			if got := after != before; got != tc.wantNewID {
				t.Errorf("install id changed = %v, want %v", got, tc.wantNewID)
			}
		})
	}
}

// setupFounder sets a Quark up with the founding admin, whose home lands in
// files like every other account's (#1908).
func setupFounder(t *testing.T, database *db.DatabaseSqlc, files vfs.VFS) {
	t.Helper()
	if _, err := authutil.Setup(context.Background(), authutil.SetupParams{
		Database: database,
		Username: "admin",
		AuthKey:  dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret,
		Files: files,
	}); err != nil {
		t.Fatal(err)
	}
}

// request asks for username with the auth key of password and the recovery
// key of "<username>-phrase".
func request(database *db.DatabaseSqlc, username, password string) (authutil.RequestAccountResult, error) {
	return authutil.RequestAccount(context.Background(), database, authutil.RequestAccountParams{
		Username:        username,
		AuthKey:         dbtest.AuthKey(password),
		RecoveryKey:     dbtest.AuthKey(username + "-phrase"),
		SaltSecret:      dbtest.SaltSecret,
		RequestsEnabled: true,
	})
}

// TestRequestAccount_RefusedWhenOffOrBeforeSetup checks a request is refused
// while the toggle is off and on a Quark nobody has set up, and that the
// refusal leaves no row that would count as setup.
func TestRequestAccount_RefusedWhenOffOrBeforeSetup(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()

	if _, err := request(database, "bob", "bob-password"); !errors.Is(err, authutil.ErrAccessRequestsOff) {
		t.Errorf("request before setup = %v, want ErrAccessRequestsOff", err)
	}
	if complete, _ := authutil.IsSetupComplete(ctx, q); complete {
		t.Fatal("a refused request completed setup")
	}

	setupFounder(t, database, vfstest.NewMemVFS("files"))
	_, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{Username: "bob", AuthKey: dbtest.AuthKey("bob-password"), SaltSecret: dbtest.SaltSecret})
	if !errors.Is(err, authutil.ErrAccessRequestsOff) {
		t.Errorf("request with requests off = %v, want ErrAccessRequestsOff", err)
	}
}

// TestRequestAccount_PendingUntilApproved walks a request from submission to
// sign-in: pending and refused, approved, then signing in with the auth key
// and recovering with the recovery key the request carried.
func TestRequestAccount_PendingUntilApproved(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))

	if _, err := request(database, "bob", "bob-password"); err != nil {
		t.Fatalf("request: %v", err)
	}
	user, err := q.GetUserByUsername(ctx, "bob")
	if err != nil {
		t.Fatal(err)
	}
	if user.Status != authutil.StatusPending || user.IsAdmin != 0 {
		t.Errorf("requested account status=%q admin=%d, want pending non-admin", user.Status, user.IsAdmin)
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("bob-password")}); !errors.Is(err, authutil.ErrAccountPending) {
		t.Errorf("login while pending = %v, want ErrAccountPending", err)
	}

	if _, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{
		Database: database,
		Username: "bob",
		Files:    vfstest.NewMemVFS("files"),
	}); err != nil {
		t.Fatalf("approve: %v", err)
	}
	if _, err := authutil.Login(ctx, q, authutil.LoginParams{Username: "bob", AuthKey: dbtest.AuthKey("bob-password")}); err != nil {
		t.Errorf("login after approval: %v", err)
	}
	if _, err := authutil.Recover(ctx, database, authutil.RecoverParams{Username: "bob", RecoveryKey: dbtest.AuthKey("bob-phrase"), NewAuthKey: dbtest.AuthKey("new-bob-password"), SaltSecret: dbtest.SaltSecret}); err != nil {
		t.Errorf("recover with the request's recovery key: %v", err)
	}
	if _, err := authutil.ApproveRequest(ctx, authutil.ApproveRequestParams{
		Database: database,
		Username: "bob",
		Files:    vfstest.NewMemVFS("files"),
	}); !errors.Is(err, authutil.ErrRequestNotFound) {
		t.Errorf("approve an active account = %v, want ErrRequestNotFound", err)
	}
}

// TestRequestAccount_TakenAndDenied checks a username held by an account or a
// pending request is taken, a denial frees it at once, and deny touches only
// pending requests.
func TestRequestAccount_TakenAndDenied(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	q := database.Queries
	ctx := context.Background()
	setupFounder(t, database, vfstest.NewMemVFS("files"))

	if _, err := request(database, "admin", "whatever-password"); !errors.Is(err, authutil.ErrUsernameTaken) {
		t.Errorf("request an existing account's name = %v, want ErrUsernameTaken", err)
	}
	if _, err := request(database, "bob", "bob-password"); err != nil {
		t.Fatal(err)
	}
	if _, err := request(database, "bob", "other-password"); !errors.Is(err, authutil.ErrUsernameTaken) {
		t.Errorf("request a pending name = %v, want ErrUsernameTaken", err)
	}

	if _, err := authutil.DenyRequest(ctx, q, authutil.DenyRequestParams{Username: "bob"}); err != nil {
		t.Fatalf("deny: %v", err)
	}
	if _, err := request(database, "bob", "other-password"); err != nil {
		t.Errorf("request a denied name again: %v", err)
	}
	if _, err := authutil.DenyRequest(ctx, q, authutil.DenyRequestParams{Username: "admin"}); !errors.Is(err, authutil.ErrRequestNotFound) {
		t.Errorf("deny an active account = %v, want ErrRequestNotFound", err)
	}
	if _, err := q.GetUserByUsername(ctx, "admin"); err != nil {
		t.Errorf("deny removed an active account: %v", err)
	}
}

// TestRequestAccount_Validation checks the username rule.
func TestRequestAccount_Validation(t *testing.T) {
	t.Parallel()
	database := newTestDB(t)
	setupFounder(t, database, vfstest.NewMemVFS("files"))

	for _, name := range []string{"../x", "a/b", ".trash", "Bob"} {
		if _, err := request(database, name, "long-enough"); !errors.Is(err, authutil.ErrInvalidUsername) {
			t.Errorf("request %q = %v, want ErrInvalidUsername", name, err)
		}
	}
}

// TestNewUsernameIsNoNickname checks that no way of making an account
// (#5386) takes a username some account already goes by in chat, and that the
// answer is the one a taken username gets, so a stranger asking for an account
// can't tell the two apart.
func TestNewUsernameIsNoNickname(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	owner, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "owner"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserAdmin(ctx, db.SetUserAdminParams{IsAdmin: 1, Username: "owner"}); err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetChatNickname(ctx, db.SetChatNicknameParams{UserID: owner.ID, Nickname: "Bobby", NameKey: "bobby"}); err != nil {
		t.Fatal(err)
	}
	files := vfstest.NewMemVFS("files")
	makeAccount := map[string]func(username string) error{
		"request": func(username string) error {
			_, err := authutil.RequestAccount(ctx, database, authutil.RequestAccountParams{
				Username: username, AuthKey: dbtest.AuthKey(username), SaltSecret: dbtest.SaltSecret, RequestsEnabled: true,
			})
			return err
		},
		"create": func(username string) error {
			_, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
				Database: database, Files: files, Username: username, AuthKey: dbtest.AuthKey(username), SaltSecret: dbtest.SaltSecret,
			})
			return err
		},
		"invite": func(username string) error {
			_, err := authutil.CreateInvitation(ctx, authutil.CreateInvitationParams{Database: database, Username: username, CreatedBy: owner.ID})
			return err
		},
	}
	for name, makeOne := range makeAccount {
		if err := makeOne("bobby"); !errors.Is(err, authutil.ErrUsernameTaken) {
			t.Errorf("%s: bobby = %v, want ErrUsernameTaken", name, err)
		}
	}
	// Each waits for whoever is choosing a nickname right now.
	tx, err := database.Db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = tx.Rollback() }()
	if err := db.New(tx).LockChatNames(ctx); err != nil {
		t.Fatal(err)
	}
	var blockerPID int
	if err := tx.QueryRowContext(ctx, `SELECT pg_backend_pid()`).Scan(&blockerPID); err != nil {
		t.Fatal(err)
	}
	waiting := map[string]chan error{}
	for name, makeOne := range makeAccount {
		answered := make(chan error, 1)
		waiting[name] = answered
		go func() { answered <- makeOne("bobby") }()
	}
	deadline := time.Now().Add(5 * time.Second)
	for {
		// Clear tx's stats snapshot so pg_stat_activity stays fresh while
		// tx plus the three blocked calls fill testMaxOpenConns.
		if _, err := tx.ExecContext(ctx, `SELECT pg_stat_clear_snapshot()`); err != nil {
			t.Fatal(err)
		}
		var blocked int
		if err := tx.QueryRowContext(ctx, `SELECT count(*) FROM pg_stat_activity WHERE $1 = ANY(pg_blocking_pids(pid))`, blockerPID).Scan(&blocked); err != nil {
			t.Fatal(err)
		}
		if blocked == len(makeAccount) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("only %d of %d account creations blocked on chat name lock within 5s", blocked, len(makeAccount))
		}
		time.Sleep(5 * time.Millisecond)
	}
	for name, answered := range waiting {
		if len(answered) != 0 {
			t.Errorf("%s didn't wait for the lock", name)
		}
	}
	if err := tx.Rollback(); err != nil {
		t.Fatal(err)
	}
	for name, answered := range waiting {
		if err := <-answered; !errors.Is(err, authutil.ErrUsernameTaken) {
			t.Errorf("%s after waiting = %v, want ErrUsernameTaken", name, err)
		}
	}

	if _, err := database.Queries.DeleteChatNickname(ctx, owner.ID); err != nil {
		t.Fatal(err)
	}
	if err := makeAccount["request"]("bobby"); err != nil {
		t.Errorf("once cleared: %v", err)
	}
}
