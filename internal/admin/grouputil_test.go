package admin_test

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func everyoneID(t *testing.T, database *db.DatabaseSqlc) int64 {
	t.Helper()
	var id int64
	if err := database.Db.QueryRow(`SELECT id FROM groups WHERE builtin = 1`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

// filesByDB remembers each test database's files namespace, so create and
// rename helpers agree on it without threading it through every call.
var filesByDB = map[*db.DatabaseSqlc]vfs.VFS{}

// filesFor is the files namespace the groups of database live in.
func filesFor(t *testing.T, database *db.DatabaseSqlc) vfs.VFS {
	t.Helper()
	if files, ok := filesByDB[database]; ok {
		return files
	}
	files := vfstest.NewMemVFS("files")
	useFiles(t, database, files)
	return files
}

// useFiles makes files the namespace the groups of database live in.
func useFiles(t *testing.T, database *db.DatabaseSqlc, files vfs.VFS) {
	t.Helper()
	filesByDB[database] = files
	t.Cleanup(func() { delete(filesByDB, database) })
}

// renameParams renames a group through a registry whose files namespace is
// the test's, as the server's is.
func renameParams(t *testing.T, database *db.DatabaseSqlc, groupID int64, name string) admin.RenameGroupParams {
	t.Helper()
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, filesFor(t, database)); err != nil {
		t.Fatal(err)
	}
	return admin.RenameGroupParams{
		Database: database, Registry: registry, EventBus: eventbus.New(),
		GroupID: groupID, Name: name,
	}
}

func createParams(t *testing.T, database *db.DatabaseSqlc, name string) admin.CreateGroupParams {
	t.Helper()
	return admin.CreateGroupParams{Database: database, Files: filesFor(t, database), Name: name}
}

func create(t *testing.T, database *db.DatabaseSqlc, name string) admin.Group {
	t.Helper()
	result, err := admin.CreateGroup(context.Background(), createParams(t, database, name))
	if err != nil {
		t.Fatalf("CreateGroup(%q): %v", name, err)
	}
	return result.Group
}

func TestCreateGroupValidatesTheName(t *testing.T) {
	database := dbtest.NewDB(t)
	for _, tc := range []struct {
		name string
		want string
		err  error
	}{
		{name: "  Family  ", want: "Family"},
		{name: strings.Repeat("é", 64), want: strings.Repeat("é", 64)},
		{name: "Book club"},
		{name: "", err: admin.ErrInvalidGroupName},
		{name: "   ", err: admin.ErrInvalidGroupName},
		{name: strings.Repeat("a", 65), err: admin.ErrInvalidGroupName},
		{name: "two\nlines", err: admin.ErrInvalidGroupName},
		{name: "tab\there", err: admin.ErrInvalidGroupName},
		{name: "bad \xff byte", err: admin.ErrInvalidGroupName},
		{name: "a/b", err: admin.ErrInvalidGroupName},
		{name: "../escape", err: admin.ErrInvalidGroupName},
		{name: `a\b`, err: admin.ErrInvalidGroupName},
		{name: ".", err: admin.ErrInvalidGroupName},
		{name: " .. ", err: admin.ErrInvalidGroupName},
		{name: "...", want: "..."},
	} {
		result, err := admin.CreateGroup(context.Background(), createParams(t, database, tc.name))
		if !errors.Is(err, tc.err) {
			t.Errorf("CreateGroup(%q) error = %v, want %v", tc.name, err, tc.err)
			continue
		}
		if tc.want != "" && result.Group.Name != tc.want {
			t.Errorf("CreateGroup(%q) name = %q, want %q", tc.name, result.Group.Name, tc.want)
		}
	}
}

func TestDeleteGroupCascades(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	family := create(t, database, "Family")
	kept := create(t, database, "Kept")
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []int64{family.ID, kept.ID} {
		if _, err := database.Db.Exec(`INSERT INTO group_members (group_id, user_id) VALUES ($1, $2)`, id, user.ID); err != nil {
			t.Fatal(err)
		}
		if _, err := database.Db.Exec(`INSERT INTO path_access (rel_path, group_id, level) VALUES ('shared', $1, 'read')`, id); err != nil {
			t.Fatal(err)
		}
	}

	listed, err := admin.ListGroups(ctx, admin.ListGroupsParams{Database: database})
	if err != nil || len(listed.Groups) != 3 || len(listed.Groups[1].Members) != 1 || listed.Groups[1].Members[0] != (admin.Member{ID: user.ID, Username: "bob"}) {
		t.Fatalf("ListGroups = %+v, %v; want Family listing bob", listed, err)
	}
	if err := admin.DeleteGroup(ctx, admin.DeleteGroupParams{Database: database, GroupID: family.ID}); err != nil {
		t.Fatalf("DeleteGroup: %v", err)
	}
	// Kept keeps its share and the grant on its own folder.
	for table, want := range map[string]int{"group_members": 1, "path_access": 2, "groups": 2} {
		var n int
		if err := database.Db.QueryRow(`SELECT COUNT(*) FROM ` + table).Scan(&n); err != nil {
			t.Fatal(err)
		}
		if n != want {
			t.Errorf("%s rows = %d, want %d", table, n, want)
		}
	}
}
