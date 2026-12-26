package shares_test

import (
	"context"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
)

// TestRevokeByAdminReachesTheAuditLog checks an admin removing a link somebody
// else made is recorded for its creator, and that removing a link of one's
// own records nothing (#5416).
func TestRevokeByAdminReachesTheAuditLog(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	revoke := func(as string, id int64) {
		t.Helper()
		if rec := h.do(http.MethodDelete, "/api/v1/shares/"+strconv.FormatInt(id, 10)+"?as="+as, ""); rec.Code != http.StatusNoContent {
			t.Fatalf("revoke as %s = %d: %s", as, rec.Code, rec.Body)
		}
	}
	var ids []int64
	for _, as := range []string{"bob", "bob", "admin"} {
		code, link := h.createLink(t, as, map[string]any{"relPath": bobFolder})
		if code != http.StatusCreated {
			t.Fatalf("create link as %s = %d", as, code)
		}
		ids = append(ids, link.ID)
	}

	revoke("bob", ids[0])
	revoke("admin", ids[1])
	revoke("admin", ids[2])

	events, err := audit.List(ctx, h.database.Queries, audit.ListParams{})
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 1 {
		t.Fatalf("audit log = %+v, want only the admin's removal of bob's link", events)
	}
	got := events[0]
	if got.Action != audit.ActionShareLinkAdminRevoked || got.Scope != "share_link:Photos" ||
		got.Actor != (audit.Account{ID: h.admin, Username: "admin"}) || got.Target != (audit.Account{ID: h.bob, Username: "bob"}) {
		t.Errorf("event = %+v, want admin removing bob's link for Photos", got)
	}
}
