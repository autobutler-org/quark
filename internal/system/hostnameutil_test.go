package system_test

import (
	"context"
	"errors"
	"slices"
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

func TestSetHostname_SetsHostnameThenRefreshesTheCert(t *testing.T) {
	f := &fakeHostnameSystem{advertised: "kitchen-2"}
	got, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: "kitchen"})
	if err != nil {
		t.Fatalf("SetHostname: %v", err)
	}
	if want := []string{"SetStaticHostname:kitchen", "GetHostName"}; !slices.Equal(f.calls, want) {
		t.Fatalf("ran %v, want %v", f.calls, want)
	}
	if f.certRefreshes != 1 {
		t.Errorf("certificate refreshed %d times, want 1", f.certRefreshes)
	}
	// Another device already answers to kitchen.local, so Avahi took the next
	// free name; the result says what this Quark really advertises.
	if got.Hostname != "kitchen" || got.AdvertisedHostname != "kitchen-2" {
		t.Errorf("result = %+v, want kitchen advertised as kitchen-2", got)
	}
}

func TestSetHostname_Unavailable(t *testing.T) {
	for _, reason := range []system.Reason{system.ReasonUnsupportedOS, system.ReasonNotService} {
		f := &fakeHostnameSystem{reason: reason}
		_, err := system.SetHostname(context.Background(), system.SetHostnameParams{System: f.system(t), Hostname: "kitchen"})
		if !errors.Is(err, system.ErrHostnameUnavailable) {
			t.Errorf("%s: SetHostname = %v, want ErrHostnameUnavailable", reason, err)
		}
		if len(f.calls) != 0 || f.certRefreshes != 0 {
			t.Errorf("%s: ran %v on a Quark that can't be renamed", reason, f.calls)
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

func TestHostnameService_GetHostname(t *testing.T) {
	f := &fakeHostnameSystem{advertised: "quark-2"}
	got, err := system.GetHostname(context.Background(), system.GetHostnameParams{System: f.system(t)})
	if err != nil {
		t.Fatalf("GetHostname: %v", err)
	}
	want := system.GetHostnameResult{Available: true, Hostname: "quark", AdvertisedHostname: "quark-2"}
	if got != want {
		t.Errorf("GetHostname = %+v, want %+v", got, want)
	}

	// A Quark that can't be renamed still says what it is called, and runs
	// nothing to find out.
	f = &fakeHostnameSystem{reason: system.ReasonUnsupportedOS, advertised: "quark-2"}
	got, err = system.GetHostname(context.Background(), system.GetHostnameParams{System: f.system(t)})
	if err != nil {
		t.Fatalf("GetHostname: %v", err)
	}
	want = system.GetHostnameResult{Reason: system.ReasonUnsupportedOS, Hostname: "quark"}
	if got != want || len(f.calls) != 0 {
		t.Errorf("GetHostname = %+v after running %v, want %+v and no calls", got, f.calls, want)
	}
}
