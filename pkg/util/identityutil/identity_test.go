// cspell:ignore identityutil COPD JNKJ SQHG

package identityutil_test

import (
	"bytes"
	"crypto/ed25519"
	"errors"
	"os"
	"path/filepath"
	"regexp"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/identityutil"
)

func TestLoadOrCreate_KeepsOneKey(t *testing.T) {
	dir := t.TempDir()
	first, err := identityutil.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	second, err := identityutil.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(first.PublicKey(), second.PublicKey()) {
		t.Fatal("a second load made a new key; paired clients would see an impersonator")
	}
	info, err := os.Stat(filepath.Join(dir, identityutil.KeyFileName))
	if err != nil {
		t.Fatal(err)
	}
	if perm := info.Mode().Perm(); perm != 0o600 {
		t.Errorf("key file mode = %o, want 600", perm)
	}
}

func TestLoadOrCreate_RefusesADamagedKey(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, identityutil.KeyFileName)
	if err := os.WriteFile(path, []byte("not a key"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := identityutil.LoadOrCreate(dir); err == nil {
		t.Fatal("a damaged key file was replaced or accepted; want an error")
	}
	data, err := os.ReadFile(path)
	if err != nil || string(data) != "not a key" {
		t.Errorf("the damaged key file was changed: %q, %v", data, err)
	}
}

func TestFingerprint_Shape(t *testing.T) {
	identity, err := identityutil.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if !regexp.MustCompile(`^[A-Z2-7]{4}(-[A-Z2-7]{4}){3}$`).MatchString(identity.Fingerprint()) {
		t.Errorf("fingerprint %q is not four groups of four base32 characters", identity.Fingerprint())
	}
	// A known key gives a known code, so a client computing it agrees.
	public := ed25519.NewKeyFromSeed(make([]byte, ed25519.SeedSize)).Public().(ed25519.PublicKey)
	if got, want := identityutil.FingerprintOf(public), "COPD-SQHG-JNKJ-C4RA"; got != want {
		t.Errorf("fingerprint of the zero-seed key = %q, want %q", got, want)
	}
}

func TestSign_VerifiesOnlyForItsChallengeAndKey(t *testing.T) {
	identity, err := identityutil.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	other, err := identityutil.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	challenge := bytes.Repeat([]byte{7}, identityutil.MinChallengeBytes)
	signature, err := identity.Sign(challenge)
	if err != nil {
		t.Fatal(err)
	}
	if !identityutil.Verify(identity.PublicKey(), challenge, signature) {
		t.Fatal("the signature does not verify with its own key")
	}
	if identityutil.Verify(other.PublicKey(), challenge, signature) {
		t.Error("the signature verifies with another Quark's key")
	}
	if identityutil.Verify(identity.PublicKey(), bytes.Repeat([]byte{8}, identityutil.MinChallengeBytes), signature) {
		t.Error("the signature verifies for another challenge")
	}
	// The context is part of what is signed: a bare signature over the
	// challenge is not this one.
	if ed25519.Verify(identity.PublicKey(), challenge, signature) {
		t.Error("the signature covers the bare challenge, without the context")
	}
}

func TestSign_RefusesABadChallengeLength(t *testing.T) {
	identity, err := identityutil.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	for _, n := range []int{0, identityutil.MinChallengeBytes - 1, identityutil.MaxChallengeBytes + 1} {
		if _, err := identity.Sign(make([]byte, n)); !errors.Is(err, identityutil.ErrChallengeLength) {
			t.Errorf("a %d-byte challenge: err = %v, want ErrChallengeLength", n, err)
		}
	}
}
