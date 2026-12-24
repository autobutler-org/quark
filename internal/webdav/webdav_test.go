package webdav

// cspell:ignore xwebdav

import (
	"strings"
	"testing"
	"time"

	xwebdav "golang.org/x/net/webdav"
)

func TestValidateNewPathAndNFC(t *testing.T) {
	// macOS NFD "cafe\u0301.txt" normalizes to NFC "caf\u00e9.txt".
	got, err := validateNewPath("users/alice/cafe\u0301.txt")
	if err != nil {
		t.Fatalf("validateNewPath NFD: %v", err)
	}
	if want := "users/alice/caf\u00e9.txt"; got != want {
		t.Errorf("validateNewPath = %q, want %q", got, want)
	}

	invalid := []string{
		"",
		"/",
		"users/alice/..",
		"users/./alice",
		"users/alice/bad\x00name",
		"users/alice/bad\nname",
		"users/alice/bad\\name",
		"users/alice/" + strings.Repeat("a", 256),
	}
	for _, p := range invalid {
		if _, err := validateNewPath(p); err == nil {
			t.Errorf("validateNewPath(%q) succeeded, want error", p)
		}
	}

	forbidden := []string{
		".trash",
		"users/alice/.quark-versions/file",
		"users/alice/.vfs-write-123",
		".quark-uploads/part",
	}
	for _, p := range forbidden {
		if _, err := validateNewPath(p); err != errForbiddenName {
			t.Errorf("validateNewPath(%q) err = %v, want errForbiddenName", p, err)
		}
	}
}

func TestParseDAVPath(t *testing.T) {
	cases := []struct {
		in         string
		wantKind   targetKind
		wantSerial string
		wantRel    string
		wantPrefix string
	}{
		{"/dav", targetRoot, "", "", ""},
		{"/dav/", targetRoot, "", "", ""},
		{"/dav/drives", targetDrivesRoot, "", "", ""},
		{"/dav/drives/", targetDrivesRoot, "", "", ""},
		{"/dav/files", targetDrive, "", "", "/dav/files"},
		{"/dav/files/", targetDrive, "", "", "/dav/files"},
		{"/dav/files/users/alice/doc.txt", targetDrive, "", "users/alice/doc.txt", "/dav/files"},
		{"/dav/drives/USB123", targetDrive, "USB123", "", "/dav/drives/USB123"},
		{"/dav/drives/USB123/photos/a.jpg", targetDrive, "USB123", "photos/a.jpg", "/dav/drives/USB123"},
		{"/dav/files/../secret", targetNotFound, "", "", ""},
		{"/dav/other/place", targetNotFound, "", "", ""},
		{"/api/v0/files", targetNotFound, "", "", ""},
	}
	for _, tc := range cases {
		got := parseDAVPath(tc.in)
		if got.kind != tc.wantKind || got.serial != tc.wantSerial || got.rel != tc.wantRel || got.prefix != tc.wantPrefix {
			t.Errorf("parseDAVPath(%q) = %+v, want kind=%v serial=%q rel=%q prefix=%q",
				tc.in, got, tc.wantKind, tc.wantSerial, tc.wantRel, tc.wantPrefix)
		}
	}
}

func TestETagHeaderMatches(t *testing.T) {
	cur := `"abc123"`
	if !etagHeaderMatches(`"abc123"`, cur, false) {
		t.Error("exact strong ETag did not match")
	}
	if etagHeaderMatches(`W/"abc123"`, cur, false) {
		t.Error("weak ETag should not match in strong comparison")
	}
	if !etagHeaderMatches(`W/"abc123"`, cur, true) {
		t.Error("weak ETag should match in weak comparison")
	}
	if !etagHeaderMatches(`"other", "abc123"`, cur, false) {
		t.Error("list ETag did not match")
	}
	if !etagHeaderMatches(`*`, cur, false) {
		t.Error("wildcard did not match existing ETag")
	}
	if etagHeaderMatches(`*`, "", false) {
		t.Error("wildcard matched empty ETag")
	}
}

func TestNormalizeDeviceSecret(t *testing.T) {
	got := NormalizeDeviceSecret("  K7MQ-9XPT-4WVN-8RJB-2HCF \n")
	if want := "k7mq9xpt4wvn8rjb2hcf"; got != want {
		t.Errorf("NormalizeDeviceSecret = %q, want %q", got, want)
	}
}

func TestLockManagerIsolationCapsAndExpiry(t *testing.T) {
	now := time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)
	mgr := NewLockManager()
	mgr.now = func() time.Time { return now }

	aliceInternal := mgr.ForRequest(1, "")
	bobInternal := mgr.ForRequest(2, "")
	aliceUSB := mgr.ForRequest(1, "USB-1")

	// Infinite timeout is clamped to MaxLockDuration (10m).
	tok, err := aliceInternal.Create(now, xwebdav.LockDetails{
		Root:      "/users/alice/doc.txt",
		Duration:  -1,
		OwnerXML:  "<D:href>alice-laptop</D:href>",
		ZeroDepth: true,
	})
	if err != nil {
		t.Fatalf("alice Create: %v", err)
	}

	// Owner XML is visible to Alice and stripped for Bob.
	owner, locked := mgr.OwnerXMLFor(1, "", "users/alice/doc.txt")
	if !locked || owner != "<D:href>alice-laptop</D:href>" {
		t.Errorf("OwnerXMLFor(alice) = (%q, %v), want owner XML and locked=true", owner, locked)
	}
	owner, locked = mgr.OwnerXMLFor(2, "", "users/alice/doc.txt")
	if !locked || owner != "" {
		t.Errorf("OwnerXMLFor(bob) = (%q, %v), want empty owner XML and locked=true", owner, locked)
	}

	// Same path on a different drive does not collide.
	usbTok, err := aliceUSB.Create(now, xwebdav.LockDetails{
		Root:      "/users/alice/doc.txt",
		Duration:  time.Hour,
		ZeroDepth: true,
	})
	if err != nil {
		t.Fatalf("alice Create on USB drive: %v", err)
	}
	_ = aliceUSB.Unlock(now, usbTok)

	// Bob cannot refresh, confirm, or unlock Alice's token.
	if _, err := bobInternal.Refresh(now, tok, time.Minute); err != xwebdav.ErrNoSuchLock {
		t.Errorf("bob Refresh err = %v, want ErrNoSuchLock", err)
	}
	if err := bobInternal.Unlock(now, tok); err != xwebdav.ErrNoSuchLock {
		t.Errorf("bob Unlock err = %v, want ErrNoSuchLock", err)
	}
	if _, err := bobInternal.Confirm(now, "/users/alice/doc.txt", "", xwebdav.Condition{Token: tok}); err != xwebdav.ErrConfirmationFailed {
		t.Errorf("bob Confirm with alice token err = %v, want ErrConfirmationFailed", err)
	}

	// Alice can confirm and refresh her own token, capped to MaxLockDuration.
	rel, err := aliceInternal.Confirm(now, "/users/alice/doc.txt", "", xwebdav.Condition{Token: tok})
	if err != nil {
		t.Fatalf("alice Confirm: %v", err)
	}
	rel()
	details, err := aliceInternal.Refresh(now, tok, time.Hour)
	if err != nil {
		t.Fatalf("alice Refresh: %v", err)
	}
	if details.Duration != MaxLockDuration {
		t.Errorf("clamped duration = %v, want %v", details.Duration, MaxLockDuration)
	}

	// Advancing past MaxLockDuration expires the lock so Bob can now lock it.
	now = now.Add(MaxLockDuration + time.Second)
	bobTok, err := bobInternal.Create(now, xwebdav.LockDetails{
		Root:      "/users/alice/doc.txt",
		Duration:  time.Minute,
		ZeroDepth: true,
	})
	if err != nil {
		t.Fatalf("bob Create after expiry: %v", err)
	}
	if err := bobInternal.Unlock(now, bobTok); err != nil {
		t.Fatalf("bob Unlock: %v", err)
	}

	// Per-user cap (MaxLocksPerUser = 1000).
	for i := range MaxLocksPerUser {
		if _, err := aliceInternal.Create(now, xwebdav.LockDetails{
			Root:      "/cap/" + strings.Repeat("x", 1) + "/" + time.Duration(i).String(),
			Duration:  time.Minute,
			ZeroDepth: true,
		}); err != nil {
			t.Fatalf("Create #%d: %v", i, err)
		}
	}
	if _, err := aliceInternal.Create(now, xwebdav.LockDetails{
		Root:      "/cap/overflow",
		Duration:  time.Minute,
		ZeroDepth: true,
	}); err != xwebdav.ErrLocked {
		t.Errorf("Create over cap err = %v, want ErrLocked", err)
	}
}
