package chatutil_test

import (
	"context"
	"errors"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/chatutil"
)

// hideHistory turns hiding a channel's history from new members on or off.
func (f fixture) hideHistory(as string, channelID int64, hide bool) (chatutil.Channel, error) {
	result, err := chatutil.UpdateChannel(chatutil.UpdateChannelParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, HideHistory: &hide,
	})
	return result.Channel, err
}

// postUnder posts a message sealed under key version version.
func (f fixture) postUnder(t *testing.T, as string, channelID, version int64, nonce byte) int64 {
	t.Helper()
	result, err := chatutil.PostMessage(chatutil.PostMessageParams{
		Ctx: context.Background(), Database: f.database, EventBus: f.bus, Principal: f.as(as),
		ChannelID: channelID, KeyVersion: version, Ciphertext: sealedMessage(nonce, 'm'),
	})
	if err != nil {
		t.Fatalf("PostMessage under version %d: %v", version, err)
	}
	return result.Message.ID
}

// listedMessages is the ids of the messages the account is served in a
// channel, oldest first.
func (f fixture) listedMessages(t *testing.T, as string, channelID int64) []int64 {
	t.Helper()
	result, err := chatutil.ListMessages(chatutil.ListMessagesParams{
		Ctx: context.Background(), Database: f.database, Principal: f.as(as), ChannelID: channelID,
	})
	if err != nil {
		t.Fatalf("ListMessages as %s: %v", as, err)
	}
	return messageIDs(result.Messages)
}

// TestHiddenHistoryKeepsEarlierVersionsFromNewMembers walks a channel through
// hiding its history (#4426): members already in keep it, a newcomer forces a
// new key version and is pending only from it, is served and counts only the
// messages sealed under it, and turning hiding off makes them pending for
// the earlier versions too.
func TestHiddenHistoryKeepsEarlierVersionsFromNewMembers(t *testing.T) {
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	f.publishKeys(t, "bob", "carol", "dave")
	if _, err := f.grant("bob", room, 1, "carol", 1); err != nil {
		t.Fatal(err)
	}
	before := f.postUnder(t, "bob", room, 1, 'a')

	channel, err := f.hideHistory("bob", room, true)
	if err != nil || !channel.HideHistory {
		t.Fatalf("hiding history = %+v, %v", channel, err)
	}
	if listed, _ := f.listed(t, "carol", room); !listed.HideHistory {
		t.Error("the channel list doesn't say the channel hides its history")
	}
	// carol was in when hiding was turned on, so nothing changes for her.
	if got := f.channelKeys(t, "bob", room); got.RotationNeeded {
		t.Error("hiding history asks for a rotation with nobody new")
	}
	if got := f.listedMessages(t, "carol", room); !slices.Equal(got, []int64{before}) {
		t.Errorf("carol is served %v, want the earlier message", got)
	}

	// dave joins: he may not hold version 1, so the key has to rotate.
	if err := f.set(t, "bob", room, f.users["dave"], 0, chatutil.PermReadMessages|chatutil.PermSendMessages); err != nil {
		t.Fatal(err)
	}
	if got := f.pendingFor(t, "bob", room); len(got) != 0 {
		t.Errorf("before the rotation, pending = %v, want none", got)
	}
	if got := f.channelKeys(t, "dave", room); !got.RotationNeeded {
		t.Error("a newcomer doesn't ask for a new key version")
	}
	if got := f.listedMessages(t, "dave", room); len(got) != 0 {
		t.Errorf("dave is served %v from before he joined", got)
	}
	if got := f.unread(t, "dave", room); got != 0 {
		t.Errorf("dave's unread count = %d, want 0", got)
	}
	if got := f.unread(t, "carol", room); got != 1 {
		t.Errorf("carol's unread count = %d, want 1", got)
	}

	// The newcomer's own client may make the version; then he is pending
	// for nothing earlier, and carol for the new one.
	if _, err := f.createVersion("dave", room, 2); err != nil {
		t.Fatal(err)
	}
	if got := f.channelKeys(t, "bob", room); got.RotationNeeded {
		t.Error("rotation still needed after the new version")
	}
	if got := f.pendingFor(t, "dave", room); !slices.Equal(got[2], []string{"bob", "carol"}) || len(got) != 1 {
		t.Errorf("dave may fill %v, want bob and carol for version 2", got)
	}
	if got := f.pendingFor(t, "bob", room); len(got) != 0 {
		t.Errorf("bob may fill %v; dave must not get version 1", got)
	}
	if _, err := f.grant("bob", room, 1, "dave", 4); !errors.Is(err, chatutil.ErrInvalidGrant) {
		t.Errorf("granting dave version 1 = %v, want ErrInvalidGrant", err)
	}
	after := f.postUnder(t, "dave", room, 2, 'b')
	if got := f.listedMessages(t, "dave", room); !slices.Equal(got, []int64{after}) {
		t.Errorf("dave is served %v, want only %d", got, after)
	}
	if got := f.listedMessages(t, "carol", room); !slices.Equal(got, []int64{before, after}) {
		t.Errorf("carol is served %v, want both", got)
	}

	// Showing the history again owes dave version 1.
	if _, err := f.hideHistory("bob", room, false); err != nil {
		t.Fatal(err)
	}
	if got := f.pendingFor(t, "bob", room); !slices.Equal(got[1], []string{"dave"}) {
		t.Errorf("after showing history, bob may fill %v, want dave for version 1", got)
	}
	if got := f.listedMessages(t, "dave", room); !slices.Equal(got, []int64{before, after}) {
		t.Errorf("after showing history, dave is served %v", got)
	}
}

// TestHiddenHistoryRejoinStartsLater checks a member who leaves a channel
// that hides its history, and comes back after a key version was made, is
// not owed the versions made while they were away.
func TestHiddenHistoryRejoinStartsLater(t *testing.T) {
	f := newFixture(t)
	room := f.keyedRoom(t, "room")
	f.publishKeys(t, "bob", "carol", "dave")
	if err := f.set(t, "bob", room, f.users["dave"], 0, chatutil.PresetViewer); err != nil {
		t.Fatal(err)
	}
	if _, err := f.hideHistory("bob", room, true); err != nil {
		t.Fatal(err)
	}
	if got := f.pendingFor(t, "bob", room); !slices.Equal(got[1], []string{"carol", "dave"}) {
		t.Fatalf("members already in are owed %v, want carol and dave for version 1", got)
	}
	if _, err := f.grant("bob", room, 1, "dave", 4); err != nil {
		t.Fatal(err)
	}
	if err := f.remove("bob", room, f.users["dave"], 0); err != nil {
		t.Fatal(err)
	}
	if _, err := f.createVersion("bob", room, 2); err != nil {
		t.Fatal(err)
	}
	if err := f.set(t, "bob", room, f.users["dave"], 0, chatutil.PresetViewer); err != nil {
		t.Fatal(err)
	}
	if got := f.channelKeys(t, "bob", room); !got.RotationNeeded {
		t.Fatal("a returning member doesn't ask for a new key version")
	}
	if _, err := f.createVersion("bob", room, 3); err != nil {
		t.Fatal(err)
	}
	got := f.pendingFor(t, "bob", room)
	if slices.Contains(got[2], "dave") || !slices.Contains(got[3], "dave") {
		t.Errorf("bob may fill %v; dave is owed version 3 and not 2", got)
	}
}

// TestHiddenHistoryIsNotForDirectMessages checks a direct message, which
// takes no new members, can't be given the setting.
func TestHiddenHistoryIsNotForDirectMessages(t *testing.T) {
	f := newFixture(t)
	dm := f.dm(t, "bob", "carol")
	if _, err := f.hideHistory("bob", dm.Channel.ID, true); !errors.Is(err, chatutil.ErrDirectMessage) {
		t.Errorf("hiding a direct message's history = %v, want ErrDirectMessage", err)
	}
}
