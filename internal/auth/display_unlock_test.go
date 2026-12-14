package auth_test

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/gin-gonic/gin"
)

// Unlocking a screen that is already signed in (#4722): a photo frame asks a
// phone before it leaves its album or signs out, so a passerby tapping the
// picture cannot take it off its slideshow.

// startUnlock asks for an unlock code as the screen holding screenToken.
func startUnlock(t *testing.T, engine *gin.Engine, screenToken string) (code, pollToken string) {
	t.Helper()
	w := testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/display-sign-in", screenToken, map[string]bool{"unlock": true})
	if w.Code != http.StatusCreated {
		t.Fatalf("start unlock = %d, want 201: %s", w.Code, w.Body.String())
	}
	body := decodeBody(t, w)
	code, _ = body["code"].(string)
	pollToken, _ = body["pollToken"].(string)
	return code, pollToken
}

func approveUnlock(engine *gin.Engine, phoneToken, code string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/display-sign-in/approve", phoneToken, map[string]any{"code": code, "unlock": true})
}

func claimUnlock(engine *gin.Engine, screenToken, pollToken string) *httptest.ResponseRecorder {
	return testkit.DoBearer(engine, http.MethodPost, "/api/v0/auth/display-sign-in/claim", screenToken, map[string]string{"pollToken": pollToken})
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
	w := testkit.DoCookie(engine, http.MethodPost, "/api/v0/auth/display-sign-in/claim", cookie, map[string]string{"pollToken": pollToken})
	if w.Code != http.StatusOK || decodeBody(t, w)["unlocked"] != true {
		t.Fatalf("claim with the cookie = %d %s, want 200 unlocked", w.Code, w.Body.String())
	}
}
