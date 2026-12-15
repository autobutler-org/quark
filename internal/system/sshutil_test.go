package system

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"golang.org/x/crypto/ssh"
)

type fakeHost struct {
	reason Reason
	active bool
	calls  []string
	err    error
}

func (f *fakeHost) system(t *testing.T) SSHSystem {
	t.Helper()
	return SSHSystem{
		Unavailable: func() Reason { return f.reason },
		IsActive: func(_ context.Context) (bool, error) {
			f.calls = append(f.calls, "IsActive")
			if f.err != nil {
				return false, f.err
			}
			return f.active, nil
		},
		SetUnitEnabled: func(_ context.Context, enabled bool) error {
			if enabled {
				f.calls = append(f.calls, "enable")
			} else {
				f.calls = append(f.calls, "disable")
			}
			if f.err != nil {
				return f.err
			}
			f.active = enabled
			return nil
		},
		AuthorizedKeysPath: filepath.Join(t.TempDir(), ".ssh", "authorized_keys"),
		EnabledFlagPath:    filepath.Join(t.TempDir(), "ssh-enabled"),
	}
}

func newKeyLine(t *testing.T, comment string) (string, string) {
	t.Helper()
	pub, _, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sshPub, err := ssh.NewPublicKey(pub)
	if err != nil {
		t.Fatal(err)
	}
	line := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(sshPub))) + " " + comment
	return line, ssh.FingerprintSHA256(sshPub)
}

func TestKeys_AddListRemove(t *testing.T) {
	host := &fakeHost{active: true}
	sys := host.system(t)
	line, fingerprint := newKeyLine(t, "me@laptop")

	// Options are dropped: an admin pasting a restricted key gets the key alone.
	added, err := AddKey(AddKeyParams{System: sys, Key: `command="/bin/true" ` + line + "\n"})
	if err != nil {
		t.Fatal(err)
	}
	if added.Fingerprint != fingerprint || added.Type != "ssh-ed25519" || added.Comment != "me@laptop" {
		t.Errorf("added = %+v", added)
	}
	data, err := os.ReadFile(sys.AuthorizedKeysPath)
	if err != nil {
		t.Fatal(err)
	}
	if string(data) != line+"\n" {
		t.Errorf("authorized_keys = %q, want %q", data, line+"\n")
	}
	for path, want := range map[string]os.FileMode{sys.AuthorizedKeysPath: 0o600, filepath.Dir(sys.AuthorizedKeysPath): 0o700} {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != want {
			t.Errorf("%s mode = %o, want %o", path, info.Mode().Perm(), want)
		}
	}

	if _, err := AddKey(AddKeyParams{System: sys, Key: line}); !errors.Is(err, ErrKeyExists) {
		t.Errorf("adding the same key again = %v, want ErrKeyExists", err)
	}
	other, _ := newKeyLine(t, "")
	if _, err := AddKey(AddKeyParams{System: sys, Key: other}); err != nil {
		t.Fatal(err)
	}

	status, err := GetStatus(context.Background(), GetStatusParams{System: sys})
	if err != nil {
		t.Fatal(err)
	}
	if !status.Available || !status.Enabled || len(status.Keys) != 2 || status.Keys[0].Fingerprint != fingerprint {
		t.Errorf("status = %+v", status)
	}

	if err := RemoveKey(RemoveKeyParams{System: sys, Fingerprint: fingerprint}); err != nil {
		t.Fatal(err)
	}
	if err := RemoveKey(RemoveKeyParams{System: sys, Fingerprint: fingerprint}); !errors.Is(err, ErrKeyNotFound) {
		t.Errorf("removing it again = %v, want ErrKeyNotFound", err)
	}
	keys, err := listKeys(sys.AuthorizedKeysPath)
	if err != nil {
		t.Fatal(err)
	}
	if len(keys) != 1 || keys[0].Fingerprint == fingerprint {
		t.Errorf("keys after remove = %+v", keys)
	}
}

func TestAddKey_RejectsWhatIsNotOneKey(t *testing.T) {
	sys := (&fakeHost{}).system(t)
	one, _ := newKeyLine(t, "a")
	two, _ := newKeyLine(t, "b")
	for name, key := range map[string]string{
		"empty":     "  ",
		"garbage":   "not a key",
		"private":   "-----BEGIN OPENSSH PRIVATE KEY-----",
		"two lines": one + "\n" + two,
		"too long":  "ssh-ed25519 " + strings.Repeat("A", maxKeyLength),
	} {
		if _, err := AddKey(AddKeyParams{System: sys, Key: key}); !errors.Is(err, ErrInvalidKey) {
			t.Errorf("%s: err = %v, want ErrInvalidKey", name, err)
		}
	}
}

func TestSetEnabled_CallsSystemdOverDBus(t *testing.T) {
	host := &fakeHost{}
	sys := host.system(t)
	var flagSeenInCallback []bool
	sys.SetUnitEnabled = func(_ context.Context, enabled bool) error {
		_, err := os.Stat(sys.EnabledFlagPath)
		flagSeenInCallback = append(flagSeenInCallback, err == nil)
		if enabled {
			host.calls = append(host.calls, "enable")
		} else {
			host.calls = append(host.calls, "disable")
		}
		host.active = enabled
		return nil
	}

	// Disabling when the flag is already absent succeeds idempotently.
	if err := SetEnabled(context.Background(), SetEnabledParams{System: sys, Enabled: false}); err != nil {
		t.Fatal(err)
	}
	if err := SetEnabled(context.Background(), SetEnabledParams{System: sys, Enabled: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(sys.EnabledFlagPath); err != nil {
		t.Fatalf("flag file should exist after enabling: %v", err)
	}
	if err := SetEnabled(context.Background(), SetEnabledParams{System: sys, Enabled: false}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(sys.EnabledFlagPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("flag file should be removed after disabling, got err=%v", err)
	}
	if want := []string{"disable", "enable", "disable"}; !slices.Equal(host.calls, want) {
		t.Errorf("calls = %+v, want %+v", host.calls, want)
	}
	if want := []bool{false, true, false}; !slices.Equal(flagSeenInCallback, want) {
		t.Errorf("flag file visibility before unit call = %+v, want %+v", flagSeenInCallback, want)
	}
}

func TestDBusFailurePropagates(t *testing.T) {
	host := &fakeHost{err: errors.New("polkit denied")}
	sys := host.system(t)

	// Enable failure removes the newly created flag file.
	err := SetEnabled(context.Background(), SetEnabledParams{System: sys, Enabled: true})
	if err == nil || !strings.Contains(err.Error(), "polkit denied") {
		t.Errorf("err = %v, want the D-Bus error", err)
	}
	if _, statErr := os.Stat(sys.EnabledFlagPath); !errors.Is(statErr, os.ErrNotExist) {
		t.Errorf("flag file should be rolled back after enable failure, got err=%v", statErr)
	}

	// Disable failure restores a pre-existing flag file.
	if err := writeEnabledFlag(sys.EnabledFlagPath); err != nil {
		t.Fatal(err)
	}
	err = SetEnabled(context.Background(), SetEnabledParams{System: sys, Enabled: false})
	if err == nil || !strings.Contains(err.Error(), "polkit denied") {
		t.Errorf("err = %v, want the D-Bus error", err)
	}
	if _, statErr := os.Stat(sys.EnabledFlagPath); statErr != nil {
		t.Errorf("flag file should be restored after disable failure: %v", statErr)
	}
}

func TestUnavailable_RefusesEveryChange(t *testing.T) {
	host := &fakeHost{reason: ReasonNotService}
	sys := host.system(t)
	ctx := context.Background()
	line, fingerprint := newKeyLine(t, "")

	status, err := GetStatus(ctx, GetStatusParams{System: sys})
	if err != nil || status.Available || status.Reason != ReasonNotService {
		t.Errorf("status = %+v, %v", status, err)
	}
	errs := []error{}
	e := SetEnabled(ctx, SetEnabledParams{System: sys, Enabled: true})
	errs = append(errs, e)
	_, e = AddKey(AddKeyParams{System: sys, Key: line})
	errs = append(errs, e)
	e = RemoveKey(RemoveKeyParams{System: sys, Fingerprint: fingerprint})
	errs = append(errs, e)
	for i, err := range errs {
		if !errors.Is(err, ErrSSHUnavailable) {
			t.Errorf("change %d: err = %v, want ErrSSHUnavailable", i, err)
		}
	}
	if len(host.calls) != 0 {
		t.Errorf("an unavailable host ran calls: %+v", host.calls)
	}
}
