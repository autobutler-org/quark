package calendar

import (
	"context"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

// linkHarness is the calendar router behind the production auth middleware,
// with ann signed in and one event on the calendar.
type linkHarness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	ann      db.User
	session  string
}

func newLinkHarness(t *testing.T, limiter *ratelimitutil.Limiter) linkHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	ann, setup := testkit.CreateAdmin(t, database, "ann", "ann-password", nil)
	testkit.CreateUser(t, database, "bob")
	day := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	if _, err := CreateEvent(context.Background(), CreateEventParams{
		Queries:   database.Queries,
		Input:     EventInput{Title: "Dentist", Start: day, End: day.Add(time.Hour), Repeat: "none"},
		CreatedBy: ann.ID,
	}); err != nil {
		t.Fatal(err)
	}
	engine := testkit.NewAuthEngine(t, middleware.Config{Database: database, AuthRateLimiter: limiter},
		NewRouter(Deps{Database: database}))
	return linkHarness{engine: engine, database: database, ann: ann, session: setup.SessionToken}
}

// makeLink asks for a new link with ann's session and returns its key.
func (h linkHarness) makeLink(t *testing.T) (CalendarLinkJSON, string) {
	t.Helper()
	w := testkit.DoBearer(h.engine, http.MethodPost, "/api/v1/calendar/ical/link", h.session, nil)
	if w.Code != http.StatusCreated {
		t.Fatalf("make link = %d %s, want 201", w.Code, w.Body.String())
	}
	link := decode[CalendarLinkJSON](t, w)
	parsed, err := url.Parse(link.URL)
	if err != nil {
		t.Fatal(err)
	}
	if parsed.Path != "/api/v1/calendar/ical" || len(parsed.Query()) != 1 {
		t.Fatalf("link = %q, want the feed with only calendarKey", link.URL)
	}
	return link, parsed.Query().Get("calendarKey")
}

// feed reads the calendar with key and nothing else.
func (h linkHarness) feed(key string) (int, string) {
	w := testkit.DoGet(h.engine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(key))
	return w.Code, w.Body.String()
}

func (h linkHarness) status(t *testing.T) CalendarLinkJSON {
	t.Helper()
	w := testkit.DoBearer(h.engine, http.MethodGet, "/api/v1/calendar/ical/link", h.session, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("link status = %d %s, want 200", w.Code, w.Body.String())
	}
	return decode[CalendarLinkJSON](t, w)
}

func TestCalendarLinkKeyReadsTheFeed(t *testing.T) {
	h := newLinkHarness(t, nil)
	if got := h.status(t); got != (CalendarLinkJSON{}) {
		t.Fatalf("status before any link = %+v, want off and unchanged", got)
	}

	link, key := h.makeLink(t)
	if !link.Enabled || link.CreatedAt == "" || link.LastUsedAt != "" || link.Changed {
		t.Errorf("made link = %+v, want on, never read", link)
	}
	if len(key) < 50 {
		t.Errorf("key %q is short; want a long random secret", key)
	}
	var stored []byte
	if err := h.database.Db.QueryRow("SELECT secret_hash FROM calendar_link_keys WHERE user_id = $1", h.ann.ID).Scan(&stored); err != nil {
		t.Fatal(err)
	}
	if _, secret, _ := strings.Cut(key, "."); len(stored) != 32 || strings.Contains(string(stored), secret) {
		t.Errorf("stored %x, want a 32-byte hash and never the secret", stored)
	}

	code, body := h.feed(key)
	if code != http.StatusOK || !strings.Contains(body, "SUMMARY:Dentist") {
		t.Fatalf("feed with key = %d %s, want 200 with the calendar", code, body)
	}
	if got := h.status(t); got.URL != "" || got.LastUsedAt == "" {
		t.Errorf("status after a read = %+v, want a last read time and no link", got)
	}
}

func TestCalendarLinkKeyOpensNothingElse(t *testing.T) {
	h := newLinkHarness(t, nil)
	_, key := h.makeLink(t)
	for _, r := range []struct{ method, path string }{
		{http.MethodGet, "/api/v1/calendar/events?from=2026-12-14T00:00:00Z&to=2026-12-15T00:00:00Z"},
		{http.MethodGet, "/api/v1/calendar/events/1"},
		{http.MethodPost, "/api/v1/calendar/events"},
		{http.MethodDelete, "/api/v1/calendar/events/1"},
		{http.MethodPost, "/api/v1/calendar/ical"},
		{http.MethodGet, "/api/v1/calendar/ical/link"},
		{http.MethodPost, "/api/v1/calendar/ical/link"},
		{http.MethodDelete, "/api/v1/calendar/ical/link"},
	} {
		path := r.path + "?calendarKey=" + url.QueryEscape(key)
		if strings.Contains(r.path, "?") {
			path = r.path + "&calendarKey=" + url.QueryEscape(key)
		}
		if w := testkit.DoRequest(h.engine, r.method, path, nil, ""); w.Code != http.StatusUnauthorized {
			t.Errorf("%s %s with the key = %d, want 401", r.method, r.path, w.Code)
		}
	}
	// The key is still good: refusing it elsewhere did not spend it.
	if code, _ := h.feed(key); code != http.StatusOK {
		t.Errorf("feed after refusals = %d, want 200", code)
	}
}

func TestCalendarFeedRefusesASessionInTheURL(t *testing.T) {
	h := newLinkHarness(t, nil)
	w := testkit.DoGet(h.engine, "/api/v1/calendar/ical?token="+h.session)
	if w.Code != http.StatusUnauthorized {
		t.Errorf("feed with ?token= = %d, want 401", w.Code)
	}
	// The app's own download sends the session as a header, which still works.
	if w := testkit.DoBearer(h.engine, http.MethodGet, "/api/v1/calendar/ical", h.session, nil); w.Code != http.StatusOK {
		t.Errorf("feed with a bearer session = %d, want 200", w.Code)
	}
}

func TestCalendarLinkOutlivesSessions(t *testing.T) {
	h := newLinkHarness(t, nil)
	_, key := h.makeLink(t)
	ctx := context.Background()
	if err := authutil.Logout(ctx, h.database.Queries, h.session); err != nil {
		t.Fatal(err)
	}
	// A password change ends every session the account holds.
	if err := h.database.Queries.DeleteUserSessions(ctx, h.ann.ID); err != nil {
		t.Fatal(err)
	}
	if code, _ := h.feed(key); code != http.StatusOK {
		t.Errorf("feed after sign-out = %d, want 200", code)
	}
	// A restart is a new middleware over the same database.
	restarted := testkit.NewAuthEngine(t, middleware.Config{Database: h.database}, NewRouter(Deps{Database: h.database}))
	if w := testkit.DoGet(restarted, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(key)); w.Code != http.StatusOK {
		t.Errorf("feed after a restart = %d, want 200", w.Code)
	}
}

func TestCalendarLinkStopsWithTheAccount(t *testing.T) {
	h := newLinkHarness(t, nil)
	ctx := context.Background()
	bob, err := h.database.Queries.GetUserByUsername(ctx, "bob")
	if err != nil {
		t.Fatal(err)
	}
	bobKey, err := authutil.NewCalendarLinkKey(ctx, h.database.Queries, bob.ID)
	if err != nil {
		t.Fatal(err)
	}
	if code, _ := h.feed(bobKey); code != http.StatusOK {
		t.Fatalf("bob's feed = %d, want 200", code)
	}
	if _, err := authutil.DisableUser(ctx, authutil.DisableUserParams{Database: h.database, Username: "bob", ActorUserID: h.ann.ID}); err != nil {
		t.Fatal(err)
	}
	if code, _ := h.feed(bobKey); code != http.StatusUnauthorized {
		t.Errorf("disabled account's feed = %d, want 401", code)
	}
	if _, err := authutil.DeleteUser(ctx, authutil.DeleteUserParams{Database: h.database, Username: "bob", ActorUserID: h.ann.ID}); err != nil {
		t.Fatal(err)
	}
	if code, _ := h.feed(bobKey); code != http.StatusUnauthorized {
		t.Errorf("deleted account's feed = %d, want 401", code)
	}
	var rows int
	if err := h.database.Db.QueryRow("SELECT COUNT(*) FROM calendar_link_keys WHERE user_id = $1", bob.ID).Scan(&rows); err != nil || rows != 0 {
		t.Errorf("deleted account left %d key rows (%v), want none", rows, err)
	}
}

func TestCalendarLinkReplaceAndTurnOff(t *testing.T) {
	h := newLinkHarness(t, nil)
	_, old := h.makeLink(t)
	_, current := h.makeLink(t)
	if old == current {
		t.Fatal("a new link reused the old key")
	}
	none := testkit.DoGet(h.engine, "/api/v1/calendar/ical")
	selector, _, _ := strings.Cut(current, ".")
	for name, key := range map[string]string{
		"the replaced key":    old,
		"a wrong secret":      selector + ".not-the-secret",
		"an unknown selector": "nobody." + strings.Repeat("A", 43),
		"no separator":        "garbage",
	} {
		w := testkit.DoGet(h.engine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(key))
		if w.Code != none.Code || w.Body.String() != none.Body.String() {
			t.Errorf("%s = %d %s, want the no-key answer %d %s", name, w.Code, w.Body.String(), none.Code, none.Body.String())
		}
	}
	if code, _ := h.feed(current); code != http.StatusOK {
		t.Fatalf("current key = %d, want 200", code)
	}

	for range 2 { // turning off a link that is off is fine too
		if w := testkit.DoBearer(h.engine, http.MethodDelete, "/api/v1/calendar/ical/link", h.session, nil); w.Code != http.StatusNoContent {
			t.Fatalf("turn off = %d %s, want 204", w.Code, w.Body.String())
		}
	}
	w := testkit.DoGet(h.engine, "/api/v1/calendar/ical?calendarKey="+url.QueryEscape(current))
	if w.Code != none.Code || w.Body.String() != none.Body.String() {
		t.Errorf("turned-off key = %d %s, want the no-key answer", w.Code, w.Body.String())
	}
	if got := h.status(t); got != (CalendarLinkJSON{}) {
		t.Errorf("status after turning off = %+v, want off", got)
	}
}

// An account from before calendar link keys may have handed out the old
// session link; the migration marks it so Sync can say the link changed.
func TestCalendarLinkChangedUntilANewOneIsMade(t *testing.T) {
	h := newLinkHarness(t, nil)
	if _, err := h.database.Db.Exec("INSERT INTO calendar_link_keys (user_id) VALUES ($1)", h.ann.ID); err != nil {
		t.Fatal(err)
	}
	if got := h.status(t); got != (CalendarLinkJSON{Changed: true}) {
		t.Errorf("status of an old account = %+v, want off and changed", got)
	}
	h.makeLink(t)
	if got := h.status(t); !got.Enabled || got.Changed {
		t.Errorf("status after a new link = %+v, want on and not changed", got)
	}
}

func TestCalendarLinkKeyIsRateLimited(t *testing.T) {
	h := newLinkHarness(t, ratelimitutil.NewWithRate(0, 2))
	_, key := h.makeLink(t)
	for i, want := range []int{http.StatusOK, http.StatusUnauthorized, http.StatusTooManyRequests, http.StatusTooManyRequests} {
		k := key
		if i == 1 {
			k = "guess.guess"
		}
		if code, _ := h.feed(k); code != want {
			t.Errorf("request %d = %d, want %d", i, code, want)
		}
	}
	// A request without a key spends nothing.
	if w := testkit.DoBearer(h.engine, http.MethodGet, "/api/v1/calendar/ical", h.session, nil); w.Code != http.StatusOK {
		t.Errorf("bearer feed = %d, want 200", w.Code)
	}
}
