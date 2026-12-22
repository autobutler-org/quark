package settings_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"path/filepath"
	"testing"

	settingspkg "github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/testkit"
)

type fakeCNAMEResolver struct {
	fn func(ctx context.Context, host string) (string, error)
}

func (f fakeCNAMEResolver) LookupCNAME(ctx context.Context, host string) (string, error) {
	return f.fn(ctx, host)
}

// TestInspectCustomDomain covers every verification state: unconfigured,
// pending MagicDNS target, DNS error, DNS timeout, no CNAME (self-resolution),
// CNAME mismatch, and verified match with case/trailing-dot normalization
// (#1558).
func TestInspectCustomDomain(t *testing.T) {
	ctx := context.Background()
	target := "quark-12345678.tailnet.ts.net"

	t.Run("unconfigured", func(t *testing.T) {
		called := false
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			called = true
			return "", nil
		}}
		got := settingspkg.InspectCustomDomain(ctx, "", target, r)
		if called {
			t.Fatal("resolver should not be called when unconfigured")
		}
		if got.Configured || got.Verified || got.Status != settingspkg.CustomDomainStatusUnconfigured || got.CNAMETarget != target || got.Record != nil {
			t.Errorf("got = %+v", got)
		}
	})

	t.Run("pending target when remote access is not connected", func(t *testing.T) {
		called := false
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			called = true
			return "", nil
		}}
		got := settingspkg.InspectCustomDomain(ctx, "home.example.com", "", r)
		if called {
			t.Fatal("resolver should not be called without a CNAME target")
		}
		if !got.Configured || got.Verified || got.Status != settingspkg.CustomDomainStatusPendingTarget || got.Record != nil {
			t.Errorf("got = %+v", got)
		}
	})

	t.Run("verified match normalizes case and trailing dot", func(t *testing.T) {
		r := fakeCNAMEResolver{fn: func(_ context.Context, host string) (string, error) {
			if host != "home.example.com" {
				t.Errorf("LookupCNAME host = %q; want home.example.com", host)
			}
			return "Quark-12345678.Tailnet.TS.NET.", nil
		}}
		got := settingspkg.InspectCustomDomain(ctx, "HOME.Example.com.", "QUARK-12345678.tailnet.ts.net.", r)
		if !got.Configured || !got.Verified || got.Status != settingspkg.CustomDomainStatusVerified {
			t.Fatalf("got = %+v; want verified", got)
		}
		if got.ResolvedTarget != target || got.Error != "" {
			t.Errorf("resolvedTarget=%q error=%q; want %q and empty", got.ResolvedTarget, got.Error, target)
		}
		if got.Record == nil || got.Record.Type != "CNAME" || got.Record.Name != "home.example.com" || got.Record.Target != target {
			t.Errorf("record = %+v; want CNAME home.example.com -> %s", got.Record, target)
		}
	})

	t.Run("not propagated when resolver returns error", func(t *testing.T) {
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			return "", errors.New("no such host")
		}}
		got := settingspkg.InspectCustomDomain(ctx, "home.example.com", target, r)
		if !got.Configured || got.Verified || got.Status != settingspkg.CustomDomainStatusNotPropagated || got.Error == "" {
			t.Errorf("got = %+v; want not_propagated with error", got)
		}
	})

	t.Run("not propagated when resolver times out", func(t *testing.T) {
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			return "", context.DeadlineExceeded
		}}
		got := settingspkg.InspectCustomDomain(ctx, "home.example.com", target, r)
		if got.Status != settingspkg.CustomDomainStatusNotPropagated || got.Error != "DNS lookup timed out" {
			t.Errorf("got = %+v; want timeout not_propagated", got)
		}
	})

	t.Run("not propagated when lookup resolves back to self", func(t *testing.T) {
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			return "home.example.com.", nil
		}}
		got := settingspkg.InspectCustomDomain(ctx, "home.example.com", target, r)
		if got.Verified || got.Status != settingspkg.CustomDomainStatusNotPropagated || got.ResolvedTarget != "" {
			t.Errorf("got = %+v; want not_propagated without resolvedTarget", got)
		}
	})

	t.Run("mismatch when CNAME points elsewhere", func(t *testing.T) {
		r := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
			return "other.example.net.", nil
		}}
		got := settingspkg.InspectCustomDomain(ctx, "home.example.com", target, r)
		if got.Verified || got.Status != settingspkg.CustomDomainStatusMismatch || got.ResolvedTarget != "other.example.net" || got.Error == "" {
			t.Errorf("got = %+v; want mismatch pointing to other.example.net", got)
		}
	})
}

// TestCustomDomainRoutes_AdminLifecycle verifies GET, PUT, and DELETE on
// /api/v0/settings/custom-domain, on-demand re-checking when DNS changes,
// validation refusals, and additive fields on GET /api/v0/settings/remote-access
// (#1558).
func TestCustomDomainRoutes_AdminLifecycle(t *testing.T) {
	t.Setenv("QUARK_TAILSCALE_SOCKET", filepath.Join(t.TempDir(), "missing.sock"))
	store := testkit.NewSettingsStore(t)
	if err := store.SetRemoteAccess(true); err != nil {
		t.Fatal(err)
	}
	if err := store.SetHousehold("household-abc", "tok-abc"); err != nil {
		t.Fatal(err)
	}
	remote := settingspkg.NewManager(store)
	restore := remote.SetStatusForTesting(settingspkg.StatusResult{
		Connected: true,
		RemoteURL: "https://100.64.0.10:443",
		DNSName:   "quark-a1b2c3d4.tailnet.ts.net",
	})
	t.Cleanup(restore)

	cnameResult := ""
	cnameErr := errors.New("nxdomain")
	resolver := fakeCNAMEResolver{fn: func(_ context.Context, _ string) (string, error) {
		return cnameResult, cnameErr
	}}

	deps := settingspkg.Deps{
		Settings:      store,
		Remote:        remote,
		CNAMEResolver: resolver,
	}
	// Public router must not expose custom-domain endpoints.
	pubEngine := testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewRouter(deps)))
	for _, method := range []string{http.MethodGet, http.MethodPut, http.MethodDelete} {
		if w := doSettingsReq(pubEngine, method, "/api/v0/settings/custom-domain", []byte(`{"domain":"home.example.com"}`)); w.Code != http.StatusNotFound {
			t.Errorf("%s /settings/custom-domain on public router = %d; want 404", method, w.Code)
		}
	}

	engine := testkit.NewTestEngine(testkit.WithRouter(settingspkg.NewRouter(deps), settingspkg.NewAdminRouter(deps)))

	// Initial GET: unconfigured, but surfaces cnameTarget.
	w := doSettingsReq(engine, http.MethodGet, "/api/v0/settings/custom-domain", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET = %d: %s", w.Code, w.Body.String())
	}
	var resp settingspkg.CustomDomainResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.Configured || resp.Verified || resp.Status != settingspkg.CustomDomainStatusUnconfigured || resp.CNAMETarget != "quark-a1b2c3d4.tailnet.ts.net" {
		t.Fatalf("initial GET = %+v", resp)
	}

	// Refused PUTs (missing field, apex domain, IP, scheme, .ts.net).
	for _, body := range []string{
		`{}`,
		`{"domain":""}`,
		`{"domain":"example.com"}`,
		`{"domain":"100.64.0.1"}`,
		`{"domain":"https://home.example.com"}`,
		`{"domain":"quark.tailnet.ts.net"}`,
	} {
		if w := doSettingsReq(engine, http.MethodPut, "/api/v0/settings/custom-domain", []byte(body)); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %s = %d; want 400: %s", body, w.Code, w.Body.String())
		}
	}

	// Valid PUT before DNS propagates -> saved, returns record instructions and not_propagated.
	w = doSettingsReq(engine, http.MethodPut, "/api/v0/settings/custom-domain", []byte(`{"domain":"Home.MyDomain.COM."}`))
	if w.Code != http.StatusOK {
		t.Fatalf("PUT valid = %d: %s", w.Code, w.Body.String())
	}
	resp = settingspkg.CustomDomainResponse{}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode PUT: %v", err)
	}
	if !resp.Configured || resp.Verified || resp.Domain != "home.mydomain.com" || resp.Status != settingspkg.CustomDomainStatusNotPropagated {
		t.Fatalf("PUT before propagation = %+v", resp)
	}
	if resp.Record == nil || resp.Record.Type != "CNAME" || resp.Record.Name != "home.mydomain.com" || resp.Record.Target != "quark-a1b2c3d4.tailnet.ts.net" {
		t.Fatalf("PUT record = %+v", resp.Record)
	}

	// GET /api/v0/settings/remote-access surfaces customDomain and dnsName.
	w = doSettingsReq(engine, http.MethodGet, "/api/v0/settings/remote-access", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET remote-access = %d: %s", w.Code, w.Body.String())
	}
	var ra settingspkg.RemoteAccessResponse
	if err := json.Unmarshal(w.Body.Bytes(), &ra); err != nil {
		t.Fatalf("decode remote-access: %v", err)
	}
	if ra.CustomDomain != "home.mydomain.com" || ra.DNSName != "quark-a1b2c3d4.tailnet.ts.net" {
		t.Errorf("remote-access = %+v; want customDomain and dnsName", ra)
	}

	// Once DNS propagates, GET re-checks live and returns verified.
	cnameResult = "quark-a1b2c3d4.tailnet.ts.net."
	cnameErr = nil
	w = doSettingsReq(engine, http.MethodGet, "/api/v0/settings/custom-domain", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET after propagation = %d: %s", w.Code, w.Body.String())
	}
	resp = settingspkg.CustomDomainResponse{}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode GET verified: %v", err)
	}
	if !resp.Verified || resp.Status != settingspkg.CustomDomainStatusVerified || resp.ResolvedTarget != "quark-a1b2c3d4.tailnet.ts.net" {
		t.Fatalf("GET after propagation = %+v; want verified", resp)
	}

	// If DNS later changes to a different target, GET detects mismatch on demand.
	cnameResult = "wrong.example.net."
	w = doSettingsReq(engine, http.MethodGet, "/api/v0/settings/custom-domain", nil)
	resp = settingspkg.CustomDomainResponse{}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode GET mismatch: %v", err)
	}
	if resp.Verified || resp.Status != settingspkg.CustomDomainStatusMismatch || resp.ResolvedTarget != "wrong.example.net" {
		t.Fatalf("GET after repoint = %+v; want mismatch", resp)
	}

	// DELETE clears the stored custom domain.
	w = doSettingsReq(engine, http.MethodDelete, "/api/v0/settings/custom-domain", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("DELETE = %d: %s", w.Code, w.Body.String())
	}
	resp = settingspkg.CustomDomainResponse{}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode DELETE: %v", err)
	}
	if resp.Configured || resp.Domain != "" || resp.Status != settingspkg.CustomDomainStatusUnconfigured {
		t.Fatalf("DELETE response = %+v; want unconfigured", resp)
	}
	if got := store.GetCustomDomain(); got != "" {
		t.Errorf("stored custom domain after DELETE = %q; want empty", got)
	}
}
