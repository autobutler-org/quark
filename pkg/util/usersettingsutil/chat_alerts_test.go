package usersettingsutil_test

import (
	"errors"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_ChatAlerts: Do Not Disturb and a list of distinct positive
// channel ids are kept; any other list is ErrInvalid (#2427).
func TestDecode_ChatAlerts(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"chatDoNotDisturb":true,"mutedChatChannels":[3,7],"mentionsOnlyChatChannels":[5]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !s.ChatDoNotDisturb {
		t.Error("ChatDoNotDisturb = false, want true")
	}
	if !slices.Equal(s.MutedChatChannels, []int64{3, 7}) {
		t.Errorf("MutedChatChannels = %v, want [3 7]", s.MutedChatChannels)
	}

	if !slices.Equal(s.MentionsOnlyChatChannels, []int64{5}) {
		t.Errorf("MentionsOnlyChatChannels = %v, want [5]", s.MentionsOnlyChatChannels)
	}

	for name, body := range map[string]string{
		"zero":     `{"mutedChatChannels":[0]}`,
		"negative": `{"mutedChatChannels":[-2]}`,
		"repeated": `{"mutedChatChannels":[4,4]}`,
		"not ids":  `{"mutedChatChannels":["family"]}`,

		"mentions-only zero":     `{"mentionsOnlyChatChannels":[0]}`,
		"mentions-only repeated": `{"mentionsOnlyChatChannels":[4,4]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}

	many := make([]int64, usersettingsutil.MaxMutedChatChannels+1)
	for i := range many {
		many[i] = int64(i + 1)
	}
	if err := (usersettingsutil.Settings{MutedChatChannels: many}).Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("too many: err = %v, want ErrInvalid", err)
	}
}

// TestPushesChatChannel: a push goes out only for a channel at the default
// level, since the Quark cannot tell whether a message mentions anyone (#5629).
func TestPushesChatChannel(t *testing.T) {
	s := usersettingsutil.Settings{MutedChatChannels: []int64{1}, MentionsOnlyChatChannels: []int64{2}}
	for id, want := range map[int64]bool{1: false, 2: false, 3: true} {
		if got := s.PushesChatChannel(id); got != want {
			t.Errorf("PushesChatChannel(%d) = %v, want %v", id, got, want)
		}
	}
	s.ChatDoNotDisturb = true
	if s.PushesChatChannel(3) {
		t.Error("PushesChatChannel(3) = true with Do Not Disturb on")
	}
}

// TestCopy_LeavesOutChatAlerts checks a new account does not start silenced
// because the admin it was started from is (#2427).
func TestCopy_LeavesOutChatAlerts(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), ChatDoNotDisturb: true, MutedChatChannels: []int64{1}, MentionsOnlyChatChannels: []int64{2}})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}
