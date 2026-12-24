package opensubsonic

import (
	"testing"

	"github.com/autobutler-org/quark/internal/photos"
)

func TestIsPrivateClientIP(t *testing.T) {
	cases := []struct {
		ip   string
		want bool
	}{
		{"127.0.0.1", true},
		{"::1", true},
		{"10.0.0.5", true},
		{"172.16.12.3", true},
		{"192.168.1.42", true},
		{"169.254.1.2", true},
		{"fe80::1", true},
		{"fd7a:115c:a1e0::1", true},
		{"100.64.0.1", true},
		{"100.127.255.254", true},
		{"8.8.8.8", false},
		{"203.0.113.42", false},
		{"2001:db8::1", false},
		{"", false},
		{"not-an-ip", false},
	}
	for _, tc := range cases {
		if got := isPrivateClientIP(tc.ip); got != tc.want {
			t.Errorf("isPrivateClientIP(%q) = %v, want %v", tc.ip, got, tc.want)
		}
	}
}

func TestCoverTierClamping(t *testing.T) {
	cases := []struct {
		raw  string
		want photos.Size
	}{
		{"", photos.SizeLg},
		{"bad", photos.SizeLg},
		{"0", photos.SizeLg},
		{"-10", photos.SizeLg},
		{"64", photos.SizeSm},
		{"120", photos.SizeSm},
		{"121", photos.SizeMd},
		{"240", photos.SizeMd},
		{"280", photos.SizeMd},
		{"281", photos.SizeLg},
		{"9999", photos.SizeLg},
	}
	for _, tc := range cases {
		if got := coverTier(tc.raw); got != tc.want {
			t.Errorf("coverTier(%q) = %v, want %v", tc.raw, got, tc.want)
		}
	}
}

func TestIndexBucketAndIDs(t *testing.T) {
	if got := indexBucket("The Beatles"); got != "B" {
		t.Errorf("indexBucket(The Beatles) = %q, want B", got)
	}
	if got := indexBucket("Les Mis"); got != "M" {
		t.Errorf("indexBucket(Les Mis) = %q, want M", got)
	}
	if got := indexBucket("123 Band"); got != "#" {
		t.Errorf("indexBucket(123 Band) = %q, want #", got)
	}

	if id, ok := parseTrackID(trackID(42)); !ok || id != 42 {
		t.Errorf("round-trip trackID(42) = (%d, %v)", id, ok)
	}
	if _, ok := parseTrackID("tr-0"); ok {
		t.Error("parseTrackID(tr-0) should fail")
	}
	if _, ok := parseTrackID("al-42"); ok {
		t.Error("parseTrackID(al-42) should fail")
	}

	serial, relPath, ok := parseDirID(dirID("usb1", "Music/Miles Davis"))
	if !ok || serial != "usb1" || relPath != "Music/Miles Davis" {
		t.Errorf("round-trip dirID = (%q, %q, %v)", serial, relPath, ok)
	}
	if _, _, ok := parseDirID(dirID("", "")); ok {
		t.Error("empty relPath dirID should fail")
	}

	if name, ok := parsePlaylistID(playlistID("Road Trip")); !ok || name != "Road Trip" {
		t.Errorf("round-trip playlistID = (%q, %v)", name, ok)
	}
}

func TestStreamLimiter(t *testing.T) {
	l := newStreamLimiter(2)
	r1, ok := l.acquire(1)
	if !ok {
		t.Fatal("first acquire failed")
	}
	r2, ok := l.acquire(1)
	if !ok {
		t.Fatal("second acquire failed")
	}
	if _, ok := l.acquire(1); ok {
		t.Fatal("third acquire should fail at cap 2")
	}
	// Another user has an independent cap.
	rOther, ok := l.acquire(2)
	if !ok {
		t.Fatal("other user acquire failed")
	}
	r1()
	r1() // idempotent release
	r3, ok := l.acquire(1)
	if !ok {
		t.Fatal("acquire after release failed")
	}
	r2()
	r3()
	rOther()
}
