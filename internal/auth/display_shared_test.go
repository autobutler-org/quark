package auth_test

import (
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// One screen, several people (#3438). The screen names the sign-ins it
// already holds when it collects a new one, and the Quark decides which it
// may keep.

// phoneOf creates an account named username and returns a full session of it,
// the phone that approves the screen.
func phoneOf(t *testing.T, database *db.DatabaseSqlc, username string) string {
	t.Helper()
	testkit.CreateUserWithAuthKey(t, database, username, username+"-password")
	login := postJSON(newPublicAuthEngine(t, database), "/api/v0/auth/login", map[string]string{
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
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v0/auth/display-sign-in/claim", map[string]any{"pollToken": pollToken, "keep": keep})
	if w.Code != http.StatusOK {
		t.Fatalf("claim = %d: %s", w.Code, w.Body.String())
	}
	return decodeBody(t, w)
}

func showsPhotos(engine *gin.Engine, token string) bool {
	return testkit.DoBearer(engine, http.MethodGet, "/api/v0/photo?filePath=/a.jpg", token, nil).Code == http.StatusOK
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
	w := testkit.DoJSON(engine, http.MethodPost, "/api/v0/auth/display-sign-in/claim", map[string]any{"pollToken": pollToken, "keep": keep})
	if w.Code != http.StatusBadRequest {
		t.Errorf("claim with 17 kept = %d, want 400", w.Code)
	}
}
