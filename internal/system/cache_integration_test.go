package system_test

import (
	"context"
	"database/sql"
	"net/http/httptest"
	"reflect"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
)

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
