package main

import (
	"context"
	"errors"
	"net"
	"strconv"
	"sync/atomic"
	"testing"
	"time"
)

// startVoice runs a node whose dial reaches an echoing UDP socket, with the
// forwarder open on a free port. It returns that port's address and the count
// of dials, and fails the test for a dial to anything but the voice port.
func startVoice(t *testing.T) (string, *atomic.Int32) {
	t.Helper()
	echo, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = echo.Close() })
	go func() {
		buf := make([]byte, maxPacket)
		for {
			n, from, err := echo.ReadFrom(buf)
			if err != nil {
				return
			}
			_, _ = echo.WriteTo(append([]byte("re:"), buf[:n]...), from)
		}
	}()
	listenAnywhere(t)
	dials := &atomic.Int32{}
	t.Cleanup(func() { _ = Stop() })
	if _, _, err := Start(Config{
		// The web port is never the one the forwarder reaches.
		Upstream: "https://100.64.0.1:8443",
		Dial: func(_ context.Context, network, addr string) (net.Conn, error) {
			if network != "udp" || addr != "100.64.0.1:41911" {
				t.Errorf("dialed %s %s", network, addr)
			}
			dials.Add(1)
			return net.Dial("udp4", echo.LocalAddr().String())
		},
	}); err != nil {
		t.Fatal(err)
	}
	if err := OpenVoice(); err != nil {
		t.Fatal(err)
	}
	return voice.local.LocalAddr().String(), dials
}

// listenAnywhere has the forwarder listen on a free port, so a test does not
// need the real one.
func listenAnywhere(t *testing.T) {
	t.Helper()
	saved := voiceListen
	voiceListen = "127.0.0.1:0"
	t.Cleanup(func() { voiceListen = saved })
}

func shortVoiceIdle(t *testing.T, idle time.Duration) {
	t.Helper()
	saved := voiceIdle
	voiceIdle = idle
	t.Cleanup(func() { voiceIdle = saved })
}

func voiceClient(t *testing.T, addr string) net.Conn {
	t.Helper()
	conn, err := net.Dial("udp4", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

// say sends text and returns what came back within wait, empty for nothing.
func say(t *testing.T, conn net.Conn, text string, wait time.Duration) string {
	t.Helper()
	_, _ = conn.Write([]byte(text))
	_ = conn.SetReadDeadline(time.Now().Add(wait))
	buf := make([]byte, maxPacket)
	n, err := conn.Read(buf)
	if err != nil {
		return ""
	}
	return string(buf[:n])
}

func mappingCount(f *voiceForwarder) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.mappings)
}

func waitFor(t *testing.T, what string, done func() bool) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
		if done() {
			return
		}
	}
	t.Fatalf("timed out waiting for %s", what)
}

func TestVoice_ListensOnTheVoicePortOnLoopback(t *testing.T) {
	if voicePort != 41911 || voiceListen != "127.0.0.1:"+strconv.Itoa(voicePort) {
		t.Fatalf("listens on %s, voice port %d", voiceListen, voicePort)
	}
}

func TestVoice_CopiesPacketsBothWaysToTheVoicePortOnly(t *testing.T) {
	addr, dials := startVoice(t)
	one, two := voiceClient(t, addr), voiceClient(t, addr)
	// The first packet is not lost while its connection is made.
	if got := say(t, one, "a", 5*time.Second); got != "re:a" {
		t.Fatalf("first reply = %q", got)
	}
	if got := say(t, two, "b", 5*time.Second); got != "re:b" {
		t.Fatalf("second sender's reply = %q", got)
	}
	if got := say(t, one, "c", 5*time.Second); got != "re:c" {
		t.Fatalf("later reply = %q", got)
	}
	if n := dials.Load(); n != 2 {
		t.Fatalf("dials = %d, want one for each local port", n)
	}
	// Opening an open one keeps it.
	if err := OpenVoice(); err != nil {
		t.Fatal(err)
	}
	if got := say(t, one, "d", 5*time.Second); got != "re:d" {
		t.Fatalf("reply after a second open = %q", got)
	}
}

func TestVoice_ClosesAnIdleMapping(t *testing.T) {
	shortVoiceIdle(t, 300*time.Millisecond)
	addr, dials := startVoice(t)
	conn := voiceClient(t, addr)
	// Traffic keeps it: this lasts longer than one idle time.
	for range 10 {
		if got := say(t, conn, "a", 5*time.Second); got != "re:a" {
			t.Fatalf("reply = %q", got)
		}
		time.Sleep(50 * time.Millisecond)
	}
	if n := dials.Load(); n != 1 {
		t.Fatalf("dials = %d while busy, want 1", n)
	}
	waitFor(t, "the idle mapping to close", func() bool { return mappingCount(voice) == 0 })
	if got := say(t, conn, "b", 5*time.Second); got != "re:b" {
		t.Fatalf("reply after idling = %q", got)
	}
	if n := dials.Load(); n != 2 {
		t.Fatalf("dials = %d, want a new one after idling", n)
	}
}

func TestVoice_CapsMappings(t *testing.T) {
	addr, dials := startVoice(t)
	conns := make([]net.Conn, maxVoiceMappings)
	for i := range conns {
		conns[i] = voiceClient(t, addr)
		if got := say(t, conns[i], "a", 5*time.Second); got != "re:a" {
			t.Fatalf("sender %d: reply = %q", i, got)
		}
	}
	if got := say(t, voiceClient(t, addr), "a", 200*time.Millisecond); got != "" {
		t.Fatalf("a sender past the cap got %q", got)
	}
	if got := say(t, conns[0], "b", 5*time.Second); got != "re:b" {
		t.Fatalf("a sender within the cap got %q", got)
	}
	if n := dials.Load(); n != maxVoiceMappings {
		t.Fatalf("dials = %d, want %d", n, maxVoiceMappings)
	}
}

func TestVoice_ClosesOnRequestAndWithTheNode(t *testing.T) {
	for name, stop := range map[string]func(){
		"CloseVoice": CloseVoice,
		"Stop":       func() { _ = Stop() },
	} {
		t.Run(name, func(t *testing.T) {
			addr, _ := startVoice(t)
			f := voice
			if got := say(t, voiceClient(t, addr), "a", 5*time.Second); got != "re:a" {
				t.Fatalf("reply = %q", got)
			}
			stop()
			stop()
			if voice != nil {
				t.Fatal("the forwarder is still there")
			}
			waitFor(t, "its mapping to close", func() bool { return mappingCount(f) == 0 })
			again, err := net.ListenPacket("udp4", addr)
			if err != nil {
				t.Fatalf("the port is still held: %v", err)
			}
			_ = again.Close()
		})
	}
}

func TestVoice_ReportsWhyItDidNotOpen(t *testing.T) {
	listenAnywhere(t)
	if err := OpenVoice(); errorCode(err) != codeVoiceFailed {
		t.Fatalf("without a node: %v", err)
	}
	t.Cleanup(func() { _ = Stop() })
	if _, err := startFor(t, false); err != nil {
		t.Fatal(err)
	}
	taken, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer taken.Close()
	voiceListen = taken.LocalAddr().String()
	var coded *codedError
	if err := OpenVoice(); !errors.As(err, &coded) || coded.code != codeVoicePortTaken {
		t.Fatalf("on a taken port: %v", err)
	}
	if st := Status(); st.State != "Running" || st.Error != "" {
		t.Fatalf("the node did not survive: %+v", st)
	}
}
