package main

import (
	"context"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/tsnet"
)

const testUpstream = "http://100.64.0.1"

func noDial(context.Context, string, string) (net.Conn, error) { return nil, net.ErrClosed }

func startFor(t *testing.T, background bool) (int, error) {
	t.Helper()
	port, _, err := Start(Config{Upstream: testUpstream, Dial: noDial, Background: background})
	return port, err
}

func TestStopBackground_StopsOnlyABackgroundNode(t *testing.T) {
	t.Cleanup(func() { _ = Stop() })
	if _, err := startFor(t, true); err != nil {
		t.Fatal(err)
	}
	StopBackground()
	if st := Status(); st.State != "Stopped" {
		t.Fatalf("after StopBackground: %+v", st)
	}

	port, err := startFor(t, false)
	if err != nil {
		t.Fatal(err)
	}
	StopBackground()
	if st := Status(); st.State != "Running" || st.Port != port {
		t.Fatalf("the app's node did not survive: %+v", st)
	}
}

func TestStart_BackgroundLeavesARunningNodeAlone(t *testing.T) {
	t.Cleanup(func() { _ = Stop() })
	port, err := startFor(t, false)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := startFor(t, true); err == nil {
		t.Fatal("a background start replaced the app's node")
	}
	StopBackground()
	if st := Status(); st.State != "Running" || st.Port != port {
		t.Fatalf("status = %+v, want the app's node on %d", st, port)
	}
}

func TestStart_AppTakesOverFromABackgroundNode(t *testing.T) {
	t.Cleanup(func() { _ = Stop() })
	if _, err := startFor(t, true); err != nil {
		t.Fatal(err)
	}
	old := Token()
	port, err := startFor(t, false)
	if err != nil {
		t.Fatalf("the app could not take over: %v", err)
	}
	if Token() == old {
		t.Fatal("the app was handed the background node")
	}
	// The background run winding down must not take the app's node with it.
	StopBackground()
	if st := Status(); st.State != "Running" || st.Port != port {
		t.Fatalf("status = %+v, want the app's node on %d", st, port)
	}
}

// slowJoin replaces joinTailnet with one that never finishes by itself, and
// takes a moment to wind down, as a real node does. It counts how many run at
// once.
func slowJoin(t *testing.T) (joined <-chan struct{}, most *atomic.Int32) {
	t.Helper()
	began := make(chan struct{}, 8)
	most = &atomic.Int32{}
	var now atomic.Int32
	original := joinTailnet
	joinTailnet = func(ctx context.Context, cfg Config) (*tsnet.Server, DialFunc, error) {
		if n := now.Add(1); n > most.Load() {
			most.Store(n)
		}
		defer now.Add(-1)
		began <- struct{}{}
		if !cfg.Background {
			return nil, noDial, nil
		}
		<-ctx.Done()
		time.Sleep(20 * time.Millisecond)
		return nil, nil, ctx.Err()
	}
	t.Cleanup(func() {
		_ = Stop()
		joinTailnet = original
	})
	return began, most
}

func TestStopBackground_EndsAStartGoingOn(t *testing.T) {
	joined, _ := slowJoin(t)
	failed := make(chan error, 1)
	go func() {
		_, _, err := Start(Config{Upstream: testUpstream, Background: true})
		failed <- err
	}()
	<-joined
	StopBackground()
	select {
	case err := <-failed:
		if err == nil {
			t.Fatal("the canceled start succeeded")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the start was not canceled")
	}
	if st := Status(); st.State != "Stopped" {
		t.Fatalf("status = %+v", st)
	}
}

func TestStart_AppTakesOverFromABackgroundStart(t *testing.T) {
	joined, most := slowJoin(t)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		if _, _, err := Start(Config{Upstream: testUpstream, Background: true}); err == nil {
			t.Error("the background start succeeded")
		}
	}()
	<-joined
	port, _, err := Start(Config{Upstream: testUpstream})
	if err != nil {
		t.Fatalf("the app could not take over: %v", err)
	}
	StopBackground()
	wg.Wait()
	if st := Status(); st.State != "Running" || st.Port != port {
		t.Fatalf("status = %+v, want the app's node on %d", st, port)
	}
	if n := most.Load(); n != 1 {
		t.Fatalf("%d nodes joined at once from one state directory", n)
	}
}
