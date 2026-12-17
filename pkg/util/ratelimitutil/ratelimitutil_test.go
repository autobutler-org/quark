package ratelimitutil_test

import (
	"testing"

	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"golang.org/x/time/rate"
)

func TestAllow_UnderLimit(t *testing.T) {
	l := ratelimitutil.NewWithRate(10, 10)
	for i := range 10 {
		if !l.Allow("1.2.3.4") {
			t.Fatalf("expected Allow on request %d", i)
		}
	}
}

func TestLimiter_BurstAndPerIPIsolation(t *testing.T) {
	cases := []struct {
		name  string
		allow func(l *ratelimitutil.Limiter, ip string) bool
	}{
		{"Allow", func(l *ratelimitutil.Limiter, ip string) bool { return l.Allow(ip) }},
		{"AllowN(1)", func(l *ratelimitutil.Limiter, ip string) bool { return l.AllowN(ip, 1) }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			l := ratelimitutil.NewWithRate(rate.Limit(0.001), 2)
			for i := range 2 {
				if !tc.allow(l, "1.1.1.1") {
					t.Fatalf("expected request %d within burst to pass", i+1)
				}
			}
			if tc.allow(l, "1.1.1.1") {
				t.Fatal("expected request past burst to be denied")
			}
			if !tc.allow(l, "2.2.2.2") {
				t.Fatal("exhausting 1.1.1.1 must not block 2.2.2.2")
			}
		})
	}
}

// TestAllowN_ConsumesMultipleTokens verifies that AllowN deducts n tokens
// from the bucket, so a burst-2 limiter is exhausted after one AllowN(2).
func TestAllowN_ConsumesMultipleTokens(t *testing.T) {
	l := ratelimitutil.NewWithRate(rate.Limit(0.001), 2)
	// Consume both tokens at once.
	if !l.AllowN("1.2.3.4", 2) {
		t.Fatal("expected AllowN(2) to succeed with burst=2")
	}
	// No tokens left.
	if l.AllowN("1.2.3.4", 1) {
		t.Fatal("expected AllowN(1) to fail after burst exhausted")
	}
}

func TestExtractIP(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"1.2.3.4:8080", "1.2.3.4"},
		{"1.2.3.4", "1.2.3.4"},
		{"::1", "::1"},
		{"[::1]:9090", "::1"},
	}
	for _, tc := range cases {
		got := ratelimitutil.ExtractIP(tc.in)
		if got != tc.want {
			t.Errorf("ExtractIP(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
