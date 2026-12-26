package albums_test

import (
	"context"
	"encoding/json"
	"image/color"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// photoCommentFixture is Alice's album "Family Trip" holding two of her
// photos, with paths to the comment routes of each.
type photoCommentFixture struct {
	*shareTestHarness
	albumID   int64
	albumPath string
	// beach and receipt are the album's two items.
	beach       albums.AlbumItemJSON
	receipt     albums.AlbumItemJSON
	beachPath   string
	receiptPath string
}

const (
	commentBeachPhoto   = "users/alice/vacation/beach.jpg"
	commentReceiptPhoto = "users/alice/vacation/receipt.jpg"
)

func newPhotoCommentFixture(t *testing.T) *photoCommentFixture {
	t.Helper()
	h := newShareTestHarness(t)
	writeTestJPEG(t, h.storage.FilesPath, commentBeachPhoto, color.RGBA{R: 20, G: 120, B: 220, A: 255})
	writeTestJPEG(t, h.storage.FilesPath, commentReceiptPhoto, color.RGBA{R: 220, G: 20, B: 20, A: 255})

	h.actAs(h.alice, false)
	w := h.do(http.MethodPost, "/api/v1/albums", `{"name":"Family Trip"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create album = %d (%s), want 201", w.Code, w.Body.String())
	}
	album := testkit.DecodeJSON[albums.AlbumJSON](t, w)
	f := &photoCommentFixture{
		shareTestHarness: h,
		albumID:          album.ID,
		albumPath:        "/api/v1/albums/" + strconv.FormatInt(album.ID, 10),
	}
	f.beach = f.addPhoto(f.albumPath, commentBeachPhoto)
	f.receipt = f.addPhoto(f.albumPath, commentReceiptPhoto)
	f.beachPath = f.itemPath(f.beach.ID)
	f.receiptPath = f.itemPath(f.receipt.ID)
	return f
}

func (f *photoCommentFixture) addPhoto(albumPath, relPath string) albums.AlbumItemJSON {
	f.t.Helper()
	w := f.do(http.MethodPost, albumPath+"/items", `{"deviceSerial":"","relPath":"`+relPath+`"}`)
	if w.Code != http.StatusCreated {
		f.t.Fatalf("add photo %s = %d (%s), want 201", relPath, w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[albums.AlbumItemJSON](f.t, w)
}

func (f *photoCommentFixture) itemPath(itemID int64) string {
	return f.albumPath + "/items/" + strconv.FormatInt(itemID, 10)
}

func (f *photoCommentFixture) share(user db.User, role string) {
	f.t.Helper()
	f.actAs(f.alice, false)
	body := `{"userId":` + strconv.FormatInt(user.ID, 10) + `,"role":"` + role + `"}`
	if w := f.do(http.MethodPut, f.albumPath+"/shares", body); w.Code != http.StatusOK {
		f.t.Fatalf("share with %s = %d (%s), want 200", user.Username, w.Code, w.Body.String())
	}
}

// comment posts text on the item at itemPath as the acting account and
// returns the thread it answers.
func (f *photoCommentFixture) comment(itemPath, text string) albums.PhotoCommentThreadJSON {
	f.t.Helper()
	body, _ := json.Marshal(map[string]string{"text": text})
	w := f.do(http.MethodPost, itemPath+"/comments", string(body))
	if w.Code != http.StatusCreated {
		f.t.Fatalf("POST comment = %d (%s), want 201", w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[albums.PhotoCommentThreadJSON](f.t, w)
}

func (f *photoCommentFixture) thread(itemPath string) albums.PhotoCommentThreadJSON {
	f.t.Helper()
	w := f.do(http.MethodGet, itemPath+"/comments", "")
	if w.Code != http.StatusOK {
		f.t.Fatalf("GET comments = %d (%s), want 200", w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[albums.PhotoCommentThreadJSON](f.t, w)
}

func (f *photoCommentFixture) summaries() []albums.PhotoCommentSummaryJSON {
	f.t.Helper()
	w := f.do(http.MethodGet, f.albumPath+"/comments", "")
	if w.Code != http.StatusOK {
		f.t.Fatalf("GET album comments = %d (%s), want 200", w.Code, w.Body.String())
	}
	return testkit.DecodeJSON[albums.PhotoCommentSummariesJSON](f.t, w).Items
}

// commentNotifications lists user's photo_comments notifications.
func (f *photoCommentFixture) commentNotifications(user db.User) []notifications.Notification {
	f.t.Helper()
	listed, err := notifications.List(context.Background(), notifications.ListParams{
		Queries: f.database.Queries,
		UserID:  user.ID,
		Now:     time.Now(),
	})
	if err != nil {
		f.t.Fatalf("list notifications for %s: %v", user.Username, err)
	}
	var out []notifications.Notification
	for _, n := range listed.Notifications {
		if n.Type == notifications.TypePhotoComments {
			out = append(out, n)
		}
	}
	return out
}

// everyCommentRequest is one request to each comment and reaction route of
// the item at itemPath, for checking who is turned away.
func (f *photoCommentFixture) everyCommentRequest(itemPath string, commentID int64) []struct{ method, path, body string } {
	comment := itemPath + "/comments/" + strconv.FormatInt(commentID, 10)
	return []struct{ method, path, body string }{
		{http.MethodGet, f.albumPath + "/comments", ""},
		{http.MethodGet, itemPath + "/comments", ""},
		{http.MethodPost, itemPath + "/comments", `{"text":"hello"}`},
		{http.MethodPatch, comment, `{"text":"changed"}`},
		{http.MethodDelete, comment, ""},
		{http.MethodPut, itemPath + "/comments/seen", ""},
		{http.MethodPut, itemPath + "/reaction", `{"reaction":"heart"}`},
		{http.MethodDelete, itemPath + "/reaction", ""},
	}
}

// TestPhotoComments_NonMembersGet404Everywhere is the access rule that matters
// most (#4182): an account outside the album, an admin included, learns
// nothing from any comment route, before the album is shared, while it is
// shared with someone else, and after their own access is taken away.
func TestPhotoComments_NonMembersGet404Everywhere(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.actAs(f.alice, false)
	first := f.comment(f.beachPath, "Look at the dog's face!").Comments[0]

	assertAll404 := func(t *testing.T, user db.User, isAdmin bool) {
		t.Helper()
		f.actAs(user, isAdmin)
		for _, req := range f.everyCommentRequest(f.beachPath, first.ID) {
			w := f.do(req.method, req.path, req.body)
			if w.Code != http.StatusNotFound {
				t.Errorf("%s %s as %s = %d (%s), want 404", req.method, req.path, user.Username, w.Code, w.Body.String())
			}
			if strings.Contains(w.Body.String(), "dog") {
				t.Errorf("%s %s as %s leaked comment text: %s", req.method, req.path, user.Username, w.Body.String())
			}
		}
		if got := f.commentNotifications(user); len(got) != 0 {
			t.Errorf("%s got photo_comments notifications %+v, want none", user.Username, got)
		}
	}

	t.Run("before sharing", func(t *testing.T) {
		assertAll404(t, f.bob, false)
		assertAll404(t, f.carol, false)
		assertAll404(t, f.admin, true)
	})

	f.share(f.bob, "viewer")
	t.Run("shared with someone else", func(t *testing.T) {
		assertAll404(t, f.carol, false)
		assertAll404(t, f.admin, true)
	})

	f.actAs(f.bob, false)
	f.comment(f.beachPath, "What a day")
	f.actAs(f.alice, false)
	if w := f.do(http.MethodDelete, f.albumPath+"/shares/"+strconv.FormatInt(f.bob.ID, 10), ""); w.Code != http.StatusOK {
		t.Fatalf("unshare = %d (%s), want 200", w.Code, w.Body.String())
	}
	t.Run("after the share is removed", func(t *testing.T) {
		assertAll404(t, f.bob, false)
	})

	// Nothing a non-member tried changed the photo's comments, and Bob's
	// comment stays under his name after he lost access.
	f.actAs(f.alice, false)
	thread := f.thread(f.beachPath)
	if len(thread.Comments) != 2 || len(thread.Reactions) != 0 {
		t.Fatalf("thread after refused requests = %+v, want Alice's and Bob's comments and no reactions", thread)
	}
	if thread.Comments[0].Text != "Look at the dog's face!" || thread.Comments[1].Username != "bob" || thread.Comments[1].Text != "What a day" {
		t.Errorf("comments = %+v, want Alice's unchanged and Bob's kept under his name", thread.Comments)
	}
}

// TestPhotoComments_MembersCommentAndReact checks what each role may do: a
// view-only member comments and reacts like anyone, only an author edits a
// comment, and the album owner deletes any.
func TestPhotoComments_MembersCommentAndReact(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.share(f.bob, "viewer")
	f.share(f.carol, "contributor")

	f.actAs(f.alice, false)
	aliceComment := f.comment(f.beachPath, "  Look at the dog's face!  ").Comments[0]
	if aliceComment.Text != "Look at the dog's face!" || aliceComment.Username != "alice" || !aliceComment.CanEdit || !aliceComment.CanDelete {
		t.Fatalf("alice's comment = %+v, want trimmed text she can edit and delete", aliceComment)
	}

	f.actAs(f.bob, false)
	thread := f.comment(f.beachPath, "Ha!")
	if len(thread.Comments) != 2 {
		t.Fatalf("viewer's thread = %+v, want two comments", thread)
	}
	if seen := thread.Comments[0]; seen.CanEdit || seen.CanDelete {
		t.Errorf("viewer may edit/delete alice's comment: %+v", seen)
	}
	bobComment := thread.Comments[1]
	if !bobComment.CanEdit || !bobComment.CanDelete {
		t.Errorf("viewer cannot edit/delete own comment: %+v", bobComment)
	}
	aliceCommentPath := f.beachPath + "/comments/" + strconv.FormatInt(aliceComment.ID, 10)
	bobCommentPath := f.beachPath + "/comments/" + strconv.FormatInt(bobComment.ID, 10)

	// A member edits and deletes only their own.
	if w := f.do(http.MethodPatch, aliceCommentPath, `{"text":"hacked"}`); w.Code != http.StatusForbidden {
		t.Errorf("viewer edit of owner's comment = %d, want 403", w.Code)
	}
	if w := f.do(http.MethodDelete, aliceCommentPath, ""); w.Code != http.StatusForbidden {
		t.Errorf("viewer delete of owner's comment = %d, want 403", w.Code)
	}
	f.actAs(f.carol, false)
	if w := f.do(http.MethodDelete, bobCommentPath, ""); w.Code != http.StatusForbidden {
		t.Errorf("contributor delete of viewer's comment = %d, want 403", w.Code)
	}
	f.actAs(f.bob, false)
	w := f.do(http.MethodPatch, bobCommentPath, `{"text":"Ha ha!"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("viewer edit of own comment = %d (%s), want 200", w.Code, w.Body.String())
	}
	if edited := testkit.DecodeJSON[albums.PhotoCommentThreadJSON](t, w).Comments[1]; edited.Text != "Ha ha!" || edited.EditedAt == "" {
		t.Errorf("edited comment = %+v, want new text marked edited", edited)
	}

	// The owner cannot put words in a member's mouth, but can delete theirs.
	f.actAs(f.alice, false)
	if w := f.do(http.MethodPatch, bobCommentPath, `{"text":"rewritten"}`); w.Code != http.StatusForbidden {
		t.Errorf("owner edit of member's comment = %d, want 403", w.Code)
	}
	if got := f.thread(f.beachPath).Comments[1]; !got.CanDelete || got.CanEdit {
		t.Errorf("owner's view of member's comment = %+v, want deletable and not editable", got)
	}
	if w := f.do(http.MethodDelete, bobCommentPath, ""); w.Code != http.StatusOK {
		t.Fatalf("owner delete of member's comment = %d (%s), want 200", w.Code, w.Body.String())
	}
	if w := f.do(http.MethodDelete, bobCommentPath, ""); w.Code != http.StatusNotFound {
		t.Errorf("delete of a deleted comment = %d, want 404", w.Code)
	}

	// Reactions: one per account per photo, replaced by the next, from the
	// fixed set only.
	f.actAs(f.bob, false)
	if w := f.do(http.MethodPut, f.beachPath+"/reaction", `{"reaction":"heart"}`); w.Code != http.StatusOK {
		t.Fatalf("viewer react = %d (%s), want 200", w.Code, w.Body.String())
	}
	w = f.do(http.MethodPut, f.beachPath+"/reaction", `{"reaction":"surprised"}`)
	reacted := testkit.DecodeJSON[albums.PhotoCommentThreadJSON](t, w)
	if len(reacted.Reactions) != 1 || reacted.Reactions[0].Reaction != "surprised" || reacted.Reactions[0].Username != "bob" || reacted.MyReaction != "surprised" {
		t.Errorf("reactions after replacing = %+v (mine %q), want bob's one surprised", reacted.Reactions, reacted.MyReaction)
	}
	for _, body := range []string{`{"reaction":"skull"}`, `{"reaction":""}`, `{}`, `not json`} {
		if w := f.do(http.MethodPut, f.beachPath+"/reaction", body); w.Code != http.StatusBadRequest {
			t.Errorf("react %s = %d, want 400", body, w.Code)
		}
	}
	f.actAs(f.alice, false)
	if got := f.thread(f.beachPath); got.MyReaction != "" || len(got.Reactions) != 1 {
		t.Errorf("owner's view of reactions = %+v (mine %q), want bob's only", got.Reactions, got.MyReaction)
	}
	f.actAs(f.bob, false)
	w = f.do(http.MethodDelete, f.beachPath+"/reaction", "")
	if cleared := testkit.DecodeJSON[albums.PhotoCommentThreadJSON](t, w); w.Code != http.StatusOK || len(cleared.Reactions) != 0 || cleared.MyReaction != "" {
		t.Errorf("clear reaction = %d %+v, want 200 and none left", w.Code, cleared)
	}

	// Text limits.
	for name, text := range map[string]string{
		"empty":    "",
		"blank":    "   \n ",
		"too long": strings.Repeat("é", albums.MaxPhotoCommentLength+1),
	} {
		body, _ := json.Marshal(map[string]string{"text": text})
		if w := f.do(http.MethodPost, f.beachPath+"/comments", string(body)); w.Code != http.StatusBadRequest {
			t.Errorf("%s comment = %d, want 400", name, w.Code)
		}
	}
	longest := strings.Repeat("é", albums.MaxPhotoCommentLength)
	if got := f.comment(f.beachPath, longest); got.Comments[len(got.Comments)-1].Text != longest {
		t.Errorf("a %d-character comment was not stored whole", albums.MaxPhotoCommentLength)
	}
}

// TestPhotoComments_BelongToThePhotoInThatAlbum checks a comment is reachable
// only through its own album and item: not through another album holding the
// same photo, not through another item's path, and not on a system album.
func TestPhotoComments_BelongToThePhotoInThatAlbum(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.actAs(f.alice, false)
	comment := f.comment(f.beachPath, "Only here").Comments[0]

	w := f.do(http.MethodPost, "/api/v1/albums", `{"name":"Other"}`)
	other := testkit.DecodeJSON[albums.AlbumJSON](t, w)
	otherPath := "/api/v1/albums/" + strconv.FormatInt(other.ID, 10)
	otherItem := f.addPhoto(otherPath, commentBeachPhoto)

	// The same photo in another album has its own, empty, thread.
	w = f.do(http.MethodGet, otherPath+"/items/"+strconv.FormatInt(otherItem.ID, 10)+"/comments", "")
	if got := testkit.DecodeJSON[albums.PhotoCommentThreadJSON](t, w); w.Code != http.StatusOK || len(got.Comments) != 0 {
		t.Errorf("same photo in another album = %d %+v, want an empty thread", w.Code, got)
	}
	// An item id is only good inside its own album.
	if w := f.do(http.MethodGet, otherPath+"/items/"+strconv.FormatInt(f.beach.ID, 10)+"/comments", ""); w.Code != http.StatusNotFound {
		t.Errorf("item through another album = %d, want 404", w.Code)
	}
	// A comment id is only good under its own item.
	wrongItem := f.receiptPath + "/comments/" + strconv.FormatInt(comment.ID, 10)
	if w := f.do(http.MethodPatch, wrongItem, `{"text":"moved"}`); w.Code != http.StatusNotFound {
		t.Errorf("edit through another item = %d, want 404", w.Code)
	}
	if w := f.do(http.MethodDelete, wrongItem, ""); w.Code != http.StatusNotFound {
		t.Errorf("delete through another item = %d, want 404", w.Code)
	}
	if w := f.do(http.MethodGet, f.albumPath+"/items/999999/comments", ""); w.Code != http.StatusNotFound {
		t.Errorf("missing item = %d, want 404", w.Code)
	}
	if w := f.do(http.MethodGet, f.albumPath+"/items/abc/comments", ""); w.Code != http.StatusBadRequest {
		t.Errorf("malformed item id = %d, want 400", w.Code)
	}

	// Favorites cannot be shared, so it has no comments.
	listed := testkit.DecodeJSON[[]albums.AlbumJSON](t, f.do(http.MethodGet, "/api/v1/albums", ""))
	favorites := slices.IndexFunc(listed, func(a albums.AlbumJSON) bool { return a.SmartType != nil })
	if favorites < 0 {
		t.Fatal("no system album listed")
	}
	favoritesPath := "/api/v1/albums/" + strconv.FormatInt(listed[favorites].ID, 10)
	if w := f.do(http.MethodGet, favoritesPath+"/comments", ""); w.Code != http.StatusForbidden {
		t.Errorf("comments on a system album = %d, want 403", w.Code)
	}

	// Taking the photo out of the album removes its comments with it.
	if w := f.do(http.MethodDelete, f.albumPath+"/items", `{"deviceSerial":"","relPath":"`+commentBeachPhoto+`"}`); w.Code != http.StatusNoContent {
		t.Fatalf("remove photo = %d (%s), want 204", w.Code, w.Body.String())
	}
	if w := f.do(http.MethodGet, f.beachPath+"/comments", ""); w.Code != http.StatusNotFound {
		t.Errorf("comments of a removed photo = %d, want 404", w.Code)
	}
	if left, err := f.database.Queries.ListPhotoComments(context.Background(), f.beach.ID); err != nil || len(left) != 0 {
		t.Errorf("comments left behind by a removed photo: %+v %v", left, err)
	}
}

// TestPhotoComments_OwnerPrivatePhotoHidesItsComments checks a photo the owner
// keeps private takes its comments out of a member's reach, counts and
// notifications, while the owner still sees them.
func TestPhotoComments_OwnerPrivatePhotoHidesItsComments(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.share(f.bob, "viewer")
	f.actAs(f.alice, false)
	comment := f.comment(f.receiptPath, "Keep this one quiet").Comments[0]
	f.comment(f.beachPath, "Sunny")

	if err := f.database.Queries.MarkPhotoVisibility(context.Background(), db.MarkPhotoVisibilityParams{
		UserID:       f.alice.ID,
		DeviceSerial: "",
		RelPath:      commentReceiptPhoto,
		State:        visibilityutil.StatePrivate,
	}); err != nil {
		t.Fatal(err)
	}

	f.actAs(f.bob, false)
	for _, req := range f.everyCommentRequest(f.receiptPath, comment.ID)[1:] {
		if w := f.do(req.method, req.path, req.body); w.Code != http.StatusNotFound {
			t.Errorf("%s %s on owner's private photo = %d (%s), want 404", req.method, req.path, w.Code, w.Body.String())
		}
	}
	if got := f.summaries(); len(got) != 1 || got[0].ItemID != f.beach.ID {
		t.Errorf("member's summaries = %+v, want only the photo they can see", got)
	}
	if got := f.commentNotifications(f.bob); len(got) != 1 || got[0].CommentCount != 1 {
		t.Errorf("member's notifications = %+v, want one new comment (the visible photo's)", got)
	}
}

// TestPhotoComments_NewCommentCountsAndNotifications follows "N new comments"
// from a comment to the bell and back to zero, and checks the notification
// and the event carry counts and ids, never text.
func TestPhotoComments_NewCommentCountsAndNotifications(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.actAs(f.alice, false)
	f.comment(f.beachPath, "Written before Bob joined")
	f.share(f.bob, "viewer")

	// What was said before Bob joined is not new to him.
	if got := f.commentNotifications(f.bob); len(got) != 0 {
		t.Errorf("notifications for comments older than the share = %+v, want none", got)
	}

	f.drainEvents()
	f.actAs(f.alice, false)
	f.comment(f.beachPath, "SECRET-TEXT one")
	f.comment(f.receiptPath, "SECRET-TEXT two")

	var changed []eventbus.PhotoCommentsChanged
	for _, evt := range f.drainEvents() {
		if evt.Kind != eventbus.EventPhotoCommentsChanged {
			continue
		}
		data, ok := evt.Data.(eventbus.PhotoCommentsChanged)
		if !ok {
			t.Fatalf("event data = %T, want PhotoCommentsChanged", evt.Data)
		}
		changed = append(changed, data)
		if body, err := json.Marshal(evt); err != nil || strings.Contains(string(body), "SECRET") || strings.Contains(string(body), "alice") {
			t.Errorf("event JSON = %s %v, want ids only", body, err)
		}
	}
	if len(changed) != 2 || changed[0].AlbumID != f.albumID || changed[0].ItemID != f.beach.ID || changed[1].ItemID != f.receipt.ID {
		t.Fatalf("events = %+v, want one per comment naming album and item", changed)
	}
	for _, data := range changed {
		audience := slices.Sorted(slices.Values(data.Audience))
		if !slices.Equal(audience, slices.Sorted(slices.Values([]int64{f.alice.ID, f.bob.ID}))) {
			t.Errorf("event audience = %v, want alice and bob only", data.Audience)
		}
	}

	// Alice wrote them, so they are not new to her.
	if got := f.commentNotifications(f.alice); len(got) != 0 {
		t.Errorf("author's notifications = %+v, want none", got)
	}
	got := f.commentNotifications(f.bob)
	if len(got) != 1 || got[0].CommentCount != 2 || got[0].AlbumID != f.albumID || got[0].AlbumName != "Family Trip" ||
		got[0].Link != "/photos?album="+strconv.FormatInt(f.albumID, 10) {
		t.Fatalf("bob's notifications = %+v, want one for the album counting 2", got)
	}
	if body, err := json.Marshal(got); err != nil || strings.Contains(string(body), "SECRET") {
		t.Errorf("notification JSON = %s %v, want no comment text", body, err)
	}

	f.actAs(f.bob, false)
	unseen := map[int64]int64{}
	for _, s := range f.summaries() {
		unseen[s.ItemID] = s.UnseenCount
		if s.ItemID == f.beach.ID && s.CommentCount != 2 {
			t.Errorf("beach comment count = %d, want 2", s.CommentCount)
		}
	}
	if unseen[f.beach.ID] != 1 || unseen[f.receipt.ID] != 1 {
		t.Errorf("unseen counts = %v, want 1 on each photo", unseen)
	}

	// Looking at one photo's comments clears that photo only, and tells only
	// Bob's own sessions.
	f.drainEvents()
	if w := f.do(http.MethodPut, f.beachPath+"/comments/seen", ""); w.Code != http.StatusNoContent {
		t.Fatalf("mark seen = %d (%s), want 204", w.Code, w.Body.String())
	}
	for _, evt := range f.drainEvents() {
		if data, ok := evt.Data.(eventbus.PhotoCommentsChanged); ok && !slices.Equal(data.Audience, []int64{f.bob.ID}) {
			t.Errorf("seen event audience = %v, want bob only", data.Audience)
		}
	}
	if got := f.commentNotifications(f.bob); len(got) != 1 || got[0].CommentCount != 1 {
		t.Errorf("notifications after seeing one photo = %+v, want 1 left", got)
	}

	// A disabled type and quiet hours both hold it back.
	listed, err := notifications.List(context.Background(), notifications.ListParams{
		Queries:  f.database.Queries,
		UserID:   f.bob.ID,
		Now:      time.Now(),
		Disabled: []notifications.Type{notifications.TypePhotoComments},
	})
	if err != nil || len(listed.Notifications) != 0 {
		t.Errorf("disabled photo_comments = %+v %v, want none", listed.Notifications, err)
	}

	// Commenting marks the photo seen for its author.
	f.comment(f.receiptPath, "Nice")
	if got := f.commentNotifications(f.bob); len(got) != 0 {
		t.Errorf("notifications after replying = %+v, want none", got)
	}
	if got := f.commentNotifications(f.alice); len(got) != 1 || got[0].CommentCount != 1 {
		t.Errorf("owner's notifications after a member's reply = %+v, want 1", got)
	}

	// Taking the share away ends Bob's notifications with his access.
	f.actAs(f.alice, false)
	f.comment(f.beachPath, "After Bob left?")
	if w := f.do(http.MethodDelete, f.albumPath+"/shares/"+strconv.FormatInt(f.bob.ID, 10), ""); w.Code != http.StatusOK {
		t.Fatalf("unshare = %d, want 200", w.Code)
	}
	if got := f.commentNotifications(f.bob); len(got) != 0 {
		t.Errorf("notifications after the share was removed = %+v, want none", got)
	}
}

// TestPhotoComments_DeletingAnAccountRemovesWhatItWrote checks an account's
// comments, reactions and read marks go with the account.
func TestPhotoComments_DeletingAnAccountRemovesWhatItWrote(t *testing.T) {
	f := newPhotoCommentFixture(t)
	f.share(f.bob, "viewer")
	f.actAs(f.bob, false)
	f.comment(f.beachPath, "From Bob")
	if w := f.do(http.MethodPut, f.beachPath+"/reaction", `{"reaction":"thumbs_up"}`); w.Code != http.StatusOK {
		t.Fatalf("react = %d, want 200", w.Code)
	}
	if err := f.database.Queries.DeleteUser(context.Background(), f.bob.ID); err != nil {
		t.Fatal(err)
	}
	f.actAs(f.alice, false)
	if got := f.thread(f.beachPath); len(got.Comments) != 0 || len(got.Reactions) != 0 {
		t.Errorf("thread after the account was deleted = %+v, want empty", got)
	}
	if got := f.summaries(); len(got) != 0 {
		t.Errorf("summaries after the account was deleted = %+v, want none", got)
	}
}
