package chat_test

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

type swappableHandler struct {
	mu sync.RWMutex
	h  http.Handler
}

func (s *swappableHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.RLock()
	h := s.h
	s.mu.RUnlock()
	h.ServeHTTP(w, r)
}

func (s *swappableHandler) set(h http.Handler) {
	s.mu.Lock()
	s.h = h
	s.mu.Unlock()
}

// harness is the chat router over a migrated database. Each request acts as
// the account its ?as= names, as an admin when that account is admin.
type harness struct {
	dataDir  string
	srv      *httptest.Server
	handler  *swappableHandler
	users    map[string]int64
	everyone int64
	events   <-chan eventbus.Event
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	presence *chat.PresenceTracker
	rooms    *chat.RoomTracker
}

func newHarness(t *testing.T) harness {
	t.Helper()
	database := dbtest.NewDB(t)
	users := map[string]int64{}
	for _, name := range []string{"admin", "bob", "carol", "dave"} {
		users[name] = testkit.CreateUser(t, database, name).ID
	}
	var everyone int64
	if err := database.Db.QueryRow(`SELECT id FROM groups WHERE name = 'everyone'`).Scan(&everyone); err != nil {
		t.Fatal(err)
	}
	bus, events := testkit.NewEventBus(t)
	h := harness{
		dataDir:  t.TempDir(),
		handler:  &swappableHandler{},
		users:    users,
		everyone: everyone,
		events:   events,
		database: database,
		bus:      bus,
		presence: chat.NewPresenceTracker(chat.NewPresenceTrackerParams{Database: database, EventBus: bus, Grace: presenceGrace}),
		rooms:    chat.NewRoomTracker(chat.NewRoomTrackerParams{Database: database, EventBus: bus}),
	}
	h.setRateLimiter(nil)
	srv := httptest.NewServer(h.handler)
	t.Cleanup(srv.Close)
	h.srv = srv
	return h
}

func (h harness) setRateLimiter(limiter *ratelimitutil.Limiter) {
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: h.users[as], IsAdmin: as == "admin"}
		}),
		testkit.WithRouter(chat.NewRouter(chat.Deps{
			ChatRateLimiter: limiter,
			Database:        h.database,
			EventBus:        h.bus,
			Presence:        h.presence,
			Rooms:           h.rooms,
			DataDir:         h.dataDir,
		})),
	)
	h.handler.set(engine)
}

func (h harness) do(t *testing.T, method, path, as, body string) (int, string) {
	t.Helper()
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	req, err := http.NewRequest(method, h.srv.URL+"/api/v1"+path+sep+"as="+as, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out bytes.Buffer
	if _, err := out.ReadFrom(resp.Body); err != nil {
		t.Fatal(err)
	}
	return resp.StatusCode, out.String()
}

// expect runs a request and fails unless it answers want, decoding the body
// into into when it is not nil.
func (h harness) expect(t *testing.T, want int, method, path, as, body string, into any) {
	t.Helper()
	code, got := h.do(t, method, path, as, body)
	if code != want {
		t.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, code, got, want)
	}
	if into != nil {
		if err := json.Unmarshal([]byte(got), into); err != nil {
			t.Fatalf("decode %s: %v", got, err)
		}
	}
}

func (h harness) channelNames(t *testing.T, as string) []string {
	t.Helper()
	var result chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", as, "", &result)
	names := make([]string, 0, len(result.Channels))
	for _, channel := range result.Channels {
		names = append(names, channel.Name)
	}
	return names
}

// drain returns every event published since the last drain, in order. The
// subscription queues what its channel cannot hold rather than dropping it
// (#2753), so it reads up to a marker it publishes itself instead of stopping
// at the first empty read.
func (h harness) drain() []eventbus.Event {
	const marker = "chat-integration-test-drained"
	h.bus.Publish(eventbus.Event{Kind: eventbus.EventResync, Path: marker})
	var events []eventbus.Event
	for evt := range h.events {
		if evt.Kind == eventbus.EventResync && evt.Path == marker {
			break
		}
		events = append(events, evt)
	}
	return events
}

// heard drains the bus and reports how many chat_channel_changed events were
// published for a channel.
func (h harness) heard(channelID int64) int {
	n := 0
	for _, evt := range h.drain() {
		if changed, ok := evt.Data.(eventbus.ChatChannelChanged); ok && evt.Kind == eventbus.EventChatChannelChanged && changed.ChannelID == channelID {
			n++
		}
	}
	return n
}

// userBody names an account and, for a PUT, the set it gets.
func userBody(id int64, permissions ...string) string {
	names, _ := json.Marshal(append([]string{}, permissions...))
	return `{"userId":` + strconv.FormatInt(id, 10) + `,"permissions":` + string(names) + `}`
}

var (
	viewer = []string{"read_messages"}
	member = []string{"read_messages", "send_messages", "add_reactions", "attach_files"}
	owner  = []string{"read_messages", "send_messages", "add_reactions", "delete_messages", "manage_channel", "manage_members", "manage_reactions", "attach_files", "mention_everyone"}
)

// TestChat_ChannelLifecycle has bob create a channel, share it with carol and
// take it back, while carol gets 404 whenever her set is empty and 403 while
// she is a member without the permission a change needs.
func TestChat_ChannelLifecycle(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	if got := h.channelNames(t, "carol"); len(got) != 1 || got[0] != "general" {
		t.Fatalf("carol's channels = %v, want [general]", got)
	}

	var channel chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans","topic":"weekend"}`, &channel)
	if channel.Name != "plans" || channel.Topic != "weekend" || !slices.Equal(channel.Permissions.Names(), owner) || !channel.IsPrivate || channel.CreatedBy != h.users["bob"] {
		t.Errorf("created %+v", channel)
	}
	if h.heard(channel.ID) != 1 {
		t.Error("create published no chat_channel_changed")
	}
	h.expect(t, http.StatusConflict, http.MethodPost, "/chat/channels", "carol", `{"name":"PLANS"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/chat/channels", "carol", `{"name":" "}`, nil)

	path := "/chat/channels/" + strconv.FormatInt(channel.ID, 10)
	for _, req := range []struct{ method, path, body string }{
		{http.MethodGet, path + "/members", ""},
		{http.MethodPatch, path, `{"name":"mine"}`},
		{http.MethodDelete, path, ""},
		{http.MethodPut, path + "/members", userBody(h.users["carol"], owner...)},
		{http.MethodDelete, path + "/members", userBody(h.users["bob"])},
		{http.MethodGet, "/chat/channels/9999/members", ""},
		{http.MethodGet, "/chat/channels/..%2F1/members", ""},
	} {
		code, body := h.do(t, req.method, req.path, "carol", req.body)
		if code != http.StatusNotFound || strings.Contains(body, "plans") {
			t.Errorf("%s %s as a non-member = %d %s, want 404 without the name", req.method, req.path, code, body)
		}
	}

	var members chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(h.users["carol"], viewer...), &members)
	if len(members.Members) != 2 {
		t.Errorf("members after adding carol = %+v", members.Members)
	}
	if h.heard(channel.ID) != 1 {
		t.Error("adding carol published no chat_channel_changed")
	}
	if got := h.channelNames(t, "carol"); len(got) != 2 || got[1] != "plans" {
		t.Errorf("carol's channels after the add = %v", got)
	}
	h.expect(t, http.StatusOK, http.MethodGet, path+"/members", "carol", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "carol", `{"topic":"x"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, path+"/members", "carol", userBody(h.users["bob"]), nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, path+"/members", "carol", userBody(h.users["carol"], owner...), nil)
	for _, set := range [][]string{{"admin"}, {"view_channel"}, {"send_messages"}, {"delete_messages", "manage_members"}, {}} {
		code, body := h.do(t, http.MethodPut, path+"/members", "bob", userBody(h.users["carol"], set...))
		if code != http.StatusUnprocessableEntity {
			t.Errorf("PUT %v = %d %s, want 422", set, code, body)
		}
	}
	if code, body := h.do(t, http.MethodPut, path+"/members", "bob", userBody(h.users["carol"], "send_messages")); !strings.Contains(body, "send_messages needs read_messages") {
		t.Errorf("an incoherent set = %d %s, want the missing prerequisite named", code, body)
	}
	h.expect(t, http.StatusNotFound, http.MethodPut, path+"/members", "bob", userBody(9999, viewer...), nil)

	var updated chat.Channel
	h.expect(t, http.StatusOK, http.MethodPatch, path, "bob", `{"topic":"sunday"}`, &updated)
	if updated.Name != "plans" || updated.Topic != "sunday" || updated.HideHistory {
		t.Errorf("updated %+v", updated)
	}
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "carol", `{"hideHistory":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPatch, path, "bob", `{"hideHistory":true}`, &updated)
	if updated.Name != "plans" || updated.Topic != "sunday" || !updated.HideHistory {
		t.Errorf("after hiding history %+v", updated)
	}
	h.expect(t, http.StatusOK, http.MethodDelete, path+"/members", "carol", userBody(h.users["carol"]), nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, path+"/members", "bob", userBody(h.users["carol"]), nil)
	h.expect(t, http.StatusNoContent, http.MethodDelete, path, "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, path+"/members", "bob", "", nil)
}

// TestChat_GeneralIsProtected refuses to delete general or take everyone out
// of it, even for an admin.
func TestChat_GeneralIsProtected(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var result chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "admin", "", &result)
	general := result.Channels[0]
	if !general.IsDefault || !slices.Equal(general.Permissions.Names(), member) {
		t.Fatalf("general = %+v", general)
	}
	path := "/chat/channels/" + strconv.FormatInt(general.ID, 10)
	h.expect(t, http.StatusBadRequest, http.MethodDelete, path, "admin", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodDelete, path+"/members", "admin", `{"groupId":`+strconv.FormatInt(h.everyone, 10)+`}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodDelete, path+"/members", "admin", `{}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, path+"/members", "admin", `{"groupId":`+strconv.FormatInt(h.everyone, 10)+`,"permissions":["manage_members"]}`, nil)

	var members chat.ListMembersResult
	h.expect(t, http.StatusOK, http.MethodGet, path+"/members", "carol", "", &members)
	if len(members.Members) != 1 || !members.Members[0].Builtin || len(members.Members[0].Users) != 4 {
		t.Errorf("general's members = %+v, want everyone with all four accounts", members.Members)
	}
}

// TestChat_AdminManagesWithoutSeeing lets an admin rename, re-member and delete
// a channel they are not in, which never shows up in their own list.
func TestChat_AdminManagesWithoutSeeing(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var channel chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"private"}`, &channel)
	path := "/chat/channels/" + strconv.FormatInt(channel.ID, 10)

	var updated chat.Channel
	h.expect(t, http.StatusOK, http.MethodPatch, path, "admin", `{"name":"renamed"}`, &updated)
	if updated.Name != "renamed" || updated.Permissions != 0 {
		t.Errorf("admin rename = %+v", updated)
	}
	h.expect(t, http.StatusOK, http.MethodGet, path+"/members", "admin", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "admin", userBody(h.users["carol"], member...), nil)
	if got := h.channelNames(t, "admin"); len(got) != 1 || got[0] != "general" {
		t.Errorf("admin's channels = %v, want [general]", got)
	}
	h.expect(t, http.StatusNoContent, http.MethodDelete, path, "admin", "", nil)
	if got := h.channelNames(t, "carol"); len(got) != 1 {
		t.Errorf("carol's channels after the delete = %v", got)
	}
}

// TestChat_DelegatedManager gives carol manage_members alone: she sees the
// channel and its members and may change them within what she holds, without
// reading it. dave, with an empty set, gets 404 for all of it.
func TestChat_DelegatedManager(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var channel chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"ops"}`, &channel)
	path := "/chat/channels/" + strconv.FormatInt(channel.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "bob", userBody(h.users["carol"], "manage_members"), nil)

	var result chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "carol", "", &result)
	if len(result.Channels) != 2 || !slices.Equal(result.Channels[1].Permissions.Names(), []string{"manage_members"}) {
		t.Errorf("carol's channels = %+v", result.Channels)
	}
	h.expect(t, http.StatusOK, http.MethodGet, path+"/members", "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, path+"/members", "carol", userBody(h.users["admin"], "manage_members"), nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, path+"/members", "carol", userBody(h.users["admin"], viewer...), nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, path, "carol", `{"topic":"x"}`, nil)

	for _, req := range []struct{ method, path, body string }{
		{http.MethodGet, path + "/members", ""},
		{http.MethodPut, path + "/members", userBody(h.users["dave"], viewer...)},
		{http.MethodPatch, path, `{"topic":"x"}`},
	} {
		if code, body := h.do(t, req.method, req.path, "dave", req.body); code != http.StatusNotFound {
			t.Errorf("%s %s with an empty set = %d %s, want 404", req.method, req.path, code, body)
		}
	}
}

// TestChat_AdminListsEveryChannel has an admin find a channel they are not in
// with all=1, which anyone else is refused.
func TestChat_AdminListsEveryChannel(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"secret"}`, nil)

	h.expect(t, http.StatusForbidden, http.MethodGet, "/chat/channels?all=1", "bob", "", nil)
	var result chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels?all=1", "admin", "", &result)
	if len(result.Channels) != 2 || result.Channels[1].Name != "secret" || result.Channels[1].Permissions != 0 {
		t.Errorf("all=1 as admin = %+v, want general then secret with an empty set", result.Channels)
	}
	if names := h.channelNames(t, "admin"); len(names) != 1 {
		t.Errorf("without all=1 the admin sees %v, want only general", names)
	}
}

// TestChat_LastOwnerCantLeave refuses the last holder of manage_channel
// leaving a channel that still has members with 400.
func TestChat_LastOwnerCantLeave(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var channel chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"design"}`, &channel)
	path := "/chat/channels/" + strconv.FormatInt(channel.ID, 10) + "/members"
	bob := `{"userId":` + strconv.FormatInt(h.users["bob"], 10) + `}`

	h.expect(t, http.StatusOK, http.MethodPut, path, "bob", userBody(h.users["carol"], viewer...), nil)
	code, body := h.do(t, http.MethodDelete, path, "bob", bob)
	if code != http.StatusBadRequest || !strings.Contains(body, "manage_channel") {
		t.Errorf("last manager leaving = %d %s, want 400 naming manage_channel", code, body)
	}
	h.expect(t, http.StatusOK, http.MethodPut, path, "bob", userBody(h.users["carol"], owner...), nil)
	h.expect(t, http.StatusOK, http.MethodDelete, path, "bob", bob, nil)
}
