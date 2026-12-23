package usersettingsutil_test

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// TestDecode_DrawerOrder: a list of distinct app names is kept, one this
// Quark does not know included; anything else is ErrInvalid (#5264).
func TestDecode_DrawerOrder(t *testing.T) {
	s, err := usersettingsutil.Decode(strings.NewReader(`{"drawerOrder":["music","files","new-app"]}`))
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(s.DrawerOrder, []string{"music", "files", "new-app"}) {
		t.Errorf("DrawerOrder = %v, want [music files new-app]", s.DrawerOrder)
	}

	tooMany := make([]string, usersettingsutil.MaxDrawerOrder+1)
	for i := range tooMany {
		tooMany[i] = fmt.Sprintf("%q", fmt.Sprintf("app%d", i))
	}
	for name, body := range map[string]string{
		"empty name": `{"drawerOrder":[""]}`,
		"not a name": `{"drawerOrder":["Files & more"]}`,
		"too long":   `{"drawerOrder":["` + strings.Repeat("a", 33) + `"]}`,
		"repeated":   `{"drawerOrder":["files","files"]}`,
		"not names":  `{"drawerOrder":[1]}`,
		"too many":   `{"drawerOrder":[` + strings.Join(tooMany, ",") + `]}`,
	} {
		if _, err := usersettingsutil.Decode(strings.NewReader(body)); !errors.Is(err, usersettingsutil.ErrInvalid) {
			t.Errorf("%s: err = %v, want ErrInvalid", name, err)
		}
	}
}
