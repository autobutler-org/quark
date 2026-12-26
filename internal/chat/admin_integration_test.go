package chat_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func findAdminChannel(t *testing.T, channels []chat.AdminChannelOverview, id int64) chat.AdminChannelOverview {
	t.Helper()
	for _, ch := range channels {
		if ch.ID == id {
			return ch
		}
	}
	t.Fatalf("channel %d not found in overview: %+v", id, channels)
	return chat.AdminChannelOverview{}
}

func findAdminMember(t *testing.T, members []chat.AdminMemberOverview, userID int64) chat.AdminMemberOverview {
	t.Helper()
	for _, m := range members {
		if m.UserID == userID {
			return m
		}
	}
	t.Fatalf("member %d not found in overview: %+v", userID, members)
	return chat.AdminMemberOverview{}
}

// TestChatAdmin_NonAdminForbidden verifies all four household chat admin
// endpoints reject non-admin callers with 403 (#3555, #5552).
func TestChatAdmin_NonAdminForbidden(t *testing.T) {
	h := newHarness(t)

	var room chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &room)

	transferPath := fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", room.ID)
	removePath := fmt.Sprintf("/chat/admin/users/%d/remove-from-channels", h.users["bob"])
	transferBody := fmt.Sprintf(`{"userId":%d}`, h.users["carol"])

	for _, user := range []string{"bob", "carol", "dave"} {
		h.expect(t, http.StatusForbidden, http.MethodGet, "/chat/admin/overview", user, "", nil)
		h.expect(t, http.StatusForbidden, http.MethodGet, "/chat/admin/events", user, "", nil)
		h.expect(t, http.StatusForbidden, http.MethodPost, transferPath, user, transferBody, nil)
		h.expect(t, http.StatusForbidden, http.MethodPost, removePath, user, `{}`, nil)
	}
}

// TestChatAdmin_OverviewStorageKeyHealthAndOwnerlessAfterDeletion verifies that
// GET /chat/admin/overview excludes direct messages and private read markers,
// computes live message and attachment byte totals, tracks X-Wing key-grant
// health (#5244), and flags channels left without an owner after account deletion (#5552).
func TestChatAdmin_OverviewStorageKeyHealthAndOwnerlessAfterDeletion(t *testing.T) {
	h := newHarness(t)
	dataDir := storageutil.GetDataDir()
	t.Cleanup(func() { _ = os.RemoveAll(filepath.Join(dataDir, "chat-attachments")) })

	for name, fill := range map[string]byte{"admin": 'a', "bob": 'b', "carol": 'c', "dave": 'd'} {
		h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", name, keysBody(fill, false), nil)
	}

	// Open a direct message between bob and carol, upload an attachment, and post
	// a message: none of this may appear in or alter the household admin overview.
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		fmt.Sprintf(`{"userIds":[%d]}`, h.users["carol"]), &dm)
	dmPath := channelPath(dm.ID)
	h.expect(t, http.StatusOK, http.MethodPost, dmPath+"/keys", "carol", createKeyBody('c', dm.ID, 1, h.users["carol"]), nil)
	dmAttachment := strings.Repeat("d", 64)
	h.expect(t, http.StatusCreated, http.MethodPut, dmPath+"/attachments/"+dmAttachment, "carol", "dm-secret-bytes", nil)
	h.expect(t, http.StatusCreated, http.MethodPost, dmPath+"/messages", "carol",
		fmt.Sprintf(`{"keyVersion":1,"ciphertext":%q,"attachmentIds":[%q]}`, b64('m', 56), dmAttachment), nil)

	// Baseline overview has only #general with zero messages and zero bytes.
	var initial chat.AdminOverviewResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/overview", "admin", "", &initial)
	if initial.ChannelCount != 1 || initial.TotalMessages != 0 || initial.TotalStorageBytes != 0 || initial.ChannelsNeedingAttention != 0 {
		t.Fatalf("initial overview = %+v, want only general with 0 storage and 0 attention", initial)
	}
	if initial.Channels[0].Name != "general" || !initial.Channels[0].IsDefault || initial.Channels[0].NeedsOwner || initial.Channels[0].WaitingForKeyHolder {
		t.Fatalf("general overview = %+v", initial.Channels[0])
	}
	if bobMember := findAdminMember(t, initial.Members, h.users["bob"]); bobMember.DirectChannelCount != 0 {
		t.Fatalf("bob directChannelCount with only DM = %d, want 0", bobMember.DirectChannelCount)
	}

	// Create #plans with bob (Owner), carol (Member), and dave (delegated manager without read_messages).
	var plans chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"plans"}`, &plans)
	plansPath := channelPath(plans.ID)
	h.expect(t, http.StatusOK, http.MethodPut, plansPath+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPut, plansPath+"/members", "bob", userBody(h.users["dave"], "manage_members"), nil)

	// Upload a valid 1168-byte X-Wing grant for carol (replacing the 80-byte row),
	// then have carol upload a 17-byte attachment, post one live 48-byte message
	// and one deleted message, and advance her read marker.
	// First check key health while carol only has the legacy 80-byte grant!
	h.expect(t, http.StatusOK, http.MethodPost, plansPath+"/keys", "bob", createKeyBody('b', plans.ID, 1, h.users["bob"]), nil)

	// Insert a legacy pre-#5244 80-byte grant row for carol: overview must treat
	// wrong-length sealed keys as missing, matching loadKeyState.
	if _, err := h.database.Db.Exec(
		`INSERT INTO chat_key_grants (channel_id, version, user_id, sealed_key, granted_by, granter_sign_key, signature)
		 VALUES ($1, 1, $2, $3, $4, $5, $6)`,
		plans.ID, h.users["carol"], make([]byte, 80), h.users["bob"], make([]byte, 32), make([]byte, 64),
	); err != nil {
		t.Fatalf("insert legacy grant: %v", err)
	}

	var waiting chat.AdminOverviewResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/overview", "admin", "", &waiting)
	plansWaiting := findAdminChannel(t, waiting.Channels, plans.ID)
	if plansWaiting.MemberCount != 3 ||
		plansWaiting.OwnerCount != 1 ||
		plansWaiting.LatestKeyVersion != 1 ||
		plansWaiting.MembersWithLatestKey != 1 ||
		plansWaiting.MembersMissingLatestKey != 1 ||
		!plansWaiting.WaitingForKeyHolder ||
		plansWaiting.NeedsOwner ||
		waiting.ChannelsNeedingAttention != 1 {
		t.Fatalf("plans waiting overview = %+v (summary %+v)", plansWaiting, waiting)
	}
	if bobMember := findAdminMember(t, waiting.Members, h.users["bob"]); bobMember.DirectChannelCount != 1 {
		t.Errorf("bob directChannelCount = %d, want 1", bobMember.DirectChannelCount)
	}

	// Upload a valid 1168-byte X-Wing grant for carol (replacing the 80-byte row):
	// dave is a delegated manager without read_messages, so 0 readers are missing v1.
	h.expect(t, http.StatusOK, http.MethodPost, plansPath+"/keys/grants", "bob",
		`{"grants":[`+grantBody('b', plans.ID, 1, h.users["carol"], 'x')+`]}`, nil)

	attID := strings.Repeat("a", 64)
	const attPayload = "seventeen-bytes!!"
	h.expect(t, http.StatusCreated, http.MethodPut, plansPath+"/attachments/"+attID, "carol", attPayload, nil)

	var liveMsg, doomedMsg chat.Message
	h.expect(t, http.StatusCreated, http.MethodPost, plansPath+"/messages", "carol",
		fmt.Sprintf(`{"keyVersion":1,"ciphertext":%q,"attachmentIds":[%q]}`, b64('p', 48), attID), &liveMsg)
	h.expect(t, http.StatusCreated, http.MethodPost, plansPath+"/messages", "carol",
		fmt.Sprintf(`{"keyVersion":1,"ciphertext":%q}`, b64('q', 60)), &doomedMsg)
	h.expect(t, http.StatusOK, http.MethodDelete, "/chat/messages/"+strconv.FormatInt(doomedMsg.ID, 10), "carol", "", nil)
	h.expect(t, http.StatusOK, http.MethodPut, plansPath+"/read", "carol",
		fmt.Sprintf(`{"messageId":%d}`, liveMsg.ID), nil)

	code, rawOverview := h.do(t, http.MethodGet, "/chat/admin/overview", "admin", "")
	if code != http.StatusOK {
		t.Fatalf("GET /chat/admin/overview = %d %s", code, rawOverview)
	}
	for _, forbidden := range []string{"lastReadMessageId", "unreadCount", `"ciphertext"`} {
		if strings.Contains(rawOverview, forbidden) {
			t.Errorf("overview leaked %s: %s", forbidden, rawOverview)
		}
	}
	var healthy chat.AdminOverviewResult
	if err := json.Unmarshal([]byte(rawOverview), &healthy); err != nil {
		t.Fatalf("decode overview: %v", err)
	}
	if healthy.ChannelCount != 2 || healthy.TotalMessages != 1 || healthy.TotalStorageBytes != 48+17 || healthy.ChannelsNeedingAttention != 0 {
		t.Fatalf("healthy summary = %+v", healthy)
	}
	for _, ch := range healthy.Channels {
		if ch.ID == dm.ID {
			t.Fatalf("direct message %d leaked into admin overview", dm.ID)
		}
	}
	plansHealthy := findAdminChannel(t, healthy.Channels, plans.ID)
	if plansHealthy.MessageCount != 1 ||
		plansHealthy.CiphertextBytes != 48 ||
		plansHealthy.AttachmentBytes != 17 ||
		plansHealthy.TotalBytes != 65 ||
		plansHealthy.MembersWithLatestKey != 2 ||
		plansHealthy.MembersMissingLatestKey != 0 ||
		plansHealthy.WaitingForKeyHolder ||
		plansHealthy.NeedsOwner {
		t.Fatalf("healthy overview = %+v (plans %+v)", healthy, plansHealthy)
	}

	// Delete bob's account: #plans now has ownerCount == 0 and needsOwner == true.
	if err := h.database.Queries.DeleteUser(context.Background(), h.users["bob"]); err != nil {
		t.Fatalf("delete bob: %v", err)
	}
	var orphaned chat.AdminOverviewResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/overview", "admin", "", &orphaned)
	plansOrphaned := findAdminChannel(t, orphaned.Channels, plans.ID)
	if plansOrphaned.OwnerCount != 0 || !plansOrphaned.NeedsOwner || orphaned.ChannelsNeedingAttention != 1 {
		t.Fatalf("orphaned overview = %+v (plans %+v)", orphaned, plansOrphaned)
	}
}

// TestChatAdmin_EventsVerificationAnonymousRedactionAndRetentionSweep verifies
// GET /chat/admin/events marks unsigned events verified=false, redacts actor
// identity on anonymous channels, excludes direct messages, supports cursor
// paging, and trims events older than 90 days in PurgeExpiredMessages (#5552).
func TestChatAdmin_EventsVerificationAnonymousRedactionAndRetentionSweep(t *testing.T) {
	h := newHarness(t)
	for name, fill := range map[string]byte{"admin": 'a', "bob": 'b', "carol": 'c'} {
		h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", name, keysBody(fill, false), nil)
	}

	// Named channel with one unsigned member_set event and one signed key_created event.
	var family chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"family"}`, &family)
	familyPath := channelPath(family.ID)
	h.expect(t, http.StatusOK, http.MethodPut, familyPath+"/members", "bob", userBody(h.users["carol"], member...), nil)

	var createdKey chat.CreateKeyVersionResult
	h.expect(t, http.StatusOK, http.MethodPost, familyPath+"/keys", "bob", createKeyBody('b', family.ID, 1, h.users["bob"]), &createdKey)
	signPath := fmt.Sprintf("%s/events/%d/signature", familyPath, createdKey.Event.ID)
	h.expect(t, http.StatusOK, http.MethodPut, signPath, "bob", `{"signature":"`+b64('s', chat.SignatureBytes)+`"}`, nil)

	// Direct message event must never appear in /chat/admin/events.
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		fmt.Sprintf(`{"userIds":[%d]}`, h.users["carol"]), &dm)
	h.expect(t, http.StatusOK, http.MethodPost, channelPath(dm.ID)+"/keys", "bob", createKeyBody('b', dm.ID, 1, h.users["bob"]), nil)

	// Anonymous channel event must redact actorId and actorName.
	var masks chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"masks","anonymous":true}`, &masks)
	masksPath := channelPath(masks.ID)
	h.expect(t, http.StatusOK, http.MethodPut, masksPath+"/keys/me", "bob", channelKeysBody('B'), nil)
	h.expect(t, http.StatusOK, http.MethodPut, masksPath+"/members", "bob", userBody(h.users["carol"], member...), nil)

	code, rawEvents := h.do(t, http.MethodGet, "/chat/admin/events", "admin", "")
	if code != http.StatusOK {
		t.Fatalf("GET /chat/admin/events = %d %s", code, rawEvents)
	}
	var feed chat.ListAdminEventsResult
	if err := json.Unmarshal([]byte(rawEvents), &feed); err != nil {
		t.Fatalf("decode events: %v", err)
	}
	if feed.RetentionDays != chat.ChannelEventRetentionDays || len(feed.Events) != 3 {
		t.Fatalf("admin events = %+v, want 3 named-channel events and retentionDays=90", feed)
	}
	// Newest first: masks member_set (unsigned, redacted), family key_created (signed), family member_set (unsigned).
	anonEvt, signedEvt, unsignedEvt := feed.Events[0], feed.Events[1], feed.Events[2]
	if anonEvt.ChannelID != masks.ID || anonEvt.ActorID != 0 || anonEvt.ActorName != "" || anonEvt.Verified {
		t.Errorf("anonymous channel event = %+v, want redacted actor and verified=false", anonEvt)
	}
	if strings.Contains(anonEvt.Payload, "carol") || strings.Contains(anonEvt.Payload, "bob") {
		t.Errorf("anonymous event payload leaked username: %s", anonEvt.Payload)
	}
	if signedEvt.ID != createdKey.Event.ID || !signedEvt.Verified || signedEvt.ActorID != h.users["bob"] || signedEvt.ActorName != "bob" {
		t.Errorf("signed event = %+v, want verified=true with actor bob", signedEvt)
	}
	if unsignedEvt.ChannelID != family.ID || unsignedEvt.Kind != chat.EventMemberSet || unsignedEvt.Verified ||
		unsignedEvt.ActorID != h.users["bob"] || unsignedEvt.ActorName != "bob" {
		t.Errorf("unsigned event = %+v, want verified=false with actor bob", unsignedEvt)
	}

	// Cursor paging via limit & before.
	var page1, page2 chat.ListAdminEventsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/events?limit=2", "admin", "", &page1)
	if len(page1.Events) != 2 || page1.NextBefore != signedEvt.ID {
		t.Fatalf("page1 = %+v, want 2 events and nextBefore=%d", page1, signedEvt.ID)
	}
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/chat/admin/events?before=%d&limit=2", page1.NextBefore), "admin", "", &page2)
	if len(page2.Events) != 1 || page2.Events[0].ID != unsignedEvt.ID || page2.NextBefore != 0 {
		t.Fatalf("page2 = %+v, want [unsignedEvt] and nextBefore=0", page2)
	}

	// Backdate unsignedEvt to 91 days ago and signedEvt to 89 days ago; retention
	// sweep trims only the >90-day event.
	now := time.Now().UTC()
	if _, err := h.database.Db.Exec(`UPDATE chat_channel_events SET created_at = $1 WHERE id = $2`,
		now.Add(-91*24*time.Hour), unsignedEvt.ID); err != nil {
		t.Fatalf("backdate 91d event: %v", err)
	}
	if _, err := h.database.Db.Exec(`UPDATE chat_channel_events SET created_at = $1 WHERE id = $2`,
		now.Add(-89*24*time.Hour), signedEvt.ID); err != nil {
		t.Fatalf("backdate 89d event: %v", err)
	}
	sweepRes, err := chat.PurgeExpiredMessages(chat.PurgeExpiredMessagesParams{
		Ctx:      context.Background(),
		Database: h.database,
		EventBus: h.bus,
		Now:      func() time.Time { return now },
	})
	if err != nil {
		t.Fatalf("PurgeExpiredMessages: %v", err)
	}
	if sweepRes.DeletedEvents != 1 {
		t.Errorf("DeletedEvents = %d, want 1", sweepRes.DeletedEvents)
	}
	var afterSweep chat.ListAdminEventsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/events", "admin", "", &afterSweep)
	if len(afterSweep.Events) != 2 || afterSweep.Events[0].ID != anonEvt.ID || afterSweep.Events[1].ID != signedEvt.ID {
		t.Fatalf("events after 90d sweep = %+v, want [anonEvt, signedEvt]", afterSweep.Events)
	}
}

// TestChatAdmin_TransferOwnership verifies handing over ownership on orphaned
// and normal named channels, recording visible channel events, publishing
// chat_channel_changed, and rejecting DMs or invalid accounts (#5552).
func TestChatAdmin_TransferOwnership(t *testing.T) {
	h := newHarness(t)

	var orphaned, activeRoom, dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"orphaned"}`, &orphaned)
	h.expect(t, http.StatusOK, http.MethodPut, channelPath(orphaned.ID)+"/members", "bob", userBody(h.users["carol"], viewer...), nil)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"kitchen"}`, &activeRoom)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		fmt.Sprintf(`{"userIds":[%d]}`, h.users["carol"]), &dm)

	// Delete bob so #orphaned has no owner.
	if err := h.database.Queries.DeleteUser(context.Background(), h.users["bob"]); err != nil {
		t.Fatalf("delete bob: %v", err)
	}

	// Missing channel, DM, invalid userId, and deleted/missing target user are rejected.
	h.expect(t, http.StatusNotFound, http.MethodPost, "/chat/admin/channels/99999/transfer-ownership", "admin",
		fmt.Sprintf(`{"userId":%d}`, h.users["carol"]), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", dm.ID), "admin",
		fmt.Sprintf(`{"userId":%d}`, h.users["carol"]), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", orphaned.ID), "admin",
		`{"userId":0}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", orphaned.ID), "admin",
		fmt.Sprintf(`{"userId":%d}`, h.users["bob"]), nil)

	// Transfer #orphaned to carol and #kitchen (where dave was not yet a member) to dave.
	h.drain()
	var handed chat.TransferChannelOwnershipResult
	h.expect(t, http.StatusOK, http.MethodPost, fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", orphaned.ID), "admin",
		fmt.Sprintf(`{"userId":%d}`, h.users["carol"]), &handed)
	if handed.ChannelID != orphaned.ID || handed.UserID != h.users["carol"] || handed.Event.Kind != chat.EventMemberSet {
		t.Fatalf("transfer result = %+v", handed)
	}
	if h.heard(orphaned.ID) == 0 {
		t.Error("ownership transfer published no chat_channel_changed")
	}

	// Carol sees the visible member_set event in #orphaned's timeline and now holds Owner permissions.
	var channelEvents chat.ListEventsResult
	h.expect(t, http.StatusOK, http.MethodGet, channelPath(orphaned.ID)+"/events", "carol", "", &channelEvents)
	lastEvt := channelEvents.Events[len(channelEvents.Events)-1]
	if lastEvt.ID != handed.Event.ID || lastEvt.Kind != chat.EventMemberSet || !strings.Contains(lastEvt.Payload, `"manage_channel"`) {
		t.Fatalf("channel events after handover = %+v", channelEvents.Events)
	}
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(orphaned.ID), "carol", `{"topic":"Carol runs this now"}`, nil)

	// Transfer #kitchen to dave (not previously a member — visible member_set, never silent!).
	h.expect(t, http.StatusOK, http.MethodPost, fmt.Sprintf("/chat/admin/channels/%d/transfer-ownership", activeRoom.ID), "admin",
		fmt.Sprintf(`{"userId":%d}`, h.users["dave"]), nil)

	var overview chat.AdminOverviewResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/overview", "admin", "", &overview)
	if overview.ChannelsNeedingAttention != 0 {
		t.Fatalf("overview after handovers still needs attention: %+v", overview)
	}
	if ch := findAdminChannel(t, overview.Channels, orphaned.ID); ch.OwnerCount != 1 || ch.NeedsOwner {
		t.Errorf("orphaned after handover = %+v", ch)
	}
	if ch := findAdminChannel(t, overview.Channels, activeRoom.ID); ch.OwnerCount != 1 || ch.NeedsOwner {
		t.Errorf("kitchen after handover = %+v", ch)
	}
}

// TestChatAdmin_RemoveUserFromChannels verifies multi-channel member removal:
// refusing with 409 when a sole-owner channel would be stranded, transferring
// sole-owner channels first when transferOwnershipToUserId is supplied, clearing
// key grants and history join points on removed channels, and leaving general
// and direct messages untouched (#5552).
func TestChatAdmin_RemoveUserFromChannels(t *testing.T) {
	h := newHarness(t)
	for name, fill := range map[string]byte{"bob": 'b', "carol": 'c', "dave": 'd'} {
		h.expect(t, http.StatusOK, http.MethodPut, "/chat/keys/me", name, keysBody(fill, false), nil)
	}

	// 1. #solo-owned: bob is sole Owner (with hideHistory on + key v1), carol is Member.
	var soloOwned chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"solo-owned"}`, &soloOwned)
	h.expect(t, http.StatusOK, http.MethodPut, channelPath(soloOwned.ID)+"/members", "bob", userBody(h.users["carol"], member...), nil)
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(soloOwned.ID), "bob", `{"hideHistory":true}`, nil)
	h.expect(t, http.StatusOK, http.MethodPost, channelPath(soloOwned.ID)+"/keys", "bob", createKeyBody('b', soloOwned.ID, 1, h.users["bob"]), nil)

	// 2. #co-owned: bob and dave are both Owners.
	var coOwned chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"co-owned"}`, &coOwned)
	h.expect(t, http.StatusOK, http.MethodPut, channelPath(coOwned.ID)+"/members", "bob", userBody(h.users["dave"], owner...), nil)

	// 3. #carol-room: carol is Owner, bob is Member.
	var carolRoom chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "carol", `{"name":"carol-room"}`, &carolRoom)
	h.expect(t, http.StatusOK, http.MethodPut, channelPath(carolRoom.ID)+"/members", "carol", userBody(h.users["bob"], member...), nil)

	// 4. DM between bob and carol (must stay untouched).
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		fmt.Sprintf(`{"userIds":[%d]}`, h.users["carol"]), &dm)

	removePath := fmt.Sprintf("/chat/admin/users/%d/remove-from-channels", h.users["bob"])

	// Without transferOwnershipToUserId, removal aborts with 409 naming #solo-owned
	// and rolls back all changes.
	code, conflictBody := h.do(t, http.MethodPost, removePath, "admin", `{}`)
	if code != http.StatusConflict || !strings.Contains(conflictBody, "#solo-owned") {
		t.Fatalf("remove without handover = %d %s, want 409 naming #solo-owned", code, conflictBody)
	}
	if got := h.channelNames(t, "bob"); !slices.Equal(got, []string{"general", "", "carol-room", "co-owned", "solo-owned"}) {
		t.Fatalf("bob channels after rolled-back 409 = %v", got)
	}

	// Self-transfer (400) and nonexistent target user (404) are rejected.
	h.expect(t, http.StatusBadRequest, http.MethodPost, removePath, "admin",
		fmt.Sprintf(`{"transferOwnershipToUserId":%d}`, h.users["bob"]), nil)
	h.expect(t, http.StatusNotFound, http.MethodPost, removePath, "admin",
		`{"transferOwnershipToUserId":99999}`, nil)

	// Supplying carol as handover target transfers #solo-owned to carol and removes
	// bob from #solo-owned, #co-owned, and #carol-room atomically.
	h.drain()
	var removed chat.RemoveUserFromChannelsResult
	h.expect(t, http.StatusOK, http.MethodPost, removePath, "admin",
		fmt.Sprintf(`{"transferOwnershipToUserId":%d}`, h.users["carol"]), &removed)

	wantRemoved := []int64{soloOwned.ID, coOwned.ID, carolRoom.ID}
	slices.Sort(wantRemoved)
	if !slices.Equal(removed.RemovedChannelIDs, wantRemoved) {
		t.Fatalf("removedChannelIds = %v, want %v", removed.RemovedChannelIDs, wantRemoved)
	}
	if !slices.Equal(removed.TransferredChannelIDs, []int64{soloOwned.ID}) {
		t.Fatalf("transferredChannelIds = %v, want [%d]", removed.TransferredChannelIDs, soloOwned.ID)
	}

	// Bob keeps only #general and his DM with carol; his grants and join point on #solo-owned are gone.
	if got := h.channelNames(t, "bob"); !slices.Equal(got, []string{"general", ""}) {
		t.Fatalf("bob channels after removal = %v, want [general \"\"]", got)
	}
	var grantCount, joinCount int
	if err := h.database.Db.QueryRow(`SELECT COUNT(*) FROM chat_key_grants WHERE channel_id = $1 AND user_id = $2`,
		soloOwned.ID, h.users["bob"]).Scan(&grantCount); err != nil {
		t.Fatal(err)
	}
	if err := h.database.Db.QueryRow(`SELECT COUNT(*) FROM chat_channel_joins WHERE channel_id = $1 AND user_id = $2`,
		soloOwned.ID, h.users["bob"]).Scan(&joinCount); err != nil {
		t.Fatal(err)
	}
	if grantCount != 0 || joinCount != 0 {
		t.Errorf("bob leftover grants=%d joins=%d on #solo-owned, want 0 and 0", grantCount, joinCount)
	}

	// #solo-owned recorded carol's ownership member_set BEFORE bob's member_removed.
	var soloEvents chat.ListEventsResult
	h.expect(t, http.StatusOK, http.MethodGet, channelPath(soloOwned.ID)+"/events", "carol", "", &soloEvents)
	n := len(soloEvents.Events)
	if n < 2 || soloEvents.Events[n-2].Kind != chat.EventMemberSet || soloEvents.Events[n-1].Kind != chat.EventMemberRemoved {
		t.Fatalf("#solo-owned tail events = %+v, want member_set then member_removed", soloEvents.Events)
	}

	var overview chat.AdminOverviewResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/admin/overview", "admin", "", &overview)
	if bobMember := findAdminMember(t, overview.Members, h.users["bob"]); bobMember.DirectChannelCount != 0 {
		t.Errorf("bob directChannelCount after removal = %d, want 0", bobMember.DirectChannelCount)
	}
	if solo := findAdminChannel(t, overview.Channels, soloOwned.ID); solo.OwnerCount != 1 || solo.NeedsOwner {
		t.Errorf("#solo-owned after removal = %+v", solo)
	}
}
