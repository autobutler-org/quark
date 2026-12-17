package settingsutil_test

import (
	"errors"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// TestValidateCustomDomain verifies subdomain normalization and strict
// rejection of apex domains, single labels, IPs, reserved suffixes, URLs, and
// malformed DNS labels (#1558).
func TestValidateCustomDomain(t *testing.T) {
	valid := []struct {
		in   string
		want string
	}{
		{"home.example.com", "home.example.com"},
		{"HOME.Example.COM", "home.example.com"},
		{"  home.example.com.  ", "home.example.com"},
		{"quark-1.home.example.co.uk", "quark-1.home.example.co.uk"},
		{"a.b.cd", "a.b.cd"},
		{"123.example.com", "123.example.com"},
		{"xn--cafe-epa.example.com", "xn--cafe-epa.example.com"},
		{"home.example.xn--p1ai", "home.example.xn--p1ai"},
		{strings.Repeat("a", 63) + ".example.com", strings.Repeat("a", 63) + ".example.com"},
	}
	for _, tc := range valid {
		got, err := settingsutil.ValidateCustomDomain(tc.in)
		if err != nil {
			t.Errorf("ValidateCustomDomain(%q) error = %v; want %q", tc.in, err, tc.want)
			continue
		}
		if got != tc.want {
			t.Errorf("ValidateCustomDomain(%q) = %q; want %q", tc.in, got, tc.want)
		}
	}

	invalid := []string{
		"",
		"   ",
		"quark",
		"example.com",
		"example.com.",
		"localhost",
		"home.localhost",
		"quark.local",
		"home.quark.local",
		"ts.net",
		"quark-1234.tailnet.ts.net",
		"100.64.0.1",
		"192.168.1.10",
		"::1",
		"[::1]",
		"https://home.example.com",
		"http://home.example.com",
		"home.example.com:8080",
		"home.example.com/files",
		"home.example.com?foo=bar",
		"home.example.com#section",
		"user@home.example.com",
		"*.example.com",
		"home .example.com",
		"-home.example.com",
		"home-.example.com",
		"home..example.com",
		".home.example.com",
		"home.example.com..",
		"ho_me.example.com",
		"home.example.c",
		"home.example.123",
		strings.Repeat("a", 64) + ".example.com",
		strings.Repeat("a.", 126) + "example.com",
	}
	for _, in := range invalid {
		got, err := settingsutil.ValidateCustomDomain(in)
		if !errors.Is(err, settingsutil.ErrInvalidCustomDomain) {
			t.Errorf("ValidateCustomDomain(%q) = (%q, %v); want ErrInvalidCustomDomain", in, got, err)
		}
	}
}

// TestCustomDomain_RoundTrip verifies custom domain persistence alongside
// existing settings, normalization on write, refusal of invalid input, and
// clearing (#1558).
func TestCustomDomain_RoundTrip(t *testing.T) {
	path := settingsFile(t)
	store, _ := openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "" {
		t.Errorf("custom domain initially = %q; want empty", got)
	}
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}

	got, err := store.SetCustomDomain("Home.MyDomain.COM.")
	if err != nil {
		t.Fatalf("SetCustomDomain: %v", err)
	}
	if got != "home.mydomain.com" {
		t.Errorf("SetCustomDomain returned %q; want home.mydomain.com", got)
	}

	store, _ = openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "home.mydomain.com" {
		t.Errorf("GetCustomDomain after reload = %q; want home.mydomain.com", got)
	}
	if !store.GetRemoteAccess() {
		t.Error("setting custom domain lost remoteAccessEnabled")
	}

	if _, err := store.SetCustomDomain("mydomain.com"); !errors.Is(err, settingsutil.ErrInvalidCustomDomain) {
		t.Errorf("SetCustomDomain(apex) = %v; want ErrInvalidCustomDomain", err)
	}
	if got := store.GetCustomDomain(); got != "home.mydomain.com" {
		t.Errorf("refused SetCustomDomain overwrote stored value with %q", got)
	}

	if err := store.ClearCustomDomain(); err != nil {
		t.Fatalf("ClearCustomDomain: %v", err)
	}
	store, _ = openTestStore(t, path)
	if got := store.GetCustomDomain(); got != "" {
		t.Errorf("GetCustomDomain after clear = %q; want empty", got)
	}
}
