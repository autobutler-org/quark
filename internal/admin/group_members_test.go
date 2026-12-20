package admin_test

import (
	"context"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// TestGroupMembers_Endpoints drives PUT and DELETE
// /admin/groups/:id/members/:userId: a new membership publishes access_changed
// with no path, adding again answers 204 without an event, and each refusal
// answers its status and the sentinel's text without an event.
func TestGroupMembers_Endpoints(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	h.addUser(t, "member", authutil.StatusActive, false)
	h.addUser(t, "waiting", authutil.StatusPending, false)
	userID := func(name string) string {
		t.Helper()
		user, err := h.database.Queries.GetUserByUsername(ctx, name)
		if err != nil {
			t.Fatal(err)
		}
		return strconv.FormatInt(user.ID, 10)
	}
	created, err := admin.CreateGroup(ctx, admin.CreateGroupParams{Database: h.database, Files: h.files, Name: "Family"})
	if err != nil {
		t.Fatal(err)
	}
	groups, err := admin.ListGroups(ctx, admin.ListGroupsParams{Database: h.database})
	if err != nil {
		t.Fatal(err)
	}
	family := "/api/v0/admin/groups/" + strconv.FormatInt(created.Group.ID, 10) + "/members/"
	everyone := "/api/v0/admin/groups/" + strconv.FormatInt(groups.Groups[0].ID, 10) + "/members/"
	expect := func(step string, method, path string, code int, err error, events ...eventbus.Event) {
		t.Helper()
		w := h.do(method, path)
		if w.Code != code {
			t.Errorf("%s = %d %s, want %d", step, w.Code, w.Body.String(), code)
		}
		if err != nil && errorText(t, w) != err.Error() {
			t.Errorf("%s error = %q, want %q", step, errorText(t, w), err.Error())
		}
		var got []eventbus.Event
		for len(h.events) > 0 {
			evt := <-h.events
			evt.Seq = 0 // the bus's stamp, not part of what was published
			got = append(got, evt)
		}
		if len(got) != len(events) || (len(events) == 1 && got[0] != events[0]) {
			t.Errorf("%s published %v, want %v", step, got, events)
		}
	}
	changed := eventbus.Event{Kind: eventbus.EventAccessChanged}

	expect("add", http.MethodPut, family+userID("member"), http.StatusNoContent, nil, changed)
	expect("add again", http.MethodPut, family+userID("member"), http.StatusNoContent, nil)
	expect("add pending", http.MethodPut, family+userID("waiting"), http.StatusNotFound, authutil.ErrUserNotFound)
	expect("add missing", http.MethodPut, family+"999", http.StatusNotFound, authutil.ErrUserNotFound)
	expect("add to missing group", http.MethodPut, "/api/v0/admin/groups/999/members/"+userID("member"), http.StatusNotFound, admin.ErrGroupNotFound)
	expect("add to everyone", http.MethodPut, everyone+userID("member"), http.StatusBadRequest, admin.ErrBuiltinGroup)
	expect("remove from everyone", http.MethodDelete, everyone+userID("member"), http.StatusBadRequest, admin.ErrBuiltinGroup)

	w := h.do(http.MethodGet, "/api/v0/admin/groups")
	if want := `"members":[{"id":` + userID("member") + `,"username":"member"}]`; w.Code != http.StatusOK || !strings.Contains(w.Body.String(), want) {
		t.Errorf("list = %d %s, want %s", w.Code, w.Body.String(), want)
	}

	expect("remove", http.MethodDelete, family+userID("member"), http.StatusNoContent, nil, changed)
	expect("remove again", http.MethodDelete, family+userID("member"), http.StatusNotFound, admin.ErrNotMember)
}

// TestGroupChanges_ReloadFeedReaders checks that joining or leaving a group a
// feed is published to tells that account to reload its feeds, and deleting
// the group tells everyone who saw its feeds (#5175). A group with no
// published feed adds nothing to access_changed.
func TestGroupChanges_ReloadFeedReaders(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	h.addUser(t, "member", authutil.StatusActive, false)
	h.addUser(t, "other", authutil.StatusActive, false)
	user, err := h.database.Queries.GetUserByUsername(ctx, "member")
	if err != nil {
		t.Fatal(err)
	}
	family, err := admin.CreateGroup(ctx, admin.CreateGroupParams{Database: h.database, Files: h.files, Name: "Family"})
	if err != nil {
		t.Fatal(err)
	}
	quiet, err := admin.CreateGroup(ctx, admin.CreateGroupParams{Database: h.database, Files: h.files, Name: "Quiet"})
	if err != nil {
		t.Fatal(err)
	}
	feed, err := h.database.Queries.CreateFeed(ctx, db.CreateFeedParams{UserID: h.adminID, Url: "https://203.0.113.5/town.xml"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.AddFeedGroups(ctx, db.AddFeedGroupsParams{FeedID: feed.ID, GroupIds: "[" + strconv.FormatInt(family.Group.ID, 10) + "]"}); err != nil {
		t.Fatal(err)
	}
	drain := func() []eventbus.Event {
		var got []eventbus.Event
		for len(h.events) > 0 {
			evt := <-h.events
			evt.Seq = 0
			got = append(got, evt)
		}
		return got
	}
	feedChanged := func(step string, got []eventbus.Event, want eventbus.FeedChanged) {
		t.Helper()
		if len(got) != 2 || got[0].Kind != eventbus.EventAccessChanged || got[1].Kind != eventbus.EventFeedChanged {
			t.Fatalf("%s published %v, want access_changed then feed_changed", step, got)
		}
		data := got[1].Data.(eventbus.FeedChanged)
		if data.FeedID != 0 || data.UserID != want.UserID || !slices.Equal(data.Audience, want.Audience) {
			t.Errorf("%s feed_changed = %+v, want %+v", step, data, want)
		}
	}
	member := strconv.FormatInt(user.ID, 10)
	path := "/api/v0/admin/groups/" + strconv.FormatInt(family.Group.ID, 10)

	if w := h.do(http.MethodPut, path+"/members/"+member); w.Code != http.StatusNoContent {
		t.Fatalf("add = %d %s", w.Code, w.Body.String())
	}
	feedChanged("add", drain(), eventbus.FeedChanged{UserID: user.ID})
	if w := h.do(http.MethodDelete, path+"/members/"+member); w.Code != http.StatusNoContent {
		t.Fatalf("remove = %d %s", w.Code, w.Body.String())
	}
	feedChanged("remove", drain(), eventbus.FeedChanged{UserID: user.ID})

	if w := h.do(http.MethodPut, "/api/v0/admin/groups/"+strconv.FormatInt(quiet.Group.ID, 10)+"/members/"+member); w.Code != http.StatusNoContent {
		t.Fatalf("add to quiet = %d", w.Code)
	}
	if got := drain(); len(got) != 1 || got[0].Kind != eventbus.EventAccessChanged {
		t.Errorf("joining a group with no feed published %v", got)
	}

	if w := h.do(http.MethodPut, path+"/members/"+member); w.Code != http.StatusNoContent {
		t.Fatalf("add again = %d", w.Code)
	}
	_ = drain()
	if w := h.do(http.MethodDelete, path); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", w.Code, w.Body.String())
	}
	readers := []int64{h.adminID, user.ID}
	slices.Sort(readers)
	feedChanged("delete", drain(), eventbus.FeedChanged{Audience: readers})
}

// TestAdminChanges_ReloadFeeds checks that promoting or demoting an account
// tells it to reload its feeds when a feed is published, since admins see
// every published feed, and adds nothing when none is (#5175).
func TestAdminChanges_ReloadFeeds(t *testing.T) {
	h := newAdminHarness(t)
	ctx := context.Background()
	h.addUser(t, "member", authutil.StatusActive, false)
	user, err := h.database.Queries.GetUserByUsername(ctx, "member")
	if err != nil {
		t.Fatal(err)
	}
	drain := func() []eventbus.Event {
		var got []eventbus.Event
		for len(h.events) > 0 {
			got = append(got, <-h.events)
		}
		return got
	}
	step := func(name, path string, wantFeed bool) {
		t.Helper()
		if w := h.do(http.MethodPut, path); w.Code != http.StatusOK {
			t.Fatalf("%s = %d %s", name, w.Code, w.Body.String())
		}
		got := drain()
		if !wantFeed {
			if len(got) != 1 || got[0].Kind != eventbus.EventAccountChanged {
				t.Fatalf("%s with no published feed published %v, want account_changed alone", name, got)
			}
			return
		}
		if len(got) != 2 || got[0].Kind != eventbus.EventAccountChanged || got[1].Kind != eventbus.EventFeedChanged {
			t.Fatalf("%s published %v, want account_changed then feed_changed", name, got)
		}
		if data := got[1].Data.(eventbus.FeedChanged); data.FeedID != 0 || data.UserID != user.ID || data.Audience != nil {
			t.Errorf("%s feed_changed = %+v, want the account alone", name, data)
		}
	}

	step("promote", "/api/v0/admin/promote/member", false)
	step("demote", "/api/v0/admin/demote/member", false)

	feed, err := h.database.Queries.CreateFeed(ctx, db.CreateFeedParams{UserID: h.adminID, Url: "https://203.0.113.5/town.xml"})
	if err != nil {
		t.Fatal(err)
	}
	family, err := admin.CreateGroup(ctx, admin.CreateGroupParams{Database: h.database, Files: h.files, Name: "Family"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.AddFeedGroups(ctx, db.AddFeedGroupsParams{FeedID: feed.ID, GroupIds: "[" + strconv.FormatInt(family.Group.ID, 10) + "]"}); err != nil {
		t.Fatal(err)
	}
	_ = drain()
	step("promote", "/api/v0/admin/promote/member", true)
	step("demote", "/api/v0/admin/demote/member", true)
}
