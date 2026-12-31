package voice

import (
	"net"
	"net/http"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

// line is an app's UDP socket, which can go dead without anyone being told.
type line struct {
	net.PacketConn
	dead atomic.Bool
}

func newLine(t *testing.T) *line {
	t.Helper()
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return &line{PacketConn: conn}
}

func (l *line) ReadFrom(p []byte) (int, net.Addr, error) {
	for {
		n, from, err := l.PacketConn.ReadFrom(p)
		if err != nil || !l.dead.Load() {
			return n, from, err
		}
	}
}

func (l *line) WriteTo(p []byte, to net.Addr) (int, error) {
	if l.dead.Load() {
		return len(p), nil
	}
	return l.PacketConn.WriteTo(p, to)
}

// signUp adds an account that may talk in a channel.
func (q *quark) signUp(channelID int64, name string) {
	q.Helper()
	q.users[name] = testkit.CreateUserWithAuthKey(q.T, q.database, name, "pass-"+name).ID
	login, err := authutil.Login(q.Context(), q.database.Queries, authutil.LoginParams{Username: name, AuthKey: dbtest.AuthKey("pass-" + name)})
	if err != nil {
		q.Fatal(err)
	}
	q.cookies[name] = testkit.SessionCookie(login.SessionToken)
	q.expect(http.StatusOK, http.MethodPut, "/chat/channels/"+roomName(channelID)+"/members", "bob",
		map[string]any{"userId": q.users[name], "permissions": talks}, nil)
}

func (q *quark) joinOf(channelID int64, as string) chat.RoomJoin {
	return chat.RoomJoin{ChannelID: channelID, UserID: q.users[as], JoinID: joinIDOf(as)}
}

// connected waits until LiveKit said who connected.
func (q *quark) connected(channelID int64, as string) {
	q.Helper()
	testkit.Eventually(q.T, 15*time.Second, func() bool {
		_, ok := q.voice.current().connected.Load(q.joinOf(channelID, as))
		return ok
	})
}

// TestServer_Endings has people's connections end in every way they can
// without the app saying so (#6010). Each is off the list within about a
// minute, and bob, who really is there, stays.
func TestServer_Endings(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans")
	for _, name := range []string{"killed", "offline", "unheard", "twice", "overtaken"} {
		q.signUp(plans, name)
	}
	enter := func(name string, with *line) *app {
		joined := q.join(plans, name)
		c := connectOver(t, with, q.url+joined.URL, joined.Token, q.cookies[name], nil)
		receive(t, c.joined, name+" to connect")
		return c
	}

	enter("bob", newLine(t))
	q.connected(plans, "bob")

	// The system closes a killed app's sockets without a goodbye.
	killedLine := newLine(t)
	killed := enter("killed", killedLine)
	q.connected(plans, "killed")

	// Out of range, not even that.
	offlineLine := newLine(t)
	enter("offline", offlineLine)
	q.connected(plans, "offline")

	// As behind a router that doesn't forward the UDP port.
	unheardLine := newLine(t)
	unheardLine.dead.Store(true)
	enter("unheard", unheardLine)

	// A second connection takes the place of the first, and ends too.
	firstLine, secondLine := newLine(t), newLine(t)
	enter("twice", firstLine)
	q.connected(plans, "twice")
	first, _ := q.voice.current().connected.Load(q.joinOf(plans, "twice"))
	twice := enter("twice", secondLine)
	testkit.Eventually(t, 15*time.Second, func() bool {
		sid, _ := q.voice.current().connected.Load(q.joinOf(plans, "twice"))
		return sid != nil && sid != first
	})

	// LiveKit's participant_joined can come after the end it was overtaken
	// by, and is then the last thing it says about them.
	q.join(plans, "overtaken")
	evt := event{Event: "participant_joined"}
	evt.Room.Name = roomName(plans)
	evt.Participant.Sid, evt.Participant.Identity = "PA_gone", identity(q.joinOf(plans, "overtaken"))
	q.voice.heard(q.voice.current(), evt)

	if n := q.members(plans); n != 6 {
		t.Fatalf("%d people in the room before anyone went, want 6", n)
	}
	for _, l := range []*line{killedLine, offlineLine, secondLine} {
		l.dead.Store(true)
	}
	_ = killed.conn.CloseNow()
	_ = twice.conn.CloseNow()

	gone := time.Now()
	for left := q.members(plans); left > 1; left = q.members(plans) {
		if time.Since(gone) > 70*time.Second {
			for name := range q.users {
				if _, held := q.rooms.Holds(q.joinOf(plans, name)); held && name != "bob" {
					t.Errorf("%s is still listed after %s", name, time.Since(gone).Round(time.Second))
				}
			}
			break
		}
		time.Sleep(500 * time.Millisecond)
	}
	if _, held := q.rooms.Holds(q.joinOf(plans, "bob")); !held {
		t.Error("bob was taken out of the room while connected")
	}
	if q.rooms.Others(q.users["bob"]) {
		t.Error("Others counts someone who is gone")
	}

	q.leave(plans, "bob")
	testkit.Eventually(t, 30*time.Second, q.voice.current().idle)
}

// TestServer_LostEvents loses what LiveKit said about someone, in both
// directions, and has the check put it right.
func TestServer_LostEvents(t *testing.T) {
	q := newLiveQuark(t)
	plans := q.channel("plans", talks...)
	q.enter(plans, "bob")
	q.connected(plans, "bob")
	lk, bob, carol := q.voice.current(), q.joinOf(plans, "bob"), q.joinOf(plans, "carol")
	sid, _ := lk.connected.Load(bob)

	// carol is on her way in: neither listed as connected nor told off.
	q.join(plans, "carol")
	q.voice.check(lk)
	if _, held := q.rooms.Holds(carol); !held {
		t.Error("the check took out someone still connecting")
	}
	if now, _ := lk.connected.Load(bob); now != sid {
		t.Errorf("the check changed bob's session from %v to %v", sid, now)
	}

	// Without participant_joined bob would be off the list in 30 seconds.
	q.rooms.Disconnected(bob)
	lk.connected.Delete(bob)
	q.voice.check(lk)
	if now, _ := lk.connected.Load(bob); now != sid {
		t.Errorf("bob's session is %v after the check, want %v", now, sid)
	}

	// Without participant_left carol would hold LiveKit's address in place,
	// and stay listed, for good.
	lk.connected.Store(carol, "PA_gone")
	q.rooms.Connected(carol)
	q.voice.check(lk)
	if _, there := lk.connected.Load(carol); there {
		t.Error("carol still counts as connected")
	}
	if _, held := q.rooms.Holds(carol); !held {
		t.Error("carol has no time to come back")
	}

	// The same for someone no room holds any more.
	q.leave(plans, "carol")
	lk.connected.Store(carol, "PA_gone")
	q.voice.check(lk)
	if _, there := lk.connected.Load(carol); there {
		t.Error("someone in no room still counts as connected")
	}

	time.Sleep(chat.RoomGrace + time.Second)
	if _, held := q.rooms.Holds(bob); !held {
		t.Error("bob was taken out of the room while connected")
	}
}
