// cspell:words thumbversionutil

package photos_test

import (
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
)

func TestVersion(t *testing.T) {
	at := time.Unix(1700000000, 999_000_000)
	if got := photos.Version(at, 0, ""); got != "1700000000.0" {
		t.Errorf("Version = %q, want 1700000000.0", got)
	}
	if got := photos.Version(at, 3, ""); got != "1700000000.3" {
		t.Errorf("Version = %q, want 1700000000.3", got)
	}
	if got := photos.Version(at, 1, "9f2c"); got != "1700000000.1.k9f2c" {
		t.Errorf("Version = %q, want 1700000000.1.k9f2c", got)
	}
	if got := photos.AvatarVersion(at); got != "1700000000999" {
		t.Errorf("AvatarVersion = %q, want 1700000000999", got)
	}
}

func TestCacheControl(t *testing.T) {
	cases := []struct{ requested, current, want string }{
		{"", "1.0", photos.Revalidate},
		{"1.0", "1.0", photos.Immutable},
		{"1.0", "1.1", photos.Revalidate},
		// No current version: nothing a client names can match it.
		{"", "", photos.Revalidate},
		{"1.0", "", photos.Revalidate},
	}
	for _, tc := range cases {
		if got := photos.CacheControl(tc.requested, tc.current); got != tc.want {
			t.Errorf("CacheControl(%q, %q) = %q, want %q", tc.requested, tc.current, got, tc.want)
		}
	}
}
