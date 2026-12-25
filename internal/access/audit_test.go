package access_test

import (
	"context"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
)

// TestAdminSharingChangesReachTheAuditLog checks an admin changing the sharing
// of a folder somebody else owns is recorded for its owner, including when the
// admin makes themselves an owner, and that an owner's own changes and a
// refused change record nothing (#5416).
func TestAdminSharingChangesReachTheAuditLog(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	carol, dave := strconv.FormatInt(h.users["carol"], 10), strconv.FormatInt(h.users["dave"], 10)
	change := func(method, query, body string, want int) {
		t.Helper()
		if code, out := h.do(t, method, "/api/v0/access?"+query, body); code != want {
			t.Fatalf("%s as %s = %d %s, want %d", method, query, code, out, want)
		}
	}

	// bob owns family: his own change is his to make.
	change(http.MethodPut, "as=bob", `{"relPath":"family","userId":`+carol+`,"level":"read"}`, http.StatusOK)
	// dave can't read family, so he is refused.
	change(http.MethodPut, "as=dave", `{"relPath":"family","userId":`+dave+`,"level":"owner"}`, http.StatusNotFound)
	// dave as an admin: takes carol's share away, then makes himself an owner.
	change(http.MethodDelete, "as=dave&admin=1", `{"relPath":"family","userId":`+carol+`}`, http.StatusOK)
	change(http.MethodPut, "as=dave&admin=1", `{"relPath":"/family/","userId":`+dave+`,"level":"owner"}`, http.StatusOK)
	// Now an owner himself, his changes are an owner's.
	change(http.MethodPut, "as=dave&admin=1", `{"relPath":"family","userId":`+carol+`,"level":"write"}`, http.StatusOK)

	events, err := audit.ListForAccount(ctx, h.database.Queries, h.users["bob"], audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 2 {
		t.Fatalf("bob's audit events = %+v, want the admin's two changes", events)
	}
	admin, bob := audit.Account{ID: h.users["dave"], Username: "dave"}, audit.Account{ID: h.users["bob"], Username: "bob"}
	for i, wantChange := range []string{"set", "removed"} {
		got := events[i]
		if got.Action != audit.ActionPathAccessAdminChanged || got.Scope != "family" || got.Actor != admin || got.Target != bob || got.Metadata["change"] != wantChange {
			t.Errorf("event %d = %+v, want dave's %q on bob's family", i, got, wantChange)
		}
	}
	if got := events[0].Metadata; got["level"] != "owner" || got["userId"] != float64(h.users["dave"]) {
		t.Errorf("owner grant metadata = %v, want dave at owner", got)
	}
	if all, err := audit.List(ctx, h.database.Queries, audit.ListParams{}); err != nil || len(all) != 2 {
		t.Errorf("the whole log holds %d events, %v; want 2", len(all), err)
	}
}
