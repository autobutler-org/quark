package chat_test

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func resourceBody(nonceFill, cipherFill byte, cipherLen int, keyVersion int64) string {
	return `{"keyVersion":` + strconv.FormatInt(keyVersion, 10) +
		`,"nonce":"` + b64(nonceFill, chat.NonceBytes) +
		`","ciphertext":"` + b64(cipherFill, cipherLen) + `"}`
}

func signedResourceBody(signSeedFill byte, channelID, keyVersion int64, nonceFill, cipherFill byte, cipherLen int, includePubKey bool) string {
	nonce := []byte(strings.Repeat(string(rune(nonceFill)), chat.NonceBytes))
	ciphertext := []byte(strings.Repeat(string(rune(cipherFill)), cipherLen))
	priv := signer(signSeedFill)
	pub := priv.Public().(ed25519.PublicKey)
	sig := ed25519.Sign(priv, chat.ResourceSignMessage(channelID, keyVersion, nonce, ciphertext))
	extra := `,"signature":"` + base64.StdEncoding.EncodeToString(sig) + `"`
	if includePubKey {
		extra += `,"signingPubKey":"` + base64.StdEncoding.EncodeToString(pub) + `"`
	}
	return `{"keyVersion":` + strconv.FormatInt(keyVersion, 10) +
		`,"nonce":"` + base64.StdEncoding.EncodeToString(nonce) +
		`","ciphertext":"` + base64.StdEncoding.EncodeToString(ciphertext) + `"` +
		extra + `}`
}

func resourceDeletePath(room string, resourceID int64) string {
	return room + "/resources/" + strconv.FormatInt(resourceID, 10)
}

func (h harness) drainResourceEvents() []eventbus.ChatResourcesChanged {
	var heard []eventbus.ChatResourcesChanged
	for _, evt := range h.drain() {
		if data, ok := evt.Data.(eventbus.ChatResourcesChanged); ok && evt.Kind == eventbus.EventChatResourcesChanged {
			heard = append(heard, data)
		}
	}
	return heard
}

// TestResource_LifecycleSignaturesAndValidation attaches signed and unsigned
// resources, lists most-recently-attached first with sealed ciphertext, checks
// validation bounds and event audience scoping, and deletes non-destructively
// (#5537).
func TestResource_LifecycleSignaturesAndValidation(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	roomID, room := roomWithKey(t, h)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)
	h.drain()

	var first, second chat.ChannelResource
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "bob",
		resourceBody('a', '1', 64, 1), &first)
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "bob",
		signedResourceBody('b', roomID, 1, 'b', '2', 64, true), &second)

	if first.AddedBy != h.users["bob"] || first.AddedByName != "bob" || first.KeyVersion != 1 || len(first.Signature) != 0 {
		t.Errorf("first resource = %+v, want bob unsigned", first)
	}
	wantPub := signer('b').Public().(ed25519.PublicKey)
	if second.AddedBy != h.users["bob"] || len(second.Signature) != ed25519.SignatureSize ||
		!bytes.Equal(second.SigningPubKey, wantPub) {
		t.Errorf("second resource = %+v, want bob signed with published key", second)
	}

	heard := h.drainResourceEvents()
	if len(heard) != 2 ||
		heard[0].ChannelID != roomID || heard[0].ResourceID != first.ID || !heard[0].Added ||
		heard[1].ChannelID != roomID || heard[1].ResourceID != second.ID || !heard[1].Added {
		t.Fatalf("resource events = %+v", heard)
	}
	if len(heard[0].Audience) != 2 {
		t.Errorf("audience = %v, want bob and carol", heard[0].Audience)
	}
	for _, id := range heard[0].Audience {
		if id == h.users["admin"] || id == h.users["dave"] {
			t.Errorf("non-reader in resource event audience: %v", heard[0].Audience)
		}
	}

	var listed chat.ListResourcesResult
	h.expect(t, http.StatusOK, http.MethodGet, room+"/resources", "carol", "", &listed)
	if listed.MaxResources != chat.MaxResourcesPerChannel {
		t.Errorf("maxResources = %d, want %d", listed.MaxResources, chat.MaxResourcesPerChannel)
	}
	gotIDs := []int64{}
	for _, r := range listed.Resources {
		gotIDs = append(gotIDs, r.ID)
	}
	if wantOrder := []int64{second.ID, first.ID}; !slices.Equal(gotIDs, wantOrder) {
		t.Fatalf("listed resource IDs = %v, want %v", gotIDs, wantOrder)
	}
	if !bytes.Equal(listed.Resources[1].Ciphertext, first.Ciphertext) ||
		!bytes.Equal(listed.Resources[1].Nonce, first.Nonce) {
		t.Errorf("listed resource bytes mismatch: got %+v, want %+v", listed.Resources[1], first)
	}

	// Validation checks: bad nonce size, short ciphertext, oversized ciphertext,
	// nonexistent key version, nonce reuse, and forged signature.
	h.expect(t, http.StatusBadRequest, http.MethodPost, room+"/resources", "bob",
		`{"keyVersion":1,"nonce":"`+b64('n', 12)+`","ciphertext":"`+b64('c', 64)+`"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, room+"/resources", "bob",
		`{"keyVersion":1,"nonce":"`+b64('n', chat.NonceBytes)+`","ciphertext":"`+b64('c', 16)+`"}`, nil)
	h.expect(t, http.StatusRequestEntityTooLarge, http.MethodPost, room+"/resources", "bob",
		resourceBody('z', 'c', chat.MaxResourceCiphertextBytes+1, 1), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, room+"/resources", "bob",
		resourceBody('y', 'c', 64, 99), nil)
	h.expect(t, http.StatusConflict, http.MethodPost, room+"/resources", "bob",
		resourceBody('a', '9', 64, 1), nil)
	// Signed with carol's key while acting as bob is rejected with 400.
	h.expect(t, http.StatusBadRequest, http.MethodPost, room+"/resources", "bob",
		signedResourceBody('c', roomID, 1, 'q', '3', 64, false), nil)

	// Removing deletes the link row and emits chat_resources_changed.
	h.expect(t, http.StatusNoContent, http.MethodDelete, resourceDeletePath(room, second.ID), "bob", "", nil)
	delEvents := h.drainResourceEvents()
	if len(delEvents) != 1 || delEvents[0].ChannelID != roomID || delEvents[0].ResourceID != second.ID || delEvents[0].Added {
		t.Errorf("remove events = %+v", delEvents)
	}
	h.expect(t, http.StatusNotFound, http.MethodDelete, resourceDeletePath(room, second.ID), "bob", "", nil)

	h.expect(t, http.StatusOK, http.MethodGet, room+"/resources", "carol", "", &listed)
	if len(listed.Resources) != 1 || listed.Resources[0].ID != first.ID {
		t.Errorf("resources after delete = %+v, want [%d]", listed.Resources, first.ID)
	}
}

// TestResource_CapAndRemoveFreesSlot enforces the 25-resource per-channel cap
// with 409 and verifies removing one frees a slot (#5537).
func TestResource_CapAndRemoveFreesSlot(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)

	created := make([]chat.ChannelResource, chat.MaxResourcesPerChannel)
	for i := range created {
		h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "bob",
			resourceBody(byte(i+1), 'r', 48, 1), &created[i])
	}

	code, body := h.do(t, http.MethodPost, room+"/resources", "bob",
		resourceBody(byte(chat.MaxResourcesPerChannel+1), 'r', 48, 1))
	if code != http.StatusConflict || !strings.Contains(body, "25 resources") {
		t.Fatalf("26th resource = %d %s, want 409 naming 25 resources", code, body)
	}

	h.expect(t, http.StatusNoContent, http.MethodDelete, resourceDeletePath(room, created[0].ID), "bob", "", nil)
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "bob",
		resourceBody(byte(chat.MaxResourcesPerChannel+1), 'r', 48, 1), nil)
}

// TestResource_PermissionsAndRefusals verifies PermReadMessages is required to
// list and PermManageChannel (alongside PermReadMessages) is required to
// attach or remove (#5537).
func TestResource_PermissionsAndRefusals(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	_, room := roomWithKey(t, h)

	var otherRoom chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"other"}`, &otherRoom)
	otherPath := "/chat/channels/" + strconv.FormatInt(otherRoom.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, otherPath+"/keys", "bob", createKeyBody('b', otherRoom.ID, 1, h.users["bob"]), nil)

	var res, otherRes chat.ChannelResource
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "bob", resourceBody('1', 'a', 48, 1), &res)
	h.expect(t, http.StatusCreated, http.MethodPost, otherPath+"/resources", "bob", resourceBody('2', 'z', 48, 1), &otherRes)

	// Viewer reads resources (200) but cannot attach or remove (403).
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusOK, http.MethodGet, room+"/resources", "carol", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, room+"/resources", "carol", resourceBody('3', 'c', 48, 1), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, resourceDeletePath(room, res.ID), "carol", "", nil)

	// Ordinary Member (without manage_channel) also gets 403 on attach and remove.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodGet, room+"/resources", "carol", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, room+"/resources", "carol", resourceBody('4', 'c', 48, 1), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, resourceDeletePath(room, res.ID), "carol", "", nil)

	// Moderator with delete_messages and manage_members (still without manage_channel) gets 403.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob",
		userBody(h.users["carol"], "read_messages", "send_messages", "delete_messages", "manage_members"), nil)
	h.expect(t, http.StatusForbidden, http.MethodPost, room+"/resources", "carol", resourceBody('5', 'c', 48, 1), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, resourceDeletePath(room, res.ID), "carol", "", nil)

	// Granting carol read_messages + manage_channel lets her attach and remove.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob",
		userBody(h.users["carol"], "read_messages", "manage_channel"), nil)
	var carolRes chat.ChannelResource
	h.expect(t, http.StatusCreated, http.MethodPost, room+"/resources", "carol", resourceBody('6', 'c', 48, 1), &carolRes)
	h.expect(t, http.StatusNoContent, http.MethodDelete, resourceDeletePath(room, carolRes.ID), "carol", "", nil)

	// Non-joined admin and delegated manager (manage_channel without read_messages) get 404 on all 3 routes.
	h.expect(t, http.StatusOK, http.MethodPut, room+"/members", "bob", userBody(h.users["dave"], "manage_channel"), nil)
	for _, as := range []string{"admin", "dave"} {
		h.expect(t, http.StatusNotFound, http.MethodGet, room+"/resources", as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, room+"/resources", as, resourceBody('7', 'd', 48, 1), nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, resourceDeletePath(room, res.ID), as, "", nil)
	}

	// Cross-channel resourceId gets 404 and leaves the other channel's resource untouched.
	h.expect(t, http.StatusNotFound, http.MethodDelete, resourceDeletePath(room, otherRes.ID), "bob", "", nil)
	var otherListed chat.ListResourcesResult
	h.expect(t, http.StatusOK, http.MethodGet, otherPath+"/resources", "bob", "", &otherListed)
	if len(otherListed.Resources) != 1 || otherListed.Resources[0].ID != otherRes.ID {
		t.Errorf("other channel resources = %+v, want intact [%d]", otherListed.Resources, otherRes.ID)
	}
}

// TestResource_AnonymousAndGeneralAdmin verifies anonymous channel pseudonym
// attribution and per-channel signing key enforcement, plus admin management
// on general where everyone reads (#5537).
func TestResource_AnonymousAndGeneralAdmin(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "admin", keysBody('a', false), nil)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", "bob", keysBody('b', false), nil)

	// Admin holds read_messages on general via everyone and can manage general's resources.
	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "admin", "", &channels)
	generalID := channels.Channels[0].ID
	generalPath := "/chat/channels/" + strconv.FormatInt(generalID, 10)
	h.expect(t, http.StatusOK, http.MethodPost, generalPath+"/keys", "admin", createKeyBody('a', generalID, 1, h.users["admin"]), nil)
	var genRes chat.ChannelResource
	h.expect(t, http.StatusCreated, http.MethodPost, generalPath+"/resources", "admin",
		signedResourceBody('a', generalID, 1, 'g', '1', 48, true), &genRes)
	h.expect(t, http.StatusForbidden, http.MethodDelete, resourceDeletePath(generalPath, genRes.ID), "bob", "", nil)
	h.expect(t, http.StatusNoContent, http.MethodDelete, resourceDeletePath(generalPath, genRes.ID), "admin", "", nil)

	// Anonymous channel serves pseudonym addedBy / addedByName and requires the
	// channel's anonymous signing key rather than the account's signing key.
	var anon chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"whispers","anonymous":true}`, &anon)
	anonPath := "/chat/channels/" + strconv.FormatInt(anon.ID, 10)
	h.expect(t, http.StatusOK, http.MethodPut, anonPath+"/keys/me", "bob", channelKeysBody('x'), nil)
	h.expect(t, http.StatusOK, http.MethodPost, anonPath+"/keys", "bob", createKeyBody('x', anon.ID, 1, anon.SelfID), nil)

	// Signing with bob's account key ('b') in an anonymous channel is rejected (400).
	h.expect(t, http.StatusBadRequest, http.MethodPost, anonPath+"/resources", "bob",
		signedResourceBody('b', anon.ID, 1, 'w', '1', 48, true), nil)

	// Signing with bob's anonymous channel key ('x') succeeds and serves pseudonym attribution.
	var anonRes chat.ChannelResource
	h.expect(t, http.StatusCreated, http.MethodPost, anonPath+"/resources", "bob",
		signedResourceBody('x', anon.ID, 1, 'w', '1', 48, true), &anonRes)
	if anonRes.AddedBy >= 0 || anonRes.AddedByName == "bob" || !strings.HasPrefix(anonRes.AddedByName, "Anonymous ") {
		t.Errorf("anonymous resource leaked account: %+v", anonRes)
	}

	// Late joiner carol receives the sealed resource entry with pseudonym attribution.
	h.expect(t, http.StatusOK, http.MethodPut, anonPath+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	var carolListed chat.ListResourcesResult
	h.expect(t, http.StatusOK, http.MethodGet, anonPath+"/resources", "carol", "", &carolListed)
	if len(carolListed.Resources) != 1 || carolListed.Resources[0].AddedBy != anonRes.AddedBy ||
		carolListed.Resources[0].AddedByName != anonRes.AddedByName {
		t.Fatalf("carol anonymous resources = %+v, want %+v", carolListed.Resources, anonRes)
	}
}
