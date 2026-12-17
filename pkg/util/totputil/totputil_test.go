package totputil

import (
	"bytes"
	"encoding/base32"
	"net/url"
	"strings"
	"testing"
	"time"
)

// RFC 6238 Appendix B test seed for HMAC-SHA1: ASCII "12345678901234567890".
const rfc6238SHA1Seed = "12345678901234567890"

func TestRFC6238AppendixBVectors(t *testing.T) {
	secret := base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString([]byte(rfc6238SHA1Seed))
	vectors := []struct {
		unix  int64
		want8 string
		want6 string
	}{
		{59, "94287082", "287082"},
		{1111111109, "07081804", "081804"},
		{1111111111, "14050471", "050471"},
		{1234567890, "89005924", "005924"},
		{2000000000, "69279037", "279037"},
		{20000000000, "65353130", "353130"},
	}

	for _, tc := range vectors {
		now := time.Unix(tc.unix, 0).UTC()
		step := StepAt(now)
		if got8 := hotp([]byte(rfc6238SHA1Seed), uint64(step), 8); got8 != tc.want8 {
			t.Errorf("unix=%d 8-digit TOTP = %s, want %s", tc.unix, got8, tc.want8)
		}
		got6, err := CodeAt(secret, now)
		if err != nil {
			t.Fatalf("CodeAt(unix=%d) error: %v", tc.unix, err)
		}
		if got6 != tc.want6 {
			t.Errorf("unix=%d 6-digit TOTP = %s, want %s", tc.unix, got6, tc.want6)
		}
		matchedStep, ok := Verify(secret, tc.want6, now)
		if !ok || matchedStep != step {
			t.Errorf("Verify(unix=%d) = (%d, %v), want (%d, true)", tc.unix, matchedStep, ok, step)
		}
	}
}

func TestVerifyClockSkewBounds(t *testing.T) {
	secret, err := GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}
	baseTime := time.Unix(1_700_000_010, 0).UTC()
	baseStep := StepAt(baseTime)

	for _, tc := range []struct {
		name     string
		offset   time.Duration
		wantOK   bool
		wantStep int64
	}{
		{"two steps behind", -60 * time.Second, false, 0},
		{"one step behind", -30 * time.Second, true, baseStep - 1},
		{"current step", 0, true, baseStep},
		{"one step ahead", 30 * time.Second, true, baseStep + 1},
		{"two steps ahead", 60 * time.Second, false, 0},
	} {
		code, err := CodeAt(secret, baseTime.Add(tc.offset))
		if err != nil {
			t.Fatalf("%s: CodeAt error: %v", tc.name, err)
		}
		gotStep, ok := Verify(secret, code, baseTime)
		if ok != tc.wantOK || gotStep != tc.wantStep {
			t.Errorf("%s: Verify = (%d, %v), want (%d, %v)", tc.name, gotStep, ok, tc.wantStep, tc.wantOK)
		}
	}
}

func TestVerifyInvalidInputs(t *testing.T) {
	secret, err := GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}
	now := time.Unix(1_700_000_010, 0).UTC()
	valid, err := CodeAt(secret, now)
	if err != nil {
		t.Fatal(err)
	}
	wrong := "000000"
	if valid == wrong {
		wrong = "111111"
	}

	for _, tc := range []struct {
		name   string
		secret string
		code   string
	}{
		{"empty code", secret, ""},
		{"short code", secret, "12345"},
		{"long code", secret, "1234567"},
		{"non-digit code", secret, "12a456"},
		{"wrong digits", secret, wrong},
		{"empty secret", "", valid},
		{"malformed secret", "not-valid-base32!!!", valid},
	} {
		if step, ok := Verify(tc.secret, tc.code, now); ok || step != 0 {
			t.Errorf("%s: Verify = (%d, %v), want (0, false)", tc.name, step, ok)
		}
	}
}

func TestGenerateSecret(t *testing.T) {
	s1, err := GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}
	s2, err := GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}
	if len(s1) != 32 {
		t.Fatalf("len(secret) = %d, want 32 (160 bits unpadded base32)", len(s1))
	}
	if strings.Contains(s1, "=") || s1 != strings.ToUpper(s1) {
		t.Errorf("secret %q must be unpadded uppercase base32", s1)
	}
	raw, err := base32.StdEncoding.WithPadding(base32.NoPadding).DecodeString(s1)
	if err != nil || len(raw) != SecretBytes {
		t.Fatalf("decoded secret len = %d, err = %v; want %d", len(raw), err, SecretBytes)
	}
	if s1 == s2 {
		t.Error("two generated secrets collided")
	}
}

func TestFormatOtpauthURI(t *testing.T) {
	uri := FormatOtpauthURI("Quark", "alice", "JBSWY3DPEHPK3PXP")
	want := "otpauth://totp/Quark:alice?secret=JBSWY3DPEHPK3PXP&issuer=Quark&algorithm=SHA1&digits=6&period=30"
	if uri != want {
		t.Errorf("FormatOtpauthURI = %q, want %q", uri, want)
	}

	// cspell:ignore jbsw ehpk
	escaped := FormatOtpauthURI("My Quark", "alice@home", "jbsw-y3dp ehpk 3pxp==")
	parsed, err := url.Parse(escaped)
	if err != nil {
		t.Fatalf("url.Parse(%q): %v", escaped, err)
	}
	if parsed.Scheme != "otpauth" || parsed.Host != "totp" {
		t.Errorf("scheme/host = %s://%s, want otpauth://totp", parsed.Scheme, parsed.Host)
	}
	q := parsed.Query()
	if q.Get("secret") != "JBSWY3DPEHPK3PXP" || q.Get("issuer") != "My Quark" || q.Get("algorithm") != "SHA1" || q.Get("digits") != "6" || q.Get("period") != "30" {
		t.Errorf("unexpected query params: %v", q)
	}
}

func TestSealAndOpenSecret(t *testing.T) {
	masterKey := bytes.Repeat([]byte{0x42}, 32)
	otherKey := bytes.Repeat([]byte{0x43}, 32)
	secret, err := GenerateSecret()
	if err != nil {
		t.Fatal(err)
	}

	ct1, err := SealSecret(masterKey, 7, secret)
	if err != nil {
		t.Fatalf("SealSecret: %v", err)
	}
	ct2, err := SealSecret(masterKey, 7, secret)
	if err != nil {
		t.Fatalf("SealSecret second call: %v", err)
	}
	if bytes.Equal(ct1, ct2) {
		t.Error("two SealSecret calls produced identical ciphertext; nonce was not fresh")
	}

	opened, err := OpenSecret(masterKey, 7, ct1)
	if err != nil {
		t.Fatalf("OpenSecret: %v", err)
	}
	if opened != secret {
		t.Errorf("OpenSecret = %q, want %q", opened, secret)
	}

	// Swapping ciphertext to another userID must fail AAD authentication.
	if _, err := OpenSecret(masterKey, 8, ct1); err == nil {
		t.Error("OpenSecret accepted ciphertext under a different userID")
	}
	// Wrong master key must fail.
	if _, err := OpenSecret(otherKey, 7, ct1); err == nil {
		t.Error("OpenSecret accepted ciphertext under a different master key")
	}
	// Tampering with a ciphertext byte must fail.
	tampered := append([]byte(nil), ct1...)
	tampered[len(tampered)-1] ^= 0xff
	if _, err := OpenSecret(masterKey, 7, tampered); err == nil {
		t.Error("OpenSecret accepted tampered ciphertext")
	}
	// Truncated ciphertext must fail.
	if _, err := OpenSecret(masterKey, 7, ct1[:10]); err == nil {
		t.Error("OpenSecret accepted truncated ciphertext")
	}
	// Empty master key must fail.
	if _, err := SealSecret(nil, 7, secret); err == nil {
		t.Error("SealSecret accepted empty master key")
	}
	if _, err := OpenSecret(nil, 7, ct1); err == nil {
		t.Error("OpenSecret accepted empty master key")
	}
}
