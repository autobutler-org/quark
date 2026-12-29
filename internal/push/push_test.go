// cspell:words apns

package push_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/gin-gonic/gin"
)

type pushHarness struct {
	database *db.DatabaseSqlc
	engine   *gin.Engine
	bus      *eventbus.Bus
	users    map[string]int64
}

func newPushHarness(t *testing.T, relayURL string) pushHarness {
	t.Helper()
	database := dbtest.NewDB(t)
	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")
	carol := testkit.CreateUser(t, database, "carol")
	users := map[string]int64{
		"alice": alice.ID,
		"bob":   bob.ID,
		"carol": carol.ID,
	}
	bus := eventbus.New()
	engine := testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			if name := c.GetHeader("X-Test-User"); name != "" {
				if uid, ok := users[name]; ok {
					c = ctxutil.With(c, "principal", accessutil.Principal{
						UserID:  uid,
						IsAdmin: name == "alice",
					})
				}
			}
			c.Next()
		}),
		testkit.WithRouter(push.NewRouter(push.Deps{
			Database: database,
			RelayURL: relayURL,
		})),
	)
	return pushHarness{
		database: database,
		engine:   engine,
		bus:      bus,
		users:    users,
	}
}

func (h pushHarness) doJSON(t *testing.T, method, path, user, authHeader, body string, wantStatus int, out any) string {
	t.Helper()
	req := httptest.NewRequest(method, "/api/v1"+path, strings.NewReader(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	if user != "" {
		req.Header.Set("X-Test-User", user)
	}
	if authHeader != "" {
		req.Header.Set("Authorization", authHeader)
	}
	w := httptest.NewRecorder()
	h.engine.ServeHTTP(w, req)
	if w.Code != wantStatus {
		t.Fatalf("%s %s = %d, want %d: %s", method, path, w.Code, wantStatus, w.Body.String())
	}
	if out != nil {
		if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
			t.Fatalf("decode %s: %v", w.Body.String(), err)
		}
	}
	return w.Body.String()
}

func createChannelWithMessage(t *testing.T, h pushHarness, owner, name string, anonymous bool, members []int64) (chat.Channel, chat.Message) {
	t.Helper()
	ctx := context.Background()
	ownerPrincipal := accessutil.Principal{UserID: h.users[owner], IsAdmin: owner == "alice"}
	ch, err := chat.CreateChannel(chat.CreateChannelParams{
		Ctx:       ctx,
		Database:  h.database,
		EventBus:  h.bus,
		Principal: ownerPrincipal,
		Name:      name,
		Anonymous: anonymous,
	})
	if err != nil {
		t.Fatalf("CreateChannel: %v", err)
	}
	for _, uid := range members {
		if _, err := chat.SetMember(chat.SetMemberParams{
			Ctx:         ctx,
			Database:    h.database,
			EventBus:    h.bus,
			Principal:   ownerPrincipal,
			ChannelID:   ch.ID,
			UserID:      uid,
			Permissions: chat.PermReadMessages | chat.PermSendMessages,
		}); err != nil {
			t.Fatalf("SetMember(%d): %v", uid, err)
		}
	}
	if _, err := h.database.Queries.CreateChatChannelKey(ctx, db.CreateChatChannelKeyParams{
		ChannelID: ch.ID,
		Version:   1,
		CreatedBy: sql.NullInt64{Int64: h.users[owner], Valid: true},
	}); err != nil {
		t.Fatalf("CreateChatChannelKey: %v", err)
	}
	ciphertext := bytes.Repeat([]byte{0x42}, chat.MinCiphertextBytes+16)
	res, err := chat.PostMessage(chat.PostMessageParams{
		Ctx:        ctx,
		Database:   h.database,
		EventBus:   h.bus,
		Principal:  ownerPrincipal,
		ChannelID:  ch.ID,
		KeyVersion: 1,
		Ciphertext: ciphertext,
	})
	if err != nil {
		t.Fatalf("PostMessage: %v", err)
	}
	return ch, res.Message
}

func TestResolveRelayURL(t *testing.T) {
	if got, want := push.ResolveRelayURL(""), "https://quark.push.autobutler.org"; got != want {
		t.Errorf("empty = %q, want %q", got, want)
	}
	for _, off := range []string{"off", "OFF", "disabled", "none", "false"} {
		if got := push.ResolveRelayURL(off); got != "" {
			t.Errorf("%q = %q, want empty", off, got)
		}
	}
	if got := push.ResolveRelayURL("https://relay.example.com/"); got != "https://relay.example.com" {
		t.Errorf("custom = %q", got)
	}
}

func TestPushTokensRegisterTransferStatusUnregister(t *testing.T) {
	h := newPushHarness(t, push.DefaultRelayURL)
	apnsToken := strings.Repeat("AB", 32)

	// Invalid platform and token rejected.
	h.doJSON(t, http.MethodPut, "/push/tokens", "alice", "", `{"deviceId":"iphone-1","platform":"android","token":"`+apnsToken+`"}`, http.StatusBadRequest, nil)
	h.doJSON(t, http.MethodPut, "/push/tokens", "alice", "", `{"deviceId":"iphone-1","platform":"ios","token":"not-hex"}`, http.StatusBadRequest, nil)

	// Alice registers token.
	var aliceReg push.RegisterTokenResult
	h.doJSON(t, http.MethodPut, "/push/tokens", "alice", "", `{"deviceId":"iphone-1","platform":"ios","token":"`+apnsToken+`","sandbox":true}`, http.StatusOK, &aliceReg)
	if aliceReg.WakeToken == "" || aliceReg.DeviceID != "iphone-1" || aliceReg.Platform != "ios" {
		t.Fatalf("unexpected register result: %+v", aliceReg)
	}

	// Status reports count without leaking raw token or wake secret.
	var status push.StatusResult
	rawStatus := h.doJSON(t, http.MethodGet, "/push/status", "alice", "", "", http.StatusOK, &status)
	if !status.RelayConfigured || status.RegisteredDevices != 1 {
		t.Fatalf("status = %+v", status)
	}
	if strings.Contains(strings.ToLower(rawStatus), strings.ToLower(apnsToken)) || strings.Contains(rawStatus, aliceReg.WakeToken) {
		t.Fatalf("status leaked secret: %s", rawStatus)
	}

	// Bob signs in on the same physical phone and registers the same APNs token.
	// Ownership transfers cleanly to Bob and Alice's old wake token is immediately invalid.
	var bobReg push.RegisterTokenResult
	h.doJSON(t, http.MethodPut, "/push/tokens", "bob", "", `{"deviceId":"iphone-1","platform":"ios","token":"`+apnsToken+`"}`, http.StatusOK, &bobReg)
	h.doJSON(t, http.MethodGet, "/push/status", "alice", "", "", http.StatusOK, &status)
	if status.RegisteredDevices != 0 {
		t.Fatalf("alice registeredDevices = %d, want 0 after transfer", status.RegisteredDevices)
	}
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+aliceReg.WakeToken, "", http.StatusUnauthorized, nil)
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, nil)

	// Bob unregisters on sign-out -> wake token immediately invalidated.
	h.doJSON(t, http.MethodDelete, "/push/tokens/iphone-1", "bob", "", "", http.StatusNoContent, nil)
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusUnauthorized, nil)
}

func TestPushWakeSummaryFilteringAndDirectMessageNicknames(t *testing.T) {
	h := newPushHarness(t, push.DefaultRelayURL)
	ctx := context.Background()

	// Missing or malformed Authorization rejected.
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "", "", http.StatusUnauthorized, nil)
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Bearer some-session-token", "", http.StatusUnauthorized, nil)

	// Register Bob's iOS device.
	var bobReg push.RegisterTokenResult
	h.doJSON(t, http.MethodPut, "/push/tokens", "bob", "", `{"deviceId":"bob-phone","platform":"ios","token":"`+strings.Repeat("11", 32)+`"}`, http.StatusOK, &bobReg)

	// No unread messages -> suppress: true.
	var summary push.WakeSummaryResult
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if !summary.Suppress || summary.UnreadCount != 0 {
		t.Fatalf("empty summary = %+v, want suppress=true unreadCount=0", summary)
	}

	// Alice posts a message to #family with Bob as member.
	ch, _ := createChannelWithMessage(t, h, "alice", "family", false, []int64{h.users["bob"]})

	raw := h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if summary.Suppress || summary.Title != "Quark" || summary.Body != "New message in #family" || summary.UnreadCount != 1 {
		t.Fatalf("channel summary = %+v", summary)
	}
	if !strings.HasPrefix(summary.Link, "quark://app/chat/") {
		t.Errorf("link = %q", summary.Link)
	}
	if strings.Contains(raw, "ciphertext") {
		t.Errorf("wake-summary should never expose ciphertext: %s", raw)
	}

	// Muting #family suppresses it.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["bob"],
		Settings: usersettingsutil.Settings{MutedChatChannels: []int64{ch.ID}},
	}); err != nil {
		t.Fatal(err)
	}
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if !summary.Suppress {
		t.Fatalf("muted channel should suppress: %+v", summary)
	}

	// So does Mentions only: the Quark cannot see who a message mentions (#5629).
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["bob"],
		Settings: usersettingsutil.Settings{MentionsOnlyChatChannels: []int64{ch.ID}},
	}); err != nil {
		t.Fatal(err)
	}
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if !summary.Suppress {
		t.Fatalf("mentions-only channel should suppress: %+v", summary)
	}

	// Direct message from Alice (with nickname "Ali") shows nickname, not username.
	if _, err := chat.SetNickname(chat.SetNicknameParams{
		Ctx:       ctx,
		Database:  h.database,
		Principal: accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
		Nickname:  "Ali",
	}); err != nil {
		t.Fatalf("SetNickname: %v", err)
	}
	dmRes, err := chat.OpenDirectMessage(chat.OpenDirectMessageParams{
		Ctx:       ctx,
		Database:  h.database,
		Principal: accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
		UserIDs:   []int64{h.users["bob"]},
	})
	if err != nil {
		t.Fatalf("OpenDirectMessage: %v", err)
	}
	if _, err := h.database.Queries.CreateChatChannelKey(ctx, db.CreateChatChannelKeyParams{
		ChannelID: dmRes.Channel.ID,
		Version:   1,
		CreatedBy: sql.NullInt64{Int64: h.users["alice"], Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := chat.PostMessage(chat.PostMessageParams{
		Ctx:        ctx,
		Database:   h.database,
		Principal:  accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
		ChannelID:  dmRes.Channel.ID,
		KeyVersion: 1,
		Ciphertext: bytes.Repeat([]byte{0x55}, chat.MinCiphertextBytes+16),
	}); err != nil {
		t.Fatal(err)
	}

	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if summary.Suppress || summary.Body != "New message from Ali" || summary.UnreadCount != 1 {
		t.Fatalf("dm summary = %+v, want New message from Ali, unreadCount=1", summary)
	}

	// With names hidden, nothing the phone gets names the channel or the person.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["bob"],
		Settings: usersettingsutil.Settings{ChatAlertsHideNames: true},
	}); err != nil {
		t.Fatal(err)
	}
	raw = h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if summary.Suppress || summary.Body != "You have chat updates" {
		t.Fatalf("summary with names hidden = %+v", summary)
	}
	for _, name := range []string{"Ali", "alice", "family"} {
		if strings.Contains(raw, name) {
			t.Errorf("summary with names hidden contains %q: %s", name, raw)
		}
	}

	// Chat Do Not Disturb suppresses everything.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["bob"],
		Settings: usersettingsutil.Settings{ChatDoNotDisturb: true},
	}); err != nil {
		t.Fatal(err)
	}
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if !summary.Suppress {
		t.Fatalf("DND should suppress: %+v", summary)
	}

	// Revoking AppChat suppresses wakes even when DND is off.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["bob"],
		Settings: usersettingsutil.Settings{},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := authutil.SetUserApps(ctx, authutil.SetUserAppsParams{
		Database: h.database,
		Username: "bob",
		Apps:     []string{authutil.AppFiles},
	}); err != nil {
		t.Fatal(err)
	}
	h.doJSON(t, http.MethodGet, "/push/wake-summary", "", "Wake "+bobReg.WakeToken, "", http.StatusOK, &summary)
	if !summary.Suppress {
		t.Fatalf("missing AppChat grant should suppress: %+v", summary)
	}
}

func TestPushDispatcherWakesOnlyReadersAndPrunesDeadTokens(t *testing.T) {
	var (
		mu       sync.Mutex
		payloads []map[string]any
		nextCode = http.StatusOK
	)
	relaySrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/v1/wake" {
			t.Errorf("unexpected relay request: %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		raw, _ := io.ReadAll(r.Body)
		var decoded map[string]any
		if err := json.Unmarshal(raw, &decoded); err != nil {
			t.Errorf("invalid json sent to relay: %v", err)
		}
		mu.Lock()
		payloads = append(payloads, decoded)
		code := nextCode
		mu.Unlock()
		w.WriteHeader(code)
	}))
	defer relaySrv.Close()

	h := newPushHarness(t, relaySrv.URL)
	ctx, cancel := context.WithCancel(context.Background())

	aliceTok := strings.Repeat("aa", 32)
	bobTok := strings.Repeat("bb", 32)
	carolTok := strings.Repeat("cc", 32)

	h.doJSON(t, http.MethodPut, "/push/tokens", "alice", "", `{"deviceId":"a1","platform":"ios","token":"`+aliceTok+`"}`, http.StatusOK, nil)
	h.doJSON(t, http.MethodPut, "/push/tokens", "bob", "", `{"deviceId":"b1","platform":"ios","token":"`+bobTok+`","sandbox":true}`, http.StatusOK, nil)
	h.doJSON(t, http.MethodPut, "/push/tokens", "carol", "", `{"deviceId":"c1","platform":"ios","token":"`+carolTok+`"}`, http.StatusOK, nil)

	// Carol turns on Chat Do Not Disturb so she must never be woken.
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{
		Queries:  h.database.Queries,
		UserID:   h.users["carol"],
		Settings: usersettingsutil.Settings{ChatDoNotDisturb: true},
	}); err != nil {
		t.Fatal(err)
	}

	dispatcher := push.NewDispatcher(push.DispatcherConfig{
		Database: h.database,
		EventBus: h.bus,
		RelayURL: relaySrv.URL,
		Debounce: 250 * time.Millisecond,
	})
	done := make(chan struct{})
	go func() {
		defer close(done)
		dispatcher.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})

	// Alice posts 3 rapid messages in an anonymous channel with Bob and Carol.
	// Alice (sender, even under pseudonym!) and Carol (DND) must NOT get wakes;
	// Bob must get a wake carrying ONLY token + sandbox.
	ch, _ := createChannelWithMessage(t, h, "alice", "anon-room", true, []int64{h.users["bob"], h.users["carol"]})
	for i := byte(1); i <= 2; i++ {
		if _, err := chat.PostMessage(chat.PostMessageParams{
			Ctx:        ctx,
			Database:   h.database,
			EventBus:   h.bus,
			Principal:  accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
			ChannelID:  ch.ID,
			KeyVersion: 1,
			Ciphertext: bytes.Repeat([]byte{0x60 + i}, chat.MinCiphertextBytes+16),
		}); err != nil {
			t.Fatal(err)
		}
	}

	testkit.Eventually(t, 10*time.Second, func() bool {
		mu.Lock()
		defer mu.Unlock()
		return len(payloads) >= 1
	})
	// Give a wake for Alice or Carol a chance to fire.
	time.Sleep(300 * time.Millisecond)

	mu.Lock()
	got := append([]map[string]any(nil), payloads...)
	mu.Unlock()
	// A busy machine can post slower than the window is long, and Bob then gets
	// more than one. TestScheduleWake_SendsOneWakeForABurst counts them.
	for _, wake := range got {
		if len(wake) != 2 || wake["token"] != bobTok || wake["sandbox"] != true {
			t.Fatalf("relay payload must contain ONLY Bob's token and sandbox, got %+v", wake)
		}
	}

	// Next relay call returns 410 Gone -> Bob's dead token is automatically pruned.
	mu.Lock()
	nextCode = http.StatusGone
	mu.Unlock()
	if _, err := chat.PostMessage(chat.PostMessageParams{
		Ctx:        ctx,
		Database:   h.database,
		EventBus:   h.bus,
		Principal:  accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
		ChannelID:  ch.ID,
		KeyVersion: 1,
		Ciphertext: bytes.Repeat([]byte{0x77}, chat.MinCiphertextBytes+16),
	}); err != nil {
		t.Fatal(err)
	}

	testkit.Eventually(t, 10*time.Second, func() bool {
		count, err := h.database.Queries.CountPushTokensForUser(ctx, h.users["bob"])
		if err != nil {
			t.Fatal(err)
		}
		return count == 0
	})
}

// A Mac that has the app open shows its own alert, so only a closed one is
// woken. An iPhone is woken either way: iOS suspends an app without closing its
// socket (#5901).
func TestPushDispatcher_SparesAMacWithTheAppOpen(t *testing.T) {
	h := newPushHarness(t, "")
	openApps := push.NewOpenApps()
	relay := &recordingRelay{}
	bob := h.users["bob"]
	tokens := map[string]string{
		"mac-open":    strings.Repeat("11", 32),
		"mac-closed":  strings.Repeat("22", 32),
		"iphone-open": strings.Repeat("33", 32),
	}
	for device, token := range tokens {
		platform := "macos"
		if device == "iphone-open" {
			platform = "ios"
		}
		var reg push.RegisterTokenResult
		h.doJSON(t, http.MethodPut, "/push/tokens", "bob", "", `{"deviceId":"`+device+`","platform":"`+platform+`","token":"`+token+`"}`, http.StatusOK, &reg)
		if reg.Platform != platform {
			t.Errorf("%s registered as %q, want %q", device, reg.Platform, platform)
		}
	}
	release := openApps.Connect(bob, "mac-open")
	defer openApps.Connect(bob, "iphone-open")()

	dispatcher := push.NewDispatcher(push.DispatcherConfig{
		Database: h.database, EventBus: h.bus, Relay: relay, OpenApps: openApps, Debounce: 10 * time.Millisecond,
	})
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		dispatcher.Run(ctx)
	}()
	t.Cleanup(func() {
		cancel()
		<-done
	})

	// The dispatcher takes a user's devices together, so once both of the others
	// are woken the open Mac has been passed over.
	ch, _ := createChannelWithMessage(t, h, "alice", "family", false, []int64{bob})
	testkit.Eventually(t, 10*time.Second, func() bool {
		return relay.woke(tokens["mac-closed"]) && relay.woke(tokens["iphone-open"])
	})
	time.Sleep(50 * time.Millisecond)
	if relay.woke(tokens["mac-open"]) {
		t.Error("a Mac with the app open was sent a push")
	}

	release()
	if _, err := chat.PostMessage(chat.PostMessageParams{
		Ctx: ctx, Database: h.database, EventBus: h.bus,
		Principal: accessutil.Principal{UserID: h.users["alice"], IsAdmin: true},
		ChannelID: ch.ID, KeyVersion: 1,
		Ciphertext: bytes.Repeat([]byte{0x77}, chat.MinCiphertextBytes+16),
	}); err != nil {
		t.Fatal(err)
	}
	testkit.Eventually(t, 10*time.Second, func() bool { return relay.woke(tokens["mac-open"]) })
}

// recordingRelay is a relay that remembers which tokens it woke.
type recordingRelay struct {
	mu    sync.Mutex
	woken map[string]bool
}

func (r *recordingRelay) SendWake(_ context.Context, token string, _ bool) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.woken == nil {
		r.woken = map[string]bool{}
	}
	r.woken[token] = true
	return nil
}

func (r *recordingRelay) woke(token string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.woken[token]
}
