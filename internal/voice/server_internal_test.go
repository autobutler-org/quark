package voice

// cspell:words remb rtcp

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"github.com/pion/rtcp"
)

// quark is a Quark with bob and carol signed in and voice rooms on.
type quark struct {
	*testing.T
	database *db.DatabaseSqlc
	engine   *gin.Engine
	url      string
	port     int
	voice    *Server
	rooms    *chat.RoomTracker
	users    map[string]int64
	cookies  map[string]*http.Cookie
	// logged is everything Quark logged.
	logged *lockedBuffer
}

type lockedBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *lockedBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *lockedBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// newQuark returns a Quark with nobody in a room. It takes over the log, so
// its tests don't run in parallel.
func newQuark(t *testing.T) *quark {
	t.Helper()
	logged := &lockedBuffer{}
	ginWriter := gin.DefaultWriter
	log.SetOutput(logged)
	gin.DefaultWriter = logged
	t.Cleanup(func() {
		log.SetOutput(os.Stderr)
		gin.DefaultWriter = ginWriter
	})

	database := dbtest.NewDB(t)
	q := &quark{T: t, database: database, port: freeUDPPort(t), users: map[string]int64{}, cookies: map[string]*http.Cookie{}, logged: logged}
	for _, name := range []string{"bob", "carol"} {
		q.users[name] = testkit.CreateUserWithAuthKey(t, database, name, "pass-"+name).ID
		login, err := authutil.Login(t.Context(), database.Queries, authutil.LoginParams{Username: name, AuthKey: dbtest.AuthKey("pass-" + name)})
		if err != nil {
			t.Fatal(err)
		}
		q.cookies[name] = testkit.SessionCookie(login.SessionToken)
	}
	bus, _ := testkit.NewEventBus(t)
	q.voice = NewServer(q.port, "")
	t.Cleanup(q.voice.Close)
	q.rooms = chat.NewRoomTracker(chat.NewRoomTrackerParams{Database: database, EventBus: bus, Audio: q.voice})
	q.voice.Follow(q.rooms)
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	go q.rooms.Watch(ctx)()

	q.engine = testkit.NewAuthEngine(t, middleware.Config{Database: database},
		chat.NewRouter(chat.Deps{Database: database, EventBus: bus, Rooms: q.rooms, DataDir: t.TempDir()}))
	// The access log wraps everything, as it does in server.go.
	outer := gin.New()
	outer.Use(serverutil.AccessLogger())
	// Closing a test server doesn't wait for a hijacked connection, so this does.
	var signaling sync.WaitGroup
	t.Cleanup(signaling.Wait)
	outer.Use(func(c *gin.Context) {
		signaling.Add(1)
		defer signaling.Done()
		c.Next()
	})
	outer.NoRoute(gin.WrapH(q.engine))
	q.url = testkit.NewServer(t, outer).URL
	return q
}

// newLiveQuark is newQuark, skipping the test where LiveKit isn't installed.
func newLiveQuark(t *testing.T) *quark {
	t.Helper()
	if testkit.LookTool(t, binary, "make setup/test-tools") == "" {
		t.Skip("voice rooms need livekit-server: run `make setup/test-tools`")
	}
	return newQuark(t)
}

// freeUDPPort is free on every address, since LiveKit takes it on all of them.
func freeUDPPort(t *testing.T) int {
	t.Helper()
	conn, err := net.ListenPacket("udp4", ":0")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	return conn.LocalAddr().(*net.UDPAddr).Port
}

// portTaken reports whether anything listens on the voice port.
func (q *quark) portTaken() bool {
	conn, err := net.ListenPacket("udp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(q.port)))
	if err != nil {
		return true
	}
	_ = conn.Close()
	return false
}

func (q *quark) expect(want int, method, path, as string, body, into any) {
	q.Helper()
	w := testkit.DoCookie(q.engine, method, "/api/v1"+path, q.cookies[as], body)
	if w.Code != want {
		q.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, w.Code, w.Body, want)
	}
	switch into := into.(type) {
	case *chat.Channel:
		*into = testkit.DecodeJSON[chat.Channel](q.T, w)
	case *chat.JoinRoomResult:
		*into = testkit.DecodeJSON[chat.JoinRoomResult](q.T, w)
	case *map[string]any:
		*into = testkit.DecodeJSON[map[string]any](q.T, w)
	}
}

// channel makes a channel bob owns, with carol in it if she has permissions.
func (q *quark) channel(name string, carol ...string) int64 {
	q.Helper()
	var channel chat.Channel
	q.expect(http.StatusCreated, http.MethodPost, "/chat/channels", "bob", map[string]any{"name": name}, &channel)
	if len(carol) > 0 {
		q.allow(channel.ID, carol...)
	}
	return channel.ID
}

func (q *quark) allow(channelID int64, permissions ...string) {
	q.Helper()
	q.expect(http.StatusOK, http.MethodPut, "/chat/channels/"+roomName(channelID)+"/members", "bob",
		map[string]any{"userId": q.users["carol"], "permissions": permissions}, nil)
}

func joinIDOf(as string) string {
	return base64.StdEncoding.EncodeToString([]byte((as + strings.Repeat("-", chat.JoinIDBytes))[:chat.JoinIDBytes]))
}

func (q *quark) join(channelID int64, as string) chat.JoinRoomResult {
	q.Helper()
	var joined chat.JoinRoomResult
	q.expect(http.StatusOK, http.MethodPost, "/chat/channels/"+roomName(channelID)+"/room/join", as,
		map[string]any{"joinId": joinIDOf(as), "announcement": "c2VhbGVk"}, &joined)
	return joined
}

// enter joins and connects as an app does.
func (q *quark) enter(channelID int64, as string) (*app, chat.JoinRoomResult) {
	q.Helper()
	joined := q.join(channelID, as)
	c := connect(q.T, q.url+joined.URL, joined.Token, q.cookies[as], nil)
	receive(q.T, c.joined, as+" to connect")
	return c, joined
}

func (q *quark) leave(channelID int64, as string) {
	q.Helper()
	q.expect(http.StatusNoContent, http.MethodPost, "/chat/channels/"+roomName(channelID)+"/room/leave", as, map[string]any{"joinId": joinIDOf(as)}, nil)
}

func (q *quark) members(channelID int64) int {
	q.Helper()
	var room map[string]any
	q.expect(http.StatusOK, http.MethodGet, "/chat/channels/"+roomName(channelID)+"/room", "bob", nil, &room)
	members, _ := room["members"].([]any)
	return len(members)
}

var (
	listens = []string{"read_messages"}
	talks   = []string{"read_messages", "send_messages"}
)

// TestServer_Sound has bob and carol hear each other, then takes away
// carol's right to talk and then to listen.
func TestServer_Sound(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	if q.portTaken() {
		t.Fatal("the voice port is open before anyone joined a room")
	}

	bob, bobJoin := q.enter(plans, "bob")
	carol, carolJoin := q.enter(plans, "carol")
	if !q.portTaken() {
		t.Error("nothing listens on the voice port while people are in a room")
	}
	bob.talk("bob")
	carol.talk("carol")
	bob.hears("carol")
	carol.hears("bob")

	q.allow(plans, listens...)
	bob.silent()
	carol.hears("bob")

	q.expect(http.StatusOK, http.MethodDelete, "/chat/channels/"+roomName(plans)+"/members", "bob", map[string]any{"userId": q.users["carol"]}, nil)
	carol.silent()
	receive(t, carol.ended, "carol's connection to end")
	if n := q.members(plans); n != 1 {
		t.Errorf("%d people in the room, want bob alone", n)
	}

	// Clients hear of no server but this Quark.
	for name, c := range map[string]*app{"bob": bob, "carol": carol} {
		c.mu.Lock()
		got := strings.ToLower(string(c.received))
		c.mu.Unlock()
		if own := net.JoinHostPort(ownAddress(), strconv.Itoa(q.port)); !strings.Contains(got, "stun:"+own) {
			t.Errorf("%s was not told to use this Quark, %s, as the STUN server", name, own)
		}
		for _, outside := range []string{"google", "twilio"} {
			if strings.Contains(got, outside) {
				t.Errorf("%s was sent an address at %s", name, outside)
			}
		}
	}

	secret := q.voice.current().secret
	q.voice.Close()
	if q.portTaken() {
		t.Error("the voice port is still open after Quark stopped")
	}

	// A signaling request is logged once it ends.
	testkit.Eventually(t, 5*time.Second, func() bool { return strings.Count(q.logged.String(), chat.SignalPath) == 2 })
	logged := q.logged.String()
	for name, private := range map[string]string{
		"bob's token": bobJoin.Token, "carol's token": carolJoin.Token, "LiveKit's secret": secret,
		"bob's joinId": joinIDOf("bob"), "carol's identity": identity(chat.RoomJoin{UserID: q.users["carol"], JoinID: joinIDOf("carol")}),
		"an address": ownAddress() + ":",
	} {
		if strings.Contains(logged, private) {
			t.Errorf("the log holds %s", name)
		}
	}
}

// TestServer_Listener has carol, who may only read, try to talk.
func TestServer_Listener(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", listens...)
	bob, _ := q.enter(plans, "bob")
	carol, _ := q.enter(plans, "carol")
	bob.talk("bob")
	carol.hears("bob")

	carol.announce("mic", audio, microphone)
	receive(t, carol.refused, "LiveKit to refuse carol's microphone")
	carol.announce("camera", video, camera)
	receive(t, carol.refused, "LiveKit to refuse carol's camera")
	if len(carol.published) != 0 {
		t.Error("a listener published something")
	}

	// Given the right to talk, the same connection may.
	q.allow(plans, talks...)
	testkit.Eventually(t, 5*time.Second, func() bool {
		canTalk, _ := q.rooms.Holds(chat.RoomJoin{ChannelID: plans, UserID: q.users["carol"], JoinID: joinIDOf("carol")})
		return canTalk
	})
	time.Sleep(200 * time.Millisecond)
	carol.talk("carol")
	bob.hears("carol")
	carol.show("carol")
	bob.sees("carol")
}

// TestServer_Camera has carol turn her camera on while she talks, and then
// takes away her right to.
func TestServer_Camera(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	carol, _ := q.enter(plans, "carol")
	carol.talk("carol")
	carol.show("carol")
	// Bob comes late, and sees a camera that was already on.
	bob, _ := q.enter(plans, "bob")
	bob.sees("carol")
	bob.hears("carol")

	q.allow(plans, listens...)
	bob.dark()
	bob.silent()
}

// TestServer_LittleBandwidth has bob's connection carry less than carol's
// camera needs: the picture stops and the sound goes on.
func TestServer_LittleBandwidth(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	bob, _ := q.enter(plans, "bob")
	carol, _ := q.enter(plans, "carol")
	carol.talk("carol")
	carol.show("carol")
	bob.sees("carol")
	bob.hears("carol")

	go func() {
		// What a client says it can take, less every time, as WebRTC does on
		// a connection that fills up.
		tick := time.NewTicker(100 * time.Millisecond)
		defer tick.Stop()
		for estimate := float32(500_000); ; estimate = max(estimate*0.9, 20_000) {
			bob.mu.Lock()
			picture := uint32(bob.pictures[0].SSRC())
			bob.mu.Unlock()
			_ = bob.peer[toSubscriber].WriteRTCP([]rtcp.Packet{
				&rtcp.ReceiverEstimatedMaximumBitrate{Bitrate: estimate, SSRCs: []uint32{picture}},
			})
			select {
			case <-bob.ctx.Done():
				return
			case <-tick.C:
			}
		}
	}()
	bob.stops(bob.sights, 20*time.Second)
	bob.hears("carol")
}

// TestServer_Tokens tries tokens that must not open a room.
func TestServer_Tokens(t *testing.T) {
	q := newLiveQuark(t)
	plans, other := q.channel("plans", talks...), q.channel("other")
	joined := q.join(plans, "bob")
	if joined.URL != chat.SignalPath {
		t.Errorf("url = %q, want %q", joined.URL, chat.SignalPath)
	}
	secret := q.voice.current().secret
	bob := chat.RoomJoin{ChannelID: plans, UserID: q.users["bob"], JoinID: joinIDOf("bob")}
	video := grant{RoomJoin: true, Room: roomName(plans), CanSubscribe: true, CanPublish: true}
	elsewhere := video
	elsewhere.Room = roomName(other)

	refused := func(name, token string, cookie *http.Cookie, want int) {
		t.Helper()
		_, resp, err := dial(t.Context(), q.url+joined.URL, token, cookie, nil)
		if err == nil || resp == nil || resp.StatusCode != want {
			t.Errorf("%s: got %v, want %d", name, err, want)
		}
	}
	refused("an expired token", sign(secret, identity(bob), video, time.Now().Add(-tokenLife)), q.cookies["bob"], http.StatusForbidden)
	refused("a room bob didn't join", sign(secret, identity(bob), elsewhere, time.Now()), q.cookies["bob"], http.StatusForbidden)
	refused("another account's token", joined.Token, q.cookies["carol"], http.StatusForbidden)
	refused("no sign-in", joined.Token, nil, http.StatusUnauthorized)
	refused("no token", "", q.cookies["bob"], http.StatusForbidden)

	// LiveKit's own API is out of reach.
	w := testkit.DoCookie(q.engine, http.MethodGet, "/api/v1/chat/rooms/signal/twirp/livekit.RoomService/ListRooms", q.cookies["bob"], nil)
	if w.Code != http.StatusNotFound {
		t.Errorf("LiveKit's API answered %d through Quark, want 404", w.Code)
	}

	// Naming another room beside a good token still opens the token's room.
	c := connect(t, q.url+joined.URL, joined.Token, q.cookies["bob"], url.Values{"room": {roomName(other)}})
	room := decode(receive(t, c.joined, "bob to connect")[1].bytes)
	if name := string(room[2].bytes); name != roomName(plans) {
		t.Errorf("the token opened room %q, want %q", name, roomName(plans))
	}

	q.leave(plans, "bob")
	receive(t, c.ended, "bob's connection to end")
	refused("a token after leaving", joined.Token, q.cookies["bob"], http.StatusForbidden)
}

// TestServer_TakeOut has bob take carol out: her connection ends at once, and
// her token no longer opens one.
func TestServer_TakeOut(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	bob, _ := q.enter(plans, "bob")
	carol, joined := q.enter(plans, "carol")
	bob.talk("bob")
	carol.talk("carol")
	bob.hears("carol")
	carol.hears("bob")

	q.expect(http.StatusNoContent, http.MethodPost, "/chat/channels/"+roomName(plans)+"/room/remove", "bob",
		map[string]any{"userId": q.users["carol"], "joinId": joinIDOf("carol")}, nil)
	receive(t, carol.ended, "carol's connection to end")
	bob.silent()
	if n := q.members(plans); n != 1 {
		t.Errorf("%d people in the room, want bob alone", n)
	}
	_, resp, err := dial(t.Context(), q.url+joined.URL, joined.Token, q.cookies["carol"], nil)
	if err == nil || resp == nil || resp.StatusCode != http.StatusForbidden {
		t.Errorf("carol's old token: got %v, want 403", err)
	}

	again, _ := q.enter(plans, "carol")
	again.hears("bob")
}

// TestServer_Restart has LiveKit die under a room: the room empties and the
// next join starts it again.
func TestServer_Restart(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	first := q.join(plans, "bob")
	old := q.voice.current()
	old.kill()
	<-old.done
	testkit.Eventually(t, 5*time.Second, func() bool { return q.members(plans) == 0 })

	bob, second := q.enter(plans, "bob")
	if first.Token == second.Token || q.voice.current().secret == old.secret {
		t.Error("the restarted LiveKit kept its secret")
	}
	carol, _ := q.enter(plans, "carol")
	bob.talk("bob")
	carol.hears("bob")
}

// TestServer_ForwardsNoSession checks what LiveKit gets of an app's request.
func TestServer_ForwardsNoSession(t *testing.T) {
	q := newQuark(t)
	got := make(chan *http.Request, 1)
	fake := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet {
			got <- r
		}
	}))
	t.Cleanup(fake.Close)
	api, err := url.Parse(fake.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	q.voice.live = &livekit{secret: "secret", api: api}
	joined := q.join(q.channel("plans"), "bob")

	r, _ := http.NewRequestWithContext(t.Context(), http.MethodGet, q.url+joined.URL+"rtc/validate?sdk=js", nil)
	r.Header.Set("Authorization", "Bearer "+joined.Token)
	r.Header.Set("X-Forwarded-For", "203.0.113.9")
	r.AddCookie(q.cookies["bob"])
	resp, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("answered %d, want 200", resp.StatusCode)
	}
	passed := <-got
	if passed.URL.Path != "/rtc/validate" || passed.URL.RawQuery != "sdk=js" || passed.Header.Get("Authorization") != "Bearer "+joined.Token {
		t.Errorf("LiveKit got %s with %v", passed.URL, passed.Header)
	}
	for name := range passed.Header {
		if !slices.Contains([]string{"Authorization", "User-Agent", "Accept-Encoding"}, name) {
			t.Errorf("LiveKit got the header %s", name)
		}
	}
}

// TestServer_Missing joins on a Quark without LiveKit.
func TestServer_Missing(t *testing.T) {
	q := newQuark(t)
	plans := q.channel("plans")
	t.Setenv("PATH", t.TempDir())
	var answer map[string]any
	q.expect(http.StatusConflict, http.MethodPost, "/chat/channels/"+roomName(plans)+"/room/join", "bob",
		map[string]any{"joinId": joinIDOf("bob"), "announcement": "c2VhbGVk"}, &answer)
	if answer["reason"] != chat.VoiceUnavailableReason {
		t.Errorf("answer = %v, want reason %q", answer, chat.VoiceUnavailableReason)
	}
	if n := q.members(plans); n != 0 {
		t.Errorf("%d people in a room without sound, want none", n)
	}
	if _, _, err := Find(t.Context()); err == nil || errors.Is(err, context.Canceled) {
		t.Errorf("Find = %v, want it to say LiveKit is missing", err)
	}
}
