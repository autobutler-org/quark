package vault_test

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"strconv"
	"testing"

	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func TestVaultIntegrity_StateCommitAndCAS(t *testing.T) {
	h := newHarness(t)
	bob := h.users["bob"]

	// Before setup: GET /vault/state is 404, POST /vault/commit is 409.
	h.expect(t, http.StatusNotFound, http.MethodGet, "/vault/state", "bob", "", nil)
	h.expect(t, http.StatusConflict, http.MethodPost, "/vault/commit", "bob",
		`{"expectedCounter":0,"manifest":"`+b64(1, 92)+`"}`, nil)

	// After setup: counter is 0, manifest is null, items is empty.
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 1), nil)
	h.heard()

	var state vault.State
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/state", "bob", "", &state)
	if state.Counter != 0 || state.Manifest != nil || len(state.Items) != 0 {
		t.Fatalf("initial state = %+v, want counter=0 manifest=nil items=[]", state)
	}

	// First commit (0 -> 1) inserts one item with a random safe-integer ID.
	const item1ID int64 = 812345678901234
	const item2ID int64 = 9007199254740991 // 2^53 - 1
	manifest1 := bytes.Repeat([]byte{0xA1}, 132)
	var committed vault.CommitResult
	h.expect(t, http.StatusOK, http.MethodPost, "/vault/commit", "bob", `{
		"expectedCounter": 0,
		"manifest": "`+base64.StdEncoding.EncodeToString(manifest1)+`",
		"put": [{"id": `+strconv.FormatInt(item1ID, 10)+`, "ciphertext": "`+b64(1, 48)+`", "nonce": "`+b64(1, 24)+`", "formatVersion": 1}]
	}`, &committed)
	if committed.Counter != 1 {
		t.Fatalf("commit 1 counter = %d, want 1", committed.Counter)
	}
	if heard := h.heard(); len(heard) != 1 || heard[0] != (eventbus.VaultChanged{UserID: bob, ItemID: item1ID}) {
		t.Fatalf("commit 1 events = %+v, want single item event", heard)
	}

	// Verify state snapshot reflects manifest and item.
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/state", "bob", "", &state)
	if state.Counter != 1 || !bytes.Equal(state.Manifest, manifest1) || len(state.Items) != 1 || state.Items[0].ID != item1ID {
		t.Fatalf("state after commit 1 = %+v", state)
	}

	// Stale expectedCounter returns 409 with current counter and writes nothing.
	var conflict map[string]any
	h.expect(t, http.StatusConflict, http.MethodPost, "/vault/commit", "bob", `{
		"expectedCounter": 0,
		"manifest": "`+b64(0xBB, 132)+`",
		"put": [{"id": `+strconv.FormatInt(item2ID, 10)+`, "ciphertext": "`+b64(2, 48)+`", "nonce": "`+b64(2, 24)+`", "formatVersion": 1}]
	}`, &conflict)
	if conflict["counter"] != float64(1) {
		t.Fatalf("conflict counter = %v, want 1", conflict["counter"])
	}
	if heard := h.heard(); len(heard) != 0 {
		t.Fatalf("conflict commit published %+v", heard)
	}

	// Multi-op commit (update item1, insert item2) publishes vault-level ItemID=0.
	manifest2 := bytes.Repeat([]byte{0xA2}, 172)
	h.expect(t, http.StatusOK, http.MethodPost, "/vault/commit", "bob", `{
		"expectedCounter": 1,
		"manifest": "`+base64.StdEncoding.EncodeToString(manifest2)+`",
		"put": [
			{"id": `+strconv.FormatInt(item1ID, 10)+`, "ciphertext": "`+b64(3, 48)+`", "nonce": "`+b64(3, 24)+`", "formatVersion": 1},
			{"id": `+strconv.FormatInt(item2ID, 10)+`, "ciphertext": "`+b64(4, 48)+`", "nonce": "`+b64(4, 24)+`", "formatVersion": 1}
		]
	}`, &committed)
	if committed.Counter != 2 {
		t.Fatalf("commit 2 counter = %d, want 2", committed.Counter)
	}
	if heard := h.heard(); len(heard) != 1 || heard[0] != (eventbus.VaultChanged{UserID: bob, ItemID: 0}) {
		t.Fatalf("commit 2 events = %+v, want ItemID=0", heard)
	}

	// Invalid commits (duplicate ID across put/delete, bad ID, empty manifest) write nothing.
	for _, body := range []string{
		`{"expectedCounter":2,"manifest":"` + b64(5, 92) + `","put":[{"id":1,"ciphertext":"` + b64(1, 48) + `","nonce":"` + b64(1, 24) + `","formatVersion":1}],"delete":[1]}`,
		`{"expectedCounter":2,"manifest":"` + b64(5, 92) + `","put":[{"id":` + strconv.FormatInt(vault.MaxSafeItemID+1, 10) + `,"ciphertext":"` + b64(1, 48) + `","nonce":"` + b64(1, 24) + `","formatVersion":1}]}`,
		`{"expectedCounter":2,"manifest":""}`,
		`{"expectedCounter":-1,"manifest":"` + b64(5, 92) + `"}`,
	} {
		h.expect(t, http.StatusBadRequest, http.MethodPost, "/vault/commit", "bob", body, nil)
	}
	if heard := h.heard(); len(heard) != 0 {
		t.Fatalf("invalid commits published %+v", heard)
	}

	// Delete item1 in commit 3.
	manifest3 := bytes.Repeat([]byte{0xA3}, 132)
	h.expect(t, http.StatusOK, http.MethodPost, "/vault/commit", "bob", `{
		"expectedCounter": 2,
		"manifest": "`+base64.StdEncoding.EncodeToString(manifest3)+`",
		"delete": [`+strconv.FormatInt(item1ID, 10)+`]
	}`, &committed)
	if committed.Counter != 3 {
		t.Fatalf("commit 3 counter = %d, want 3", committed.Counter)
	}
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/state", "bob", "", &state)
	if state.Counter != 3 || len(state.Items) != 1 || state.Items[0].ID != item2ID {
		t.Fatalf("state after delete = %+v", state)
	}

	// Carol can hold the exact same item2ID without colliding with bob.
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "carol", keyBody("carol", 2), nil)
	h.expect(t, http.StatusOK, http.MethodPost, "/vault/commit", "carol", `{
		"expectedCounter": 0,
		"manifest": "`+base64.StdEncoding.EncodeToString(manifest1)+`",
		"put": [{"id": `+strconv.FormatInt(item2ID, 10)+`, "ciphertext": "`+b64(9, 48)+`", "nonce": "`+b64(9, 24)+`", "formatVersion": 1}]
	}`, &committed)
	if committed.Counter != 1 {
		t.Fatalf("carol commit counter = %d, want 1", committed.Counter)
	}
	// Bob's item is untouched.
	var bobItem vault.Item
	h.expect(t, http.StatusOK, http.MethodGet, "/vault/items/"+strconv.FormatInt(item2ID, 10), "bob", "", &bobItem)
	if !bytes.Equal(bobItem.Ciphertext, bytes.Repeat([]byte{4}, 48)) {
		t.Fatalf("carol overwrote bob's item")
	}
}

func TestVaultIntegrity_RandomAndOptionalCreateIDs(t *testing.T) {
	h := newHarness(t)
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "bob", keyBody("bob", 1), nil)
	h.expect(t, http.StatusCreated, http.MethodPut, "/vault/key", "carol", keyBody("carol", 2), nil)

	// Random IDs stay in [1, MaxSafeItemID].
	seen := map[int64]bool{}
	for range 10 {
		var created vault.Item
		h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", "bob", itemBody(1), &created)
		if !vault.ValidItemID(created.ID) {
			t.Fatalf("random ID %d out of safe integer range", created.ID)
		}
		if seen[created.ID] {
			t.Fatalf("duplicate random ID %d", created.ID)
		}
		seen[created.ID] = true
	}

	// Optional explicit ID on POST /vault/items: valid succeeds, same-account duplicate is 409,
	// different account succeeds, out-of-range is 400.
	const explicitID int64 = 424242424242
	explicitBody, _ := json.Marshal(map[string]any{
		"id":            explicitID,
		"ciphertext":    b64(7, 48),
		"nonce":         b64(7, 24),
		"formatVersion": 1,
	})
	var bobCreated vault.Item
	h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", "bob", string(explicitBody), &bobCreated)
	if bobCreated.ID != explicitID {
		t.Fatalf("bob explicit ID = %d, want %d", bobCreated.ID, explicitID)
	}
	h.expect(t, http.StatusConflict, http.MethodPost, "/vault/items", "bob", string(explicitBody), nil)

	var carolCreated vault.Item
	h.expect(t, http.StatusCreated, http.MethodPost, "/vault/items", "carol", string(explicitBody), &carolCreated)
	if carolCreated.ID != explicitID {
		t.Fatalf("carol explicit ID = %d, want %d", carolCreated.ID, explicitID)
	}

	outOfRange, _ := json.Marshal(map[string]any{
		"id":            vault.MaxSafeItemID + 1,
		"ciphertext":    b64(7, 48),
		"nonce":         b64(7, 24),
		"formatVersion": 1,
	})
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/vault/items", "bob", string(outOfRange), nil)
}
