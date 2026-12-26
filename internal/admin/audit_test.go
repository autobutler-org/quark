package admin_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// auditLog lists the audit log, oldest event first.
func (h adminHarness) auditLog(t *testing.T) []audit.Event {
	t.Helper()
	events, err := audit.List(context.Background(), h.database.Queries, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	for i, j := 0, len(events)-1; i < j; i, j = i+1, j-1 {
		events[i], events[j] = events[j], events[i]
	}
	return events
}

// TestAdminActionsReachTheAuditLog drives every account and group membership
// change an admin can make and checks each lands in the audit log once, naming
// the admin and the account it was done to, and that a refused change records
// nothing (#5416).
func TestAdminActionsReachTheAuditLog(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	h.addUser(t, "asker", authutil.StatusPending, false)
	h.addUser(t, "refused", authutil.StatusPending, false)

	ok := func(w *httptest.ResponseRecorder, want int) {
		t.Helper()
		if w.Code != want {
			t.Fatalf("status = %d, want %d: %s", w.Code, want, w.Body.String())
		}
	}
	ok(h.postJSON("/api/v1/admin/users", map[string]any{"username": "member", "authKey": dbtest.AuthKey("member-password")}), http.StatusCreated)
	ok(h.do(http.MethodPut, "/api/v1/admin/approve/asker"), http.StatusOK)
	ok(h.do(http.MethodPut, "/api/v1/admin/deny/refused"), http.StatusOK)
	ok(h.do(http.MethodPut, "/api/v1/admin/promote/member"), http.StatusOK)
	ok(h.do(http.MethodPut, "/api/v1/admin/demote/member"), http.StatusOK)
	ok(h.do(http.MethodPut, "/api/v1/admin/disable/member"), http.StatusOK)
	ok(h.do(http.MethodPut, "/api/v1/admin/enable/member"), http.StatusOK)
	ok(h.putJSON("/api/v1/admin/users/member/apps", map[string]any{"apps": []string{"files"}}), http.StatusOK)
	ok(h.do(http.MethodDelete, "/api/v1/admin/users/member/apps"), http.StatusOK)

	member, err := h.database.Queries.GetUserByUsername(ctx, "member")
	if err != nil {
		t.Fatal(err)
	}
	asker, err := h.database.Queries.GetUserByUsername(ctx, "asker")
	if err != nil {
		t.Fatal(err)
	}
	group := decodeGroup(t, h.doJSON(http.MethodPost, "/api/v1/admin/groups", `{"name":"Parents"}`))
	membership := fmt.Sprintf("/api/v1/admin/groups/%d/members/%d", group.ID, member.ID)
	ok(h.do(http.MethodPut, membership), http.StatusNoContent)
	// Adding a member again changes nothing, so it records nothing.
	ok(h.do(http.MethodPut, membership), http.StatusNoContent)
	ok(h.do(http.MethodDelete, membership), http.StatusNoContent)

	// Refused: the admin's own account, and an account that does not exist.
	ok(h.do(http.MethodPut, "/api/v1/admin/disable/admin"), http.StatusBadRequest)
	ok(h.do(http.MethodPut, "/api/v1/admin/promote/nobody"), http.StatusNotFound)

	ok(h.do(http.MethodDelete, "/api/v1/admin/users/member"), http.StatusOK)

	admin := audit.Account{ID: h.adminID, Username: "admin"}
	// The account is deleted by now, so its earlier events keep only its name.
	memberGone := audit.Account{Username: "member"}
	want := []struct {
		action string
		target audit.Account
		scope  string
	}{
		{audit.ActionAccountCreated, memberGone, ""},
		{audit.ActionAccountApproved, audit.Account{ID: asker.ID, Username: "asker"}, ""},
		{audit.ActionAccountDenied, audit.Account{Username: "refused"}, ""},
		{audit.ActionAccountPromotedAdmin, memberGone, ""},
		{audit.ActionAccountDemotedAdmin, memberGone, ""},
		{audit.ActionAccountDisabled, memberGone, ""},
		{audit.ActionAccountEnabled, memberGone, ""},
		{audit.ActionAccountAppsChanged, memberGone, ""},
		{audit.ActionAccountAppsChanged, memberGone, ""},
		{audit.ActionGroupMemberAdded, memberGone, "group:Parents"},
		{audit.ActionGroupMemberRemoved, memberGone, "group:Parents"},
		{audit.ActionAccountDeleted, memberGone, ""},
	}
	got := h.auditLog(t)
	if len(got) != len(want) {
		t.Fatalf("audit log holds %d events, want %d: %+v", len(got), len(want), got)
	}
	for i, event := range got {
		if event.Action != want[i].action || event.Target != want[i].target || event.Scope != want[i].scope || event.Actor != admin {
			t.Errorf("event %d = %s by %+v on %+v scope %q, want %s by admin on %+v scope %q",
				i, event.Action, event.Actor, event.Target, event.Scope, want[i].action, want[i].target, want[i].scope)
		}
	}
	if apps, _ := got[7].Metadata["apps"].([]any); len(apps) != 1 || apps[0] != "files" || got[7].Metadata["appsCustomized"] != true {
		t.Errorf("apps change metadata = %v, want the one app and appsCustomized", got[7].Metadata)
	}
	if _, has := got[11].Metadata["ownerRowsReassigned"]; !has {
		t.Errorf("delete metadata = %v, want ownerRowsReassigned", got[11].Metadata)
	}

	// An account lists only what was done to it.
	mine, err := audit.ListForAccount(ctx, h.database.Queries, asker.ID, audit.ListParams{})
	if err != nil || len(mine) != 1 || mine[0].Action != audit.ActionAccountApproved {
		t.Errorf("asker's own events = %+v, %v; want the approval alone", mine, err)
	}

	// The request history from before the audit log is still written.
	history := h.do(http.MethodGet, "/api/v1/admin/account-requests/history")
	var decisions []map[string]any
	if err := json.Unmarshal(history.Body.Bytes(), &decisions); err != nil || history.Code != http.StatusOK || len(decisions) != 2 {
		t.Errorf("account request history = %d %s, want the approval and the denial", history.Code, history.Body.String())
	}
}
