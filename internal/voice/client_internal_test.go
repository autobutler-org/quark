package voice

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/coder/websocket"
	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
	"google.golang.org/protobuf/encoding/protowire"
)

// Field numbers in livekit_rtc.proto, version 1.14. The tests read and write
// the few messages they need by number, so LiveKit's protocol module stays
// out of go.mod.
const (
	reqOffer, reqAnswer, reqTrickle, reqAddTrack                     = 1, 2, 3, 4
	resJoin, resAnswer, resOffer, resTrickle, resPublished, resLeave = 1, 2, 3, 4, 6, 8
	resRequestResponse                                               = 22

	toPublisher, toSubscriber = 0, 1
)

// message is one protobuf message's fields, the last of each number.
type message map[protowire.Number]field

type field struct {
	bytes  []byte
	varint uint64
}

func decode(raw []byte) message {
	m := message{}
	for len(raw) > 0 {
		num, typ, n := protowire.ConsumeTag(raw)
		if n < 0 {
			return m
		}
		raw = raw[n:]
		var f field
		switch typ {
		case protowire.BytesType:
			f.bytes, n = protowire.ConsumeBytes(raw)
		case protowire.VarintType:
			f.varint, n = protowire.ConsumeVarint(raw)
		default:
			n = protowire.ConsumeFieldValue(num, typ, raw)
		}
		if n < 0 {
			return m
		}
		raw = raw[n:]
		m[num] = f
	}
	return m
}

func putBytes(num protowire.Number, value []byte) []byte {
	return protowire.AppendBytes(protowire.AppendTag(nil, num, protowire.BytesType), value)
}

func putInt(num protowire.Number, value uint64) []byte {
	return protowire.AppendVarint(protowire.AppendTag(nil, num, protowire.VarintType), value)
}

func concat(parts ...[]byte) []byte {
	var out []byte
	for _, part := range parts {
		out = append(out, part...)
	}
	return out
}

// dial opens the signaling connection an app opens: at the url the join
// answered with, signed in as cookie, carrying token.
func dial(ctx context.Context, base, token string, cookie *http.Cookie, extra url.Values) (*websocket.Conn, *http.Response, error) {
	query := url.Values{"access_token": {token}, "protocol": {"16"}, "auto_subscribe": {"1"}}
	for key, values := range extra {
		query[key] = values
	}
	header := http.Header{}
	if cookie != nil {
		header.Set("Cookie", cookie.String())
	}
	conn, resp, err := websocket.Dial(ctx, base+"rtc?"+query.Encode(), &websocket.DialOptions{HTTPHeader: header})
	if err == nil {
		conn.SetReadLimit(1 << 20)
	}
	return conn, resp, err
}

// app is one app in a room.
type app struct {
	t    *testing.T
	ctx  context.Context
	conn *websocket.Conn
	peer [2]*webrtc.PeerConnection

	mu sync.Mutex
	// early is each peer's candidates that came before its description.
	early [2][]webrtc.ICECandidateInit
	// received is every byte the signaling connection brought.
	received []byte
	heard    []string

	joined, published, refused, ended chan message
}

// connect joins the signaling connection and answers what it asks.
func connect(t *testing.T, base, token string, cookie *http.Cookie, extra url.Values) *app {
	t.Helper()
	return connectOver(t, nil, base, token, cookie, extra)
}

// connectOver is connect with the sound going over a line of the test's own.
func connectOver(t *testing.T, over *line, base, token string, cookie *http.Cookie, extra url.Values) *app {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	conn, resp, err := dial(ctx, base, token, cookie, extra)
	if err != nil {
		cancel()
		if resp != nil {
			body, _ := io.ReadAll(resp.Body)
			t.Logf("answered %s", body)
		}
		t.Fatalf("open the signaling connection: %v", err)
	}
	c := &app{
		t: t, ctx: ctx, conn: conn,
		joined: make(chan message, 1), published: make(chan message, 8), refused: make(chan message, 8), ended: make(chan message, 1),
	}
	var engine webrtc.SettingEngine
	// Loopback alone: with every address of a developer's machine on both
	// sides, pion's ICE sometimes never settles on a pair.
	engine.SetIncludeLoopbackCandidate(true)
	engine.SetIPFilter(net.IP.IsLoopback)
	engine.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	if over != nil {
		// cspell:ignore ICEUDP
		engine.SetICEUDPMux(webrtc.NewICEUDPMux(nil, over))
	}
	api := webrtc.NewAPI(webrtc.WithSettingEngine(engine), webrtc.WithMediaEngine(opusOnly(t)))
	for target := range c.peer {
		peer, err := api.NewPeerConnection(webrtc.Configuration{})
		if err != nil {
			t.Fatal(err)
		}
		peer.OnICECandidate(func(candidate *webrtc.ICECandidate) {
			if candidate != nil {
				raw, _ := json.Marshal(candidate.ToJSON())
				c.send(reqTrickle, concat(putBytes(1, raw), putInt(2, uint64(target))))
			}
		})
		c.peer[target] = peer
	}
	c.peer[toSubscriber].OnTrack(func(track *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
		for {
			packet, _, err := track.ReadRTP()
			if err != nil {
				return
			}
			c.mu.Lock()
			c.heard = append(c.heard, string(packet.Payload))
			c.mu.Unlock()
		}
	})
	go c.read()
	t.Cleanup(func() {
		cancel()
		_ = conn.CloseNow()
		for _, peer := range c.peer {
			_ = peer.Close()
		}
	})
	return c
}

func opusOnly(t *testing.T) *webrtc.MediaEngine {
	t.Helper()
	media := &webrtc.MediaEngine{}
	err := media.RegisterCodec(webrtc.RTPCodecParameters{RTPCodecCapability: opus, PayloadType: 111}, webrtc.RTPCodecTypeAudio)
	if err != nil {
		t.Fatal(err)
	}
	return media
}

var opus = webrtc.RTPCodecCapability{MimeType: webrtc.MimeTypeOpus, ClockRate: 48000, Channels: 2}

func (c *app) send(kind protowire.Number, body []byte) {
	_ = c.conn.Write(c.ctx, websocket.MessageBinary, putBytes(kind, body))
}

func (c *app) read() {
	defer close(c.ended)
	defer c.conn.CloseNow()
	for {
		_, raw, err := c.conn.Read(c.ctx)
		if err != nil {
			return
		}
		c.mu.Lock()
		c.received = append(c.received, raw...)
		c.mu.Unlock()
		for kind, value := range decode(raw) {
			body := decode(value.bytes)
			switch kind {
			case resJoin:
				c.joined <- body
			case resOffer:
				c.describe(toSubscriber, webrtc.SDPTypeOffer, string(body[2].bytes))
				answer, err := c.peer[toSubscriber].CreateAnswer(nil)
				if err == nil {
					err = c.peer[toSubscriber].SetLocalDescription(answer)
				}
				if err != nil {
					c.t.Errorf("answer LiveKit's offer: %v", err)
					return
				}
				c.send(reqAnswer, concat(putBytes(1, []byte("answer")), putBytes(2, []byte(answer.SDP)), putInt(3, body[3].varint)))
			case resAnswer:
				c.describe(toPublisher, webrtc.SDPTypeAnswer, string(body[2].bytes))
			case resTrickle:
				var candidate webrtc.ICECandidateInit
				if json.Unmarshal(body[1].bytes, &candidate) == nil {
					c.candidate(int(body[2].varint), candidate)
				}
			case resPublished:
				c.published <- body
			case resRequestResponse:
				c.refused <- body
			case resLeave:
				return
			}
		}
	}
}

func (c *app) describe(target int, kind webrtc.SDPType, sdp string) {
	if err := c.peer[target].SetRemoteDescription(webrtc.SessionDescription{Type: kind, SDP: sdp}); err != nil {
		c.t.Errorf("take LiveKit's %s: %v", kind, err)
		return
	}
	for _, candidate := range c.early[target] {
		_ = c.peer[target].AddICECandidate(candidate)
	}
	c.early[target] = nil
}

func (c *app) candidate(target int, candidate webrtc.ICECandidateInit) {
	if c.peer[target].RemoteDescription() == nil {
		c.early[target] = append(c.early[target], candidate)
		return
	}
	_ = c.peer[target].AddICECandidate(candidate)
}

// announce asks to publish a microphone.
func (c *app) announce(cid string) {
	const microphone = 2
	c.send(reqAddTrack, concat(putBytes(1, []byte(cid)), putBytes(2, []byte("mic")), putInt(8, microphone), putInt(13, 1)))
}

// talk publishes a microphone and sends a numbered packet that starts with
// says every 20 ms until the test ends.
func (c *app) talk(says string) {
	c.t.Helper()
	track, err := webrtc.NewTrackLocalStaticRTP(opus, "mic-"+says, "stream-"+says)
	if err != nil {
		c.t.Fatal(err)
	}
	c.announce(track.ID())
	receive(c.t, c.published, "the microphone to be accepted")
	publisher := c.peer[toPublisher]
	if _, err := publisher.AddTrack(track); err != nil {
		c.t.Fatal(err)
	}
	offer, err := publisher.CreateOffer(nil)
	if err != nil {
		c.t.Fatal(err)
	}
	if err := publisher.SetLocalDescription(offer); err != nil {
		c.t.Fatal(err)
	}
	c.send(reqOffer, concat(putBytes(1, []byte("offer")), putBytes(2, []byte(offer.SDP)), putInt(3, 1)))
	go func() {
		tick := time.NewTicker(20 * time.Millisecond)
		defer tick.Stop()
		for n := uint16(1); ; n++ {
			select {
			case <-c.ctx.Done():
				return
			case <-tick.C:
			}
			_ = track.WriteRTP(&rtp.Packet{
				Header:  rtp.Header{Version: 2, SequenceNumber: n, Timestamp: uint32(n) * 960},
				Payload: spoken(says, n),
			})
		}
	}()
}

// spoken is a packet's payload: like sealed sound, it is not valid Opus.
func spoken(says string, n uint16) []byte {
	return append([]byte(says), byte(n>>8), byte(n), 0xff, 0x00, 0xfe)
}

// count is how many packets c has heard.
func (c *app) count() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.heard)
}

// hears waits for more packets and fails if any isn't one says sent.
func (c *app) hears(says string) {
	c.t.Helper()
	from := c.count()
	testkit.Eventually(c.t, 15*time.Second, func() bool { return c.count() >= from+10 })
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, payload := range c.heard {
		rest, ok := strings.CutPrefix(payload, says)
		if !ok || len(rest) != 5 || payload != string(spoken(says, uint16(rest[0])<<8|uint16(rest[1]))) {
			c.t.Fatalf("heard %x, which %q never sent", payload, says)
		}
	}
}

// silent fails unless c soon stops hearing anything: half a second with
// nothing, where a packet comes every 20 ms.
func (c *app) silent() {
	c.t.Helper()
	last, since := c.count(), time.Now()
	testkit.Eventually(c.t, 2*time.Second, func() bool {
		if now := c.count(); now != last {
			last, since = now, time.Now()
		}
		return time.Since(since) >= 500*time.Millisecond
	})
}

func receive(t *testing.T, from <-chan message, what string) message {
	t.Helper()
	select {
	case m := <-from:
		return m
	case <-time.After(15 * time.Second):
		t.Fatalf("timed out waiting for %s", what)
		return nil
	}
}
