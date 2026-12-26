package auth_test

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// connectCertDER stands in for the certificate's DER; only its hash is read.
var connectCertDER = []byte("connect-test-certificate")

// newConnectEngine mounts the auth router behind the real middleware with a
// fixed certificate and fixed LAN addresses.
func newConnectEngine(t *testing.T, database *db.DatabaseSqlc) *gin.Engine {
	t.Helper()
	return testkit.NewAuthEngine(t, middleware.Config{Database: database},
		auth.NewRouter(auth.Deps{
			Database: database,
			Settings: settingsutil.NewStore(database.Queries),
			Certificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
				return &tls.Certificate{Certificate: [][]byte{connectCertDER}}, nil
			},
			LANAddresses: func() []string { return []string{"quark.local", "192.168.1.20"} },
		}),
	)
}

func issueConnect(engine *gin.Engine, token string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/connect-code", token, nil)
}

func redeemConnect(engine *gin.Engine, code string) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/connect-code/redeem", map[string]string{"code": code})
}

// issuedCode asks for a connect code as token and checks what comes with it.
func issuedCode(t *testing.T, engine *gin.Engine, token string) string {
	t.Helper()
	w := issueConnect(engine, token)
	if w.Code != http.StatusCreated {
		t.Fatalf("issue = %d, want 201: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	code, _ := body["code"].(string)
	if code == "" {
		t.Fatalf("issue answered %v, want a code", body)
	}
	if body["expiresIn"] != float64(120) {
		t.Errorf("expiresIn = %v, want 120", body["expiresIn"])
	}
	hosts, _ := body["hosts"].([]any)
	if len(hosts) != 2 || hosts[0] != "quark.local" || hosts[1] != "192.168.1.20" {
		t.Errorf("hosts = %v, want [quark.local 192.168.1.20]", body["hosts"])
	}
	sum := sha256.Sum256(connectCertDER)
	if want := hex.EncodeToString(sum[:]); body["certificateSha256"] != want {
		t.Errorf("certificateSha256 = %v, want %s", body["certificateSha256"], want)
	}
	return code
}

// A signed-in browser makes a code, and a phone redeems it for a new session
// of the same account: a working one, never the browser's own. The code
// redeems once.
func TestConnectCode_PhoneRedeemsOnce(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newConnectEngine(t, database)

	code := issuedCode(t, engine, setup.SessionToken)

	if w := redeemConnect(engine, "not-the-code"); w.Code != http.StatusNotFound {
		t.Fatalf("redeem a wrong code = %d, want 404", w.Code)
	}
	w := redeemConnect(engine, code)
	if w.Code != http.StatusOK {
		t.Fatalf("redeem = %d, want 200: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	token, _ := body["token"].(string)
	if token == "" || token == setup.SessionToken || authutil.IsDisplaySession(token) {
		t.Fatalf("redeem token %q, want a new full session", token)
	}
	if body["username"] != "owner" {
		t.Errorf("username = %v, want owner", body["username"])
	}
	if cookie := w.Header().Get("Set-Cookie"); cookie != "" {
		t.Errorf("redeem Set-Cookie = %q, want none", cookie)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/auth/sessions", token, nil); w.Code != http.StatusOK {
		t.Errorf("the phone's session lists sessions = %d, want 200", w.Code)
	}

	if w := redeemConnect(engine, code); w.Code != http.StatusNotFound {
		t.Fatalf("redeem the same code again = %d, want 404", w.Code)
	}
}

// Only a session signed in at the browser may make a code: not a caller with
// no session, not HTTP Basic, and not a photo frame's display session.
func TestConnectCode_OnlyASessionIssues(t *testing.T) {
	database := dbtest.NewDB(t)
	owner, _ := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newConnectEngine(t, database)

	if w := issueConnect(engine, ""); w.Code != http.StatusUnauthorized {
		t.Errorf("issue with no session = %d, want 401", w.Code)
	}

	req := httptest.NewRequest(http.MethodPost, "/api/v1/auth/connect-code", nil)
	req.SetBasicAuth("owner", dbtest.AuthKey("owner-password"))
	if w := testkit.Serve(engine, req); w.Code != http.StatusForbidden {
		t.Errorf("issue with Basic = %d, want 403: %s", w.Code, w.Body.String())
	}

	display, err := authutil.NewDisplaySession(context.Background(), database.Queries, owner.ID)
	if err != nil {
		t.Fatal(err)
	}
	if w := issueConnect(engine, display); w.Code != http.StatusForbidden {
		t.Errorf("issue with a display session = %d, want 403", w.Code)
	}
}

// A code signs nobody in once the session that made it has ended, here by
// signing out.
func TestConnectCode_EndsWithItsSession(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newConnectEngine(t, database)

	code := issuedCode(t, engine, setup.SessionToken)
	if w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/logout", setup.SessionToken, nil); w.Code != http.StatusOK {
		t.Fatalf("logout = %d, want 200: %s", w.Code, w.Body.String())
	}
	if w := redeemConnect(engine, code); w.Code != http.StatusNotFound {
		t.Fatalf("redeem after the browser signed out = %d, want 404", w.Code)
	}
}

// On plain HTTP there is no certificate to pin, and the field is left out.
func TestConnectCode_PlainHTTPHasNoFingerprint(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database},
		auth.NewRouter(auth.Deps{
			Database:     database,
			Settings:     settingsutil.NewStore(database.Queries),
			LANAddresses: func() []string { return nil },
		}),
	)
	w := issueConnect(engine, setup.SessionToken)
	if w.Code != http.StatusCreated {
		t.Fatalf("issue = %d, want 201: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	if _, ok := body["certificateSha256"]; ok {
		t.Errorf("certificateSha256 = %v, want it left out", body["certificateSha256"])
	}
	if hosts, ok := body["hosts"].([]any); !ok || len(hosts) != 0 {
		t.Errorf("hosts = %v, want []", body["hosts"])
	}
}
