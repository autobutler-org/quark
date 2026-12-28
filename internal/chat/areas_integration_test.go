package chat_test

import (
	"fmt"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func (h harness) drainAreasChanged() int {
	n := 0
	for _, evt := range h.drain() {
		if evt.Kind == eventbus.EventChatAreasChanged {
			n++
		}
	}
	return n
}

func areaPath(id int64) string {
	return "/chat/areas/" + strconv.FormatInt(id, 10)
}

func channelPath(id int64) string {
	return "/chat/channels/" + strconv.FormatInt(id, 10)
}

func areaNames(areas []chat.Area) []string {
	out := make([]string, 0, len(areas))
	for _, a := range areas {
		out = append(out, a.Name)
	}
	return out
}

// TestAreas_LifecycleAndReorder exercises create, validation, duplicate
// rejection, rename, atomic reorder, delete, and chat_areas_changed SSE events (#5535).
func TestAreas_LifecycleAndReorder(t *testing.T) {
	t.Parallel()
	h := newHarness(t)
	h.drain()

	var home, kids, projects chat.Area
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"  Home  "}`, &home)
	if home.Name != "Home" || home.Position != 0 {
		t.Fatalf("home = %+v, want trimmed Home at position 0", home)
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("create emitted %d chat_areas_changed events, want 1", got)
	}

	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"Kids"}`, &kids)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"Projects"}`, &projects)
	if kids.Position != 1 || projects.Position != 2 {
		t.Fatalf("positions = (%d, %d), want (1, 2)", kids.Position, projects.Position)
	}
	h.drain()

	// Validation and case-insensitive uniqueness.
	h.expect(t, http.StatusConflict, http.MethodPost, "/chat/areas", "admin", `{"name":"home"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/chat/areas", "admin", `{"name":"   "}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/chat/areas", "admin", fmt.Sprintf(`{"name":%q}`, strings.Repeat("a", 49)), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/chat/areas", "admin", `{"name":"line\nbreak"}`, nil)

	// Rename.
	var renamed chat.Area
	h.expect(t, http.StatusOK, http.MethodPatch, areaPath(kids.ID), "admin", `{"name":"School & Kids"}`, &renamed)
	if renamed.Name != "School & Kids" || renamed.Position != 1 {
		t.Fatalf("renamed = %+v, want School & Kids at position 1", renamed)
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("rename emitted %d chat_areas_changed events, want 1", got)
	}
	h.expect(t, http.StatusConflict, http.MethodPatch, areaPath(kids.ID), "admin", `{"name":"HOME"}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, areaPath(99999), "admin", `{"name":"Missing"}`, nil)

	// Reorder atomically.
	var reordered chat.ListAreasResult
	reorderBody := fmt.Sprintf(`{"areaIds":[%d,%d,%d]}`, projects.ID, home.ID, kids.ID)
	h.expect(t, http.StatusOK, http.MethodPut, "/chat/areas/order", "admin", reorderBody, &reordered)
	if !reordered.CanManage || !slices.Equal(areaNames(reordered.Areas), []string{"Projects", "Home", "School & Kids"}) {
		t.Fatalf("reordered = %+v", reordered)
	}
	for i, a := range reordered.Areas {
		if a.Position != int32(i) {
			t.Errorf("area %d (%s) position = %d, want %d", i, a.Name, a.Position, i)
		}
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("reorder emitted %d chat_areas_changed events, want 1", got)
	}

	// Reject malformed reorder payloads (missing, duplicate, or unknown area IDs).
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/areas/order", "admin", fmt.Sprintf(`{"areaIds":[%d,%d]}`, projects.ID, home.ID), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/areas/order", "admin", fmt.Sprintf(`{"areaIds":[%d,%d,%d]}`, projects.ID, projects.ID, home.ID), nil)
	h.expect(t, http.StatusBadRequest, http.MethodPut, "/chat/areas/order", "admin", fmt.Sprintf(`{"areaIds":[%d,%d,99999]}`, projects.ID, home.ID), nil)

	// Delete area.
	h.drain()
	h.expect(t, http.StatusNoContent, http.MethodDelete, areaPath(home.ID), "admin", "", nil)
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("delete emitted %d chat_areas_changed events, want 1", got)
	}
	h.expect(t, http.StatusNotFound, http.MethodDelete, areaPath(home.ID), "admin", "", nil)

	var listed chat.ListAreasResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/areas", "admin", "", &listed)
	if !slices.Equal(areaNames(listed.Areas), []string{"Projects", "School & Kids"}) {
		t.Fatalf("listed after delete = %+v", listed)
	}
}

// TestAreas_ChannelGroupingAndDeleteSafety tests assigning a channel on create
// and patch, moving between areas and back to ungrouped (via clearArea, null,
// and 0), and preserving channels ungrouped when an area is deleted (#5535).
func TestAreas_ChannelGroupingAndDeleteSafety(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	var home, kids chat.Area
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"Home"}`, &home)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"Kids"}`, &kids)
	h.drain()

	// Create a channel directly inside Home.
	var bills chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob",
		fmt.Sprintf(`{"name":"bills","areaId":%d,"areaPosition":2}`, home.ID), &bills)
	if bills.AreaID == nil || *bills.AreaID != home.ID || bills.AreaPosition != 2 {
		t.Fatalf("created bills = %+v, want areaId=%d areaPosition=2", bills, home.ID)
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("creating channel in area emitted %d chat_areas_changed, want 1", got)
	}

	// Create an ungrouped channel, move it into Home, then move it to Kids,
	// then move it back to ungrouped via clearArea, explicit null, and 0.
	var school chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"school"}`, &school)
	if school.AreaID != nil || school.AreaPosition != 0 {
		t.Fatalf("ungrouped school = %+v, want nil areaId", school)
	}
	h.drain()

	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob",
		fmt.Sprintf(`{"areaId":%d,"areaPosition":1}`, home.ID), &school)
	if school.AreaID == nil || *school.AreaID != home.ID || school.AreaPosition != 1 {
		t.Fatalf("school in Home = %+v", school)
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("moving channel into area emitted %d chat_areas_changed, want 1", got)
	}

	// Updating topic alone preserves areaId and areaPosition and emits no chat_areas_changed.
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob", `{"topic":"bus schedule"}`, &school)
	if school.AreaID == nil || *school.AreaID != home.ID || school.AreaPosition != 1 || school.Topic != "bus schedule" {
		t.Fatalf("topic update lost area state: %+v", school)
	}
	if got := h.drainAreasChanged(); got != 0 {
		t.Fatalf("topic-only update emitted %d chat_areas_changed, want 0", got)
	}

	// Move between areas (Home -> Kids).
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob",
		fmt.Sprintf(`{"areaId":%d}`, kids.ID), &school)
	if school.AreaID == nil || *school.AreaID != kids.ID || school.AreaPosition != 0 {
		t.Fatalf("school moved to Kids = %+v", school)
	}
	if got := h.drainAreasChanged(); got != 1 {
		t.Fatalf("moving channel between areas emitted %d chat_areas_changed, want 1", got)
	}

	// Ungroup via clearArea: true.
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob", `{"clearArea":true}`, &school)
	if school.AreaID != nil || school.AreaPosition != 0 {
		t.Fatalf("school after clearArea = %+v, want ungrouped", school)
	}
	h.drain()

	// Re-group and ungroup via explicit JSON null {"areaId":null}.
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob",
		fmt.Sprintf(`{"areaId":%d,"areaPosition":4}`, kids.ID), &school)
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob", `{"areaId":null}`, &school)
	if school.AreaID != nil || school.AreaPosition != 0 {
		t.Fatalf("school after areaId:null = %+v, want ungrouped", school)
	}

	// Put school back in Kids, delete Home via API and Kids via raw SQL ON DELETE SET NULL:
	// neither bills nor school is deleted, and both become ungrouped!
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(school.ID), "bob",
		fmt.Sprintf(`{"areaId":%d}`, kids.ID), &school)
	h.expect(t, http.StatusNoContent, http.MethodDelete, areaPath(home.ID), "bob", "", nil)

	if _, err := h.database.Db.Exec(`DELETE FROM chat_channel_areas WHERE id = $1`, kids.ID); err != nil {
		t.Fatalf("raw delete kids area: %v", err)
	}

	var channels chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "bob", "", &channels)
	foundBills, foundSchool := false, false
	for _, ch := range channels.Channels {
		if ch.ID == bills.ID {
			foundBills = true
			if ch.AreaID != nil || ch.AreaPosition != 0 {
				t.Errorf("bills after area API delete = %+v, want ungrouped", ch)
			}
		}
		if ch.ID == school.ID {
			foundSchool = true
			if ch.AreaID != nil {
				t.Errorf("school after raw ON DELETE SET NULL = %+v, want nil AreaID", ch)
			}
		}
	}
	if !foundBills || !foundSchool {
		t.Fatalf("channels missing after area deletes: foundBills=%v foundSchool=%v", foundBills, foundSchool)
	}
}

// TestAreas_GeneralAndDirectMessageRejected refuses placing general or a direct
// message in an area with 400 Bad Request (#3560, #5535).
func TestAreas_GeneralAndDirectMessageRejected(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	var home chat.Area
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "admin", `{"name":"Home"}`, &home)

	var listed chat.ListChannelsResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/channels", "admin", "", &listed)
	general := listed.Channels[0]
	if !general.IsDefault || general.AreaID != nil {
		t.Fatalf("general = %+v", general)
	}

	// Attempting to assign general to an area is 400, while editing general's topic still works.
	code, body := h.do(t, http.MethodPatch, channelPath(general.ID), "admin", fmt.Sprintf(`{"areaId":%d}`, home.ID))
	if code != http.StatusBadRequest || !strings.Contains(body, "general") {
		t.Fatalf("assigning general to area = %d %s, want 400 naming general", code, body)
	}
	var updatedGeneral chat.Channel
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(general.ID), "admin", `{"topic":"Household lobby"}`, &updatedGeneral)
	if updatedGeneral.Topic != "Household lobby" || updatedGeneral.AreaID != nil {
		t.Fatalf("updated general = %+v", updatedGeneral)
	}

	// Open a DM between bob and carol; members get 400 when placing it in an area,
	// while outsiders (including a non-member admin) get 404.
	var dm chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/dms", "bob",
		fmt.Sprintf(`{"userIds":[%d]}`, h.users["carol"]), &dm)
	dmCode, dmBody := h.do(t, http.MethodPatch, channelPath(dm.ID), "bob", fmt.Sprintf(`{"areaId":%d}`, home.ID))
	if dmCode != http.StatusBadRequest || !strings.Contains(dmBody, "direct message") {
		t.Fatalf("assigning DM to area = %d %s, want 400 naming direct message", dmCode, dmBody)
	}
	h.expect(t, http.StatusNotFound, http.MethodPatch, channelPath(dm.ID), "dave", fmt.Sprintf(`{"areaId":%d}`, home.ID), nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, channelPath(dm.ID), "admin", fmt.Sprintf(`{"areaId":%d}`, home.ID), nil)

	// Nonexistent areaId on channel create or patch returns 404.
	h.expect(t, http.StatusNotFound, http.MethodPost, "/chat/channels", "bob", `{"name":"ghost","areaId":99999}`, nil)
	var chores chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"chores"}`, &chores)
	h.expect(t, http.StatusNotFound, http.MethodPatch, channelPath(chores.ID), "bob", `{"areaId":99999}`, nil)
}

// TestAreas_PermissionsAndVisibilityFiltering hides empty and inaccessible
// areas from non-managers while showing all areas to managers, and verifies an
// area never grants access to private channels inside it (#3560, #5535).
func TestAreas_PermissionsAndVisibilityFiltering(t *testing.T) {
	t.Parallel()
	h := newHarness(t)

	// Before bob creates or manages any channel, bob and carol are ordinary readers.
	h.expect(t, http.StatusForbidden, http.MethodPost, "/chat/areas", "carol", `{"name":"Nope"}`, nil)

	// bob creates #secret-plans (gaining manage_channel) and #recipes (sharing viewer with carol).
	var secret, recipes chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"secret-plans"}`, &secret)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob", `{"name":"recipes"}`, &recipes)
	h.expect(t, http.StatusOK, http.MethodPut, channelPath(recipes.ID)+"/members", "bob", userBody(h.users["carol"], viewer...), nil)

	// Now bob is a channel manager and can create areas.
	var emptyArea, privateArea, familyArea chat.Area
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "bob", `{"name":"Empty"}`, &emptyArea)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "bob", `{"name":"Private"}`, &privateArea)
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/areas", "bob", `{"name":"Family"}`, &familyArea)

	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(secret.ID), "bob", fmt.Sprintf(`{"areaId":%d}`, privateArea.ID), nil)
	h.expect(t, http.StatusOK, http.MethodPatch, channelPath(recipes.ID), "bob", fmt.Sprintf(`{"areaId":%d}`, familyArea.ID), nil)

	// Managers (admin and bob) see every area, empty and private included, with canManage=true.
	for _, manager := range []string{"admin", "bob"} {
		var res chat.ListAreasResult
		h.expect(t, http.StatusOK, http.MethodGet, "/chat/areas", manager, "", &res)
		if !res.CanManage || !slices.Equal(areaNames(res.Areas), []string{"Empty", "Private", "Family"}) {
			t.Fatalf("%s areas = %+v, want all 3 with canManage=true", manager, res)
		}
	}

	// Non-manager carol sees only Family (where she sees #recipes), with canManage=false.
	var carolAreas chat.ListAreasResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/areas", "carol", "", &carolAreas)
	if carolAreas.CanManage || !slices.Equal(areaNames(carolAreas.Areas), []string{"Family"}) {
		t.Fatalf("carol areas = %+v, want [Family] with canManage=false", carolAreas)
	}

	// Non-manager dave sees zero channels in any area, so he receives an empty area list.
	var daveAreas chat.ListAreasResult
	h.expect(t, http.StatusOK, http.MethodGet, "/chat/areas", "dave", "", &daveAreas)
	if daveAreas.CanManage || len(daveAreas.Areas) != 0 {
		t.Fatalf("dave areas = %+v, want [] with canManage=false", daveAreas)
	}

	// carol cannot mutate areas or move #recipes (where she is only a viewer).
	h.expect(t, http.StatusForbidden, http.MethodPost, "/chat/areas", "carol", `{"name":"Sneaky"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, areaPath(familyArea.ID), "carol", `{"name":"Renamed"}`, nil)
	h.expect(t, http.StatusForbidden, http.MethodPut, "/chat/areas/order", "carol", fmt.Sprintf(`{"areaIds":[%d]}`, familyArea.ID), nil)
	h.expect(t, http.StatusForbidden, http.MethodDelete, areaPath(familyArea.ID), "carol", "", nil)
	h.expect(t, http.StatusForbidden, http.MethodPatch, channelPath(recipes.ID), "carol", `{"clearArea":true}`, nil)

	// Putting another private channel (#surprise, bob-only) into Family grants carol zero access to #surprise.
	var surprise chat.Channel
	h.expect(t, http.StatusCreated, http.MethodPost, "/chat/channels", "bob",
		fmt.Sprintf(`{"name":"surprise","areaId":%d}`, familyArea.ID), &surprise)
	if got := h.channelNames(t, "carol"); !slices.Equal(got, []string{"general", "recipes"}) {
		t.Fatalf("carol channels = %v, want [general recipes]", got)
	}
	h.expect(t, http.StatusNotFound, http.MethodGet, channelPath(surprise.ID)+"/messages", "carol", "", nil)
}
