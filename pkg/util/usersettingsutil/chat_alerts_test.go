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
	s, err := usersettingsutil.Decode(strings.NewReader(`{"chatDoNotDisturb":true,"mutedChatChannels":[3,7]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !s.ChatDoNotDisturb {
		t.Error("ChatDoNotDisturb = false, want true")
	}
	if !slices.Equal(s.MutedChatChannels, []int64{3, 7}) {
		t.Errorf("MutedChatChannels = %v, want [3 7]", s.MutedChatChannels)
	}

	for name, body := range map[string]string{
		"zero":     `{"mutedChatChannels":[0]}`,
		"negative": `{"mutedChatChannels":[-2]}`,
		"repeated": `{"mutedChatChannels":[4,4]}`,
		"not ids":  `{"mutedChatChannels":["family"]}`,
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

// TestCopy_LeavesOutChatAlerts checks a new account does not start silenced
// because the admin it was started from is (#2427).
func TestCopy_LeavesOutChatAlerts(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	admin, member := addUser(t, queries, "admin"), addUser(t, queries, "member")
	save(t, queries, admin, usersettingsutil.Settings{ThemeMode: ptr("dark"), ChatDoNotDisturb: true, MutedChatChannels: []int64{1}})
	if !copySettings(t, queries, admin, member) {
		t.Fatal("Copy reported nothing copied")
	}
	if got, want := load(t, queries, member), (usersettingsutil.Settings{ThemeMode: ptr("dark")}); !reflect.DeepEqual(got, want) {
		t.Errorf("copied settings = %+v, want %+v", got, want)
	}
}
