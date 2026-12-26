package calendar

// cspell:ignore VCALENDAR VEVENT DTSTART DTEND CALNAME webcal

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// secretURL is a private calendar's address: its token must never reach an
// error, a stored failure, or another account.
const secretURL = "https://calendar.example.com/private-s3cr3tt0ken/basic.ics"

// fakeAnswer is one response the fake fetcher gives.
type fakeAnswer struct {
	status int
	body   string
	etag   string
	err    error
}

// fakeFetcher answers each Open with the next answer, repeating the last.
type fakeFetcher struct {
	mu       sync.Mutex
	answers  []fakeAnswer
	requests []feeds.ConditionalRequest
}

func (f *fakeFetcher) set(answers ...fakeAnswer) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.answers = answers
}

func (f *fakeFetcher) Open(_ context.Context, req feeds.ConditionalRequest) (feeds.ConditionalResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.requests = append(f.requests, req)
	a := f.answers[0]
	if len(f.answers) > 1 {
		f.answers = f.answers[1:]
	}
	switch {
	case a.err != nil:
		return feeds.ConditionalResponse{}, a.err
	case a.status == http.StatusNotModified:
		return feeds.ConditionalResponse{StatusCode: a.status, NotModified: true}, nil
	case a.status != 0 && a.status != http.StatusOK:
		return feeds.ConditionalResponse{StatusCode: a.status}, errors.New("server returned HTTP " + fmt.Sprint(a.status) + " for " + req.URL.String())
	}
	return feeds.ConditionalResponse{
		StatusCode: http.StatusOK,
		ETag:       a.etag,
		Body:       io.NopCloser(strings.NewReader(a.body)),
	}, nil
}

func (f *fakeFetcher) calls() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.requests)
}

// publicLookup resolves every name to a public address; privateLookup to the LAN.
func publicLookup(context.Context, string) ([]net.IP, error) {
	return []net.IP{net.ParseIP("93.184.216.34")}, nil
}

func privateLookup(context.Context, string) ([]net.IP, error) {
	return []net.IP{net.ParseIP("192.168.1.10")}, nil
}

// clock is a settable now.
type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

type followHarness struct {
	engine   *gin.Engine
	database *db.DatabaseSqlc
	fetcher  *fakeFetcher
	follower *Follower
	clock    *clock
	member   db.User
	events   <-chan eventbus.Event
}

func newFollowHarness(t *testing.T, lookup feeds.IPLookup) *followHarness {
	t.Helper()
	bus, events := testkit.NewEventBus(t)
	database := dbtest.NewDB(t)
	member := testkit.CreateUser(t, database, "member")
	fetcher := &fakeFetcher{}
	clk := &clock{t: time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)}
	follower := NewFollower(FollowerConfig{Database: database, EventBus: bus, Fetcher: fetcher, Lookup: lookup, Now: clk.now})
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: member.ID}),
		testkit.WithSession("", "tok"),
		testkit.WithRouter(NewRouter(Deps{Database: database, EventBus: bus, Follower: follower})),
	)
	return &followHarness{engine: engine, database: database, fetcher: fetcher, follower: follower, clock: clk, member: member, events: events}
}

// icsOf wraps VEVENT bodies in a calendar.
func icsOf(header string, events ...string) string {
	var b strings.Builder
	b.WriteString("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-WR-CALNAME:Fixtures\r\n" + header)
	for _, e := range events {
		b.WriteString("BEGIN:VEVENT\r\n" + e + "END:VEVENT\r\n")
	}
	b.WriteString("END:VCALENDAR\r\n")
	return b.String()
}

func vevent(uid, title, start, end string) string {
	return "UID:" + uid + "\r\nSUMMARY:" + title + "\r\nDTSTART:" + start + "\r\nDTEND:" + end + "\r\n" +
		"BEGIN:VALARM\r\nTRIGGER:-PT15M\r\nACTION:DISPLAY\r\nEND:VALARM\r\n"
}

var (
	homeGame = vevent("game-1@club", "Home game", "20261205T150000Z", "20261205T170000Z")
	awayGame = vevent("game-2@club", "Away game", "20261212T150000Z", "20261212T170000Z")
	cupGame  = vevent("game-3@club", "Cup game", "20261219T150000Z", "20261219T170000Z")
)

func (h *followHarness) follow(t *testing.T, body string) FollowedCalendarJSON {
	t.Helper()
	w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", body)
	if w.Code != http.StatusCreated {
		t.Fatalf("follow = %d %s, want 201", w.Code, w.Body.String())
	}
	return decode[FollowedCalendarJSON](t, w)
}

func (h *followHarness) listDecember(t *testing.T) []EventJSON {
	t.Helper()
	w := do(h.engine, http.MethodGet, "/api/v1/calendar/events?from=2026-12-01T00:00:00Z&to=2027-01-01T00:00:00Z", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list = %d %s", w.Code, w.Body.String())
	}
	return decode[EventListJSON](t, w).Events
}

func (h *followHarness) row(t *testing.T, id int64) db.Calendar {
	t.Helper()
	row, err := h.database.Queries.GetFollowedCalendar(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	return row.Calendar
}

func titles(events []EventJSON) map[string]EventJSON {
	out := map[string]EventJSON{}
	for _, e := range events {
		out[e.Title] = e
	}
	return out
}

func TestFollowStoresReadOnlyEvents(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame, awayGame), etag: `"v1"`})

	followed := h.follow(t, `{"url":"`+strings.Replace(secretURL, "https://", "webcal://", 1)+`","colorIndex":3}`)
	if followed.Name != "Fixtures" || followed.ColorIndex != 3 || !followed.Mine || followed.AddedBy != "member" {
		t.Errorf("followed = %+v, want the calendar's own name, the color, and the caller as adder", followed)
	}
	if followed.URL != secretURL {
		t.Errorf("url = %q, want webcal read as https", followed.URL)
	}
	if got := h.fetcher.requests[0].URL.Scheme; got != "https" {
		t.Errorf("fetched scheme = %q, want https", got)
	}
	if !heard(h.events, 0) {
		t.Error("follow published no calendar change")
	}

	events := h.listDecember(t)
	if len(events) != 2 {
		t.Fatalf("listed %d events, want the 2 followed ones", len(events))
	}
	for _, e := range events {
		if !e.ReadOnly || e.CalendarID != followed.ID || !colorIs(e.ColorIndex, 3) || e.ReminderMinutes != nil {
			t.Errorf("event = %+v, want read-only on the followed calendar in its color, with no reminder", e)
		}
	}

	id := events[0].ID
	for _, req := range []struct{ method, path, body string }{
		{http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d", id), vet},
		{http.MethodPut, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=all", id), vet},
		{http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d", id), ""},
		{http.MethodDelete, fmt.Sprintf("/api/v1/calendar/events/%d/occurrence?scope=all", id), ""},
		{http.MethodPost, fmt.Sprintf("/api/v1/calendar/events/%d/move", id),
			`{"scope":"all","occurrenceStart":"2026-12-05T15:00:00Z","start":"2026-12-06T15:00:00Z","end":"2026-12-06T17:00:00Z"}`},
	} {
		if w := do(h.engine, req.method, req.path, req.body); w.Code != http.StatusForbidden {
			t.Errorf("%s %s = %d %s, want 403", req.method, req.path, w.Code, w.Body.String())
		}
	}

	w := do(h.engine, http.MethodGet, "/api/v1/calendar/ical", "")
	if w.Code != http.StatusOK || strings.Contains(w.Body.String(), "Home game") {
		t.Errorf("export = %d, want 200 without the followed calendar's events", w.Code)
	}

	w = do(h.engine, http.MethodGet, "/api/v1/calendar/followed", "")
	list := decode[FollowedListJSON](t, w)
	if len(list.Calendars) != 1 || list.Calendars[0].URL != secretURL || list.Calendars[0].LastFetchedAt == nil {
		t.Errorf("list = %+v, want the calendar with its address for its adder", list)
	}
}

func TestFollowedAddressHiddenFromHousemates(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	other := testkit.CreateUser(t, h.database, "housemate")
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
	if _, err := h.follower.Follow(context.Background(), other.ID, "Club", secretURL, 0); err != nil {
		t.Fatal(err)
	}
	w := do(h.engine, http.MethodGet, "/api/v1/calendar/followed", "")
	if strings.Contains(w.Body.String(), "s3cr3t") {
		t.Errorf("list = %s, want no address for an account that did not add it", w.Body.String())
	}
	if len(h.listDecember(t)) != 1 {
		t.Error("the household does not see a housemate's followed calendar")
	}
}

func TestRefreshAddsUpdatesAndRemoves(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame, awayGame), etag: `"v1"`})
	followed := h.follow(t, `{"name":"Club","url":"`+secretURL+`"}`)
	before := titles(h.listDecember(t))

	moved := vevent("game-1@club", "Home game (moved)", "20261206T150000Z", "20261206T170000Z")
	h.fetcher.set(fakeAnswer{body: icsOf("", moved, cupGame), etag: `"v2"`})
	h.clock.t = h.clock.t.Add(7 * time.Hour)
	<-h.events // the follow's own change
	changed, err := h.follower.Refresh(context.Background(), h.row(t, followed.ID))
	if err != nil || !changed {
		t.Fatalf("refresh = %v, %v; want a change", changed, err)
	}
	if !heard(h.events, 0) {
		t.Error("a refresh that changed events published no calendar change")
	}
	if got := h.fetcher.requests[1].ETag; got != `"v1"` {
		t.Errorf("refresh sent If-None-Match %q, want the first read's ETag", got)
	}

	after := titles(h.listDecember(t))
	if len(after) != 2 {
		t.Fatalf("events = %v, want the moved home game and the cup game", after)
	}
	if got, ok := after["Home game (moved)"]; !ok || got.ID != before["Home game"].ID || got.Start != "2026-12-06T15:00:00Z" {
		t.Errorf("moved = %+v, want the same event updated in place", got)
	}
	if _, ok := after["Away game"]; ok {
		t.Error("the dropped away game is still there")
	}
	if _, ok := after["Cup game"]; !ok {
		t.Error("the new cup game was not added")
	}
}

func TestRefreshUnchangedCostsNothing(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	body := icsOf("", homeGame)
	h.fetcher.set(fakeAnswer{body: body, etag: `"v1"`})
	followed := h.follow(t, `{"url":"`+secretURL+`"}`)
	<-h.events

	h.fetcher.set(fakeAnswer{status: http.StatusNotModified})
	changed, err := h.follower.Refresh(context.Background(), h.row(t, followed.ID))
	if err != nil || changed {
		t.Fatalf("304 refresh = %v, %v; want no change", changed, err)
	}
	if got := h.row(t, followed.ID).Etag; got != `"v1"` {
		t.Errorf("etag after 304 = %q, want the kept one", got)
	}

	h.fetcher.set(fakeAnswer{body: body, etag: `"v1"`})
	changed, err = h.follower.Refresh(context.Background(), h.row(t, followed.ID))
	if err != nil || changed {
		t.Fatalf("identical refresh = %v, %v; want no change", changed, err)
	}
	if heard(h.events, 0) {
		t.Error("an unchanged calendar published a change")
	}
	if len(h.listDecember(t)) != 1 {
		t.Error("an unchanged refresh changed the events")
	}
}

func TestRefreshTooLargeKeepsLastGoodEvents(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
	followed := h.follow(t, `{"url":"`+secretURL+`"}`)

	huge := icsOf(strings.Repeat("X-FILLER:"+strings.Repeat("x", 1000)+"\r\n", maxICalBytes/1000+10), homeGame)
	h.fetcher.set(fakeAnswer{body: huge})
	if _, err := h.follower.Refresh(context.Background(), h.row(t, followed.ID)); !errors.Is(err, ErrCalendarTooLarge) {
		t.Fatalf("refresh = %v, want ErrCalendarTooLarge", err)
	}
	row := h.row(t, followed.ID)
	if row.LastError != ErrCalendarTooLarge.Error() || row.ConsecutiveFailures != 1 {
		t.Errorf("row = %+v, want the failure recorded", row)
	}
	if !row.NextFetchAt.Valid || !row.NextFetchAt.Time.Equal(h.clock.t.Add(followedRetryBase)) {
		t.Errorf("next fetch = %v, want a retry after %v", row.NextFetchAt, followedRetryBase)
	}
	if len(h.listDecember(t)) != 1 {
		t.Error("a calendar over the cap lost its last good events")
	}

	h.fetcher.set(fakeAnswer{body: huge})
	w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"https://other.example.com/big.ics"}`)
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "8 MiB") {
		t.Errorf("follow of a calendar over the cap = %d %s, want 400 naming the cap", w.Code, w.Body.String())
	}
}

func TestFollowRefusesAddresses(t *testing.T) {
	for name, tc := range map[string]struct {
		lookup feeds.IPLookup
		url    string
	}{
		"loopback":    {publicLookup, "http://127.0.0.1/cal.ics"},
		"link-local":  {publicLookup, "http://169.254.169.254/latest/meta-data"},
		"private DNS": {privateLookup, secretURL},
		"file scheme": {publicLookup, "file:///etc/passwd"},
		"ftp scheme":  {publicLookup, "ftp://example.com/cal.ics"},
	} {
		t.Run(name, func(t *testing.T) {
			h := newFollowHarness(t, tc.lookup)
			h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
			w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"`+tc.url+`"}`)
			if w.Code != http.StatusBadRequest {
				t.Errorf("follow = %d %s, want 400", w.Code, w.Body.String())
			}
			if strings.Contains(w.Body.String(), "s3cr3t") {
				t.Errorf("error %s repeats the address", w.Body.String())
			}
			if h.fetcher.calls() != 0 {
				t.Error("a refused address was fetched")
			}
		})
	}
}

func TestFollowRefusesWhatIsNotACalendar(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: "<!doctype html><html><body>Sign in</body></html>"})
	w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"`+secretURL+`"}`)
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "not a calendar") {
		t.Errorf("follow of a web page = %d %s, want 400 saying it is not a calendar", w.Code, w.Body.String())
	}
	h.fetcher.set(fakeAnswer{status: http.StatusNotFound})
	w = do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"`+secretURL+`"}`)
	if w.Code != http.StatusBadRequest || strings.Contains(w.Body.String(), "s3cr3t") || !strings.Contains(w.Body.String(), "404") {
		t.Errorf("follow of a missing calendar = %d %s, want 400 naming the status and not the address", w.Code, w.Body.String())
	}
	var count int
	if err := h.database.Db.QueryRow("SELECT COUNT(*) FROM calendars WHERE url <> ''").Scan(&count); err != nil || count != 0 {
		t.Errorf("stored %d followed calendars (%v), want none", count, err)
	}
}

func TestFailedRefreshNeverStoresTheAddress(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
	followed := h.follow(t, `{"url":"`+secretURL+`"}`)
	h.fetcher.set(fakeAnswer{err: errors.New("dial tcp: Get " + secretURL + ": connection refused")})
	_, err := h.follower.Refresh(context.Background(), h.row(t, followed.ID))
	if err == nil || strings.Contains(err.Error(), "s3cr3t") {
		t.Errorf("refresh error = %v, want one without the address", err)
	}
	if got := h.row(t, followed.ID).LastError; got == "" || strings.Contains(got, "s3cr3t") {
		t.Errorf("stored error = %q, want one without the address", got)
	}
}

func TestFollowLimitAndDuplicates(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
	h.follow(t, `{"url":"`+secretURL+`"}`)
	if w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"`+secretURL+`"}`); w.Code != http.StatusConflict {
		t.Errorf("second follow of one address = %d %s, want 409", w.Code, w.Body.String())
	}
	for i := 1; i < MaxFollowedCalendars; i++ {
		if _, err := h.database.Queries.CreateFollowedCalendar(context.Background(), db.CreateFollowedCalendarParams{
			Name: "c", Url: fmt.Sprintf("https://example.com/%d.ics", i), AddedBy: sql.NullInt64{Int64: h.member.ID, Valid: true},
		}); err != nil {
			t.Fatal(err)
		}
	}
	w := do(h.engine, http.MethodPost, "/api/v1/calendar/followed", `{"url":"https://example.com/one-more.ics"}`)
	if w.Code != http.StatusConflict || !strings.Contains(w.Body.String(), "at most 20") {
		t.Errorf("follow past the limit = %d %s, want 409", w.Code, w.Body.String())
	}
}

func TestRenameRecolorAndUnfollow(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("", homeGame)})
	followed := h.follow(t, `{"url":"`+secretURL+`"}`)
	path := fmt.Sprintf("/api/v1/calendar/followed/%d", followed.ID)

	w := do(h.engine, http.MethodPatch, path, `{"colorIndex":5}`)
	if got := decode[FollowedCalendarJSON](t, w); w.Code != http.StatusOK || got.ColorIndex != 5 || got.Name != "Fixtures" {
		t.Errorf("recolor = %d %+v, want color 5 and the name kept", w.Code, got)
	}
	if events := h.listDecember(t); !colorIs(events[0].ColorIndex, 5) {
		t.Errorf("event color = %v, want the recolored calendar's", events[0].ColorIndex)
	}
	w = do(h.engine, http.MethodPatch, path, `{"name":"Club"}`)
	if got := decode[FollowedCalendarJSON](t, w); got.Name != "Club" || got.ColorIndex != 5 {
		t.Errorf("rename = %+v", got)
	}
	if w := do(h.engine, http.MethodPatch, path, `{"colorIndex":9}`); w.Code != http.StatusBadRequest {
		t.Errorf("color 9 = %d, want 400", w.Code)
	}
	if w := do(h.engine, http.MethodDelete, path, ""); w.Code != http.StatusNoContent {
		t.Fatalf("unfollow = %d %s", w.Code, w.Body.String())
	}
	if events := h.listDecember(t); len(events) != 0 {
		t.Errorf("events after unfollow = %d, want none", len(events))
	}
	if w := do(h.engine, http.MethodDelete, path, ""); w.Code != http.StatusNotFound {
		t.Errorf("second unfollow = %d, want 404", w.Code)
	}
}

func TestSyncDueReadsOnTheCalendarsSchedule(t *testing.T) {
	h := newFollowHarness(t, publicLookup)
	h.fetcher.set(fakeAnswer{body: icsOf("REFRESH-INTERVAL;VALUE=DURATION:PT10M\r\n", homeGame)})
	followed := h.follow(t, `{"url":"`+secretURL+`"}`)
	row := h.row(t, followed.ID)
	if got := row.NextFetchAt.Time.Sub(row.LastFetchedAt.Time); got != MinFollowedRefresh {
		t.Errorf("interval for PT10M = %v, want it held to %v", got, MinFollowedRefresh)
	}

	summary, err := h.follower.SyncDue(context.Background())
	if err != nil || summary.Read != 0 {
		t.Errorf("sync before due = %+v, %v; want nothing read", summary, err)
	}
	h.clock.t = h.clock.t.Add(MinFollowedRefresh)
	h.fetcher.set(fakeAnswer{status: http.StatusNotModified})
	summary, err = h.follower.SyncDue(context.Background())
	if err != nil || summary.Read != 1 || summary.Changed != 0 {
		t.Errorf("sync when due = %+v, %v; want one unchanged read", summary, err)
	}
	row = h.row(t, followed.ID)
	if got := row.NextFetchAt.Time.Sub(row.LastFetchedAt.Time); got != MinFollowedRefresh {
		t.Errorf("interval after 304 = %v, want the kept %v", got, MinFollowedRefresh)
	}
}

func TestRefreshInterval(t *testing.T) {
	for asked, want := range map[time.Duration]time.Duration{
		0:                DefaultFollowedRefresh,
		10 * time.Minute: MinFollowedRefresh,
		3 * time.Hour:    3 * time.Hour,
		72 * time.Hour:   MaxFollowedRefresh,
	} {
		if got := refreshInterval(asked); got != want {
			t.Errorf("refreshInterval(%v) = %v, want %v", asked, got, want)
		}
	}
	if got := retryDelay(30); got != MaxFollowedRefresh {
		t.Errorf("retryDelay(30) = %v, want the cap", got)
	}
}
