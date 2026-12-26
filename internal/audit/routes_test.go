package audit_test

import (
	"context"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/gin-gonic/gin"
)

// memberEngine serves the account activity routes as one account.
func memberEngine(database *db.DatabaseSqlc, account audit.Account) *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithUser(account.ID, account.Username),
		testkit.WithRouter(audit.NewRouter(audit.Deps{Database: database})),
	)
}

// adminEngine serves the activity log routes as one account, behind the
// admin middleware as the server mounts them.
func adminEngine(database *db.DatabaseSqlc, account audit.Account) *gin.Engine {
	return testkit.NewTestEngine(
		testkit.WithUser(account.ID, account.Username),
		testkit.WithAdminRouter(database, audit.NewAdminRouter(audit.Deps{Database: database})),
	)
}

func listEvents(t *testing.T, engine *gin.Engine, path string) audit.ListResponse {
	t.Helper()
	w := testkit.DoGet(engine, path)
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d: %s", path, w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[audit.ListResponse](t, w)
}

func actions(page audit.ListResponse) []string {
	got := make([]string, 0, len(page.Events))
	for _, event := range page.Events {
		got = append(got, event.Action)
	}
	return got
}

// TestAccountActivityShowsOnlyTheCallersEvents checks an account reads what
// was done to it as it was written, newest first, and nothing about anyone
// else whatever the query asks for.
func TestAccountActivityShowsOnlyTheCallersEvents(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	appendEntry(t, queries, audit.Entry{
		Actor: alex, Target: mom, Action: audit.ActionAccountDisabled, Scope: "users/mom", Reason: "asked to",
		Metadata: map[string]any{"fileCount": 12}, OccurredAt: noon,
	})
	appendEntry(t, queries, audit.Entry{Actor: mom, Target: alex, Action: audit.ActionShareLinkAdminRevoked})
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountEnabled})

	page := listEvents(t, memberEngine(database, mom), "/api/v0/account/activity?account=alex&category=sharing")
	if got := fmt.Sprint(actions(page)); got != fmt.Sprint([]string{audit.ActionAccountEnabled, audit.ActionAccountDisabled}) {
		t.Fatalf("mom's activity = %s, want only her two events, newest first", got)
	}
	if page.NextBefore != 0 {
		t.Fatalf("nextBefore = %d on a page that was not full, want none", page.NextBefore)
	}
	first := page.Events[1]
	if first.Actor != "alex" || first.Target != "mom" || first.Scope != "users/mom" || first.Reason != "asked to" ||
		!first.OccurredAt.Equal(noon) || fmt.Sprint(first.Metadata["fileCount"]) != "12" {
		t.Fatalf("event = %+v, want it as it was written", first)
	}

	empty := listEvents(t, memberEngine(database, audit.Account{ID: testkit.CreateUser(t, database, "sam").ID, Username: "sam"}), "/api/v0/account/activity")
	if empty.Events == nil || len(empty.Events) != 0 {
		t.Fatalf("an account with no events = %#v, want an empty list", empty.Events)
	}
}

// TestActivityPagesByCursor walks the log two events at a time and checks
// the pages do not overlap and the last one carries no cursor.
func TestActivityPagesByCursor(t *testing.T) {
	database, alex, mom := accounts(t)
	for range 5 {
		appendEntry(t, database.Queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountAppsChanged})
	}
	engine := memberEngine(database, mom)
	var seen []int64
	path := "/api/v0/account/activity?limit=2"
	for pages := 0; ; pages++ {
		if pages > 5 {
			t.Fatal("paging never ended")
		}
		page := listEvents(t, engine, path)
		for _, event := range page.Events {
			seen = append(seen, event.ID)
		}
		if page.NextBefore == 0 {
			break
		}
		path = fmt.Sprintf("/api/v0/account/activity?limit=2&before=%d", page.NextBefore)
	}
	if len(seen) != 5 {
		t.Fatalf("paged ids = %v, want all 5 once", seen)
	}
	for i := 1; i < len(seen); i++ {
		if seen[i] >= seen[i-1] {
			t.Fatalf("paged ids = %v, want strictly newest first", seen)
		}
	}
	for _, bad := range []string{"limit=0", "limit=201", "limit=x", "before=x", "before=-1"} {
		if w := testkit.DoGet(engine, "/api/v0/account/activity?"+bad); w.Code != http.StatusBadRequest {
			t.Errorf("GET ?%s = %d, want 400", bad, w.Code)
		}
	}
}

// TestAdminActivityFiltersAndRefusesMembers checks an admin reads every
// account's events, narrowed by category and by account, and that a member
// is refused both admin routes.
func TestAdminActivityFiltersAndRefusesMembers(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	if err := queries.SetUserAdmin(context.Background(), db.SetUserAdminParams{IsAdmin: 1, Username: alex.Username}); err != nil {
		t.Fatal(err)
	}
	sam := audit.Account{ID: testkit.CreateUser(t, database, "sam").ID, Username: "sam"}
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountPromotedAdmin})
	appendEntry(t, queries, audit.Entry{Actor: mom, Target: mom, Action: audit.ActionPasswordChanged})
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: sam, Action: audit.ActionPathAccessAdminChanged, Scope: "users/sam/Taxes"})
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: sam, Action: audit.ActionGroupMemberAdded, Scope: "group:Parents"})

	engine := adminEngine(database, alex)
	for _, tc := range []struct {
		query string
		want  []string
	}{
		{"", []string{audit.ActionGroupMemberAdded, audit.ActionPathAccessAdminChanged, audit.ActionPasswordChanged, audit.ActionAccountPromotedAdmin}},
		{"?category=accounts", []string{audit.ActionGroupMemberAdded, audit.ActionAccountPromotedAdmin}},
		{"?category=security", []string{audit.ActionPasswordChanged}},
		{"?category=sharing", []string{audit.ActionPathAccessAdminChanged}},
		{"?account=mom", []string{audit.ActionPasswordChanged, audit.ActionAccountPromotedAdmin}},
		{"?account=sam&category=accounts", []string{audit.ActionGroupMemberAdded}},
		{"?account=nobody", []string{}},
	} {
		if got := actions(listEvents(t, engine, "/api/v0/admin/activity"+tc.query)); fmt.Sprint(got) != fmt.Sprint(tc.want) {
			t.Errorf("GET /admin/activity%s = %v, want %v", tc.query, got, tc.want)
		}
	}
	if w := testkit.DoGet(engine, "/api/v0/admin/activity?category=everything"); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown category = %d, want 400", w.Code)
	}

	member := adminEngine(database, mom)
	if w := testkit.DoGet(member, "/api/v0/admin/activity"); w.Code != http.StatusForbidden {
		t.Errorf("a member listing the activity log = %d, want 403", w.Code)
	}
	if w := testkit.DoJSON(member, http.MethodPut, "/api/v0/admin/activity/seen", map[string]any{"eventId": 1}); w.Code != http.StatusForbidden {
		t.Errorf("a member marking the activity log seen = %d, want 403", w.Code)
	}
}

// TestUnseenNoticeAndMarkSeen checks which events are worth a bell notice in
// each view, and that marking a view seen over HTTP clears them without
// touching the other view, moving back, or running ahead of the log.
func TestUnseenNoticeAndMarkSeen(t *testing.T) {
	database, alex, mom := accounts(t)
	queries := database.Queries
	ctx := context.Background()
	sam := audit.Account{ID: testkit.CreateUser(t, database, "sam").ID, Username: "sam"}
	now := time.Now()
	unseen := func(account audit.Account, view audit.View) audit.Unseen {
		t.Helper()
		got, err := audit.UnseenNotice(ctx, queries, account.ID, view, now)
		if err != nil {
			t.Fatal(err)
		}
		return got
	}

	if got := unseen(mom, audit.ViewAccount); got != (audit.Unseen{}) {
		t.Fatalf("unseen on an empty log = %+v, want none", got)
	}

	// Not worth a notice: too old, an everyday change, and what mom did to
	// her own sharing.
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountDisabled, OccurredAt: now.Add(-audit.NoticeWindow - time.Hour)})
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountAppsChanged})
	appendEntry(t, queries, audit.Entry{Actor: mom, Target: mom, Action: audit.ActionShareLinkAdminRevoked})
	if got := unseen(mom, audit.ViewAccount); got != (audit.Unseen{}) {
		t.Fatalf("unseen after events not worth a notice = %+v, want none", got)
	}

	promoted := appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountPromotedAdmin})
	// A change to how mom signs in counts though she made it herself.
	appendEntry(t, queries, audit.Entry{Actor: mom, Target: mom, Action: audit.ActionPasswordChanged})
	if got, want := unseen(mom, audit.ViewAccount), (audit.Unseen{Count: 2, Action: audit.ActionPasswordChanged, Actor: "mom"}); got != want {
		t.Fatalf("mom's unseen = %+v, want %+v", got, want)
	}
	// The promotion is household news for sam, who is neither side of it, and
	// not for alex, who did it. Mom's own password is nobody else's news.
	if got, want := unseen(sam, audit.ViewHousehold), (audit.Unseen{Count: 1, Action: audit.ActionAccountPromotedAdmin, Actor: "alex", Target: "mom"}); got != want {
		t.Fatalf("sam's household unseen = %+v, want %+v", got, want)
	}
	for _, account := range []audit.Account{alex, mom} {
		if got := unseen(account, audit.ViewHousehold); got != (audit.Unseen{}) {
			t.Fatalf("%s's household unseen = %+v, want none", account.Username, got)
		}
	}

	engine := memberEngine(database, mom)
	mark := func(eventID any, want int) {
		t.Helper()
		if w := testkit.DoJSON(engine, http.MethodPut, "/api/v0/account/activity/seen", map[string]any{"eventId": eventID}); w.Code != want {
			t.Fatalf("PUT seen %v = %d, want %d: %s", eventID, w.Code, want, w.Body.String())
		}
	}
	mark(0, http.StatusBadRequest)
	mark("x", http.StatusBadRequest)
	mark(promoted, http.StatusNoContent)
	if got := unseen(mom, audit.ViewAccount); got.Count != 1 || got.Action != audit.ActionPasswordChanged {
		t.Fatalf("mom's unseen after seeing the promotion = %+v, want the password change only", got)
	}
	// A mark far past the newest event stops at the newest, so the next
	// event still raises a notice; an older mark does not move it back.
	mark(promoted+1000, http.StatusNoContent)
	mark(promoted, http.StatusNoContent)
	if got := unseen(mom, audit.ViewAccount); got != (audit.Unseen{}) {
		t.Fatalf("mom's unseen after seeing everything = %+v, want none", got)
	}
	appendEntry(t, queries, audit.Entry{Actor: alex, Target: mom, Action: audit.ActionAccountDemotedAdmin})
	if got := unseen(mom, audit.ViewAccount); got.Count != 1 || got.Action != audit.ActionAccountDemotedAdmin {
		t.Fatalf("mom's unseen after a later event = %+v, want the demotion", got)
	}
	// Mom's mark is hers alone, and only for her own activity.
	if got := unseen(sam, audit.ViewHousehold); got.Count != 2 {
		t.Fatalf("sam's household unseen = %+v, want both role changes", got)
	}
}
