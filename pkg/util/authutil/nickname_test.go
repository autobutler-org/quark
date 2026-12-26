package authutil_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestNewUsernameIsNoNickname checks that no way of making an account
// (#5386) takes a username some account already goes by in chat, and that the
// answer is the one a taken username gets, so a stranger asking for an account
// can't tell the two apart.
func TestNewUsernameIsNoNickname(t *testing.T) {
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
