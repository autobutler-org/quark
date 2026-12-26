package vault_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"

	"github.com/gin-gonic/gin"
)

type harness struct {
	srv      *httptest.Server
	database *db.DatabaseSqlc
	users    map[string]int64
	events   <-chan eventbus.Event
}

// newHarness serves the vault router to admin, bob and carol, each named by
// the as query parameter the way requireAuth leaves a signed-in principal.
func newHarness(t *testing.T) harness {
	t.Helper()
	database := dbtest.NewDB(t)
	users := map[string]int64{}
	for _, name := range []string{"admin", "bob", "carol"} {
		users[name] = testkit.CreateUserWithAuthKey(t, database, name, name+"-password").ID
	}
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as], IsAdmin: as == "admin"}
		}),
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "username", c.Query("as"))
			c.Next()
		}),
		testkit.WithRouter(vault.NewRouter(vault.Deps{
			Database: database,
			EventBus: bus,
		})),
	)
	return harness{srv: testkit.NewServer(t, engine), database: database, users: users, events: events}
}

// expect sends body to path as the named account, fails unless the answer is
// want, and decodes the answer into out when out is not nil.
func (h harness) expect(t *testing.T, want int, method, path, as, body string, out any) {
	t.Helper()
	h.expectHeaders(t, want, method, path, as, body, nil, out)
}

// expectHeaders sends body with extra request headers, checks the status code,
// decodes JSON into out when non-nil, and returns the response headers.
func (h harness) expectHeaders(t *testing.T, want int, method, path, as, body string, headers map[string]string, out any) http.Header {
	t.Helper()
	req, err := http.NewRequest(method, h.srv.URL+"/api/v1"+path+"?as="+as, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = res.Body.Close() }()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		t.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, res.StatusCode, raw, want)
	}
	if out != nil {
		if err := json.Unmarshal(raw, out); err != nil {
			t.Fatalf("%s %s: %v in %s", method, path, err, raw)
		}
	}
	return res.Header
}

// heard drains the vault events published so far.
func (h harness) heard() []eventbus.VaultChanged {
	var out []eventbus.VaultChanged
	for {
		select {
		case evt := <-h.events:
			if data, ok := evt.Data.(eventbus.VaultChanged); ok && evt.Kind == eventbus.EventVaultChanged {
				out = append(out, data)
			}
		default:
			return out
		}
	}
}

func b64(fill byte, n int) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{fill}, n))
}

// keyBody is a vault key wrapped under as's login password, with the auth key
// that re-confirms it.
func keyBody(as string, fill byte) string {
	return `{"password":"` + dbtest.AuthKey(as+"-password") + `","wrappedByPassword":"` + b64(fill, 72) + `","saltPw":"` + b64(fill, 16) +
		`","kdfParams":{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}}`
}

// passwordBody re-confirms as with the auth key of its login password.
func passwordBody(as string) string {
	return `{"password":"` + dbtest.AuthKey(as+"-password") + `"}`
}

func itemBody(fill byte) string {
	return `{"ciphertext":"` + b64(fill, 48) + `","nonce":"` + b64(fill, 24) + `","formatVersion":1}`
}

func TestVault_KeyAndItems(t *testing.T) {
	h := newHarness(t)
	bob := h.users["bob"]

	h.expect(t, http.StatusUnauthorized, http.MethodGet, "/vault/key", "stranger", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/key", "bob", "", nil)
	h.expect(t, http.StatusConflict, http.MethodPost, "/vault/items", "bob", itemBody(1), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/vault/key", "bob", `{"wrappedByPassword":"AAAA"}`, nil)
	h.expect(t, http.StatusRequestEntityTooLarge, http.MethodPut, "/vault/key", "bob", `{"pad":"`+strings.Repeat("x", vault.MaxKeyRequestBytes)+`"}`, nil)
	// Only the login password may wrap the key: carol's auth key is not bob's.
	h.expect(t, http.StatusForbidden, http.MethodPut, "/vault/key", "bob", keyBody("carol", 1), nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/key", "bob", "", nil)
	if heard := h.heard(); len(heard) != 0 {
		t.Errorf("refused requests published %v", heard)
	}

	var key vault.Key
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 1), &key)
	if !bytes.Equal(key.SaltPw, bytes.Repeat([]byte{1}, 16)) || key.WrappedByPhrase != nil {
		t.Errorf("stored key = %+v", key)
	}
	h.expect(t, http.StatusConflict, http.MethodPut, "/vault/key", "bob", keyBody("bob", 2), nil)
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/key", "bob", "", &key)
	if !bytes.Equal(key.WrappedByPassword, bytes.Repeat([]byte{1}, 72)) {
		t.Error("a second PUT /vault/key replaced the key")
	}

	var created vault.Item
	h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", "bob", itemBody(1), &created)
	id := strconv.FormatInt(created.ID, 10)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/vault/items", "bob", `{"ciphertext":"","nonce":"AAAA","formatVersion":1}`, nil)
	h.expect(t, http.StatusRequestEntityTooLarge, http.MethodPost, "/vault/items", "bob",
		`{"ciphertext":"`+strings.Repeat("A", vault.MaxItemRequestBytes)+`","nonce":"AAAA","formatVersion":1}`, nil)
	h.expect(t, http.StatusRequestEntityTooLarge, http.MethodPut, "/vault/items/"+id, "bob",
		`{"ciphertext":"`+strings.Repeat("A", vault.MaxItemRequestBytes)+`","nonce":"AAAA","formatVersion":1}`, nil)

	var got vault.Item
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items/"+id, "bob", "", &got)
	if !bytes.Equal(got.Ciphertext, bytes.Repeat([]byte{1}, 48)) || got.FormatVersion != 1 {
		t.Errorf("GET item = %+v", got)
	}
	h.expect(t, http.StatusOK, http.MethodPut, "/vault/items/"+id, "bob", itemBody(2), &got)
	if !bytes.Equal(got.Ciphertext, bytes.Repeat([]byte{2}, 48)) {
		t.Errorf("PUT item = %+v", got)
	}
	var listed []vault.Item
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items", "bob", "", &listed)
	if len(listed) != 1 || listed[0].ID != created.ID {
		t.Errorf("list = %+v, want the one item", listed)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/items/nope", "bob", "", nil)

	// Every change went to bob alone: the key, then the item twice.
	want := []eventbus.VaultChanged{{UserID: bob}, {ItemID: created.ID, UserID: bob}, {ItemID: created.ID, UserID: bob}}
	if heard := h.heard(); len(heard) != len(want) || heard[0] != want[0] || heard[1] != want[1] || heard[2] != want[2] {
		t.Errorf("events = %+v, want %+v", heard, want)
	}

	// Another member, and an admin, reach none of it and change nothing.
	for _, as := range []string{"carol", "admin"} {
		h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/items/"+id, as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPut, "/vault/items/"+id, as, itemBody(3), nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, "/vault/items/"+id, as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/key", as, "", nil)
		var theirs []vault.Item
		h.expect(t, http.StatusOK, http.MethodGet, "/vault/items", as, "", &theirs)
		if theirs == nil || len(theirs) != 0 {
			t.Errorf("%s lists %v, want an empty array", as, theirs)
		}
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items/"+id, "bob", "", &got)
	if !bytes.Equal(got.Ciphertext, bytes.Repeat([]byte{2}, 48)) {
		t.Error("another account changed bob's item")
	}
	if heard := h.heard(); len(heard) != 0 {
		t.Errorf("refused requests from other accounts published %v", heard)
	}

	h.expect(t, http.StatusNoContent, http.MethodDelete, "/vault/items/"+id, "bob", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, "/vault/items/"+id, "bob", "", nil)
	if heard := h.heard(); len(heard) != 1 || heard[0] != (eventbus.VaultChanged{ItemID: created.ID, UserID: bob}) {
		t.Errorf("delete events = %+v", heard)
	}
}

// TestVault_DeleteVault wipes one account's items and key, and lets it start
// over.
func TestVault_DeleteVault(t *testing.T) {
	h := newHarness(t)
	for _, as := range []string{"bob", "carol"} {
		h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", as, keyBody(as, 1), nil)
		h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", as, itemBody(1), nil)
	}
	h.heard()

	h.expect(t, http.StatusNoContent, http.MethodDelete, "/vault", "bob", passwordBody("bob"), nil)
	if heard := h.heard(); len(heard) != 1 || heard[0] != (eventbus.VaultChanged{UserID: h.users["bob"]}) {
		t.Errorf("events = %+v, want one vault-level change for bob", heard)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/key", "bob", "", nil)
	var listed []vault.Item
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items", "bob", "", &listed)
	if len(listed) != 0 {
		t.Errorf("bob still has %d items", len(listed))
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items", "carol", "", &listed)
	if len(listed) != 1 {
		t.Errorf("carol has %d items after bob's wipe, want 1", len(listed))
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/key", "carol", "", nil)

	h.expect(t, http.StatusNoContent, http.MethodDelete, "/vault", "bob", passwordBody("bob"), nil)
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 2), nil)
}

// TestVault_DeleteVaultReconfirmsThePassword checks that a session alone does
// not wipe a vault (#3615): without the caller's own auth key nothing is
// deleted and nothing is published.
func TestVault_DeleteVaultReconfirmsThePassword(t *testing.T) {
	h := newHarness(t)
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 1), nil)
	h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", "bob", itemBody(1), nil)
	h.heard()

	for _, tc := range []struct {
		name string
		want int
		body string
	}{
		{"no body", http.StatusBadRequest, ""},
		{"no password", http.StatusForbidden, `{}`},
		{"empty password", http.StatusForbidden, `{"password":""}`},
		{"another account's key", http.StatusForbidden, passwordBody("carol")},
		{"a wrong key", http.StatusForbidden, `{"password":"` + dbtest.AuthKey("not-bob") + `"}`},
		{"a raw password", http.StatusUpgradeRequired, `{"password":"bob-password"}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h.expect(t, tc.want, http.MethodDelete, "/vault", "bob", tc.body, nil)
		})
	}
	if heard := h.heard(); len(heard) != 0 {
		t.Errorf("refused deletes published %v", heard)
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/key", "bob", "", nil)
	var listed []vault.Item
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items", "bob", "", &listed)
	if len(listed) != 1 {
		t.Errorf("bob has %d items after refused deletes, want 1", len(listed))
	}
}

// TestVault_SetupChecksRecoveryKey checks optional recoveryKey confirmation on
// PUT /vault/key (#3530): malformed or mismatched recovery keys are rejected
// before anything is stored, the account's real key succeeds, and omitting it
// continues to work.
func TestVault_SetupChecksRecoveryKey(t *testing.T) {
	h := newHarness(t)
	ctx := context.Background()
	ada, err := authutil.CreateUser(ctx, authutil.CreateUserParams{
		Database:   h.database,
		Username:   "ada",
		AuthKey:    dbtest.AuthKey("ada-password"),
		SaltSecret: dbtest.SaltSecret,
		Files:      vfstest.NewMemVFS("files"),
	})
	if err != nil {
		t.Fatal(err)
	}
	h.users["ada"] = ada.UserID
	recoveryKey := dbtest.AuthKey("ada-recovery-phrase")
	if _, err := authutil.SetRecoveryKey(ctx, h.database, authutil.SetRecoveryKeyParams{
		UserID:      ada.UserID,
		RecoveryKey: recoveryKey,
	}); err != nil {
		t.Fatal(err)
	}
	h.heard()

	withRecoveryKey := func(as, rk string, fill byte) string {
		return `{"password":"` + dbtest.AuthKey(as+"-password") + `","recoveryKey":"` + rk +
			`","wrappedByPassword":"` + b64(fill, 72) + `","saltPw":"` + b64(fill, 16) +
			`","wrappedByPhrase":"` + b64(fill, 72) + `","saltRp":"` + b64(fill, 16) +
			`","kdfParams":{"alg":"argon2id13","opsLimit":3,"memLimit":67108864}}`
	}

	h.expect(t, http.StatusBadRequest, http.MethodPut, "/vault/key", "ada", withRecoveryKey("ada", "not-base64", 1), nil)
	var errBody map[string]string
	h.expect(t, http.StatusForbidden, http.MethodPut, "/vault/key", "ada", withRecoveryKey("ada", dbtest.AuthKey("wrong-phrase"), 1), &errBody)
	if errBody["error"] != authutil.ErrInvalidRecoveryPhrase.Error() {
		t.Errorf("wrong recovery key error = %q, want %q", errBody["error"], authutil.ErrInvalidRecoveryPhrase.Error())
	}
	// bob has no recoveryKeyHash, so sending recoveryKey must be refused.
	errBody = nil
	h.expect(t, http.StatusForbidden, http.MethodPut, "/vault/key", "bob", withRecoveryKey("bob", recoveryKey, 1), &errBody)
	if errBody["error"] != authutil.ErrInvalidRecoveryPhrase.Error() {
		t.Errorf("no-recovery-key error = %q, want %q", errBody["error"], authutil.ErrInvalidRecoveryPhrase.Error())
	}

	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/key", "ada", "", nil)
	if heard := h.heard(); len(heard) != 0 {
		t.Errorf("refused vault setup published %v", heard)
	}

	var created vault.Key
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "ada", withRecoveryKey("ada", recoveryKey, 2), &created)
	if !bytes.Equal(created.WrappedByPhrase, bytes.Repeat([]byte{2}, 72)) {
		t.Errorf("stored wrappedByPhrase = %x", created.WrappedByPhrase)
	}
	// Omitting recoveryKey still succeeds.
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 3), nil)
}

// TestVault_ItemETagAndIfMatch checks ETag issuance on POST/GET/PUT and
// optional If-Match compare-and-set on PUT /vault/items/{id} (#3206).
func TestVault_ItemETagAndIfMatch(t *testing.T) {
	h := newHarness(t)
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 1), nil)
	h.heard()

	var created vault.Item
	postHeaders := h.expectHeaders(t, http.StatusCreated, http.MethodPost, "/vault/items", "bob", itemBody(1), nil, &created)
	etag1 := postHeaders.Get("ETag")
	if etag1 == "" || !strings.HasPrefix(etag1, `"`) || !strings.HasSuffix(etag1, `"`) {
		t.Fatalf("POST /vault/items ETag = %q, want strong quoted ETag", etag1)
	}
	id := strconv.FormatInt(created.ID, 10)

	var got vault.Item
	getHeaders := h.expectHeaders(t, http.StatusOK, http.MethodGet, "/vault/items/"+id, "bob", "", nil, &got)
	if gotETag := getHeaders.Get("ETag"); gotETag != etag1 {
		t.Fatalf("GET /vault/items/%s ETag = %q, want %q", id, gotETag, etag1)
	}
	h.heard()

	// Matching If-Match succeeds and returns a new ETag.
	var updated vault.Item
	putHeaders := h.expectHeaders(t, http.StatusOK, http.MethodPut, "/vault/items/"+id, "bob", itemBody(2), map[string]string{"If-Match": etag1}, &updated)
	etag2 := putHeaders.Get("ETag")
	if etag2 == "" || etag2 == etag1 {
		t.Fatalf("PUT ETag = %q, want new ETag different from %q", etag2, etag1)
	}
	if !bytes.Equal(updated.Ciphertext, bytes.Repeat([]byte{2}, 48)) {
		t.Fatalf("PUT ciphertext did not update")
	}
	if heard := h.heard(); len(heard) != 1 {
		t.Fatalf("matching PUT published %d events, want 1", len(heard))
	}

	// Stale If-Match returns 412 without modifying ciphertext or publishing events.
	h.expectHeaders(t, http.StatusPreconditionFailed, http.MethodPut, "/vault/items/"+id, "bob", itemBody(3), map[string]string{"If-Match": etag1}, nil)
	// Weak ETag also fails RFC 9110 strong comparison.
	h.expectHeaders(t, http.StatusPreconditionFailed, http.MethodPut, "/vault/items/"+id, "bob", itemBody(3), map[string]string{"If-Match": "W/" + etag2}, nil)
	if heard := h.heard(); len(heard) != 0 {
		t.Fatalf("refused 412 PUT published %v", heard)
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items/"+id, "bob", "", &got)
	if !bytes.Equal(got.Ciphertext, bytes.Repeat([]byte{2}, 48)) {
		t.Fatal("stale If-Match modified stored ciphertext")
	}

	// Omitting If-Match remains backward-compatible and updates unconditionally.
	putHeaders3 := h.expectHeaders(t, http.StatusOK, http.MethodPut, "/vault/items/"+id, "bob", itemBody(4), nil, &updated)
	etag3 := putHeaders3.Get("ETag")
	if etag3 == "" || etag3 == etag2 {
		t.Fatalf("unconditional PUT ETag = %q, want new ETag different from %q", etag3, etag2)
	}
	if !bytes.Equal(updated.Ciphertext, bytes.Repeat([]byte{4}, 48)) {
		t.Fatal("unconditional PUT did not update ciphertext")
	}
	h.heard()

	// Cross-account isolation: another member and admin get 404 (never 412),
	// even when supplying the real or stale ETag.
	for _, as := range []string{"carol", "admin"} {
		h.expectHeaders(t, http.StatusNotFound, http.MethodPut, "/vault/items/"+id, as, itemBody(5), map[string]string{"If-Match": etag3}, nil)
		h.expectHeaders(t, http.StatusNotFound, http.MethodPut, "/vault/items/"+id, as, itemBody(5), map[string]string{"If-Match": `"wrong"`}, nil)
	}
	if heard := h.heard(); len(heard) != 0 {
		t.Fatalf("cross-account PUT attempts published %v", heard)
	}
}
