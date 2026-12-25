// Package cast shows photos on a TV on the home network (#4191). The Quark
// finds the TV and drives it over DLNA itself, so casting works from every
// client and goes on when the phone sleeps. The TV fetches each photo from a
// plain HTTP listener of its own, open only while something is cast, at a URL
// that carries a random token and nothing of the user's session.
package cast

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	// targetsTTL is how long a search's answer is reused.
	targetsTTL = time.Minute
	// maxLifetime ends a cast nobody stopped, and its token with it.
	maxLifetime = 6 * time.Hour
	// showTimeout bounds rendering a photo and handing it to the TV.
	showTimeout = 20 * time.Second
	stopTimeout = 5 * time.Second
	// maxFailures is how many turns in a row may fail before the cast ends.
	maxFailures = 3
)

var (
	// ErrTargetNotFound is a TV that did not answer the last search.
	ErrTargetNotFound error = serverutil.NewHttpError(http.StatusNotFound, "that TV is no longer on the network")
	// ErrNotCasting is a command from an account that is casting nothing.
	ErrNotCasting error = serverutil.NewHttpError(http.StatusNotFound, "nothing is being cast")
	// ErrTVUnreachable is a TV that refused a photo or did not answer.
	ErrTVUnreachable error = serverutil.NewHttpError(http.StatusBadGateway, "the TV did not answer")
	// ErrNoPhotos is a cast with nothing in it the TV could show.
	ErrNoPhotos error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "none of these photos can be shown on a TV")
)

// Photo names one photo on the Quark.
type Photo struct {
	// Serial is the device holding the photo, "" for the internal drive.
	Serial string `json:"serial"`
	// RelPath is the photo's path within the device's files.
	RelPath string `json:"relPath"`
}

// State is a running cast, as its remote shows it.
type State struct {
	// TargetID is the TV's id, from GET /cast/targets.
	TargetID string `json:"targetId"`
	// TargetName is what the TV calls itself.
	TargetName string `json:"targetName"`
	// Position is the place of the photo showing, zero-based.
	Position int `json:"position"`
	// Count is how many photos are being cast.
	Count int `json:"count"`
	// Playing is false while the cast is paused.
	Playing bool `json:"playing"`
	// IntervalSeconds is how long each photo shows.
	IntervalSeconds int `json:"intervalSeconds"`
	// Photo is the photo showing.
	Photo Photo `json:"photo"`
}

// Caller is the account a cast shows photos for. Each photo is read with that
// account's access at the time.
type Caller struct {
	UserID int64
	// PrivateUnlocked is whether its private collection was open when the cast
	// started.
	PrivateUnlocked bool
}

// PhotoSource renders one photo as a JPEG a TV can show.
type PhotoSource func(ctx context.Context, caller Caller, photo Photo) ([]byte, error)

// Manager finds TVs and runs the casts, one for each account and TV.
type Manager struct {
	discover func(context.Context) ([]TV, error)

	searchMu sync.Mutex
	found    []TV
	foundAt  time.Time

	mu       sync.Mutex
	sessions []*session
	server   *http.Server
	port     int
}

// NewManager returns a Manager that has found and cast nothing.
func NewManager() *Manager {
	return &Manager{discover: Discover}
}

// session is one running cast.
type session struct {
	caller   Caller
	tv       TV
	photos   []Photo
	source   PhotoSource
	token    string
	baseURL  string
	interval time.Duration
	ctx      context.Context
	cancel   context.CancelFunc
	// wake restarts the countdown to the next photo.
	wake chan struct{}

	// turn is held while a photo goes up, so two never race to the TV.
	turn sync.Mutex

	// mu guards what follows, and is never held while waiting on the TV.
	mu       sync.Mutex
	index    int
	playing  bool
	rendered []byte
}

// Targets lists the TVs on the network, searching again when the last search
// is older than a minute.
func (m *Manager) Targets(ctx context.Context) ([]TV, error) {
	m.searchMu.Lock()
	defer m.searchMu.Unlock()
	if !m.foundAt.IsZero() && time.Since(m.foundAt) < targetsTTL {
		return m.found, nil
	}
	found, err := m.discover(ctx)
	if err != nil {
		return nil, err
	}
	m.found, m.foundAt = found, time.Now()
	return found, nil
}

// StartParams is a cast to start.
type StartParams struct {
	Caller   Caller
	TargetID string
	// Photos are shown in this order, over and over.
	Photos []Photo
	// StartIndex is the photo to begin with.
	StartIndex int
	Interval   time.Duration
	Source     PhotoSource
}

// Start puts the first photo on the TV and goes on from there. It ends the
// account's last cast, and any other on the same TV.
func (m *Manager) Start(ctx context.Context, params StartParams) (State, error) {
	if len(params.Photos) == 0 {
		return State{}, ErrNoPhotos
	}
	targets, err := m.Targets(ctx)
	if err != nil {
		return State{}, err
	}
	at := slices.IndexFunc(targets, func(tv TV) bool { return tv.ID == params.TargetID })
	if at < 0 {
		return State{}, ErrTargetNotFound
	}
	tv := targets[at]
	host, err := localAddrTo(tv.host)
	if err != nil {
		return State{}, errors.Join(ErrTVUnreachable, err)
	}
	token, err := newToken()
	if err != nil {
		return State{}, err
	}

	s := &session{
		caller:   params.Caller,
		tv:       tv,
		photos:   params.Photos,
		source:   params.Source,
		token:    token,
		interval: params.Interval,
		wake:     make(chan struct{}, 1),
		index:    min(max(params.StartIndex, 0), len(params.Photos)-1),
		playing:  true,
	}
	s.ctx, s.cancel = context.WithTimeout(context.Background(), maxLifetime)
	replaced, err := m.add(s, host)
	if err != nil {
		s.cancel()
		return State{}, err
	}
	for _, old := range replaced {
		// The new cast takes over a TV they share, so only another is cleared.
		old.close(old.tv.ID != tv.ID)
	}
	if err := s.show(0); err != nil {
		m.end(s)
		return State{}, err
	}
	go m.run(s)
	return s.state(), nil
}

// add registers s, opening the listener when it is the first, and returns the
// casts it replaces, already unregistered.
func (m *Manager) add(s *session, host string) ([]*session, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.server == nil {
		// The cast port, so a firewall can let the TV in; a taken one falls
		// back to any free port.
		ln, err := net.Listen("tcp4", fmt.Sprintf(":%d", serverutil.CastPort()))
		if err != nil {
			if ln, err = net.Listen("tcp4", ":0"); err != nil {
				return nil, fmt.Errorf("open the listener for the TV: %w", err)
			}
		}
		mux := http.NewServeMux()
		mux.HandleFunc("GET /cast/{token}/{name}", m.servePhoto)
		server := serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{Handler: mux})
		m.server, m.port = server, ln.Addr().(*net.TCPAddr).Port
		go func() {
			if err := server.Serve(ln); !errors.Is(err, http.ErrServerClosed) {
				slog.Warn("cast: the listener for the TV stopped", "err", err)
			}
		}()
	}
	s.baseURL = "http://" + net.JoinHostPort(host, strconv.Itoa(m.port)) + "/cast/" + s.token + "/"
	var replaced []*session
	m.sessions = slices.DeleteFunc(m.sessions, func(o *session) bool {
		if o.caller.UserID != s.caller.UserID && o.tv.ID != s.tv.ID {
			return false
		}
		replaced = append(replaced, o)
		return true
	})
	m.sessions = append(m.sessions, s)
	return replaced, nil
}

// end revokes the cast's token and clears the TV. Ending one twice is safe.
func (m *Manager) end(s *session) {
	m.mu.Lock()
	at := slices.Index(m.sessions, s)
	if at < 0 {
		m.mu.Unlock()
		return
	}
	m.sessions = slices.Delete(m.sessions, at, at+1)
	if len(m.sessions) == 0 {
		_ = m.server.Close()
		m.server = nil
	}
	m.mu.Unlock()
	s.close(true)
}

// close stops the slideshow, waiting for a photo on its way to the TV, and
// with clearTV takes the last one off.
func (s *session) close(clearTV bool) {
	s.cancel()
	s.turn.Lock()
	defer s.turn.Unlock()
	if !clearTV {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), stopTimeout)
	defer cancel()
	if err := s.tv.stop(ctx); err != nil {
		slog.Debug("cast: the TV did not take the stop", "err", err)
	}
}

// run advances the cast until it ends.
func (m *Manager) run(s *session) {
	timer := time.NewTimer(s.interval)
	defer timer.Stop()
	failures := 0
	for {
		select {
		case <-s.ctx.Done():
			m.end(s)
			return
		case <-s.wake:
			failures = 0
		case <-timer.C:
			if err := s.show(1); err == nil {
				failures = 0
			} else if failures++; failures >= maxFailures {
				slog.Info("cast: ended, the TV stopped answering", "err", err)
				m.end(s)
				return
			}
		}
		timer.Stop()
		if s.state().Playing && len(s.photos) > 1 {
			timer.Reset(s.interval)
		}
	}
}

// show moves by step photos and puts that one on the TV. A photo that cannot
// be rendered is passed over in the same direction.
func (s *session) show(step int) error {
	s.turn.Lock()
	defer s.turn.Unlock()
	ctx, cancel := context.WithTimeout(s.ctx, showTimeout)
	defer cancel()

	index := s.state().Position
	direction := 1
	if step < 0 {
		direction = -1
	}
	var body []byte
	for range s.photos {
		index = (index + step + len(s.photos)) % len(s.photos)
		step = direction
		rendered, err := s.source(ctx, s.caller, s.photos[index])
		if err == nil {
			body = rendered
			break
		}
		if s.ctx.Err() != nil {
			return ErrNotCasting
		}
		if ctx.Err() != nil {
			// Out of time in a long run of photos that do not render: the
			// next turn goes on from here.
			s.mu.Lock()
			s.index, s.rendered = index, nil
			s.mu.Unlock()
			return ErrNoPhotos
		}
		slog.Debug("cast: passed over a photo", "err", err)
	}
	if body == nil {
		return ErrNoPhotos
	}
	s.mu.Lock()
	s.index, s.rendered = index, body
	s.mu.Unlock()
	if err := s.tv.show(ctx, s.baseURL+strconv.Itoa(index)+".jpg"); err != nil {
		slog.Debug("cast: the TV did not take a photo", "err", err)
		return ErrTVUnreachable
	}
	return nil
}

func (s *session) state() State {
	s.mu.Lock()
	defer s.mu.Unlock()
	return State{
		TargetID:        s.tv.ID,
		TargetName:      s.tv.Name,
		Position:        s.index,
		Count:           len(s.photos),
		Playing:         s.playing,
		IntervalSeconds: int(s.interval / time.Second),
		Photo:           s.photos[s.index],
	}
}

// active returns userID's cast, or nil.
func (m *Manager) active(userID int64) *session {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, s := range m.sessions {
		if s.caller.UserID == userID {
			return s
		}
	}
	return nil
}

// State returns userID's running cast, ok false when there is none.
func (m *Manager) State(userID int64) (state State, ok bool) {
	s := m.active(userID)
	if s == nil {
		return State{}, false
	}
	return s.state(), true
}

// Commands a remote sends to its cast.
const (
	CommandNext     = "next"
	CommandPrevious = "previous"
	CommandPause    = "pause"
	CommandResume   = "resume"
)

// ErrUnknownCommand is a command that is none of the four.
var ErrUnknownCommand error = serverutil.NewHttpError(http.StatusBadRequest, "action must be next, previous, pause or resume")

// Command moves, pauses or resumes userID's cast.
func (m *Manager) Command(userID int64, action string) (State, error) {
	s := m.active(userID)
	if s == nil {
		return State{}, ErrNotCasting
	}
	var err error
	switch action {
	case CommandNext:
		err = s.show(1)
	case CommandPrevious:
		err = s.show(-1)
	case CommandPause, CommandResume:
		s.mu.Lock()
		s.playing = action == CommandResume
		s.mu.Unlock()
	default:
		return State{}, ErrUnknownCommand
	}
	if err != nil {
		return State{}, err
	}
	select {
	case s.wake <- struct{}{}:
	default:
	}
	return s.state(), nil
}

// Stop ends userID's cast, if there is one.
func (m *Manager) Stop(userID int64) {
	if s := m.active(userID); s != nil {
		m.end(s)
	}
}

// Close ends every cast, for a server shutting down.
func (m *Manager) Close() {
	m.mu.Lock()
	sessions := slices.Clone(m.sessions)
	m.mu.Unlock()
	var wg sync.WaitGroup
	for _, s := range sessions {
		wg.Go(func() { m.end(s) })
	}
	wg.Wait()
}

// servePhoto answers the TV: /cast/<token>/<index>.jpg.
func (m *Manager) servePhoto(w http.ResponseWriter, r *http.Request) {
	s := m.byToken(r.PathValue("token"))
	name := r.PathValue("name")
	index, err := strconv.Atoi(strings.TrimSuffix(name, ".jpg"))
	if s == nil || err != nil || index < 0 || index >= len(s.photos) {
		http.NotFound(w, r)
		return
	}
	s.mu.Lock()
	body := s.rendered
	if index != s.index {
		body = nil
	}
	s.mu.Unlock()
	if body == nil {
		if body, err = s.source(r.Context(), s.caller, s.photos[index]); err != nil {
			http.NotFound(w, r)
			return
		}
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("transferMode.dlna.org", "Interactive")
	w.Header().Set("contentFeatures.dlna.org", photoFeatures)
	http.ServeContent(w, r, name, time.Time{}, bytes.NewReader(body))
}

func (m *Manager) byToken(token string) *session {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, s := range m.sessions {
		if subtle.ConstantTimeCompare([]byte(s.token), []byte(token)) == 1 {
			return s
		}
	}
	return nil
}

// localAddrTo returns this machine's address on the network host is on, the
// one that host can reach it back at.
func localAddrTo(host string) (string, error) {
	// Connecting a UDP socket sends nothing; it only picks the route.
	conn, err := net.Dial("udp4", net.JoinHostPort(host, "9"))
	if err != nil {
		return "", err
	}
	defer conn.Close()
	return conn.LocalAddr().(*net.UDPAddr).IP.String(), nil
}

// newToken returns an unguessable, URL-safe token: it alone opens the photos.
func newToken() (string, error) {
	var buf [32]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return "", fmt.Errorf("make a cast token: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(buf[:]), nil
}
