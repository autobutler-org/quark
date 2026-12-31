package voice

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os/exec"
	"regexp"
	"runtime"
	"strconv"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
)

const (
	// binary is the program Quark looks for on PATH.
	binary = "livekit-server"
	// MinVersion is the oldest LiveKit Quark works with, in the 1.x line.
	MinVersion = "1.14.1"

	startTimeout = 15 * time.Second
	callTimeout  = 5 * time.Second
	// roomIdle is how many seconds LiveKit keeps a room nobody is in. It
	// outlasts a token and RoomGrace, so a connection that dropped still
	// finds its room.
	roomIdle = 90
)

var (
	errNotFound = errors.New("not found")
	versionLine = regexp.MustCompile(`version (\d+)\.(\d+)\.(\d+)`)
)

// Find returns the path and version of the livekit-server on PATH, and an
// error when there is none or it isn't MinVersion or later in 1.x.
func Find(ctx context.Context) (path, version string, err error) {
	path, err = exec.LookPath(binary)
	if err != nil {
		return "", "", fmt.Errorf("%s is not on PATH", binary)
	}
	ctx, cancel := context.WithTimeout(ctx, callTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, "--version")
	cmd.Env = []string{}
	out, err := cmd.Output()
	if err != nil {
		return path, "", fmt.Errorf("%s does not run: %w", path, err)
	}
	version, ok := supported(string(out))
	if !ok {
		return path, version, fmt.Errorf("%s is version %q; Quark needs %s or later in the 1.x line", path, version, MinVersion)
	}
	return path, version, nil
}

// supported reads the version out of livekit-server --version, and reports
// whether Quark works with it.
func supported(out string) (version string, ok bool) {
	m := versionLine.FindStringSubmatch(out)
	if m == nil {
		return "", false
	}
	minor, _ := strconv.Atoi(m[2])
	patch, _ := strconv.Atoi(m[3])
	return m[1] + "." + m[2] + "." + m[3], m[1] == "1" && (minor > 14 || minor == 14 && patch >= 1)
}

// livekit is one running livekit-server.
type livekit struct {
	secret string
	// public is the address it offers besides this machine's own, or "".
	public string
	// api is where it answers, on loopback. Its path is "/": JoinPath makes a
	// relative path of an empty one.
	api *url.URL
	// kill stops it, and done closes once it is gone.
	kill context.CancelFunc
	done chan struct{}
	// connected is each connected chat.RoomJoin's LiveKit session id.
	connected sync.Map
	// hearing is held while connected is brought up to date, by one event or
	// by one check.
	hearing sync.Mutex
}

// idle reports whether nobody is connected.
func (lk *livekit) idle() bool {
	idle := true
	lk.connected.Range(func(any, any) bool {
		idle = false
		return false
	})
	return idle
}

// config is LiveKit's configuration in JSON, which its YAML reader takes.
// public is an address to offer besides this machine's own, or "".
func config(secret string, apiPort, mediaPort int, hook, public string) string {
	type m = map[string]any
	// Marshaling strings, numbers and booleans can't fail.
	raw, _ := json.Marshal(m{
		"port":           apiPort,
		"bind_addresses": []string{"127.0.0.1"},
		"keys":           m{apiKey: secret},
		"rtc": m{
			"udp_port":        mediaPort,
			"tcp_port":        0,
			"use_external_ip": false,
			"node_ip":         public,
			// Without it the public address takes the place of the home
			// network's and loopback's, which remote access needs.
			"advertise_internal_ip": public != "",
			// Lite only answers, so it never sends to an address someone
			// merely claimed, unless their client asks for full ICE.
			"use_ice_lite":              true,
			"enable_loopback_candidate": true,
			// Left out, LiveKit names Google's and Twilio's servers to every
			// client.
			"stun_servers": []string{net.JoinHostPort(ownAddress(), strconv.Itoa(mediaPort))},
			// Off, LiveKit goes on sending the smallest pictures over a
			// connection that can't carry them, and the sound suffers.
			"congestion_control": m{"allow_pause": true},
		},
		"turn": m{"enabled": false},
		"room": m{
			"auto_create": false,
			// VP8 is the one video codec every app and browser can send and
			// play. RTX is how a lost piece of a picture is sent again.
			"enabled_codecs":    []m{{"mime": "audio/opus"}, {"mime": "video/vp8"}, {"mime": "video/rtx"}},
			"max_participants":  chat.MaxRoomMembers,
			"empty_timeout":     roomIdle,
			"departure_timeout": roomIdle,
		},
		"webhook": m{"api_key": apiKey, "urls": []string{hook}},
	})
	return string(raw)
}

// ownAddress is this Quark's first address on the home network, or loopback
// without one.
func ownAddress() string {
	for _, host := range tlsutil.LANAddresses() {
		if net.ParseIP(host) != nil {
			return host
		}
	}
	return "127.0.0.1"
}

// start runs livekit-server until ctx is done and returns once it answers.
// onEvent gets its webhooks, and onExit runs when it is gone, even when start
// failed. exits counts it until then.
func start(ctx context.Context, mediaPort int, public string, exits *sync.WaitGroup, onEvent func(*livekit, event), onExit func(*livekit)) (*livekit, error) {
	path, _, err := Find(ctx)
	if err != nil {
		return nil, err
	}
	apiPort, err := freePort()
	if err != nil {
		return nil, err
	}
	hooks, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	ctx, kill := context.WithCancel(ctx)
	lk := &livekit{
		secret: rand.Text() + rand.Text(),
		public: public,
		api:    &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", strconv.Itoa(apiPort)), Path: "/"},
		kill:   kill,
		done:   make(chan struct{}),
	}
	hookServer := &http.Server{
		Handler:           lk.webhook(onEvent),
		ReadHeaderTimeout: callTimeout,
	}
	go func() { _ = hookServer.Serve(hooks) }()

	cmd := exec.CommandContext(ctx, path)
	// The whole environment: nothing of Quark's own, such as the database's
	// password, and no variable of LiveKit's that would override this. Its
	// output is dropped, because it names rooms, accounts and addresses.
	cmd.Env = []string{"LIVEKIT_CONFIG=" + config(lk.secret, apiPort, mediaPort, "http://"+hooks.Addr().String(), public)}
	cmd.SysProcAttr = childAttr()
	started := make(chan error, 1)
	exits.Go(func() {
		// Never unlocked: see childAttr.
		runtime.LockOSThread()
		err := cmd.Start()
		started <- err
		if err == nil {
			_ = cmd.Wait()
		}
		kill()
		_ = hookServer.Close()
		close(lk.done)
		onExit(lk)
	})
	if err := <-started; err != nil {
		return nil, errors.New("livekit-server could not be started")
	}
	if err := lk.ready(ctx); err != nil {
		kill()
		return nil, err
	}
	return lk, nil
}

// freePort is a TCP port nothing on loopback is using.
// ponytail: another program could take it before LiveKit does. The start then
// fails and the next join tries another.
func freePort() (int, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port, nil
}

// ready waits until LiveKit answers.
func (lk *livekit) ready(ctx context.Context) error {
	ctx, cancel := context.WithTimeout(ctx, startTimeout)
	defer cancel()
	for {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, lk.api.String(), nil)
		if err != nil {
			return err
		}
		if resp, err := client.Do(req); err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return nil
			}
		}
		select {
		case <-lk.done:
			return errors.New("livekit-server stopped while starting; its UDP port may be in use")
		case <-ctx.Done():
			return errors.New("livekit-server did not answer in time")
		case <-time.After(50 * time.Millisecond):
		}
	}
}

// client talks to LiveKit on loopback, whatever proxy the environment names.
var client = &http.Client{Transport: &http.Transport{}}

// call makes one RoomService request. Its errors carry no room or account.
func (lk *livekit) call(ctx context.Context, method string, access grant, body map[string]any) error {
	return lk.ask(ctx, method, access, body, nil)
}

// ask is call, with the answer read into into unless that is nil.
func (lk *livekit) ask(ctx context.Context, method string, access grant, body map[string]any, into any) error {
	ctx, cancel := context.WithTimeout(ctx, callTimeout)
	defer cancel()
	raw, err := json.Marshal(body)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		lk.api.JoinPath("twirp", "livekit.RoomService", method).String(), bytes.NewReader(raw))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+sign(lk.secret, "", access, time.Now()))
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
		if into == nil {
			return nil
		}
		return json.NewDecoder(io.LimitReader(resp.Body, maxEventBytes)).Decode(into)
	case http.StatusNotFound:
		return errNotFound
	default:
		return fmt.Errorf("LiveKit answered %s with %d", method, resp.StatusCode)
	}
}
