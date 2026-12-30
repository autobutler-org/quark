package chat

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"slices"
	"testing"
	"testing/synctest"
	"time"
)

// fakeRoomAudio records what the tracker told the audio server. Like a real
// one it reports a removed join as disconnected, from inside the call.
type fakeRoomAudio struct {
	tracker *RoomTracker
	calls   []string
}

func (a *fakeRoomAudio) Open(context.Context, RoomJoin, bool) (string, error) { return "", nil }

func (a *fakeRoomAudio) ServeSignal(http.ResponseWriter, *http.Request, int64, string) {}

func (a *fakeRoomAudio) Remove(join RoomJoin) {
	a.calls = append(a.calls, fmt.Sprintf("remove %d %s", join.ChannelID, join.JoinID))
	a.tracker.Disconnected(join)
}

func (a *fakeRoomAudio) SetCanTalk(join RoomJoin, canTalk bool) {
	a.calls = append(a.calls, fmt.Sprintf("talk %d %s %t", join.ChannelID, join.JoinID, canTalk))
}

// newAudioTracker is a tracker with a fake audio server and no database, so
// it publishes nothing.
func newAudioTracker() (*RoomTracker, *fakeRoomAudio) {
	audio := &fakeRoomAudio{}
	audio.tracker = NewRoomTracker(NewRoomTrackerParams{Audio: audio})
	return audio.tracker, audio
}

func mustJoin(t *testing.T, tracker *RoomTracker, params joinParams) bool {
	t.Helper()
	post, err := tracker.join(params)
	if err != nil {
		t.Fatalf("join %+v: %v", params, err)
	}
	return post
}

func wantRoom(t *testing.T, tracker *RoomTracker, channelID int64, want ...int64) {
	t.Helper()
	if got := tracker.userIDs(channelID); !slices.Equal(got, want) {
		t.Errorf("room %d holds %v, want %v", channelID, got, want)
	}
}

// TestRoomTracker_JoinThatNeverConnects drops a join after 30 seconds without
// an audio connection, and refuses the connection when it comes later.
func TestRoomTracker_JoinThatNeverConnects(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, audio := newAudioTracker()
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 7, joinID: "a"})
		time.Sleep(RoomGrace - time.Second)
		synctest.Wait()
		wantRoom(t, tracker, 1, 7)
		time.Sleep(2 * time.Second)
		synctest.Wait()
		wantRoom(t, tracker, 1)
		if len(tracker.rooms) != 0 {
			t.Errorf("an empty room is still held: %v", tracker.rooms)
		}
		tracker.Connected(RoomJoin{1, 7, "a"})
		if want := []string{"remove 1 a", "remove 1 a"}; !slices.Equal(audio.calls, want) {
			t.Errorf("audio heard %v, want %v", audio.calls, want)
		}
	})
}

// TestRoomTracker_DisconnectGrace keeps someone listed for 30 seconds after
// their connection drops, and for good when they come back in time.
func TestRoomTracker_DisconnectGrace(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, audio := newAudioTracker()
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 7, joinID: "a"})
		tracker.Connected(RoomJoin{1, 7, "a"})
		time.Sleep(time.Hour)
		synctest.Wait()
		wantRoom(t, tracker, 1, 7)

		tracker.Disconnected(RoomJoin{1, 7, "a"})
		time.Sleep(RoomGrace - time.Second)
		tracker.Connected(RoomJoin{1, 7, "a"})
		time.Sleep(time.Hour)
		synctest.Wait()
		wantRoom(t, tracker, 1, 7)

		tracker.Disconnected(RoomJoin{1, 7, "a"})
		// Hearing it twice doesn't start the 30 seconds over.
		time.Sleep(RoomGrace - time.Second)
		tracker.Disconnected(RoomJoin{1, 7, "a"})
		synctest.Wait()
		wantRoom(t, tracker, 1, 7)
		time.Sleep(2 * time.Second)
		synctest.Wait()
		wantRoom(t, tracker, 1)
		if want := []string{"remove 1 a"}; !slices.Equal(audio.calls, want) {
			t.Errorf("audio heard %v, want %v", audio.calls, want)
		}
	})
}

// TestRoomTracker_OneRoomAtATime moves an account between rooms and between
// devices, leaving a stale join nothing to end, and keeps a join that is sent
// twice.
func TestRoomTracker_OneRoomAtATime(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, audio := newAudioTracker()
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 7, joinID: "phone"})
		tracker.Connected(RoomJoin{1, 7, "phone"})
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 8, joinID: "other"})
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 7, joinID: "laptop"})
		wantRoom(t, tracker, 1, 8, 7)
		tracker.leave(1, 7, "phone")
		tracker.leave(1, 7, "other")
		wantRoom(t, tracker, 1, 8, 7)

		mustJoin(t, tracker, joinParams{channelID: 2, userID: 7, joinID: "laptop2"})
		wantRoom(t, tracker, 1, 8)
		wantRoom(t, tracker, 2, 7)
		if !tracker.Others(7) || !tracker.Others(9) {
			t.Error("Others missed the account in room 1")
		}
		tracker.leave(1, 8, "other")
		if tracker.Others(7) || !tracker.Others(8) {
			t.Error("Others counted the asking account, or missed 7 in room 2")
		}
		audio.calls = slices.DeleteFunc(audio.calls, func(call string) bool { return call == "remove 1 other" })
		if want := []string{"remove 1 phone", "remove 1 laptop"}; !slices.Equal(audio.calls, want) {
			t.Errorf("audio heard %v, want %v", audio.calls, want)
		}

		tracker.Connected(RoomJoin{2, 7, "laptop2"})
		mustJoin(t, tracker, joinParams{channelID: 2, userID: 7, joinID: "laptop2", announcement: []byte("new")})
		time.Sleep(time.Hour)
		synctest.Wait()
		if members := tracker.room(2).Members; len(members) != 1 || string(members[0].Announcement) != "new" {
			t.Errorf("a join sent again left %+v, want it connected with its new announcement", members)
		}
		if _, err := tracker.join(joinParams{channelID: 2, userID: 9, joinID: "laptop2"}); !errors.Is(err, ErrJoinIDTaken) {
			t.Errorf("someone else's joinId = %v, want ErrJoinIDTaken", err)
		}
	})
}

// TestRoomTracker_Full refuses one more than the limit without taking them
// out of the room they are in, and lets a member of a full room rejoin it.
func TestRoomTracker_Full(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, _ := newAudioTracker()
		for id := int64(1); id <= MaxRoomMembers; id++ {
			mustJoin(t, tracker, joinParams{channelID: 1, userID: id, joinID: fmt.Sprint(id)})
		}
		mustJoin(t, tracker, joinParams{channelID: 2, userID: 99, joinID: "x"})
		if _, err := tracker.join(joinParams{channelID: 1, userID: 99, joinID: "y"}); !errors.Is(err, ErrRoomFull) {
			t.Fatalf("join a full room = %v, want ErrRoomFull", err)
		}
		wantRoom(t, tracker, 2, 99)
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 1, joinID: "again", rejoin: true})
		wantRoom(t, tracker, 1, 2, 3, 4, 5, 6, 7, 8, 1)
	})
}

// TestRoomTracker_PostMessage asks for the message only for the first person
// into an empty direct message who isn't reconnecting, once in five minutes
// for each conversation.
func TestRoomTracker_PostMessage(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, _ := newAudioTracker()
		step := func(what string, want bool, params joinParams) {
			t.Helper()
			if got := mustJoin(t, tracker, params); got != want {
				t.Errorf("%s: postMessage = %t, want %t", what, got, want)
			}
		}
		step("a channel", false, joinParams{channelID: 1, userID: 7, joinID: "a"})
		step("a reconnect", false, joinParams{channelID: 2, userID: 7, joinID: "b", direct: true, rejoin: true})
		tracker.leave(2, 7, "b")
		step("an empty direct message", true, joinParams{channelID: 2, userID: 7, joinID: "c", direct: true})
		step("the second person", false, joinParams{channelID: 2, userID: 8, joinID: "d", direct: true})
		tracker.leave(2, 7, "c")
		tracker.leave(2, 8, "d")
		step("empty again at once", false, joinParams{channelID: 2, userID: 8, joinID: "e", direct: true})
		tracker.leave(2, 8, "e")
		step("another conversation", true, joinParams{channelID: 3, userID: 8, joinID: "f", direct: true})
		time.Sleep(RoomMessageInterval)
		synctest.Wait()
		step("five minutes later", true, joinParams{channelID: 2, userID: 8, joinID: "g", direct: true})
	})
}

// TestRoomTracker_Empty takes everyone out when the audio server stops, and
// Holds only ever answers for a join's own account.
func TestRoomTracker_Empty(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		tracker, _ := newAudioTracker()
		mustJoin(t, tracker, joinParams{channelID: 1, userID: 7, joinID: "a", canTalk: true})
		mustJoin(t, tracker, joinParams{channelID: 2, userID: 8, joinID: "b"})
		for _, c := range []struct {
			join           RoomJoin
			talks, isThere bool
		}{
			{RoomJoin{1, 7, "a"}, true, true},
			{RoomJoin{2, 8, "b"}, false, true},
			{RoomJoin{1, 8, "a"}, false, false},
			{RoomJoin{2, 7, "a"}, false, false},
		} {
			if talks, isThere := tracker.Holds(c.join); talks != c.talks || isThere != c.isThere {
				t.Errorf("Holds(%v) = %t, %t, want %t, %t", c.join, talks, isThere, c.talks, c.isThere)
			}
		}
		tracker.Empty()
		wantRoom(t, tracker, 1)
		wantRoom(t, tracker, 2)
	})
}
