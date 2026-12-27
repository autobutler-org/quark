package auth_test

import (
	"context"
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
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
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/display-sign-in", nil)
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
	return testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/display-sign-in/claim", map[string]string{"pollToken": pollToken})
}

func approve(engine *gin.Engine, token, code string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/display-sign-in/approve", token, map[string]string{"code": code})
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
	w = testkit.DoBearer(engine, http.MethodGet, "/api/v1/auth/sessions", setup.SessionToken, nil)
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

	w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/trip/beach.JPG", display, nil)
	if w.Code != http.StatusOK || decodeBody(t, w)["display"] != true {
		t.Fatalf("display reads a photo = %d %s, want 200 as a display session", w.Code, w.Body.String())
	}
	// So does a track, to play the account's music (#5463).
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/music/song.FLAC", display, nil); w.Code != http.StatusOK {
		t.Errorf("display reads a track = %d, want 200", w.Code)
	}
	for _, path := range []string{"/notes/taxes.pdf", "/notes/archive.zip", "/.trash/song.mp3/song.mp3", "/drawing.svg", "/.trash/beach.jpg/beach.jpg", "/notes"} {
		if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath="+path, display, nil); w.Code != http.StatusForbidden {
			t.Errorf("display reads %s = %d, want 403", path, w.Code)
		}
	}
	// The owner's own session reads anything the route serves.
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/notes/taxes.pdf", setup.SessionToken, nil); w.Code != http.StatusOK {
		t.Errorf("owner reads a document = %d, want 200", w.Code)
	}

	code, _ := startScreen(t, engine)
	refused := []struct{ method, path string }{
		{http.MethodGet, "/api/v1/private"},
		{http.MethodGet, "/api/v1/auth/sessions"},
		{http.MethodDelete, "/api/v1/auth/sessions"},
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
	if w := testkit.DoCookie(engine, http.MethodGet, "/api/v1/private", testkit.SessionCookie(display), nil); w.Code != http.StatusForbidden {
		t.Errorf("display cookie on a private route = %d, want 403", w.Code)
	}

	if w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/logout", display, nil); w.Code != http.StatusOK {
		t.Fatalf("display signs out = %d, want 200", w.Code)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusUnauthorized {
		t.Errorf("display after signing out = %d, want 401", w.Code)
	}
}

// Disabling the account that approved the screen signs the screen out, as it
// does every other session of that account.
func TestDisplaySignIn_DisabledAccountEndsIt(t *testing.T) {
	database := dbtest.NewDB(t)
	owner, _ := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	testkit.CreateUserWithAuthKey(t, database, "grandma", "grandma-password")
	login := postJSON(newPublicAuthEngine(t, database), "/api/v1/auth/login", map[string]string{
		"username": "grandma", "authKey": dbtest.AuthKey("grandma-password"),
	})
	if login.Code != http.StatusOK {
		t.Fatalf("login = %d: %s", login.Code, login.Body.String())
	}
	phone, _ := decodeBody(t, login)["token"].(string)

	engine := newDisplayEngine(t, database)
	display := signInScreen(t, engine, phone)
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusOK {
		t.Fatalf("display before disable = %d, want 200", w.Code)
	}
	if _, err := authutil.DisableUser(t.Context(), authutil.DisableUserParams{Database: database, ActorUserID: owner.ID, Username: "grandma"}); err != nil {
		t.Fatal(err)
	}
	if w := testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/a.jpg", display, nil); w.Code != http.StatusUnauthorized {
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

// One screen, several people (#3438). The screen names the sign-ins it
// already holds when it collects a new one, and the Quark decides which it
// may keep.

// phoneOf creates an account named username and returns a full session of it,
// the phone that approves the screen.
func phoneOf(t *testing.T, database *db.DatabaseSqlc, username string) string {
	t.Helper()
	testkit.CreateUserWithAuthKey(t, database, username, username+"-password")
	login := postJSON(newPublicAuthEngine(t, database), "/api/v1/auth/login", map[string]string{
		"username": username, "authKey": dbtest.AuthKey(username + "-password"),
	})
	if login.Code != http.StatusOK {
		t.Fatalf("login %s = %d: %s", username, login.Code, login.Body.String())
	}
	token, _ := decodeBody(t, login)["token"].(string)
	return token
}

// addToScreen signs the screen holding keep in with phoneToken approving, and
// returns the claim's answer.
func addToScreen(t *testing.T, engine *gin.Engine, phoneToken string, keep ...string) map[string]any {
	t.Helper()
	code, pollToken := startScreen(t, engine)
	if w := approve(engine, phoneToken, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d: %s", w.Code, w.Body.String())
	}
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/display-sign-in/claim", map[string]any{"pollToken": pollToken, "keep": keep})
	if w.Code != http.StatusOK {
		t.Fatalf("claim = %d: %s", w.Code, w.Body.String())
	}
	return decodeBody(t, w)
}

func showsPhotos(engine *gin.Engine, token string) bool {
	return testkit.DoBearer(engine, http.MethodGet, "/api/v1/photo?filePath=/a.jpg", token, nil).Code == http.StatusOK
}

// Until an admin lets screens be shared, a screen holds one person: the next
// person to sign it in signs the first one out, and the claim says the screen
// is not shared. It also names whose sign-in it is.
func TestDisplaySignIn_NotSharedKeepsOnePerson(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)

	first := addToScreen(t, engine, phoneOf(t, database, "grandma"))
	grandma, _ := first["token"].(string)
	if first["name"] != "grandma" || first["userId"] == nil || first["shared"] != nil {
		t.Fatalf("first claim = %v, want grandma's name and id and no shared", first)
	}

	second := addToScreen(t, engine, phoneOf(t, database, "grandpa"), grandma)
	grandpa, _ := second["token"].(string)
	if second["name"] != "grandpa" || second["shared"] != nil {
		t.Fatalf("second claim = %v, want grandpa and no shared", second)
	}
	if showsPhotos(engine, grandma) {
		t.Error("grandma's sign-in still works after grandpa signed the screen in, want it ended")
	}
	if !showsPhotos(engine, grandpa) {
		t.Error("grandpa's sign-in does not work")
	}
}

// Shared, the screen keeps everyone who signed it in, and a person who signs
// it in again replaces only their own earlier sign-in.
func TestDisplaySignIn_SharedKeepsEveryone(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	if err := settingsutil.NewStore(database.Queries).SetSharedScreens(true); err != nil {
		t.Fatal(err)
	}
	engine := newDisplayEngine(t, database)
	grandmaPhone := phoneOf(t, database, "grandma")

	grandma, _ := addToScreen(t, engine, grandmaPhone)["token"].(string)
	second := addToScreen(t, engine, phoneOf(t, database, "grandpa"), grandma)
	grandpa, _ := second["token"].(string)
	if second["shared"] != true {
		t.Fatalf("claim on a shared screen = %v, want shared", second)
	}
	if !showsPhotos(engine, grandma) || !showsPhotos(engine, grandpa) {
		t.Fatal("a shared screen lost a sign-in when a second person joined")
	}

	again, _ := addToScreen(t, engine, grandmaPhone, grandma, grandpa)["token"].(string)
	if showsPhotos(engine, grandma) {
		t.Error("grandma's earlier sign-in still works after she signed in again, want it replaced")
	}
	if !showsPhotos(engine, again) || !showsPhotos(engine, grandpa) {
		t.Error("signing in again ended the wrong sign-in")
	}
}

// A claim ends display sessions only: a full session named in keep, such as a
// phone's, is left alone, so a claim cannot sign anyone out of the app.
func TestDisplaySignIn_KeepNeverEndsAFullSession(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)

	addToScreen(t, engine, phoneOf(t, database, "grandma"), setup.SessionToken)
	if !showsPhotos(engine, setup.SessionToken) {
		t.Error("the owner's own session was ended by a claim that named it")
	}
}

// More than 16 sign-ins in keep is refused before anything is ended.
func TestDisplaySignIn_KeepIsBounded(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	code, pollToken := startScreen(t, engine)
	if w := approve(engine, setup.SessionToken, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d", w.Code)
	}
	keep := make([]string, 17)
	for i := range keep {
		keep[i] = "display_x"
	}
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v1/auth/display-sign-in/claim", map[string]any{"pollToken": pollToken, "keep": keep})
	if w.Code != http.StatusBadRequest {
		t.Errorf("claim with 17 kept = %d, want 400", w.Code)
	}
}

// Unlocking a screen that is already signed in (#4722): a photo frame asks a
// phone before it leaves its album or signs out, so a passerby tapping the
// picture cannot take it off its slideshow.

// startUnlock asks for an unlock code as the screen holding screenToken.
func startUnlock(t *testing.T, engine *gin.Engine, screenToken string) (code, pollToken string) {
	t.Helper()
	w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/display-sign-in", screenToken, map[string]bool{"unlock": true})
	if w.Code != http.StatusCreated {
		t.Fatalf("start unlock = %d, want 201: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	code, _ = body["code"].(string)
	pollToken, _ = body["pollToken"].(string)
	return code, pollToken
}

func approveUnlock(engine *gin.Engine, phoneToken, code string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/display-sign-in/approve", phoneToken, map[string]any{"code": code, "unlock": true})
}

func claimUnlock(engine *gin.Engine, screenToken, pollToken string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/display-sign-in/claim", screenToken, map[string]string{"pollToken": pollToken})
}

// The phone of the account on the screen unlocks it. Collecting the unlock
// makes no session and signs nobody out.
func TestDisplayUnlock_OwnPhoneUnlocks(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	phone := phoneOf(t, database, "grandma")
	screen, _ := addToScreen(t, engine, phone)["token"].(string)

	code, pollToken := startUnlock(t, engine, screen)
	if w := claimUnlock(engine, screen, pollToken); w.Code != http.StatusAccepted {
		t.Fatalf("claim before approval = %d, want 202", w.Code)
	}
	if w := approveUnlock(engine, phone, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d, want 204: %s", w.Code, w.Body.String())
	}
	w := claimUnlock(engine, screen, pollToken)
	if w.Code != http.StatusOK {
		t.Fatalf("claim = %d, want 200: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	if body["unlocked"] != true || body["token"] != nil {
		t.Fatalf("claim answered %v, want unlocked and no token", body)
	}
	if !showsPhotos(engine, screen) {
		t.Error("the screen's sign-in ended on unlock")
	}
	if w := claimUnlock(engine, screen, pollToken); w.Code != http.StatusNotFound {
		t.Errorf("second claim = %d, want 404", w.Code)
	}
}

// A phone of another account cannot unlock someone else's frame, but an
// admin's can.
func TestDisplayUnlock_OnlyTheOwnerOrAnAdmin(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	screen, _ := addToScreen(t, engine, phoneOf(t, database, "grandma"))["token"].(string)
	guest := phoneOf(t, database, "guest")

	code, pollToken := startUnlock(t, engine, screen)
	if w := approveUnlock(engine, guest, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d, want 204", w.Code)
	}
	if w := claimUnlock(engine, screen, pollToken); w.Code != http.StatusForbidden {
		t.Fatalf("claim approved by another account = %d, want 403: %s", w.Code, w.Body.String())
	}

	code, pollToken = startUnlock(t, engine, screen)
	if w := approveUnlock(engine, setup.SessionToken, code); w.Code != http.StatusNoContent {
		t.Fatalf("admin approve = %d, want 204", w.Code)
	}
	if w := claimUnlock(engine, screen, pollToken); w.Code != http.StatusOK || decodeBody(t, w)["unlocked"] != true {
		t.Fatalf("claim approved by an admin = %d %s, want 200 unlocked", w.Code, w.Body.String())
	}
}

// A screen that claims with no session of its own can only be unlocked by an
// admin.
func TestDisplayUnlock_NoScreenSessionNeedsAnAdmin(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	phone := phoneOf(t, database, "grandma")

	code, pollToken := startUnlock(t, engine, "")
	if w := approveUnlock(engine, phone, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d, want 204", w.Code)
	}
	if w := claimUnlock(engine, "", pollToken); w.Code != http.StatusForbidden {
		t.Fatalf("claim with no session = %d, want 403", w.Code)
	}
}

// A code approves only as what the screen asked for, so a phone told it is
// unlocking a screen can never sign one in, and the other way round.
func TestDisplayUnlock_KindMustMatch(t *testing.T) {
	database := dbtest.NewDB(t)
	_, setup := testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)

	signInCode, _ := startScreen(t, engine)
	if w := approveUnlock(engine, setup.SessionToken, signInCode); w.Code != http.StatusNotFound {
		t.Fatalf("approve a sign-in code as an unlock = %d, want 404", w.Code)
	}
	unlockCode, _ := startUnlock(t, engine, "")
	if w := approve(engine, setup.SessionToken, unlockCode); w.Code != http.StatusNotFound {
		t.Fatalf("approve an unlock code as a sign-in = %d, want 404", w.Code)
	}
	// Both are still waiting for the right approval.
	if w := approve(engine, setup.SessionToken, signInCode); w.Code != http.StatusNoContent {
		t.Fatalf("approve the sign-in code = %d, want 204", w.Code)
	}
	if w := approveUnlock(engine, setup.SessionToken, unlockCode); w.Code != http.StatusNoContent {
		t.Fatalf("approve the unlock code = %d, want 204", w.Code)
	}
}

// A screen signed in with a typed password holds a cookie, not a Bearer token,
// and claims its unlock with that.
func TestDisplayUnlock_TypedSignInClaimsWithItsCookie(t *testing.T) {
	database := dbtest.NewDB(t)
	testkit.CreateAdmin(t, database, "owner", "owner-password", nil)
	engine := newDisplayEngine(t, database)
	phone := phoneOf(t, database, "grandma")

	code, pollToken := startUnlock(t, engine, "")
	if w := approveUnlock(engine, phone, code); w.Code != http.StatusNoContent {
		t.Fatalf("approve = %d, want 204", w.Code)
	}
	cookie := &http.Cookie{Name: "session", Value: phone}
	w := testkit.DoCookie(engine, http.MethodPost, "/api/v1/auth/display-sign-in/claim", cookie, map[string]string{"pollToken": pollToken})
	if w.Code != http.StatusOK || decodeBody(t, w)["unlocked"] != true {
		t.Fatalf("claim with the cookie = %d %s, want 200 unlocked", w.Code, w.Body.String())
	}
}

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
