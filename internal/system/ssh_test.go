package system_test

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	syspkg "github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"

	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/ssh"
)

type sshHarness struct {
	engine *gin.Engine
	// calls records every systemd D-Bus operation the handlers ran.
	calls *[]string
}

func newSSHHarness(t *testing.T, reason syspkg.Reason) sshHarness {
	t.Helper()
	calls := &[]string{}
	active := false
	system := syspkg.SSHSystem{
		Unavailable: func() syspkg.Reason { return reason },
		IsActive: func(_ context.Context) (bool, error) {
			*calls = append(*calls, "IsActive")
			return active, nil
		},
		SetUnitEnabled: func(_ context.Context, enabled bool) error {
			if enabled {
				*calls = append(*calls, "enable")
			} else {
				*calls = append(*calls, "disable")
			}
			active = enabled
			return nil
		},
		AuthorizedKeysPath: filepath.Join(t.TempDir(), ".ssh", "authorized_keys"),
		EnabledFlagPath:    filepath.Join(t.TempDir(), "ssh-enabled"),
	}
	engine := testkit.NewTestEngine(
		testkit.WithRouter(syspkg.NewSSHRouter(syspkg.SSHDeps{SSHSystem: system})),
	)
	return sshHarness{engine: engine, calls: calls}
}

func (h sshHarness) do(method, path, body string) *httptest.ResponseRecorder {
	return testkit.DoJSON(h.engine, method, path, body)
}

type statusBody struct {
	Available bool         `json:"available"`
	Reason    string       `json:"reason"`
	Enabled   bool         `json:"enabled"`
	Keys      []syspkg.Key `json:"keys"`
}

func (h sshHarness) status(t *testing.T) statusBody {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/ssh/status", "")
	if w.Code != http.StatusOK {
		t.Fatalf("status = %d: %s", w.Code, w.Body.String())
	}
	var got statusBody
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

func publicKeyLine(t *testing.T) (string, string) {
	t.Helper()
	pub, _, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	sshPub, err := ssh.NewPublicKey(pub)
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(sshPub))) + " admin@laptop", ssh.FingerprintSHA256(sshPub)
}

func jsonBody(t *testing.T, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// TestSSH_Endpoints drives every route against a host that can manage SSH:
// on and off call systemd over D-Bus and keys round-trip through the file.
func TestSSH_Endpoints(t *testing.T) {
	h := newSSHHarness(t, syspkg.ReasonNone)

	if got := h.status(t); !got.Available || got.Enabled || got.Keys == nil || len(got.Keys) != 0 {
		t.Errorf("fresh status = %+v, want available, disabled, with an empty key list", got)
	}

	for body, action := range map[string]string{`{"enabled":true}`: "enable", `{"enabled":false}`: "disable"} {
		*h.calls = nil
		if w := h.do(http.MethodPut, "/api/v0/ssh/enabled", body); w.Code != http.StatusOK {
			t.Fatalf("PUT enabled %s = %d: %s", body, w.Code, w.Body.String())
		}
		if !slices.Equal(*h.calls, []string{action}) {
			t.Errorf("PUT enabled %s ran %v, want [%s]", body, *h.calls, action)
		}
	}
	if w := h.do(http.MethodPut, "/api/v0/ssh/enabled", `{}`); w.Code != http.StatusBadRequest {
		t.Errorf("PUT enabled without a value = %d, want 400", w.Code)
	}

	line, fingerprint := publicKeyLine(t)
	w := h.do(http.MethodPost, "/api/v0/ssh/keys", jsonBody(t, map[string]string{"key": line}))
	if w.Code != http.StatusCreated {
		t.Fatalf("POST key = %d: %s", w.Code, w.Body.String())
	}
	var added syspkg.Key
	if err := json.Unmarshal(w.Body.Bytes(), &added); err != nil {
		t.Fatal(err)
	}
	if added.Fingerprint != fingerprint || added.Comment != "admin@laptop" {
		t.Errorf("added = %+v", added)
	}
	if w := h.do(http.MethodPost, "/api/v0/ssh/keys", jsonBody(t, map[string]string{"key": line})); w.Code != http.StatusConflict {
		t.Errorf("POST the same key = %d, want 409", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/ssh/keys", `{"key":"not a key"}`); w.Code != http.StatusBadRequest {
		t.Errorf("POST garbage = %d, want 400", w.Code)
	}
	if got := h.status(t); len(got.Keys) != 1 || got.Keys[0].Fingerprint != fingerprint {
		t.Errorf("keys = %+v", got.Keys)
	}

	removePath := "/api/v0/ssh/keys?fingerprint=" + url.QueryEscape(fingerprint)
	if w := h.do(http.MethodDelete, removePath, ""); w.Code != http.StatusOK {
		t.Fatalf("DELETE key = %d: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodDelete, removePath, ""); w.Code != http.StatusNotFound {
		t.Errorf("DELETE it again = %d, want 404", w.Code)
	}
	if w := h.do(http.MethodDelete, "/api/v0/ssh/keys", ""); w.Code != http.StatusBadRequest {
		t.Errorf("DELETE without a fingerprint = %d, want 400", w.Code)
	}
}

// TestSSH_Unavailable reports why and refuses every change with 409, running
// nothing.
func TestSSH_Unavailable(t *testing.T) {
	h := newSSHHarness(t, syspkg.ReasonNotService)

	if got := h.status(t); got.Available || got.Reason != string(syspkg.ReasonNotService) {
		t.Errorf("status = %+v, want unavailable with reason not_service", got)
	}
	line, fingerprint := publicKeyLine(t)
	for _, r := range []struct{ method, path, body string }{
		{http.MethodPut, "/api/v0/ssh/enabled", `{"enabled":true}`},
		{http.MethodPost, "/api/v0/ssh/keys", jsonBody(t, map[string]string{"key": line})},
		{http.MethodDelete, "/api/v0/ssh/keys?fingerprint=" + url.QueryEscape(fingerprint), ""},
	} {
		if w := h.do(r.method, r.path, r.body); w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d, want 409", r.method, r.path, w.Code)
		}
	}
	if len(*h.calls) != 0 {
		t.Errorf("an unavailable host ran %v", *h.calls)
	}
}

func TestSSH_MultiInstance(t *testing.T) {
	engine := testkit.NewTestEngine(
		testkit.WithRouter(syspkg.NewSSHRouter(syspkg.SSHDeps{SSHSystem: syspkg.UnavailableSSHSystem(syspkg.ReasonMultiInstance)})),
	)
	w := testkit.DoJSON(engine, http.MethodGet, "/api/v0/ssh/status", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /ssh/status = %d: %s", w.Code, w.Body.String())
	}
	var got statusBody
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.Available || got.Reason != string(syspkg.ReasonMultiInstance) || got.Enabled || len(got.Keys) != 0 {
		t.Errorf("status = %+v, want unavailable with reason multi_instance", got)
	}

	line, fingerprint := publicKeyLine(t)
	for _, r := range []struct{ method, path, body string }{
		{http.MethodPut, "/api/v0/ssh/enabled", `{"enabled":true}`},
		{http.MethodPost, "/api/v0/ssh/keys", jsonBody(t, map[string]string{"key": line})},
		{http.MethodDelete, "/api/v0/ssh/keys?fingerprint=" + url.QueryEscape(fingerprint), ""},
	} {
		w := testkit.DoJSON(engine, r.method, r.path, r.body)
		if w.Code != http.StatusConflict {
			t.Errorf("%s %s = %d, want 409", r.method, r.path, w.Code)
		}
		if !strings.Contains(w.Body.String(), "multi-instance") {
			t.Errorf("%s %s body = %s, want multi-instance explanation", r.method, r.path, w.Body.String())
		}
	}
}
