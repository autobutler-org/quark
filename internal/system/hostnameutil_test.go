package system_test

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/system"
)

// fakeHostnameSystem records every D-Bus operation and answers Avahi's
// GetHostName with advertised.
type fakeHostnameSystem struct {
	reason        system.Reason
	advertised    string
	setErr        error
	refreshErr    error
	calls         []string
	certRefreshes int
}

func (f *fakeHostnameSystem) system(t *testing.T) system.HostnameSystem {
	t.Helper()
	return system.HostnameSystem{
		Unavailable: func() system.Reason { return f.reason },
		Hostname:    func() (string, error) { return "quark", nil },
		SetStaticHostname: func(_ context.Context, name string) error {
			f.calls = append(f.calls, "SetStaticHostname:"+name)
			return f.setErr
		},
		AdvertisedHostname: func(_ context.Context) (string, error) {
			f.calls = append(f.calls, "GetHostName")
			if f.advertised == "" {
				return "", errors.New("no such name")
			}
			return f.advertised, nil
		},
		RefreshCertificate: func() error {
			f.certRefreshes++
			return f.refreshErr
		},
	}
}

func TestHostnameService_RejectsInvalidNames(t *testing.T) {
	invalid := []string{
		"",
		"-kitchen",
		"kitchen-",
		"Kitchen",
		"kitchen quark",
		"kitchen.local",
		"kitchen_quark",
		"quark\u00e9",
		"kitchen\n",
		"kitchen\nreboot",
		" kitchen",
		"kitchen;reboot",
		"$(reboot)",
		"`reboot`",
		"kitchen\x00",
		"../etc/passwd",
		strings.Repeat("a", 64),
		// inet_aton reads a bare number as an address: `ping 123` is 0.0.0.123.
		"123",
		"localhost",
	}
	for _, name := range invalid {
		f := &fakeHostnameSystem{}
		_, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: name})
		if !errors.Is(err, system.ErrInvalidHostname) {
			t.Errorf("SetHostname(%q) = %v, want ErrInvalidHostname", name, err)
		}
		if len(f.calls) != 0 || f.certRefreshes != 0 {
			t.Errorf("SetHostname(%q) ran %v before rejecting the name", name, f.calls)
		}
	}
}

func TestSetHostname_AcceptsRFC1123Labels(t *testing.T) {
	for _, name := range []string{"a", "quark", "kitchen-quark", "quark2", "2quark", "a-1", strings.Repeat("a", 63)} {
		f := &fakeHostnameSystem{advertised: name}
		got, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: name})
		if err != nil {
			t.Errorf("SetHostname(%q) = %v", name, err)
			continue
		}
		if got.Hostname != name || got.AdvertisedHostname != name {
			t.Errorf("SetHostname(%q) = %+v", name, got)
		}
	}
}

func TestSetHostname_DBusFailure(t *testing.T) {
	f := &fakeHostnameSystem{setErr: errors.New("access denied")}
	_, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: "kitchen"})
	if err == nil || !strings.Contains(err.Error(), "access denied") {
		t.Errorf("SetHostname = %v, want the D-Bus failure", err)
	}
	if errors.Is(err, system.ErrInvalidHostname) || errors.Is(err, system.ErrHostnameUnavailable) {
		t.Errorf("a D-Bus failure was reported as %v", err)
	}
	if f.certRefreshes != 0 {
		t.Error("certificate refreshed although the hostname did not change")
	}
}

// The hostname has already changed when the cert is refreshed, so a failure
// there must not report the rename as failed: the next start regenerates it.
func TestSetHostname_SucceedsWhenTheCertRefreshFails(t *testing.T) {
	f := &fakeHostnameSystem{refreshErr: errors.New("disk full")}
	got, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: "kitchen"})
	if err != nil || got.Hostname != "kitchen" {
		t.Errorf("SetHostname = %+v, %v; want kitchen", got, err)
	}
	// Avahi did not answer, so nothing is known about the advertised name.
	if got.AdvertisedHostname != "" {
		t.Errorf("advertised hostname = %q, want none", got.AdvertisedHostname)
	}
}
