package chat_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

func joinID(fill byte) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{fill}, chat.JoinIDBytes))
}

func joinBody(fill byte) string {
	return `{"joinId":"` + joinID(fill) + `","announcement":"c2VhbGVk"}`
}

func roomPath(channelID int64) string {
	return "/chat/channels/" + strconv.FormatInt(channelID, 10) + "/room"
}

// roomsHeard drains the bus and returns its chat_room_changed events.
func (h harness) roomsHeard() []eventbus.ChatRoomChanged {
	var got []eventbus.ChatRoomChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatRoomChanged); ok && evt.Kind == eventbus.EventChatRoomChanged {
			got = append(got, data)
		}
	}
	return got
}

// occupied asks GET /chat/rooms as as.
func (h harness) occupied(t *testing.T, as string) []chat.RoomOccupants {
	t.Helper()
	var result chat.ListRoomsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/rooms", as, "", &result)
	return result.Rooms
}

// TestChatRooms_ReadersOnly has bob and carol share a room that dave, who
// only manages members, and an admin outside the channel can't see, join,
// leave or hear about.
func TestChatRooms_ReadersOnly(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	bob, carol := h.users["bob"], h.users["carol"]
	var plans chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	members := "/chat/channels/" + strconv.FormatInt(plans.ID, 10) + "/members"
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(carol, viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(h.users["dave"], "manage_members"), nil)
	h.drain()
	path := roomPath(plans.ID)

	var joined chat.JoinRoomResult
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "bob", joinBody('b'), &joined)
	if !joined.CanTalk || joined.PostMessage || len(joined.Room.Members) != 1 || joined.Room.ChannelID != plans.ID {
		t.Errorf("bob joined %+v", joined)
	}
	var listed chat.ListRoomsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/rooms", "bob", "", &listed)
	if !listed.Available {
		t.Error("the list says voice rooms are not available")
	}
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "carol", joinBody('c'), &joined)
	if joined.CanTalk || len(joined.Room.Members) != 2 {
		t.Errorf("carol, who only reads, joined %+v", joined)
	}
	heard := h.roomsHeard()
	if len(heard) != 2 || !slices.Equal(heard[1].UserIDs, []int64{bob, carol}) {
		t.Fatalf("heard %+v, want a change for each join", heard)
	}
	for _, changed := range heard {
		if changed.ChannelID != plans.ID || !slices.Equal(slices.Sorted(slices.Values(changed.Audience)), []int64{bob, carol}) {
			t.Errorf("heard %+v, want it for the channel's readers alone", changed)
		}
	}

	var room chat.Room
	h.expect(t, http.StatusOK, http.MethodGet, path, "carol", "", &room)
	if len(room.Members) != 2 || room.Members[0].UserID != bob || room.Members[0].JoinID != joinID('b') ||
		string(room.Members[0].Announcement) != "sealed" || room.Members[0].JoinedAt.IsZero() {
		t.Errorf("room = %+v", room)
	}
	if rooms := h.occupied(t, "carol"); len(rooms) != 1 || rooms[0].ChannelID != plans.ID || !slices.Equal(rooms[0].UserIDs, []int64{bob, carol}) {
		t.Errorf("carol sees rooms %+v", rooms)
	}

	for _, as := range []string{"dave", "admin"} {
		if rooms := h.occupied(t, as); len(rooms) != 0 {
			t.Errorf("%s sees rooms %+v, want none", as, rooms)
		}
		h.expect(t, http.StatusNotFound, http.MethodGet, path, as, "", nil)
		for _, body := range []string{joinBody('d'), "nonsense"} {
			h.expect(t, http.StatusNotFound, http.MethodPost, path+"/join", as, body, nil)
			h.expect(t, http.StatusNotFound, http.MethodPost, path+"/leave", as, body, nil)
		}
	}

	// Leaving twice, or naming someone else's join, is not an error.
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/leave", "carol", joinBody('b'), nil)
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/leave", "carol", joinBody('c'), nil)
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/leave", "carol", joinBody('c'), nil)
	if heard := h.roomsHeard(); len(heard) != 1 || !slices.Equal(heard[0].UserIDs, []int64{bob}) {
		t.Errorf("heard %+v, want carol leaving once", heard)
	}
}

// TestChatRooms_Refusals covers bad bodies, the limiter and each 409.
func TestChatRooms_Refusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	var plans, masks chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &masks)
	join := roomPath(plans.ID) + "/join"

	sealed := func(n int) string {
		return `{"joinId":"` + joinID('b') + `","announcement":"` + base64.StdEncoding.EncodeToString(make([]byte, n)) + `"}`
	}
	for _, body := range []string{"", `{"joinId":"AAAA","announcement":"AAAA"}`, sealed(0), sealed(chat.MaxAnnouncementBytes + 1), sealed(1 << 20)} {
		h.expect(t, http.StatusBadRequest, http.MethodPost, join, "bob", body, nil)
	}
	h.expect(t, http.StatusBadRequest, http.MethodPost, roomPath(plans.ID)+"/leave", "bob", `{"joinId":"AAAA"}`, nil)
	h.expect(t, http.StatusOK, http.MethodPost, join, "bob", sealed(chat.MaxAnnouncementBytes), nil)

	h.expect(t, http.StatusConflict, http.MethodPost, roomPath(masks.ID)+"/join", "bob", joinBody('b'), nil)

	members := "/chat/channels/" + strconv.FormatInt(plans.ID, 10) + "/members"
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusConflict, http.MethodPost, join, "carol", joinBody('b'), nil)
	for i := range chat.MaxRoomMembers - 1 {
		name := "guest" + strconv.Itoa(i)
		h.users[name] = testkit.CreateUser(t, h.database, name).ID
		h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(h.users[name], member...), nil)
		h.expect(t, http.StatusOK, http.MethodPost, join, name, joinBody(byte(i)), nil)
	}
	h.expect(t, http.StatusConflict, http.MethodPost, join, "carol", joinBody('c'), nil)

	h.setRateLimiter(ratelimitutil.NewWithRate(0, 1))
	h.expect(t, http.StatusConflict, http.MethodPost, join, "carol", joinBody('c'), nil)
	h.expect(t, http.StatusTooManyRequests, http.MethodPost, join, "carol", joinBody('c'), nil)

	// Outsiders still get their 404 in multi-instance mode.
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: h.users[c.Query("as")]}
		}),
		testkit.WithRouter(chat.NewRouter(chat.Deps{Database: h.database, MultiInstance: true})),
	)
	h.handler.set(engine)
	h.expect(t, http.StatusConflict, http.MethodPost, join, "bob", joinBody('b'), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, join, "dave", joinBody('b'), nil)
	var listed chat.ListRoomsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/rooms", "bob", "", &listed)
	if listed.Available || len(listed.Rooms) != 0 {
		t.Errorf("rooms in multi-instance mode = %+v", listed)
	}
}

// TestChatRooms_MovingTellsBothRooms moves bob to another room and from one
// device to another, and asks for the direct message's post once.
func TestChatRooms_MovingTellsBothRooms(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	bob, dave := h.users["bob"], h.users["dave"]
	var plans, dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "dave", keysBody('d', false), nil)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob", `{"userIds":[`+strconv.FormatInt(dave, 10)+`]}`, &dm)
	h.expect(t, http.StatusOK, http.MethodPost, roomPath(plans.ID)+"/join", "bob", joinBody('1'), nil)
	h.drain()

	var joined chat.JoinRoomResult
	h.expect(t, http.StatusOK, http.MethodPost, roomPath(dm.ID)+"/join", "bob", joinBody('2'), &joined)
	if !joined.PostMessage {
		t.Error("the first into a direct message was not asked to post")
	}
	heard := h.roomsHeard()
	slices.SortFunc(heard, func(a, b eventbus.ChatRoomChanged) int { return int(a.ChannelID - b.ChannelID) })
	if len(heard) != 2 || len(heard[0].UserIDs) != 0 || heard[0].UserIDs == nil || !slices.Equal(heard[1].UserIDs, []int64{bob}) {
		t.Errorf("heard %+v, want the first room emptied and the second joined", heard)
	}

	// Another device takes over, and the first one's leave ends nothing.
	h.expect(t, http.StatusOK, http.MethodPost, roomPath(dm.ID)+"/join", "bob", joinBody('3'), &joined)
	if joined.PostMessage || len(joined.Room.Members) != 1 || joined.Room.Members[0].JoinID != joinID('3') {
		t.Errorf("the second device joined %+v", joined)
	}
	h.expect(t, http.StatusNoContent, http.MethodPost, roomPath(dm.ID)+"/leave", "bob", joinBody('2'), nil)
	if rooms := h.occupied(t, "dave"); len(rooms) != 1 || !slices.Equal(rooms[0].UserIDs, []int64{bob}) {
		t.Errorf("dave sees %+v, want bob in their direct message", rooms)
	}
}

// audioCalls records what the tracker told the audio server.
type audioCalls struct {
	mu    sync.Mutex
	calls []string
	// down is what Open fails with.
	down error
}

func (a *audioCalls) Open(context.Context, chat.RoomJoin, bool) (string, error) {
	return "token", a.down
}

func (a *audioCalls) ServeSignal(w http.ResponseWriter, _ *http.Request, userID int64, path string) {
	_, _ = w.Write([]byte(strconv.FormatInt(userID, 10) + " " + path))
}

func (a *audioCalls) Remove(join chat.RoomJoin) { a.add("remove " + join.JoinID) }

func (a *audioCalls) SetCanTalk(join chat.RoomJoin, canTalk bool) {
	a.add("talk " + join.JoinID + " " + strconv.FormatBool(canTalk))
}

func (a *audioCalls) add(call string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.calls = append(a.calls, call)
}

func (a *audioCalls) heard(call string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return slices.Contains(a.calls, call)
}

// TestChatRooms_LosingAccess takes someone out of a room, or stops them
// talking, for each way they can lose the permission.
func TestChatRooms_LosingAccess(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	ctx := t.Context()
	audio := &audioCalls{}
	h.rooms = chat.NewRoomTracker(chat.NewRoomTrackerParams{Database: h.database, EventBus: h.bus, Audio: audio})
	h.setRateLimiter(nil)
	watchCtx, stop := context.WithCancel(ctx)
	run := h.rooms.Watch(watchCtx)
	done := make(chan struct{})
	go func() { defer close(done); run() }()
	t.Cleanup(func() { stop(); <-done })

	var plans chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	members := "/chat/channels/" + strconv.FormatInt(plans.ID, 10) + "/members"
	carol, dave := h.users["carol"], h.users["dave"]
	erin := testkit.CreateUser(t, h.database, "erin").ID
	h.users["erin"] = erin
	team, err := h.database.Queries.CreateGroup(ctx, "team")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.AddGroupMember(ctx, db.AddGroupMemberParams{GroupID: team.ID, UserID: dave}); err != nil {
		t.Fatal(err)
	}
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(carol, member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(erin, member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob",
		`{"groupId":`+strconv.FormatInt(team.ID, 10)+`,"permissions":["read_messages","send_messages"]}`, nil)
	join := func(as string, fill byte) {
		t.Helper()
		h.expect(t, http.StatusOK, http.MethodPost, roomPath(plans.ID)+"/join", as, joinBody(fill), nil)
	}
	join("bob", 'b')
	join("carol", 'c')
	join("dave", 'd')
	join("erin", 'e')
	eventually := func(what, call string, in ...string) {
		t.Helper()
		t.Log("waiting for: " + what)
		want := []int64{}
		for _, name := range in {
			want = append(want, h.users[name])
		}
		testkit.Eventually(t, 5*time.Second, func() bool {
			rooms := h.occupied(t, "bob")
			return len(rooms) == 1 && slices.Equal(rooms[0].UserIDs, want) && audio.heard(call)
		})
	}

	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(carol, viewer...), nil)
	eventually("carol lost send_messages", "talk "+joinID('c')+" false", "bob", "carol", "dave", "erin")
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(carol, member...), nil)
	eventually("carol got it back", "talk "+joinID('c')+" true", "bob", "carol", "dave", "erin")
	h.expect(t, http.StatusOK, http.MethodDelete, members, "bob", userBody(carol), nil)
	eventually("carol lost read_messages", "remove "+joinID('c'), "bob", "dave", "erin")

	if _, err := h.database.Db.Exec(`DELETE FROM group_members WHERE user_id = $1`, dave); err != nil {
		t.Fatal(err)
	}
	h.bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	eventually("dave left the group", "remove "+joinID('d'), "bob", "erin")

	if _, err := h.database.Db.Exec(`UPDATE users SET status = 'disabled' WHERE id = $1`, erin); err != nil {
		t.Fatal(err)
	}
	h.bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	eventually("erin was turned off", "remove "+joinID('e'), "bob")
	h.expect(t, http.StatusNotFound, http.MethodPost, roomPath(plans.ID)+"/join", "erin", joinBody('e'), nil)

	if _, err := h.database.Db.Exec(`UPDATE users SET status = 'active' WHERE id = $1`, erin); err != nil {
		t.Fatal(err)
	}
	join("erin", 'f')
	if _, err := h.database.Db.Exec(`DELETE FROM users WHERE id = $1`, erin); err != nil {
		t.Fatal(err)
	}
	h.bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	eventually("erin was deleted", "remove "+joinID('f'), "bob")

	h.expect(t, http.StatusNoContent, http.MethodDelete, "/chat/channels/"+strconv.FormatInt(plans.ID, 10), "bob", "", nil)
	testkit.Eventually(t, 5*time.Second, func() bool { return audio.heard("remove " + joinID('b')) })
}

// TestChatRooms_Audio hands a joiner what connects them, passes their
// connection on as them, and lists nobody when there is no audio server.
func TestChatRooms_Audio(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	audio := &audioCalls{}
	h.rooms = chat.NewRoomTracker(chat.NewRoomTrackerParams{Database: h.database, EventBus: h.bus, Audio: audio})
	h.setRateLimiter(nil)
	var plans chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	join := roomPath(plans.ID) + "/join"

	audio.down = chat.ErrVoiceUnavailable
	code, body := h.do(t, http.MethodPost, join, "bob", joinBody('b'))
	if code != http.StatusConflict || !strings.Contains(body, `"reason":"voice_unavailable"`) {
		t.Errorf("join without an audio server = %d %s, want 409 voice_unavailable", code, body)
	}
	if rooms := h.occupied(t, "bob"); len(rooms) != 0 {
		t.Errorf("a refused join is listed: %+v", rooms)
	}

	audio.down = nil
	var joined chat.JoinRoomResult
	h.expect(t, http.StatusOK, http.MethodPost, join, "bob", joinBody('b'), &joined)
	if joined.URL != chat.SignalPath || joined.Token != "token" {
		t.Errorf("join answered url %q and token %q", joined.URL, joined.Token)
	}
	want := strconv.FormatInt(h.users["bob"], 10) + " /rtc/v1"
	if code, body := h.do(t, http.MethodGet, "/chat/rooms/signal/rtc/v1", "bob", ""); code != http.StatusOK || body != want {
		t.Errorf("signal = %d %q, want 200 %q", code, body, want)
	}
}

// TestChatRooms_TakeOut has people take each other out of a room: who may, an
// old joinId, someone already gone, and an app that comes back by itself.
func TestChatRooms_TakeOut(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	audio := &audioCalls{}
	h.rooms = chat.NewRoomTracker(chat.NewRoomTrackerParams{Database: h.database, EventBus: h.bus, Audio: audio})
	h.setRateLimiter(nil)
	bob, carol := h.users["bob"], h.users["carol"]
	erin := testkit.CreateUser(t, h.database, "erin").ID
	h.users["erin"] = erin
	var plans chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	members := "/chat/channels/" + strconv.FormatInt(plans.ID, 10) + "/members"
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(carol, viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(erin, member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, members, "bob", userBody(h.users["dave"], "manage_members"), nil)
	path := roomPath(plans.ID)
	body := func(userID int64, fill byte) string {
		return `{"userId":` + strconv.FormatInt(userID, 10) + `,"joinId":"` + joinID(fill) + `"}`
	}
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "bob", joinBody('b'), nil)
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "carol", joinBody('c'), nil)
	h.drain()

	h.expect(t, http.StatusForbidden, http.MethodPost, path+"/remove", "carol", body(bob, 'b'), nil)
	for _, as := range []string{"dave", "admin"} {
		h.expect(t, http.StatusNotFound, http.MethodPost, path+"/remove", as, body(bob, 'b'), nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, path+"/remove", as, "nonsense", nil)
	}
	h.expect(t, http.StatusBadRequest, http.MethodPost, path+"/remove", "erin", "nonsense", nil)
	// An earlier join, and a join of someone else's, end nothing.
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/remove", "erin", body(bob, 'a'), nil)
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/remove", "erin", body(bob, 'c'), nil)
	if heard := h.roomsHeard(); len(heard) != 0 || audio.heard("remove "+joinID('b')) {
		t.Fatalf("a removal that names nobody in the room did something: %+v", heard)
	}

	// erin isn't in the room herself. The second time bob is already gone.
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/remove", "erin", body(bob, 'b'), nil)
	h.expect(t, http.StatusNoContent, http.MethodPost, path+"/remove", "erin", body(bob, 'b'), nil)
	if heard := h.roomsHeard(); len(heard) != 1 || !slices.Equal(heard[0].UserIDs, []int64{carol}) {
		t.Errorf("heard %+v, want bob gone once", heard)
	}
	if !audio.heard("remove " + joinID('b')) {
		t.Error("bob's connection was left open")
	}

	// bob's app, reconnecting, may not undo it. bob may, and his app may
	// reconnect again after that.
	rejoin := func(fill byte) string { return strings.TrimSuffix(joinBody(fill), "}") + `,"rejoin":true}` }
	code, answer := h.do(t, http.MethodPost, path+"/join", "bob", rejoin('x'))
	if code != http.StatusConflict || !strings.Contains(answer, `"reason":"taken_out"`) {
		t.Errorf("rejoining after being taken out = %d %s, want 409 taken_out", code, answer)
	}
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "bob", joinBody('y'), nil)
	h.expect(t, http.StatusOK, http.MethodPost, path+"/join", "bob", rejoin('z'), nil)
}
