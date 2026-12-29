package system_test

import (
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/gin-gonic/gin"
)

func newEventsServer(t *testing.T, bus *eventbus.Bus) *httptest.Server {
	t.Helper()
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{EventBus: bus})),
	)
	return testkit.NewServer(t, engine)
}

func wsURL(srv *httptest.Server, path string) string {
	return "ws" + strings.TrimPrefix(srv.URL, "http") + path
}

// TestStreamEvents_ReceivesPublishedEvent verifies that an event published to
// the bus is delivered to a connected WebSocket client.
func TestStreamEvents_ReceivesPublishedEvent(t *testing.T) {
	bus := eventbus.New()
	srv := newEventsServer(t, bus)

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()

	conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events"), &websocket.DialOptions{})
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	defer conn.CloseNow()

	// Publish a test event.
	go bus.Publish(eventbus.Event{
		Kind: eventbus.EventUpload,
		Path: "photos/test.jpg",
	})

	// Read the event back.
	var evt eventbus.Event
	if err := wsjson.Read(ctx, conn, &evt); err != nil {
		t.Fatalf("Read: %v", err)
	}
	if evt.Kind != eventbus.EventUpload {
		t.Errorf("Kind = %q; want %q", evt.Kind, eventbus.EventUpload)
	}
	if evt.Path != "photos/test.jpg" {
		t.Errorf("Path = %q; want 'photos/test.jpg'", evt.Path)
	}
}

// TestStreamEvents_CountsPresence makes a socket's account online in chat
// while it is open, and offline after the grace period once it closes
// (#4636).
func TestStreamEvents_CountsPresence(t *testing.T) {
	const userID = 7
	presence := chat.NewPresenceTracker(chat.NewPresenceTrackerParams{Grace: 10 * time.Millisecond})
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: userID, IsAdmin: true}
		}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{EventBus: eventbus.New(), Presence: presence})),
	)
	srv := testkit.NewServer(t, engine)

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events"), &websocket.DialOptions{})
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	waitOnline := func(want bool) {
		t.Helper()
		for (len(presence.Online([]int64{userID})) == 1) != want {
			if ctx.Err() != nil {
				t.Fatalf("online never became %v", want)
			}
			time.Sleep(5 * time.Millisecond)
		}
	}
	waitOnline(true)
	if err := conn.Close(websocket.StatusNormalClosure, ""); err != nil {
		t.Fatalf("Close: %v", err)
	}
	waitOnline(false)
}

// TestStreamEvents_CountsOpenApps knows a push device's app is open for as long
// as the socket naming it is (#5901).
func TestStreamEvents_CountsOpenApps(t *testing.T) {
	const userID = 7
	openApps := push.NewOpenApps()
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: userID, IsAdmin: true}
		}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{EventBus: eventbus.New(), OpenApps: openApps})),
	)
	srv := testkit.NewServer(t, engine)

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events?pushDevice=mac-1"), &websocket.DialOptions{})
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	testkit.Eventually(t, 3*time.Second, func() bool { return openApps.Has(userID, "mac-1") })
	if openApps.Has(userID, "mac-2") || openApps.Has(userID+1, "mac-1") {
		t.Error("another device or account counts as open")
	}
	if err := conn.Close(websocket.StatusNormalClosure, ""); err != nil {
		t.Fatalf("Close: %v", err)
	}
	testkit.Eventually(t, 3*time.Second, func() bool { return !openApps.Has(userID, "mac-1") })
}

// TestStreamEvents_ClosesWithServiceRestartOnShutdown verifies that closing
// EventsDeps.Shutdown sends WebSocket close code 1012 (StatusServiceRestart)
// to connected clients so they reconnect immediately, drains Background, and
// rejects new connections with 503 (#2970).
func TestStreamEvents_ClosesWithServiceRestartOnShutdown(t *testing.T) {
	shutdownCh := make(chan struct{})
	var bg sync.WaitGroup
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			EventBus:   eventbus.New(),
			Shutdown:   shutdownCh,
			Background: &bg,
		})),
	)
	srv := testkit.NewServer(t, engine)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events"), &websocket.DialOptions{})
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	defer conn.CloseNow()

	close(shutdownCh)

	_, _, err = conn.Read(ctx)
	if got := websocket.CloseStatus(err); got != websocket.StatusServiceRestart {
		t.Fatalf("close status = %v (err=%v), want %v (1012)", got, err, websocket.StatusServiceRestart)
	}

	drained := make(chan struct{})
	go func() {
		bg.Wait()
		close(drained)
	}()
	select {
	case <-drained:
	case <-time.After(3 * time.Second):
		t.Fatal("Background WaitGroup did not drain after shutdown closed the WebSocket")
	}

	// New connections after shutdown begins get 503 instead of upgrading.
	resp, err := http.Get(srv.URL + "/api/v1/events")
	if err != nil {
		t.Fatalf("GET /api/v1/events during shutdown: %v", err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("GET /api/v1/events during shutdown = %d, want 503", resp.StatusCode)
	}
}

// systemDevice is the internal drive at "/", whose files directory lives under
// HOME.
type systemDevice struct{}

func (systemDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// TestStreamEvents_FilteredPerSubscriber connects an admin and two users with
// different access to the same bus. The admin hears every published event 1:1;
// each user hears only what they can read, with moves across the edge of what
// they can read rewritten, and a grant that lands mid-stream takes effect from
// the access_changed that announces it (#1906).
func TestStreamEvents_FilteredPerSubscriber(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if _, err := storageutil.GetFilesDir(); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	// The deadline bounds the stream, not the migrations dbtest.NewDB runs:
	// on a loaded machine those alone outlast it.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	users := map[string]int64{}
	for _, name := range []string{"bob", "carol"} {
		user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		users[name] = user.ID
	}
	grant := func(name, rel string) {
		t.Helper()
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			RelPath: rel,
			UserID:  sql.NullInt64{Int64: users[name], Valid: true},
			Level:   accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	grant("bob", "shared")
	grant("carol", "private")

	bus := eventbus.New()
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			if id, ok := users[c.Query("as")]; ok {
				return accessutil.Principal{UserID: id}
			}
			return accessutil.System
		}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			AccessCache: accessutil.NewCache(accessutil.CacheParams{}),
			Database:    database,
			EventBus:    bus,
			Storage:     storageutil.NewStorageService(systemDevice{}),
		})),
	)
	srv := testkit.NewServer(t, engine)

	conns := map[string]*websocket.Conn{}
	for _, name := range []string{"admin", "bob", "carol"} {
		conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events?as="+name), nil)
		if err != nil {
			t.Fatalf("dial as %s: %v", name, err)
		}
		t.Cleanup(func() { _ = conn.CloseNow() })
		conns[name] = conn
	}
	// Each handler subscribes and loads its access before it accepts, so a
	// dial that has returned is a stream that hears the next publish.

	published := []eventbus.Event{
		{Kind: eventbus.EventUpload, Path: "shared"},
		{Kind: eventbus.EventUpload, Path: "private"},
		{Kind: eventbus.EventMove, Path: "private/x.txt", NewPath: "shared/x.txt"},
		{Kind: eventbus.EventMove, Path: "shared/y.txt", NewPath: "shared/z.txt"},
		{Kind: eventbus.EventDelete, Path: "shared/z.txt"},
		{Kind: eventbus.EventBackupStarted},
	}
	for _, evt := range published {
		bus.Publish(evt)
	}
	// Bob is shared a folder under private; the access_changed that announces
	// it reloads his snapshot, so he hears the upload after it.
	grant("bob", "private/new")
	late := []eventbus.Event{
		{Kind: eventbus.EventAccessChanged, Path: "private/new"},
		{Kind: eventbus.EventUpload, Path: "private/new"},
		{Kind: eventbus.EventAccountChanged},
		{Kind: eventbus.EventTrashChanged},
	}
	for _, evt := range late {
		bus.Publish(evt)
	}
	published = append(published, late...)

	want := map[string][]eventbus.Event{
		"admin": published,
		"bob": {
			{Kind: eventbus.EventUpload, Path: "shared"},
			{Kind: eventbus.EventUpload, Path: "shared"},
			{Kind: eventbus.EventMove, Path: "shared/y.txt", NewPath: "shared/z.txt"},
			{Kind: eventbus.EventDelete, Path: "shared/z.txt"},
			{Kind: eventbus.EventAccessChanged, Path: "private/new"},
			{Kind: eventbus.EventUpload, Path: "private/new"},
			{Kind: eventbus.EventAccountChanged},
			{Kind: eventbus.EventTrashChanged},
		},
		"carol": {
			{Kind: eventbus.EventUpload, Path: "private"},
			{Kind: eventbus.EventDelete, Path: "private/x.txt"},
			{Kind: eventbus.EventAccessChanged, Path: "private/new"},
			{Kind: eventbus.EventUpload, Path: "private/new"},
			{Kind: eventbus.EventAccountChanged},
			{Kind: eventbus.EventTrashChanged},
		},
	}
	for name, conn := range conns {
		var got []eventbus.Event
		for len(got) == 0 || got[len(got)-1].Kind != eventbus.EventTrashChanged {
			var evt eventbus.Event
			if err := wsjson.Read(ctx, conn, &evt); err != nil {
				t.Fatalf("%s: read after %d events %v: %v", name, len(got), got, err)
			}
			got = append(got, evt)
		}
		if !reflect.DeepEqual(got, want[name]) {
			t.Errorf("%s heard\n%v\nwant\n%v", name, got, want[name])
		}
	}

	var rows int
	if err := database.Db.QueryRow(`SELECT COUNT(*) FROM path_access`).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != 3 {
		t.Errorf("path_access rows = %d, want the 3 granted: streaming wrote rows", rows)
	}
}

// TestStreamEvents_ClosesWhenTheAdminRoleChanges checks an open stream ends
// once its account's admin role no longer matches the one it connected with:
// a demoted admin's stream at the next account_changed, so it stops hearing
// everything, and a promoted account's at the next access_changed, so it
// reconnects unfiltered. A stream whose role is unchanged hears both events.
func TestStreamEvents_ClosesWhenTheAdminRoleChanges(t *testing.T) {
	database := dbtest.NewDB(t)
	// The deadline bounds the stream, not the migrations dbtest.NewDB runs:
	// on a loaded machine those alone outlast it.
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	principals := map[string]accessutil.Principal{}
	for _, name := range []string{"boss", "bob", "carol"} {
		user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		principals[name] = accessutil.Principal{UserID: user.ID}
	}
	if err := authutil.PromoteToAdmin(ctx, database.Queries, "boss"); err != nil {
		t.Fatal(err)
	}
	principals["boss"] = accessutil.Principal{UserID: principals["boss"].UserID, IsAdmin: true}

	bus := eventbus.New()
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			return principals[c.Query("as")]
		}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			AccessCache: accessutil.NewCache(accessutil.CacheParams{}),
			Database:    database,
			EventBus:    bus,
		})),
	)
	srv := testkit.NewServer(t, engine)

	conns := map[string]*websocket.Conn{}
	for _, name := range []string{"boss", "bob", "carol"} {
		conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events?as="+name), nil)
		if err != nil {
			t.Fatalf("dial as %s: %v", name, err)
		}
		t.Cleanup(func() { _ = conn.CloseNow() })
		conns[name] = conn
	}
	hears := func(name string, kind eventbus.EventKind) {
		t.Helper()
		var evt eventbus.Event
		if err := wsjson.Read(ctx, conns[name], &evt); err != nil || evt.Kind != kind {
			t.Fatalf("%s read = %+v, %v; want %s", name, evt, err, kind)
		}
	}

	if err := database.Queries.SetUserAdmin(ctx, db.SetUserAdminParams{IsAdmin: 0, Username: "boss"}); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	hears("carol", eventbus.EventAccountChanged)
	hears("bob", eventbus.EventAccountChanged)
	if !closedWithin(conns["boss"], 2*time.Second) {
		t.Error("the demoted admin's stream stayed open")
	}

	if err := authutil.PromoteToAdmin(ctx, database.Queries, "bob"); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged})
	hears("carol", eventbus.EventAccessChanged)
	if !closedWithin(conns["bob"], 2*time.Second) {
		t.Error("the promoted account's stream stayed open")
	}
}

// closedWithin reports whether the server closed conn within wait: a read
// that fails before its own deadline means the stream ended, while one that
// runs into the deadline means the stream is still open and silent.
func closedWithin(conn *websocket.Conn, wait time.Duration) bool {
	ctx, cancel := context.WithTimeout(context.Background(), wait)
	defer cancel()
	var evt eventbus.Event
	err := wsjson.Read(ctx, conn, &evt)
	return err != nil && ctx.Err() == nil
}

// TestStreamEvents_ClosesForInactiveAccount checks an open stream ends at the
// next account_changed once its account is turned off, and again once it is
// deleted, while a stream whose account is still active hears the event.
func TestStreamEvents_ClosesForInactiveAccount(t *testing.T) {
	database := dbtest.NewDB(t)
	// The deadline bounds the stream, not the migrations dbtest.NewDB runs:
	// on a loaded machine those alone outlast it.
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	users := map[string]int64{}
	for _, name := range []string{"bob", "carol"} {
		user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
		if err != nil {
			t.Fatal(err)
		}
		users[name] = user.ID
	}

	bus := eventbus.New()
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			return accessutil.Principal{UserID: users[c.Query("as")]}
		}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			AccessCache: accessutil.NewCache(accessutil.CacheParams{}),
			Database:    database,
			EventBus:    bus,
		})),
	)
	srv := testkit.NewServer(t, engine)

	conns := map[string]*websocket.Conn{}
	for _, name := range []string{"bob", "carol"} {
		conn, _, err := websocket.Dial(ctx, wsURL(srv, "/api/v1/events?as="+name), nil)
		if err != nil {
			t.Fatalf("dial as %s: %v", name, err)
		}
		t.Cleanup(func() { _ = conn.CloseNow() })
		conns[name] = conn
	}

	if _, err := database.Queries.SetUserStatus(ctx, db.SetUserStatusParams{
		Username: "bob", FromStatus: authutil.StatusActive, ToStatus: authutil.StatusDisabled,
	}); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})

	var evt eventbus.Event
	if err := wsjson.Read(ctx, conns["carol"], &evt); err != nil || evt.Kind != eventbus.EventAccountChanged {
		t.Fatalf("carol read = %+v, %v; want account_changed", evt, err)
	}
	if !closedWithin(conns["bob"], 2*time.Second) {
		t.Error("the disabled account's stream stayed open")
	}

	if err := database.Queries.DeleteUser(ctx, users["carol"]); err != nil {
		t.Fatal(err)
	}
	bus.Publish(eventbus.Event{Kind: eventbus.EventAccountChanged})
	if !closedWithin(conns["carol"], 2*time.Second) {
		t.Error("the deleted account's stream stayed open")
	}
}

// sharedStream is a server whose one account, bob, was shared "shared".
type sharedStream struct {
	srv      *httptest.Server
	cache    *accessutil.Cache
	bus      *eventbus.Bus
	database *db.DatabaseSqlc
	bob      int64
}

func newSharedStream(t *testing.T) sharedStream {
	t.Helper()
	ctx := t.Context()
	t.Setenv("HOME", t.TempDir())
	if _, err := storageutil.GetFilesDir(); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	bob, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: bob.ID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}

	bus := eventbus.New()
	cache := accessutil.NewCache(accessutil.CacheParams{})
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: bob.ID}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			AccessCache: cache,
			Database:    database,
			EventBus:    bus,
			Storage:     storageutil.NewStorageService(systemDevice{}),
		})),
	)
	srv := testkit.NewServer(t, engine)
	return sharedStream{srv: srv, cache: cache, bus: bus, database: database, bob: bob.ID}
}

func (s sharedStream) dial(ctx context.Context, t *testing.T) *websocket.Conn {
	t.Helper()
	conn, _, err := websocket.Dial(ctx, wsURL(s.srv, "/api/v1/events"), nil)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	t.Cleanup(func() { _ = conn.CloseNow() })
	return conn
}

func (s sharedStream) revoke(ctx context.Context, t *testing.T) {
	t.Helper()
	if _, err := s.database.Queries.DeleteUserPathAccess(ctx, db.DeleteUserPathAccessParams{
		UserID: sql.NullInt64{Int64: s.bob, Valid: true}, RelPath: "shared",
	}); err != nil {
		t.Fatal(err)
	}
}

// readUntil reads events until one of kind arrives, and returns them all.
func readUntil(ctx context.Context, t *testing.T, conn *websocket.Conn, kind eventbus.EventKind) []eventbus.Event {
	t.Helper()
	var got []eventbus.Event
	for len(got) == 0 || got[len(got)-1].Kind != kind {
		var evt eventbus.Event
		if err := wsjson.Read(ctx, conn, &evt); err != nil {
			t.Fatalf("read after %v: %v", got, err)
		}
		got = append(got, evt)
	}
	return got
}

// A user whose share is revoked hears nothing more under it from the
// access_changed that announces the revocation on (#2764).
func TestStreamEvents_RevokedShareHearsNothingMore(t *testing.T) {
	s := newSharedStream(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn := s.dial(ctx, t)

	s.bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	if got := readUntil(ctx, t, conn, eventbus.EventUpload); len(got) != 1 {
		t.Fatalf("heard %v before the revocation, want the one upload", got)
	}

	s.revoke(ctx, t)
	for _, evt := range []eventbus.Event{
		{Kind: eventbus.EventAccessChanged, Path: "shared"},
		{Kind: eventbus.EventUpload, Path: "shared"},
		{Kind: eventbus.EventUpload, Path: "shared/secret.txt"},
		{Kind: eventbus.EventMove, Path: "shared/a.txt", NewPath: "shared/b.txt"},
		{Kind: eventbus.EventTrashChanged},
	} {
		s.bus.Publish(evt)
	}
	want := []eventbus.Event{
		{Kind: eventbus.EventAccessChanged, Path: "shared"},
		{Kind: eventbus.EventTrashChanged},
	}
	if got := readUntil(ctx, t, conn, eventbus.EventTrashChanged); !reflect.DeepEqual(got, want) {
		t.Fatalf("heard %v after the revocation, want %v", got, want)
	}
}

// A socket that fell behind and lost the access_changed hears a resync in its
// place, and the resync reloads its access the same way: what it can no
// longer read stays filtered (#2764).
func TestStreamEvents_ResyncReloadsAccess(t *testing.T) {
	s := newSharedStream(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	conn := s.dial(ctx, t)

	s.revoke(ctx, t)
	for _, evt := range []eventbus.Event{
		{Kind: eventbus.EventResync, Data: eventbus.Resync{Dropped: 1}},
		{Kind: eventbus.EventUpload, Path: "shared"},
		{Kind: eventbus.EventTrashChanged},
	} {
		s.bus.Publish(evt)
	}
	got := readUntil(ctx, t, conn, eventbus.EventTrashChanged)
	if len(got) != 2 || got[0].Kind != eventbus.EventResync {
		t.Fatalf("heard %v after the revocation, want the resync and trash_changed", got)
	}
}

// Two hundred sockets of one account hearing one access change go to the
// database once between them, rather than once each (#2764).
func TestStreamEvents_OneRefillPerChange(t *testing.T) {
	s := newSharedStream(t)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	conns := make([]*websocket.Conn, 200)
	for i := range conns {
		conns[i] = s.dial(ctx, t)
	}

	s.bus.Publish(eventbus.Event{Kind: eventbus.EventAccessChanged, Path: "shared"})
	s.bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared"})
	var wg sync.WaitGroup
	for _, conn := range conns {
		wg.Go(func() {
			var evt eventbus.Event
			for evt.Kind != eventbus.EventUpload {
				if err := wsjson.Read(ctx, conn, &evt); err != nil {
					t.Errorf("read: %v", err)
					return
				}
			}
		})
	}
	wg.Wait()
	if got := s.cache.Refills(); got != 1 {
		t.Fatalf("Refills() = %d for 200 sockets and one change, want 1", got)
	}
}

// TestStreamEvents_CrossInstanceAccessGrantAndRevoke models two Quark instances
// sharing PostgreSQL: an access grant and later revocation performed on
// instance A relay over LISTEN/NOTIFY to instance B, reloading Bob's access
// snapshot on his live WebSocket (#2965, audit E4/E5).
func TestStreamEvents_CrossInstanceAccessGrantAndRevoke(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	t.Setenv("HOME", t.TempDir())
	if _, err := storageutil.GetFilesDir(); err != nil {
		t.Fatal(err)
	}
	dbA, dbB := dbtest.NewDBPair(t)
	bob, err := dbA.Queries.CreateUser(ctx, db.CreateUserParams{
		Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r",
	})
	if err != nil {
		t.Fatal(err)
	}

	busA := eventbus.New()
	busB := eventbus.New()
	cacheB := accessutil.NewCache(accessutil.CacheParams{})

	relayA := eventbus.NewPostgresRelay(eventbus.PostgresRelayConfig{Bus: busA, DB: dbA.Db})
	relayB := eventbus.NewPostgresRelay(eventbus.PostgresRelayConfig{Bus: busB, DB: dbB.Db, OnResync: cacheB.Invalidate})

	relayCtx, relayCancel := context.WithCancel(context.Background())
	doneA, doneB := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(doneA)
		relayA.Run(relayCtx)
	}()
	go func() {
		defer close(doneB)
		relayB.Run(relayCtx)
	}()
	defer func() {
		relayCancel()
		<-doneA
		<-doneB
	}()

	if err := relayA.WaitReady(ctx); err != nil {
		t.Fatalf("relayA WaitReady: %v", err)
	}
	if err := relayB.WaitReady(ctx); err != nil {
		t.Fatalf("relayB WaitReady: %v", err)
	}

	storageB := storageutil.NewStorageService(systemDevice{})
	engineB := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: bob.ID}),
		testkit.WithRouter(system.NewEventsRouter(system.EventsDeps{
			AccessCache: cacheB,
			Database:    dbB,
			EventBus:    busB,
			Storage:     storageB,
		})),
	)
	srvB := testkit.NewServer(t, engineB)
	conn, _, err := websocket.Dial(ctx, wsURL(srvB, "/api/v1/events"), nil)
	if err != nil {
		t.Fatalf("dial instance B: %v", err)
	}
	t.Cleanup(func() { _ = conn.CloseNow() })

	// Grant Bob read access to "shared" through instance A, then upload under it.
	if _, err := accessutil.SetGrant(accessutil.SetGrantParams{
		Ctx:      ctx,
		Database: dbA,
		EventBus: busA,
		Access:   accessutil.Access{},
		Path:     "shared",
		UserID:   bob.ID,
		Level:    accessutil.Read,
	}); err == nil {
		t.Fatal("expected zero Access to be refused")
	}
	adminAccess, err := accessutil.Load(accessutil.LoadParams{Ctx: ctx, Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := accessutil.SetGrant(accessutil.SetGrantParams{
		Ctx:      ctx,
		Database: dbA,
		EventBus: busA,
		Access:   adminAccess.Access,
		Path:     "shared",
		UserID:   bob.ID,
		Level:    accessutil.Read,
	}); err != nil {
		t.Fatalf("SetGrant on A: %v", err)
	}
	busA.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared/live.txt"})

	got := readUntil(ctx, t, conn, eventbus.EventUpload)
	wantGranted := []eventbus.Event{
		{Kind: eventbus.EventAccessChanged, Path: "shared"},
		{Kind: eventbus.EventUpload, Path: "shared/live.txt"},
	}
	if !reflect.DeepEqual(got, wantGranted) {
		t.Fatalf("after grant on A, B heard %+v, want %+v", got, wantGranted)
	}

	// Revoke Bob's access on instance A; subsequent uploads on "shared" must be
	// filtered out on instance B's open socket.
	if _, err := accessutil.RevokeGrant(accessutil.RevokeGrantParams{
		Ctx:      ctx,
		Database: dbA,
		EventBus: busA,
		Access:   adminAccess.Access,
		Path:     "shared",
		UserID:   bob.ID,
	}); err != nil {
		t.Fatalf("RevokeGrant on A: %v", err)
	}
	busA.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "shared/secret.txt"})
	busA.Publish(eventbus.Event{Kind: eventbus.EventTrashChanged})

	gotAfterRevoke := readUntil(ctx, t, conn, eventbus.EventTrashChanged)
	wantRevoked := []eventbus.Event{
		{Kind: eventbus.EventAccessChanged, Path: "shared"},
		{Kind: eventbus.EventTrashChanged},
	}
	if !reflect.DeepEqual(gotAfterRevoke, wantRevoked) {
		t.Fatalf("after revoke on A, B heard %+v, want %+v", gotAfterRevoke, wantRevoked)
	}
}
