package voice

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/authutil"
)

const (
	// clientsEnv is the commands TestClients runs, one a line, all at once.
	// Each is one client: an app, or a browser with a page of its own, running
	// integration_test/voice_rooms_test.dart against clientsAddress.
	// scripts/test-voice-clients.bash sets it.
	clientsEnv = "QUARK_VOICE_CLIENTS"
	// clientsWebEnv is the folder of the web app the browsers load.
	clientsWebEnv = "QUARK_VOICE_CLIENTS_WEB"
	// clientsIdleEnv is for how many seconds they leave the room alone.
	clientsIdleEnv = "QUARK_VOICE_CLIENTS_IDLE"
	// clientsAddress is fixed so a built app can be run again.
	clientsAddress = "127.0.0.1:41985"
)

// TestClients puts real clients in one room of a real Quark (#5980). They find
// out for themselves who hears whom, and report it here.
func TestClients(t *testing.T) {
	commands := strings.Split(strings.TrimSpace(os.Getenv(clientsEnv)), "\n")
	if commands[0] == "" {
		t.Skip("run `make test/voice`")
	}
	idle, _ := strconv.Atoi(os.Getenv(clientsIdleEnv))
	q := newLiveQuark(t)
	listener, err := net.Listen("tcp", clientsAddress)
	if err != nil {
		t.Fatalf("another voice test is running: %v", err)
	}
	room := newClientRoom(q, len(commands), idle)
	server := httptest.NewUnstartedServer(room)
	_ = server.Listener.Close()
	server.Listener = listener
	server.Start()
	t.Cleanup(server.CloseClientConnections)

	ctx, stop := context.WithCancel(t.Context())
	var clients sync.WaitGroup
	ended := make(chan string, len(commands))
	for i, command := range commands {
		profile := t.TempDir()
		clients.Go(func() {
			cmd := exec.CommandContext(ctx, "bash", "-c", command)
			cmd.Dir = "../.."
			cmd.Env = append(os.Environ(), "VOICE_CLIENT_PROFILE="+profile)
			cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
			// Asked first, so that a browser takes its helpers with it.
			cmd.Cancel = func() error { return cmd.Process.Signal(os.Interrupt) }
			cmd.WaitDelay = 5 * time.Second
			err := cmd.Run()
			ended <- fmt.Sprintf("client %d ended too soon: %v", i+1, err)
		})
	}
	defer clients.Wait()
	defer stop()

	limit := time.After(4*time.Minute + time.Duration(idle)*time.Second)
	for range commands {
		select {
		case report := <-room.reports:
			if report.problem == "" {
				t.Logf("%s: passed", report.name)
				continue
			}
			t.Errorf("%s: %s", report.name, report.problem)
		case why := <-ended:
			t.Error(why)
		case <-limit:
			t.Errorf("not every client reported; the room has %v", room.people)
		}
		t.Logf("Quark logged:\n%s", q.logged)
		return
	}
}

// clientReport is how a client's test went: problem is empty if it passed.
type clientReport struct{ name, problem string }

// clientRoom is what the clients talk to. A client has no account of its own,
// so its requests are signed in here, as whoever it says it is.
type clientRoom struct {
	http.Handler
	q *quark
	// expected is how many clients there are, and idle for how many seconds
	// they leave the room alone.
	expected, idle int
	reports        chan clientReport

	mu      sync.Mutex
	channel int64
	people  []string
	cookies map[int64]*http.Cookie
	// steps is who has come to each step of the test.
	steps map[string]map[string]bool
}

func newClientRoom(q *quark, expected, idle int) *clientRoom {
	mux := http.NewServeMux()
	r := &clientRoom{
		Handler: mux, q: q, expected: expected, idle: idle, reports: make(chan clientReport, expected),
		channel: q.channel("voice"), cookies: map[int64]*http.Cookie{}, steps: map[string]map[string]bool{},
	}
	mux.HandleFunc("POST /enter", r.enter)
	mux.HandleFunc("POST /join", r.join)
	mux.HandleFunc("GET /members", r.members)
	mux.HandleFunc("POST /leave", r.leave)
	mux.HandleFunc("POST /remove", r.remove)
	mux.HandleFunc("POST /step", r.step)
	mux.HandleFunc("POST /report", r.report)
	mux.HandleFunc(chat.SignalPath, r.signal)
	if web := os.Getenv(clientsWebEnv); web != "" {
		mux.Handle("/", http.FileServer(http.Dir(web)))
	}
	return r
}

// enter names a client after what it runs on, and signs it up.
func (r *clientRoom) enter(w http.ResponseWriter, req *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	name := fmt.Sprintf("%s-%d", req.FormValue("on"), len(r.people)+1)
	r.people = append(r.people, name)
	id := testkit.CreateUserWithAuthKey(r.q.T, r.q.database, name, "pass-"+name).ID
	login, err := authutil.Login(r.q.Context(), r.q.database.Queries, authutil.LoginParams{Username: name, AuthKey: dbtest.AuthKey("pass-" + name)})
	if err != nil {
		r.q.Error(err)
	}
	r.q.users[name], r.q.cookies[name] = id, testkit.SessionCookie(login.SessionToken)
	r.cookies[id] = r.q.cookies[name]
	r.q.expect(http.StatusOK, http.MethodPut, "/chat/channels/"+roomName(r.channel)+"/members", "bob",
		map[string]any{"userId": id, "permissions": talks}, nil)
	answer(w, map[string]any{"name": name, "idleSeconds": r.idle})
}

// step says a client has come to a step, and answers with everyone once all
// of them have, and with null until then.
func (r *clientRoom) step(w http.ResponseWriter, req *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	step := req.FormValue("step")
	if r.steps[step] == nil {
		r.steps[step] = map[string]bool{}
	}
	r.steps[step][req.FormValue("as")] = true
	if len(r.steps[step]) < r.expected {
		answer(w, nil)
		return
	}
	answer(w, r.people)
}

func (r *clientRoom) report(w http.ResponseWriter, req *http.Request) {
	r.reports <- clientReport{name: req.FormValue("as"), problem: req.FormValue("problem")}
	answer(w, true)
}

func (r *clientRoom) join(w http.ResponseWriter, req *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	name := req.FormValue("as")
	raw := make([]byte, chat.JoinIDBytes)
	_, _ = rand.Read(raw)
	joinID := base64.StdEncoding.EncodeToString(raw)
	var joined chat.JoinRoomResult
	r.q.expect(http.StatusOK, http.MethodPost, "/chat/channels/"+roomName(r.channel)+"/room/join", name,
		map[string]any{"joinId": joinID, "announcement": "c2VhbGVk"}, &joined)
	answer(w, map[string]any{
		"url": "http://" + req.Host + joined.URL, "token": joined.Token, "joinId": joinID,
		"identity": identity(chat.RoomJoin{UserID: r.q.users[name], JoinID: joinID}),
	})
}

// members is the identity of everyone in the room, by name.
func (r *clientRoom) members(w http.ResponseWriter, _ *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	names := map[int64]string{}
	for name, id := range r.q.users {
		names[id] = name
	}
	var room chat.Room
	response := testkit.DoCookie(r.q.engine, http.MethodGet, "/api/v1/chat/channels/"+roomName(r.channel)+"/room", r.q.cookies["bob"], nil)
	if err := json.Unmarshal(response.Body.Bytes(), &room); err != nil {
		r.q.Error(err)
	}
	all := map[string]string{}
	for _, m := range room.Members {
		all[names[m.UserID]] = identity(chat.RoomJoin{UserID: m.UserID, JoinID: m.JoinID})
	}
	answer(w, all)
}

func (r *clientRoom) leave(w http.ResponseWriter, req *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.q.expect(http.StatusNoContent, http.MethodPost, "/chat/channels/"+roomName(r.channel)+"/room/leave",
		req.FormValue("as"), map[string]any{"joinId": req.FormValue("joinId")}, nil)
	answer(w, true)
}

// remove has bob take a client out.
func (r *clientRoom) remove(w http.ResponseWriter, req *http.Request) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.q.expect(http.StatusNoContent, http.MethodPost, "/chat/channels/"+roomName(r.channel)+"/room/remove", "bob",
		map[string]any{"userId": r.q.users[req.FormValue("as")], "joinId": req.FormValue("joinId")}, nil)
	answer(w, true)
}

// signal passes a signaling request to the Quark, signed in as the account
// its token is for.
func (r *clientRoom) signal(w http.ResponseWriter, req *http.Request) {
	_, payload, _ := strings.Cut(req.FormValue("access_token"), ".")
	payload, _, _ = strings.Cut(payload, ".")
	raw, _ := base64.RawURLEncoding.DecodeString(payload)
	var c claims
	_ = json.Unmarshal(raw, &c)
	user, _, _ := strings.Cut(c.Subject, ":")
	id, _ := strconv.ParseInt(user, 10, 64)
	r.mu.Lock()
	cookie := r.cookies[id]
	r.mu.Unlock()
	if cookie != nil {
		req.AddCookie(cookie)
	}
	r.q.engine.ServeHTTP(w, req)
}

func answer(w http.ResponseWriter, body any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(body)
}
