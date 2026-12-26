package cast

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

// fakeTV is a DLNA media renderer on loopback that records what it is told.
type fakeTV struct {
	*httptest.Server
	mu    sync.Mutex
	calls []string
	uris  []string
	// sink is what it says it takes.
	sink string
	// broken makes it refuse every action.
	broken bool
}

var currentURI = regexp.MustCompile(`<CurrentURI>([^<]*)</CurrentURI>`)

func newFakeTV(t *testing.T) *fakeTV {
	t.Helper()
	tv := &fakeTV{sink: "http-get:*:image/jpeg:*"}
	tv.Server = httptest.NewServer(tv)
	t.Cleanup(tv.Close)
	return tv
}

func (f *fakeTV) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if r.URL.Path == "/desc.xml" {
		_, _ = io.WriteString(w, `<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
<friendlyName>Living room TV</friendlyName><UDN>uuid:tv-1</UDN><serviceList>
<service><serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType><controlURL>/cm</controlURL></service>
<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/av</controlURL></service>
</serviceList></device></root>`)
		return
	}
	body, _ := io.ReadAll(r.Body)
	_, action, _ := strings.Cut(strings.Trim(r.Header.Get("SOAPACTION"), `"`), "#")
	if action == "GetProtocolInfo" {
		_, _ = io.WriteString(w, "<Sink>"+f.sink+"</Sink>")
		return
	}
	if f.broken {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	f.calls = append(f.calls, action)
	if m := currentURI.FindSubmatch(body); m != nil {
		f.uris = append(f.uris, string(m[1]))
	}
}

func (f *fakeTV) lastURI() string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.uris[len(f.uris)-1]
}

func (f *fakeTV) called() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return slices.Clone(f.calls)
}

func (f *fakeTV) setBroken() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.broken = true
}

// newTestManager finds only tv.
func newTestManager(t *testing.T, tv *fakeTV) *Manager {
	t.Helper()
	m := NewManager()
	m.discover = func(ctx context.Context) ([]TV, error) {
		return describeAll(ctx, []string{tv.URL + "/desc.xml"}), nil
	}
	t.Cleanup(m.Close)
	return m
}

// nameSource renders a photo as its own path, and fails for one named bad.
func nameSource(_ context.Context, _ Caller, photo Photo) ([]byte, error) {
	if strings.HasPrefix(photo.RelPath, "bad") {
		return nil, errors.New("cannot render")
	}
	return []byte(photo.RelPath), nil
}

func startParams(userID int64, names ...string) StartParams {
	photos := make([]Photo, len(names))
	for i, name := range names {
		photos[i] = Photo{RelPath: name}
	}
	return StartParams{
		Caller: Caller{UserID: userID}, TargetID: "uuid:tv-1", Photos: photos,
		Interval: time.Hour, Source: nameSource,
	}
}

func fetch(t *testing.T, target string) (int, string, http.Header) {
	t.Helper()
	resp, err := http.Get(target)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(body), resp.Header
}

func TestCastShowsPhotosInOrderAndStopRevokes(t *testing.T) {
	tv := newFakeTV(t)
	m := newTestManager(t, tv)
	state, err := m.Start(t.Context(), startParams(1, "a.jpg", "b.jpg", "c.jpg"))
	if err != nil {
		t.Fatal(err)
	}
	if state.TargetName != "Living room TV" || state.Position != 0 || state.Count != 3 || !state.Playing {
		t.Errorf("state = %+v", state)
	}
	first := tv.lastURI()
	status, body, header := fetch(t, first)
	if status != http.StatusOK || body != "a.jpg" || header.Get("Content-Type") != "image/jpeg" {
		t.Errorf("first photo = %d %q %q", status, body, header.Get("Content-Type"))
	}

	for _, step := range []struct{ action, want string }{
		{CommandNext, "b.jpg"}, {CommandPrevious, "a.jpg"}, {CommandPrevious, "c.jpg"}, {CommandNext, "a.jpg"},
	} {
		if _, err := m.Command(1, step.action); err != nil {
			t.Fatal(err)
		}
		if _, body, _ := fetch(t, tv.lastURI()); body != step.want {
			t.Errorf("after %s the TV shows %q, want %q", step.action, body, step.want)
		}
	}

	// A wrong token, or a photo past the end, opens nothing.
	u, _ := url.Parse(first)
	for _, path := range []string{"/cast/nope/0.jpg", strings.Replace(u.Path, "0.jpg", "9.jpg", 1), "/", "/api/v1/photos"} {
		if status, _, _ := fetch(t, "http://"+u.Host+path); status != http.StatusNotFound {
			t.Errorf("%s = %d, want 404", path, status)
		}
	}

	m.Stop(1)
	if calls := tv.called(); calls[len(calls)-1] != "Stop" {
		t.Errorf("calls = %v, want a Stop last", calls)
	}
	if resp, err := http.Get(first); err == nil {
		resp.Body.Close()
		t.Errorf("the photo is still served after the stop: %d", resp.StatusCode)
	}
	if _, ok := m.State(1); ok {
		t.Error("the cast is still there after the stop")
	}
	if _, err := m.Command(1, CommandNext); !errors.Is(err, ErrNotCasting) {
		t.Errorf("a command after the stop = %v", err)
	}
}

func TestCastAdvancesPausesAndResumes(t *testing.T) {
	tv := newFakeTV(t)
	m := newTestManager(t, tv)
	params := startParams(1, "a.jpg", "b.jpg", "c.jpg")
	params.Interval = 100 * time.Millisecond
	if _, err := m.Start(t.Context(), params); err != nil {
		t.Fatal(err)
	}
	position := func() int { state, _ := m.State(1); return state.Position }
	waitFor(t, func() bool { return position() != 0 })
	if _, err := m.Command(1, CommandPause); err != nil {
		t.Fatal(err)
	}
	// A turn already under way when the pause came may still land.
	time.Sleep(50 * time.Millisecond)
	paused := position()
	time.Sleep(300 * time.Millisecond)
	if position() != paused {
		t.Error("the cast moved while paused")
	}
	if state, err := m.Command(1, CommandResume); err != nil || !state.Playing {
		t.Fatalf("resume = %+v, %v", state, err)
	}
	waitFor(t, func() bool { return position() != paused })
}

func TestCastEndsWhenTheTVStopsAnswering(t *testing.T) {
	tv := newFakeTV(t)
	m := newTestManager(t, tv)
	params := startParams(1, "a.jpg", "b.jpg")
	params.Interval = 20 * time.Millisecond
	if _, err := m.Start(t.Context(), params); err != nil {
		t.Fatal(err)
	}
	tv.setBroken()
	waitFor(t, func() bool { _, ok := m.State(1); return !ok })
}

func TestCastPassesOverPhotosItCannotRender(t *testing.T) {
	tv := newFakeTV(t)
	m := newTestManager(t, tv)
	state, err := m.Start(t.Context(), startParams(1, "bad1.heic", "b.jpg", "bad2.heic", "d.jpg"))
	if err != nil || state.Position != 1 {
		t.Fatalf("start = %+v, %v, want position 1", state, err)
	}
	if state, _ = m.Command(1, CommandNext); state.Position != 3 {
		t.Errorf("next = %d, want 3", state.Position)
	}
	if state, _ = m.Command(1, CommandPrevious); state.Position != 1 {
		t.Errorf("previous = %d, want 1", state.Position)
	}
	if _, err := m.Start(t.Context(), startParams(1, "bad.heic")); !errors.Is(err, ErrNoPhotos) {
		t.Errorf("a cast of nothing to show = %v", err)
	}
	if _, ok := m.State(1); ok {
		t.Error("a cast that failed to start is running")
	}
}

func TestCastToATVInUseTakesItOver(t *testing.T) {
	tv := newFakeTV(t)
	m := newTestManager(t, tv)
	if _, err := m.Start(t.Context(), startParams(1, "a.jpg")); err != nil {
		t.Fatal(err)
	}
	first := tv.lastURI()
	if _, err := m.Start(t.Context(), startParams(2, "b.jpg")); err != nil {
		t.Fatal(err)
	}
	if _, ok := m.State(1); ok {
		t.Error("the first cast is still running")
	}
	if status, _, _ := fetch(t, first); status != http.StatusNotFound {
		t.Errorf("the first cast's photo = %d, want 404", status)
	}
	if _, body, _ := fetch(t, tv.lastURI()); body != "b.jpg" {
		t.Errorf("the TV shows %q", body)
	}
	params := startParams(2, "b.jpg")
	params.TargetID = "uuid:gone"
	if _, err := m.Start(t.Context(), params); !errors.Is(err, ErrTargetNotFound) {
		t.Errorf("a TV not on the network = %v", err)
	}
}

func TestDescribeLeavesOutSpeakers(t *testing.T) {
	tv := newFakeTV(t)
	tv.sink = "http-get:*:audio/mpeg:*"
	if found := describeAll(t.Context(), []string{tv.URL + "/desc.xml"}); len(found) != 0 {
		t.Errorf("found = %+v, want no TV", found)
	}
}

func TestReplyLocation(t *testing.T) {
	const ok = "HTTP/1.1 200 OK\r\nST: x\r\nLocation: http://192.168.1.9:8080/desc.xml\r\n\r\n"
	from := &net.UDPAddr{IP: net.IPv4(192, 168, 1, 9), Port: 1900}
	for name, tc := range map[string]struct {
		reply string
		from  net.Addr
		want  string
	}{
		"a TV":                {ok, from, "http://192.168.1.9:8080/desc.xml"},
		"another host":        {ok, &net.UDPAddr{IP: net.IPv4(192, 168, 1, 10), Port: 1900}, ""},
		"not local":           {strings.ReplaceAll(ok, "192.168.1.9", "8.8.8.8"), &net.UDPAddr{IP: net.IPv4(8, 8, 8, 8), Port: 1900}, ""},
		"another scheme":      {strings.ReplaceAll(ok, "http://", "file://"), from, ""},
		"no location":         {"HTTP/1.1 200 OK\r\n\r\n", from, ""},
		"a search, not a hit": {"M-SEARCH * HTTP/1.1\r\nLocation: http://192.168.1.9/\r\n\r\n", from, ""},
	} {
		if got := replyLocation([]byte(tc.reply), tc.from); got != tc.want {
			t.Errorf("%s: location = %q, want %q", name, got, tc.want)
		}
	}
}

func TestReadRepliesListsEachDeviceOnce(t *testing.T) {
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	tv, err := net.Dial("udp4", conn.LocalAddr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer tv.Close()
	for range 2 {
		_, _ = io.WriteString(tv, "HTTP/1.1 200 OK\r\nLOCATION: http://127.0.0.1:1/desc.xml\r\n\r\n")
	}
	_ = conn.SetReadDeadline(time.Now().Add(200 * time.Millisecond))
	if got := readReplies(conn); !slices.Equal(got, []string{"http://127.0.0.1:1/desc.xml"}) {
		t.Errorf("replies = %v", got)
	}
}

func TestOnHostRefusesAnotherHost(t *testing.T) {
	base, _ := url.Parse("http://192.168.1.9:80/desc.xml")
	if got, err := onHost(base, "/av", "192.168.1.9"); err != nil || got != "http://192.168.1.9:80/av" {
		t.Errorf("onHost = %q, %v", got, err)
	}
	if _, err := onHost(base, "http://192.168.1.1/admin", "192.168.1.9"); err == nil {
		t.Error("a control URL on another host was accepted")
	}
}

func waitFor(t *testing.T, done func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !done() {
		if time.Now().After(deadline) {
			t.Fatal("timed out")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// The TV fetches photos on the port QUARK_CAST_PORT names, so a host can open
// one of its own choosing (#5428).
func TestManager_ListensOnTheConfiguredCastPort(t *testing.T) {
	free, err := net.Listen("tcp4", ":0")
	if err != nil {
		t.Fatalf("find a free port: %v", err)
	}
	port := free.Addr().(*net.TCPAddr).Port
	_ = free.Close()
	t.Setenv("QUARK_CAST_PORT", strconv.Itoa(port))

	m := NewManager()
	s := &session{token: "token"}
	if _, err := m.add(s, "192.168.1.5"); err != nil {
		t.Fatalf("add: %v", err)
	}
	t.Cleanup(func() { _ = m.server.Close() })
	want := fmt.Sprintf("http://192.168.1.5:%d/cast/token/", port)
	if s.baseURL != want {
		t.Errorf("baseURL = %s; want %s", s.baseURL, want)
	}
}
