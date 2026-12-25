package notifications_test

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// ofType keeps the notifications of one type.
func ofType(all []notifications.Notification, kind notifications.Type) []notifications.Notification {
	var kept []notifications.Notification
	for _, n := range all {
		if n.Type == kind {
			kept = append(kept, n)
		}
	}
	return kept
}

// TestActivityNotifications checks the account an admin acted on gets
// account_activity, another admin gets household_activity, neither carries a
// path or a reason, and each is gone once its view is marked seen or its
// type turned off (#5448).
func TestActivityNotifications(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	admin := audit.Account{ID: h.adminID, Username: "admin"}
	member := audit.Account{ID: h.memberID, Username: "member"}
	other := audit.Account{Username: "gone"}

	if got := ofType(h.list(t, "member"), notifications.TypeAccountActivity); len(got) != 0 {
		t.Fatalf("account_activity on an empty log = %+v, want none", got)
	}

	record := func(entry audit.Entry) int64 {
		t.Helper()
		id, err := audit.Append(ctx, h.queries, entry)
		if err != nil {
			t.Fatal(err)
		}
		return id
	}
	record(audit.Entry{Actor: admin, Target: member, Action: audit.ActionPathAccessAdminChanged, Scope: "users/member/Taxes", Reason: "private reason"})
	newest := record(audit.Entry{Actor: admin, Target: member, Action: audit.ActionAccountDisabled})

	got := ofType(h.list(t, "member"), notifications.TypeAccountActivity)
	if len(got) != 1 || got[0].Link != notifications.AccountActivityLink || got[0].ActivityCount != 2 ||
		got[0].ActivityAction != audit.ActionAccountDisabled || got[0].ActivityActor != "admin" {
		t.Fatalf("member's account_activity = %+v, want one counting 2 and naming the newest", got)
	}
	if raw, _ := json.Marshal(got); strings.Contains(string(raw), "Taxes") || strings.Contains(string(raw), "private reason") {
		t.Fatalf("account_activity carries a path or a reason: %s", raw)
	}
	// A member never gets the admins' notice, and the admin who acted gets
	// neither: it was not done to them, and they know what they did.
	if got := ofType(h.list(t, "member"), notifications.TypeHouseholdActivity); len(got) != 0 {
		t.Fatalf("member's household_activity = %+v, want none", got)
	}
	for _, kind := range []notifications.Type{notifications.TypeAccountActivity, notifications.TypeHouseholdActivity} {
		if got := ofType(h.list(t, "admin"), kind); len(got) != 0 {
			t.Fatalf("the acting admin's %s = %+v, want none", kind, got)
		}
	}

	// Another admin deleting an account is news for this admin.
	removed := record(audit.Entry{Actor: member, Target: other, Action: audit.ActionAccountDeleted})
	household := ofType(h.list(t, "admin"), notifications.TypeHouseholdActivity)
	if len(household) != 1 || household[0].Link != notifications.PeopleLink || household[0].ActivityCount != 1 ||
		household[0].ActivityAction != audit.ActionAccountDeleted || household[0].ActivityActor != "member" || household[0].ActivityTarget != "gone" {
		t.Fatalf("admin's household_activity = %+v, want one naming the deletion", household)
	}

	if err := audit.MarkSeen(ctx, h.queries, h.memberID, audit.ViewAccount, newest); err != nil {
		t.Fatal(err)
	}
	if got := ofType(h.list(t, "member"), notifications.TypeAccountActivity); len(got) != 0 {
		t.Fatalf("member's account_activity after looking = %+v, want none", got)
	}
	if got := ofType(h.list(t, "admin"), notifications.TypeHouseholdActivity); len(got) != 1 {
		t.Fatalf("admin's household_activity after the member looked = %+v, want it still", got)
	}

	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries: h.queries, UserID: h.adminID,
		Settings: usersettingsutil.Settings{DisabledNotifications: []usersettingsutil.NotificationType{notifications.TypeHouseholdActivity}},
	}); err != nil {
		t.Fatal(err)
	}
	if got := ofType(h.list(t, "admin"), notifications.TypeHouseholdActivity); len(got) != 0 {
		t.Fatalf("admin's household_activity with the type off = %+v, want none", got)
	}
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{Queries: h.queries, UserID: h.adminID}); err != nil {
		t.Fatal(err)
	}
	if err := audit.MarkSeen(ctx, h.queries, h.adminID, audit.ViewHousehold, removed); err != nil {
		t.Fatal(err)
	}
	if got := ofType(h.list(t, "admin"), notifications.TypeHouseholdActivity); len(got) != 0 {
		t.Fatalf("admin's household_activity after looking = %+v, want none", got)
	}
}
