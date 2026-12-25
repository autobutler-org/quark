package auth_test

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// photoRouter stands in for the routes a photo frame reads: one a display
// session may call, which serves a file by path the way the download and
// thumbnail routes do, and one it may not.
type photoRouter struct{}

func (photoRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/photo", func(c *gin.Context) *serverutil.Response {
			if resp := apiutil.RefuseForDisplay(c, c.Query("filePath")); resp != nil {
				return resp
			}
			return serverutil.Ok().WithData(gin.H{"display": apiutil.IsDisplaySession(c)})
		}, serverutil.WithDisplayAccess()),
		serverutil.ApiRoute(http.MethodGet, "/private", func(*gin.Context) *serverutil.Response {
			return serverutil.Ok()
		}),
	}
}

// newDisplayEngine mounts the auth router and photoRouter behind the real
// middleware, so every request goes through requireAuth.
func newDisplayEngine(t *testing.T, database *db.DatabaseSqlc) *gin.Engine {
	t.Helper()
	return testkit.NewAuthEngine(t, middleware.Config{Database: database},
		auth.NewRouter(auth.Deps{Database: database, Settings: settingsutil.NewStore(database.Queries)}),
		photoRouter{},
	)
}

// startScreen asks for a sign-in as a screen and returns its code and poll
// token.
func startScreen(t *testing.T, engine *gin.Engine) (code, pollToken string) {
	t.Helper()
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v0/auth/display-sign-in", nil)
	if w.Code != http.StatusCreated {
		t.Fatalf("start = %d, want 201: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	code, _ = body["code"].(string)
	pollToken, _ = body["pollToken"].(string)
	if code == "" || pollToken == "" || code == pollToken {
		t.Fatalf("start answered %v, want a code and a separate poll token", body)
	}
	if body["expiresIn"] != float64(300) {
		t.Errorf("expiresIn = %v, want 300", body["expiresIn"])
	}
	return code, pollToken
}

func claim(engine *gin.Engine, pollToken string) *httptest.ResponseRecorder {
	return testkit.DoJSON(engine, http.MethodPost, "/api/v0/auth/display-sign-in/claim", map[string]string{"pollToken": pollToken})
}

func approve(engine *gin.Engine, token, code string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/display-sign-in/approve", token, map[string]string{"code": code})
}

// A screen asks, a signed-in phone approves the code, and the screen collects
// a session of the phone's account: a new one, never the phone's own. The code
// approves once and the session is collected once.
func TestDisplaySignIn_PhoneApprovesAndScreenCollects(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)

	code, pollToken := startScreen(t, engine)
	if w := claim(engine, pollToken); w.Code != http.StatusAccepted || decodeBody(t, w)["waiting"] != true {
		t.Fatalf("claim before approval = %d %s, want 202 waiting", w.Code, w.Body.String())
	}

	if w := approve(engine, "", code); w.Code != http.StatusUnauthorized {
		t.Fatalf("approve with no session = %d, want 401", w.Code)
	}
	if w := approve(engine, setup.SessionToken, "not-the-code"); w.Code != http.StatusNotFound {
		t.Fatalf("approve a wrong code = %d, want 404", w.Code)
	}
	if w := approve(engine, setup.SessionToken, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d, want 204: %s", w.Code, w.Body.String())
	}
	if w := approve(engine, setup.SessionToken, code); w.Code != http.StatusNotFound {
		t.Fatalf("approve the same code again = %d, want 404", w.Code)
	}

	// The code alone, which is all a photo of the QR code holds, collects
	// nothing.
	if w := claim(engine, code); w.Code != http.StatusNotFound {
		t.Fatalf("claim with the code = %d, want 404", w.Code)
	}

	w := claim(engine, pollToken)
	if w.Code != http.StatusOK {
		t.Fatalf("claim after approval = %d, want 200: %s", w.Code, w.Body.String())
	}
	token, _ := decodeBody(t, w)["token"].(string)
	if !authutil.IsDisplaySession(token) || token == setup.SessionToken {
		t.Fatalf("claim token %q, want a new display session", token)
	}
	// No cookie (#3438): a shared screen names the person it shows on each
	// request, and a cookie would be sent beside it.
	if cookie := w.Header().Get("Set-Cookie"); cookie != "" {
		t.Errorf("claim Set-Cookie = %q, want none", cookie)
	}
	if w := claim(engine, pollToken); w.Code != http.StatusNotFound {
		t.Fatalf("claim again = %d, want 404", w.Code)
	}

	// It is the owner's account, listed beside the phone's own session.
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v0/auth/sessions", setup.SessionToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("list sessions = %d", w.Code)
	}
	if sessions, _ := decodeBody(t, w)["sessions"].([]any); len(sessions) != 2 {
		t.Errorf("owner has %d sessions, want 2", len(sessions))
	}
}

// A display session reaches only routes declared for it, and through them only
// photos and tracks. Everything else, approving another screen included, is 403, and
// signing out ends it.
func TestDisplaySignIn_SessionIsViewOnly(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	display := signInScreen(t, engine, setup.SessionToken)

	w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/trip/beach.JPG", display, nil)
	if w.Code != http.StatusOK || decodeBody(t, w)["display"] != true {
		t.Fatalf("display reads a photo = %d %s, want 200 as a display session", w.Code, w.Body.String())
	}
	// So does a track, to play the account's music (#5463).
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/music/song.FLAC", display, nil); w.Code != http.StatusOK {
		t.Errorf("display reads a track = %d, want 200", w.Code)
	}
	for _, path := range []string{"/notes/taxes.pdf", "/notes/archive.zip", "/.trash/song.mp3/song.mp3", "/drawing.svg", "/.trash/beach.jpg/beach.jpg", "/notes"} {
		if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath="+path, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display reads %s = %d, want 403", path, w.Code)
		}
	}
	// The owner's own session reads anything the route serves.
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/notes/taxes.pdf", setup.SessionToken, nil); w.Code != http.StatusOK {
		t.Errorf("owner reads a document = %d, want 200", w.Code)
	}

	code, _ := startScreen(t, engine)
	refused := []struct{ method, path string }{
		{http.MethodGet, "/api/v0/private"},
		{http.MethodGet, "/api/v0/auth/sessions"},
		{http.MethodDelete, "/api/v0/auth/sessions"},
	}
	for _, r := range refused {
		if w := testkit.DoBearer(engine, r.method, r.path, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display %s %s = %d, want 403", r.method, r.path, w.Code)
		}
	}
	if w := approve(engine, display, code); w.Code != http.StatusForbidden {
		t.Errorf("display approves another screen = %d, want 403", w.Code)
	}
	// The cookie is refused the same way as the bearer.
	if w := testkit.DoCookie(engine, http.MethodGet, "/api/v0/private", testkit.SessionCookie(display), nil); w.Code != http.StatusForbidden {
		t.Errorf("display cookie on a private route = %d, want 403", w.Code)
	}

	if w := testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/logout", display, nil); w.Code != http.StatusOK {
		t.Fatalf("display signs out = %d, want 200", w.Code)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusUnauthorized {
		t.Errorf("display after signing out = %d, want 401", w.Code)
	}
}

// Disabling the account that approved the screen signs the screen out, as it
// does every other session of that account.
func TestDisplaySignIn_DisabledAccountEndsIt(t *testing.T) {
	database := dbtest.NewDB(t)
	owner, _ := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	testkit.CreateUserWithAuthKey(t, database, "grandma", "grandma-password")
	login := postJSON(newPublicAuthEngine(t, database), "/api/v0/auth/login", map[string]string{
		"username": "grandma", "authKey": dbtest.AuthKey("grandma-password"),
	})
	if login.Code != http.StatusOK {
		t.Fatalf("login = %d: %s", login.Code, login.Body.String())
	}
	phone, _ := decodeBody(t, login)["token"].(string)

	engine := newDisplayEngine(t, database)
	display := signInScreen(t, engine, phone)
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusOK {
		t.Fatalf("display before disable = %d, want 200", w.Code)
	}
	if _, err := authutil.DisableUser(t.Context(), authutil.DisableUserParams{Database: database, ActorUserID: owner.ID, Username: "grandma"}); err != nil {
		t.Fatal(err)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusUnauthorized {
		t.Errorf("display after disable = %d, want 401", w.Code)
	}
}

// signInScreen runs the whole flow with phoneToken approving and returns the
// screen's display session.
func signInScreen(t *testing.T, engine *gin.Engine, phoneToken string) string {
	t.Helper()
	code, pollToken := startScreen(t, engine)
	if w := approve(engine, phoneToken, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d: %s", w.Code, w.Body.String())
	}
	w := claim(engine, pollToken)
	if w.Code != http.StatusOK {
		t.Fatalf("claim = %d: %s", w.Code, w.Body.String())
	}
	token, _ := decodeBody(t, w)["token"].(string)
	return token
}
