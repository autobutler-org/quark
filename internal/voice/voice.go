// Package voice passes the sound and pictures of chat's voice rooms along with
// LiveKit (#5935, #5845). Quark starts livekit-server when the first person joins a room and
// stops it when Quark stops. LiveKit's API and signaling listen on loopback
// alone; an app reaches the signaling through ServeSignal, after Quark's own
// sign-in check. Only its one UDP port, for the media, is open to the network.
//
// The apps encrypt the media, so neither Quark nor LiveKit can play it. Room members, tokens and addresses are never logged.
package voice

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
)

const (
	// tokenLife is how long a token opens its room for.
	tokenLife = time.Minute
	// maxEventBytes caps a webhook's body, and a list of a room's people.
	maxEventBytes = 1 << 20
	// checkEvery is how often the rooms are compared with LiveKit's. Someone
	// whose end went unheard is off the list after this and chat.RoomGrace.
	checkEvery = 15 * time.Second
	// revokeWithin is how long LiveKit may go on failing to apply a change of
	// access before it is stopped. The first retry comes after revokeRetry,
	// and each later one waits twice as long.
	revokeWithin = 2 * time.Second
	revokeRetry  = 125 * time.Millisecond
)

// Server runs LiveKit and is the chat.RoomAudio in front of it.
type Server struct {
	port int
	// address is the operator's public IP address or hostname, or "".
	address string
	// lookup is net.Resolver.LookupNetIP.
	lookup func(ctx context.Context, network, host string) ([]netip.Addr, error)
	// rooms is who is in each room. Follow sets it before the first join.
	rooms *chat.RoomTracker
	// ctx ends when Close is called, and every livekit-server with it.
	ctx  context.Context
	stop context.CancelFunc
	// exits counts the running processes, and the changes of access under way.
	exits sync.WaitGroup

	// mu is held while LiveKit starts, so one join starts it and the others
	// wait.
	mu   sync.Mutex
	live *livekit
}

var _ chat.RoomAudio = (*Server)(nil)

// NewServer returns a server that starts nothing until someone joins a room.
// port is the UDP port the sound uses. address is the public IP address or
// hostname callers outside send it to, or "" to offer only this machine's own
// addresses.
func NewServer(port int, address string) *Server {
	ctx, stop := context.WithCancel(context.Background())
	return &Server{port: port, address: address, lookup: net.DefaultResolver.LookupNetIP, ctx: ctx, stop: stop}
}

// Follow has the server tell rooms who connects and disconnects. Call it
// before anyone joins.
func (s *Server) Follow(rooms *chat.RoomTracker) { s.rooms = rooms }

// Close stops LiveKit for good and returns once it is gone.
func (s *Server) Close() {
	if s == nil {
		return
	}
	s.stop()
	// A start under way sees ctx end; none begins after this.
	s.mu.Lock()
	s.live = nil
	s.mu.Unlock()
	s.exits.Wait()
}

// Open implements chat.RoomAudio.
func (s *Server) Open(ctx context.Context, join chat.RoomJoin, canTalk bool) (string, error) {
	lk, err := s.running(join.UserID)
	if err != nil {
		log.Printf("[voice] cannot start LiveKit: %v", err)
		return "", chat.ErrVoiceUnavailable
	}
	room := roomName(join.ChannelID)
	if err := lk.call(ctx, "CreateRoom", grant{RoomCreate: true}, map[string]any{
		"name":             room,
		"maxParticipants":  chat.MaxRoomMembers,
		"emptyTimeout":     roomIdle,
		"departureTimeout": roomIdle,
	}); err != nil {
		return "", err
	}
	video := grant{RoomJoin: true, Room: room, CanSubscribe: true, CanPublish: canTalk, CanPublishSources: []string{"microphone", "camera"}}
	return sign(lk.secret, identity(join), video, time.Now()), nil
}

// running returns the LiveKit process for userID to join, starting one if
// there is none. LiveKit reads its public address only as it starts, so one
// whose address has changed is replaced, unless that would cut someone off.
func (s *Server) running(userID int64) (*livekit, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.live != nil && (s.address == "" || !s.live.idle() || s.rooms.Others(userID)) {
		return s.live, nil
	}
	public, err := s.publicAddress()
	if old := s.live; old != nil {
		if err != nil || public == old.public {
			return old, nil
		}
		log.Print("[voice] the address in QUARK_VOICE_ADDRESS changed; restarting LiveKit")
		// Cleared first, so exited leaves the rooms alone.
		s.live = nil
		old.kill()
		<-old.done
	} else if err != nil {
		log.Printf("[voice] not offering QUARK_VOICE_ADDRESS to callers: %v", err)
	}
	if s.ctx.Err() != nil {
		return nil, errors.New("the Quark is stopping")
	}
	lk, err := start(s.ctx, s.port, public, &s.exits, s.heard, s.exited)
	if err != nil {
		return nil, err
	}
	s.live = lk
	go s.keepChecking(lk)
	return lk, nil
}

// current is the running LiveKit, or nil.
func (s *Server) current() *livekit {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.live
}

// exited forgets a LiveKit that is gone and empties the rooms, unless Quark
// is stopping. The next join starts another.
func (s *Server) exited(lk *livekit) {
	s.mu.Lock()
	wasLive := s.live == lk
	if wasLive {
		s.live = nil
	}
	s.mu.Unlock()
	if !wasLive || s.ctx.Err() != nil {
		return
	}
	log.Print("[voice] LiveKit stopped; it starts again at the next join")
	s.rooms.Empty()
}

// Remove implements chat.RoomAudio.
func (s *Server) Remove(join chat.RoomJoin) { s.revoke(join) }

// SetCanTalk implements chat.RoomAudio.
func (s *Server) SetCanTalk(join chat.RoomJoin, _ bool) { s.revoke(join) }

// revoke has LiveKit allow a join what its room does now, in the background:
// the caller may hold a lock that others join or leave under.
func (s *Server) revoke(join chat.RoomJoin) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if lk := s.live; lk != nil {
		// Counted under mu, so Close, which clears live first, waits for it.
		s.exits.Go(func() { s.enforce(lk, join) })
	}
}

// enforce removes a join its room no longer holds, and sets whether one it
// holds may talk. It reads the room anew for each try, and again after one
// that worked, so a try that was overtaken by another change of access never
// has the last word.
//
// Someone who isn't connected is fine: ServeSignal refuses their token. Any
// other failure is tried again for revokeWithin. After that they would go on
// listening or talking, so it stops LiveKit instead, and everyone rejoins
// under the permissions they have now.
func (s *Server) enforce(lk *livekit, join chat.RoomJoin) {
	room := roomName(join.ChannelID)
	began := time.Now()
	wait := revokeRetry
	for {
		canTalk, held := s.rooms.Holds(join)
		method, body := "RemoveParticipant", map[string]any{"room": room, "identity": identity(join)}
		if held {
			method = "UpdateParticipant"
			body["permission"] = map[string]any{
				"canSubscribe":      true,
				"canPublish":        canTalk,
				"canPublishData":    false,
				"canPublishSources": []string{"MICROPHONE", "CAMERA"},
			}
		}
		err := lk.call(s.ctx, method, grant{RoomAdmin: true, Room: room}, body)
		if err == nil || errors.Is(err, errNotFound) {
			if nowTalk, nowHeld := s.rooms.Holds(join); nowTalk == canTalk && nowHeld == held {
				return
			}
			began, wait = time.Now(), revokeRetry
			continue
		}
		if s.ctx.Err() != nil {
			return
		}
		if time.Since(began)+wait > revokeWithin {
			log.Printf("[voice] LiveKit did not apply a change of access, so it is stopped: %v", err)
			lk.kill()
			return
		}
		select {
		case <-lk.done:
			return
		case <-s.ctx.Done():
			return
		case <-time.After(wait):
		}
		wait *= 2
	}
}

// signalPaths are the LiveKit paths an app may reach. Its API is not one.
var signalPaths = map[string]bool{"/rtc": true, "/rtc/validate": true, "/rtc/v1": true, "/rtc/v1/validate": true}

// signalHeaders are the request headers LiveKit gets. The session cookie and
// the caller's address stay behind.
var signalHeaders = []string{
	"Connection", "Upgrade", "User-Agent",
	"Sec-Websocket-Extensions", "Sec-Websocket-Key", "Sec-Websocket-Protocol", "Sec-Websocket-Version",
}

// ServeSignal implements chat.RoomAudio.
func (s *Server) ServeSignal(w http.ResponseWriter, r *http.Request, userID int64, path string) {
	if !signalPaths[path] {
		http.NotFound(w, r)
		return
	}
	query := r.URL.Query()
	token := query.Get("access_token")
	if token == "" {
		token = strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	}
	query.Del("access_token")
	query.Del("token")
	lk := s.current()
	if lk == nil || !s.admits(lk, token, userID) {
		http.Error(w, "this voice room token is not valid; join again", http.StatusForbidden)
		return
	}
	proxy := httputil.ReverseProxy{
		Rewrite: func(p *httputil.ProxyRequest) {
			header := http.Header{}
			for _, name := range signalHeaders {
				if values := p.Out.Header.Values(name); len(values) > 0 {
					header[name] = values
				}
			}
			header.Set("Authorization", "Bearer "+token)
			p.Out.Header = header
			p.Out.Host = ""
			p.Out.URL = lk.api.JoinPath(path)
			p.Out.URL.RawQuery = query.Encode()
		},
		Transport: client.Transport,
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			w.WriteHeader(http.StatusBadGateway)
		},
		ErrorLog: log.New(io.Discard, "", 0),
	}
	proxy.ServeHTTP(w, r)
}

// admits reports whether token connects userID now: it is unexpired and
// theirs, and the join it names is still in its room and may do what it
// allows. LiveKit renews the tokens of the people connected, so one outlives
// a change of access and has to be checked against it.
func (s *Server) admits(lk *livekit, token string, userID int64) bool {
	c, err := verify(lk.secret, token, time.Now())
	if err != nil {
		return false
	}
	join, ok := parseJoin(c.Video.Room, c.Subject)
	canTalk, held := s.rooms.Holds(join)
	return ok && held && join.UserID == userID && (canTalk || !c.Video.CanPublish)
}

// event is a LiveKit webhook, as far as Quark uses it.
type event struct {
	Event string `json:"event"`
	Room  struct {
		Name string `json:"name"`
	} `json:"room"`
	Participant participant `json:"participant"`
}

// participant is one connection to a room.
type participant struct {
	Sid        string `json:"sid"`
	Identity   string `json:"identity"`
	State      string `json:"state"`
	Permission struct {
		CanPublish bool `json:"canPublish"`
	} `json:"permission"`
}

// webhook hands the events LiveKit signed to onEvent.
func (lk *livekit) webhook(onEvent func(*livekit, event)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxEventBytes))
		if err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		sum := sha256.Sum256(body)
		c, err := verify(lk.secret, r.Header.Get("Authorization"), time.Now())
		if err != nil || c.Sha256 != base64.StdEncoding.EncodeToString(sum[:]) {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		var evt event
		if err := json.Unmarshal(body, &evt); err != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		onEvent(lk, evt)
	}
}

// heard passes who connected and disconnected on to the rooms.
func (s *Server) heard(lk *livekit, evt event) {
	lk.hearing.Lock()
	defer lk.hearing.Unlock()
	s.apply(lk, evt)
}

// apply is heard. Call it with lk.hearing held.
func (s *Server) apply(lk *livekit, evt event) {
	join, ok := parseJoin(evt.Room.Name, evt.Participant.Identity)
	if !ok {
		return
	}
	switch evt.Event {
	case "participant_joined":
		lk.connected.Store(join, evt.Participant.Sid)
		s.rooms.Connected(join)
		// Access that changed between ServeSignal's check and now reached
		// nobody in LiveKit.
		if canTalk, held := s.rooms.Holds(join); held && !canTalk && evt.Participant.Permission.CanPublish {
			s.SetCanTalk(join, false)
		}
	case "participant_left":
		// An app that reconnects replaces its own connection, and the old
		// one's end says nothing about the new one.
		if lk.connected.CompareAndDelete(join, evt.Participant.Sid) {
			s.rooms.Disconnected(join)
		}
	}
}

// keepChecking runs check until lk is gone.
func (s *Server) keepChecking(lk *livekit) {
	tick := time.NewTicker(checkEvery)
	defer tick.Stop()
	for {
		select {
		case <-lk.done:
			return
		case <-tick.C:
			s.check(lk)
		}
	}
}

// check compares who is connected with LiveKit's own list, and asks nothing
// while nobody is in a room (#6010). An event can be lost, and LiveKit sends
// participant_joined last for someone who left the moment they connected.
// Someone LiveKit no longer has gets chat.RoomGrace, as they would have.
func (s *Server) check(lk *livekit) {
	// Events wait meanwhile, so none is older than the list and heard after it.
	lk.hearing.Lock()
	defer lk.hearing.Unlock()
	channels := map[int64]bool{}
	for _, channelID := range s.rooms.Occupied() {
		channels[channelID] = true
	}
	lk.connected.Range(func(join, _ any) bool {
		channels[join.(chat.RoomJoin).ChannelID] = true
		return true
	})
	for channelID := range channels {
		room := roomName(channelID)
		var list struct {
			Participants []participant `json:"participants"`
		}
		err := lk.ask(s.ctx, "ListParticipants", grant{RoomAdmin: true, Room: room}, map[string]any{"room": room}, &list)
		if err != nil && !errors.Is(err, errNotFound) {
			continue
		}
		here := map[any]bool{}
		for _, p := range list.Participants {
			here[p.Sid] = true
			join, ok := parseJoin(room, p.Identity)
			if sid, _ := lk.connected.Load(join); !ok || p.State != "ACTIVE" || sid == p.Sid {
				continue
			}
			// The list spells the permission another way than an event does.
			// Taken as given, it is withdrawn from anyone who may not talk.
			p.Permission.CanPublish = true
			evt := event{Event: "participant_joined", Participant: p}
			evt.Room.Name = room
			s.apply(lk, evt)
		}
		lk.connected.Range(func(key, sid any) bool {
			if join := key.(chat.RoomJoin); join.ChannelID == channelID && !here[sid] {
				lk.connected.Delete(join)
				s.rooms.Disconnected(join)
			}
			return true
		})
	}
}
