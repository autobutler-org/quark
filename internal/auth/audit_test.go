package auth_test

import (
	"context"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// TestAccountSecurityChangesReachTheAuditLog checks a password change, a new
// recovery key and a recovery each land in the account's own audit events
// once, and that a refused attempt records nothing (#5416).
func TestAccountSecurityChangesReachTheAuditLog(t *testing.T) {
	engine, database := newAuthKeyEngine(t)
	queries := database.Queries
	ctx := context.Background()
	oldKey, newKey := dbtest.AuthKey("original-password"), dbtest.AuthKey("new-password")
	if _, err := authutil.CreateUser(ctx, authutil.CreateUserParams{Database: database, Username: "bob", AuthKey: oldKey, SaltSecret: dbtest.SaltSecret, Files: vfstest.NewMemVFS("files")}); err != nil {
		t.Fatal(err)
	}
	bob := userByName(t, queries, "bob")
	recoveryKey := authKeyOf(9)

	// Refused: a wrong current password, and a recovery with a wrong key.
	if w := putAs(t, database, bob, "/api/v1/auth/password", map[string]any{"password": authKeyOf(2), "newAuthKey": newKey}); w.Code != http.StatusForbidden {
		t.Fatalf("change with a wrong password = %d, want 403", w.Code)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": authKeyOf(3), "newAuthKey": newKey}); w.Code != http.StatusBadRequest {
		t.Fatalf("recover with a wrong key = %d, want 400", w.Code)
	}

	if w := putAs(t, database, bob, "/api/v1/auth/password", map[string]any{"password": oldKey, "newAuthKey": newKey}); w.Code != http.StatusNoContent {
		t.Fatalf("change password = %d: %s", w.Code, w.Body)
	}
	if w := putRecoveryKey(t, database, bob, map[string]any{"password": newKey, "recoveryKey": recoveryKey, "recoveryPhraseWords": authutil.RecoveryPhraseWords}); w.Code != http.StatusNoContent {
		t.Fatalf("set recovery key = %d: %s", w.Code, w.Body)
	}
	if w := postJSON(engine, "/api/v1/auth/recover", map[string]string{"username": "bob", "recoveryKey": recoveryKey, "newAuthKey": dbtest.AuthKey("brand-new-password")}); w.Code != http.StatusOK {
		t.Fatalf("recover = %d: %s", w.Code, w.Body)
	}

	events, err := audit.ListForAccount(ctx, queries, bob.ID, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{audit.ActionRecoveryCompleted, audit.ActionRecoveryKeyRotated, audit.ActionPasswordChanged}
	if len(events) != len(want) {
		t.Fatalf("bob's audit events = %+v, want %v", events, want)
	}
	self := audit.Account{ID: bob.ID, Username: "bob"}
	for i, event := range events {
		if event.Action != want[i] || event.Actor != self || event.Target != self {
			t.Errorf("event %d = %s by %+v on %+v, want %s by and on bob", i, event.Action, event.Actor, event.Target, want[i])
		}
	}
	if all, err := audit.List(ctx, queries, audit.ListParams{}); err != nil || len(all) != len(want) {
		t.Errorf("the whole log holds %d events, %v; want bob's %d and none for the refusals", len(all), err, len(want))
	}
}
