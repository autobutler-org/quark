package system_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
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
