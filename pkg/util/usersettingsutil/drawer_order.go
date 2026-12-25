package usersettingsutil

import (
	"fmt"
	"regexp"
	"slices"
)

// MaxDrawerOrder caps DrawerOrder (#5264). The drawer lists about a dozen
// apps; the cap leaves room for ones added later.
const MaxDrawerOrder = 64

// drawerAppName is what an app in DrawerOrder may be called. The names are
// the app's own drawer rows, some of which (music, videos, feeds) are not
// grantable apps, so they are checked by shape rather than against a list: a
// phone app newer than its Quark can save an order naming an app the Quark
// has not heard of.
var drawerAppName = regexp.MustCompile(`^[a-z][a-z0-9_-]{0,31}$`)

// validateDrawerOrder reports more than MaxDrawerOrder names, a name
// drawerAppName does not match, or one listed twice.
func validateDrawerOrder(names []string) error {
	if len(names) > MaxDrawerOrder {
		return fmt.Errorf("%d apps in the drawer order, at most %d", len(names), MaxDrawerOrder)
	}
	for i, name := range names {
		if !drawerAppName.MatchString(name) {
			return fmt.Errorf("drawer order name %q is not an app name", name)
		}
		if slices.Contains(names[:i], name) {
			return fmt.Errorf("drawer order lists %q twice", name)
		}
	}
	return nil
}
