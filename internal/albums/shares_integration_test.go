package albums_test

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/access"
	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

func writeTestJPEG(t *testing.T, root, rel string, c color.RGBA) []byte {
	t.Helper()
	full := filepath.Join(root, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", full, err)
	}
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for y := range 16 {
		for x := range 16 {
			img.SetRGBA(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90}); err != nil {
		t.Fatalf("encode jpeg: %v", err)
	}
	if err := os.WriteFile(full, buf.Bytes(), 0o644); err != nil {
		t.Fatalf("write %s: %v", full, err)
	}
	return buf.Bytes()
}

type shareTestHarness struct {
	t         *testing.T
	database  *db.DatabaseSqlc
	storage   testkit.Storage
	bus       *eventbus.Bus
	events    <-chan eventbus.Event
	engine    *gin.Engine
	alice     db.User
	bob       db.User
	carol     db.User
	admin     db.User
	principal accessutil.Principal
	username  string
}

func newShareTestHarness(t *testing.T) *shareTestHarness {
	t.Helper()
	storage := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	bus, events := testkit.NewEventBus(t)
	unlocks := visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})

	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")
	carol := testkit.CreateUser(t, database, "carol")
	admin := testkit.CreateUser(t, database, "admin")
	if err := database.Queries.SetUserAdmin(context.Background(), db.SetUserAdminParams{
		IsAdmin:  1,
		Username: admin.Username,
	}); err != nil {
		t.Fatal(err)
	}

	testkit.GrantPathAccess(t, database, alice.ID, "users/alice", accessutil.Owner)
	testkit.GrantPathAccess(t, database, bob.ID, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, carol.ID, "users/carol", accessutil.Owner)

	h := &shareTestHarness{
		t:        t,
		database: database,
		storage:  storage,
		bus:      bus,
		events:   events,
		alice:    alice,
		bob:      bob,
		carol:    carol,
		admin:    admin,
	}

	h.engine = testkit.NewTestEngine(
		testkit.WithMiddleware(func(c *gin.Context) {
			c = ctxutil.With(c, "principal", h.principal)
			if h.principal.UserID != 0 {
				c = ctxutil.With(c, "userID", h.principal.UserID)
			}
			if h.username != "" {
				c = ctxutil.With(c, "username", h.username)
			}
			c.Next()
		}),
		testkit.WithRouter(
			albums.NewRouter(albums.Deps{
				Database:     database,
				EventBus:     bus,
				PhotoUnlocks: unlocks,
				Storage:      storage.Service,
				VFSRegistry:  storage.Registry,
			}),
			thumbnails.NewRouter(thumbnails.Deps{
				Database:     database,
				PhotoUnlocks: unlocks,
				Storage:      storage.Service,
				VFSRegistry:  storage.Registry,
			}),
			files.NewRouter(files.Deps{
				Database:       database,
				DownloadTokens: downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{Database: database}),
				EventBus:       bus,
				PhotoUnlocks:   unlocks,
				Storage:        storage.Service,
				VFSRegistry:    storage.Registry,
			}),
			photos.NewRouter(photos.Deps{
				Database:     database,
				EventBus:     bus,
				PhotoUnlocks: unlocks,
				Storage:      storage.Service,
				VFSRegistry:  storage.Registry,
			}),
			access.NewRouter(access.Deps{
				Database: database,
				EventBus: bus,
				Storage:  storage.Service,
			}),
		),
	)
	return h
}

func (h *shareTestHarness) actAs(u db.User, isAdmin bool) {
	h.principal = accessutil.Principal{UserID: u.ID, IsAdmin: isAdmin}
	h.username = u.Username
}

func (h *shareTestHarness) do(method, rawPath, body string) *httptest.ResponseRecorder {
	h.t.Helper()
	w := httptest.NewRecorder()
	req := httptest.NewRequest(method, rawPath, strings.NewReader(body))
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	h.engine.ServeHTTP(w, req)
	return w
}

func (h *shareTestHarness) drainEvents() []eventbus.Event {
	var out []eventbus.Event
	for {
		select {
		case evt := <-h.events:
			out = append(out, evt)
		default:
			return out
		}
	}
}

func TestAlbumSharing_AccessControlMatrix(t *testing.T) {
	h := newShareTestHarness(t)
	ctx := context.Background()

	alicePhoto := "users/alice/vacation/beach.jpg"
	aliceSibling := "users/alice/vacation/private_receipt.jpg"
	bobPhoto := "users/bob/camera/sunset.jpg"
	carolPhoto := "users/carol/other.jpg"

	aliceOrigBytes := writeTestJPEG(t, h.storage.FilesPath, alicePhoto, color.RGBA{R: 20, G: 120, B: 220, A: 255})
	writeTestJPEG(t, h.storage.FilesPath, aliceSibling, color.RGBA{R: 220, G: 20, B: 20, A: 255})
	bobOrigBytes := writeTestJPEG(t, h.storage.FilesPath, bobPhoto, color.RGBA{R: 240, G: 140, B: 20, A: 255})
	writeTestJPEG(t, h.storage.FilesPath, carolPhoto, color.RGBA{R: 20, G: 200, B: 20, A: 255})

	// Alice creates an album and adds her photo.
	h.actAs(h.alice, false)
	w := h.do(http.MethodPost, "/api/v1/albums", `{"name":"Family Trip"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create album = %d (%s), want 201", w.Code, w.Body.String())
	}
	trip := testkit.DecodeJSON[albums.AlbumJSON](t, w)
	tripPath := "/api/v1/albums/" + strconv.FormatInt(trip.ID, 10)

	w = h.do(http.MethodPost, tripPath+"/items", `{"deviceSerial":"","relPath":"`+alicePhoto+`"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("add photo = %d (%s), want 201", w.Code, w.Body.String())
	}
	addedItem := testkit.DecodeJSON[albums.AlbumItemJSON](t, w)

	// Before sharing, Bob, Carol, and Admin all get 404 everywhere.
	for _, tc := range []struct {
		name    string
		user    db.User
		isAdmin bool
	}{
		{"bob", h.bob, false},
		{"carol", h.carol, false},
		{"admin", h.admin, true},
	} {
		t.Run("before_share_"+tc.name, func(t *testing.T) {
			h.actAs(tc.user, tc.isAdmin)
			for _, req := range []struct {
				method string
				path   string
				body   string
			}{
				{http.MethodGet, tripPath, ""},
				{http.MethodGet, tripPath + "/items", ""},
				{http.MethodGet, tripPath + "/shares", ""},
				{http.MethodPut, tripPath + "/shares", `{"userId":` + strconv.FormatInt(h.carol.ID, 10) + `}`},
				{http.MethodDelete, tripPath + "/shares/" + strconv.FormatInt(h.bob.ID, 10), ""},
				{http.MethodPost, tripPath + "/items", `{"deviceSerial":"","relPath":"` + bobPhoto + `"}`},
				{http.MethodDelete, tripPath + "/items", `{"deviceSerial":"","relPath":"` + alicePhoto + `"}`},
				{http.MethodPatch, tripPath + "/rename", `{"name":"Hacked"}`},
				{http.MethodPatch, tripPath + "/move", `{"parentId":null}`},
				{http.MethodPut, tripPath + "/cover", `{"deviceSerial":"","relPath":"` + alicePhoto + `"}`},
				{http.MethodPut, tripPath + "/order", `{"itemIds":[` + strconv.FormatInt(addedItem.ID, 10) + `]}`},
				{http.MethodDelete, tripPath, ""},
			} {
				resp := h.do(req.method, req.path, req.body)
				if resp.Code != http.StatusNotFound {
					t.Errorf("%s %s = %d (%s), want 404", req.method, req.path, resp.Code, resp.Body.String())
				}
			}
			listResp := h.do(http.MethodGet, "/api/v1/albums?tree=true", "")
			listed := testkit.DecodeJSON[[]albums.AlbumJSON](t, listResp)
			for _, a := range listed {
				if a.ID == trip.ID {
					t.Errorf("%s saw unshared album %d in GET /albums", tc.name, trip.ID)
				}
			}
		})
	}

	// Alice shares the album with Bob with no role specified -> defaults to viewer.
	h.actAs(h.alice, false)
	h.drainEvents()
	w = h.do(http.MethodPut, tripPath+"/shares", `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`}`)
	if w.Code != http.StatusOK {
		t.Fatalf("share with bob = %d (%s), want 200", w.Code, w.Body.String())
	}
	sharesResp := testkit.DecodeJSON[albums.AlbumSharesResponse](t, w)
	if len(sharesResp.Shares) != 1 || sharesResp.Shares[0].UserID != h.bob.ID || sharesResp.Shares[0].Role != albums.ShareRoleViewer || sharesResp.Shares[0].Username != "bob" {
		t.Fatalf("shares = %+v, want 1 viewer share for bob", sharesResp.Shares)
	}
	// Verify albums_changed event was published with audience [alice, bob] only.
	events := h.drainEvents()
	foundAlbumEvt := false
	for _, e := range events {
		if e.Kind == eventbus.EventAlbumsChanged {
			data, ok := e.Data.(eventbus.AlbumsChanged)
			if !ok || data.AlbumID != trip.ID {
				t.Fatalf("unexpected albums_changed payload: %#v", e.Data)
			}
			if len(data.Audience) != 2 {
				t.Fatalf("albums_changed audience = %v, want 2 members (alice and bob)", data.Audience)
			}
			foundAlbumEvt = true
		}
	}
	if !foundAlbumEvt {
		t.Errorf("expected albums_changed event on share")
	}

	// Alice sees sharedWithCount == 1 in GET /albums and GET /albums/:id.
	w = h.do(http.MethodGet, tripPath, "")
	if got := testkit.DecodeJSON[albums.AlbumJSON](t, w); got.SharedWithCount != 1 {
		t.Errorf("owner sharedWithCount = %d, want 1", got.SharedWithCount)
	}

	// Bob (viewer) sees the shared album in GET /albums and GET /albums?tree=true with ownerUsername and shareRole.
	h.actAs(h.bob, false)
	for _, listURL := range []string{"/api/v1/albums", "/api/v1/albums?tree=true"} {
		w = h.do(http.MethodGet, listURL, "")
		if w.Code != http.StatusOK {
			t.Fatalf("GET %s = %d", listURL, w.Code)
		}
		listed := testkit.DecodeJSON[[]albums.AlbumJSON](t, w)
		var found *albums.AlbumJSON
		for i := range listed {
			if listed[i].ID == trip.ID {
				found = &listed[i]
			}
		}
		if found == nil {
			t.Fatalf("bob missing shared album in %s", listURL)
		}
		if found.OwnerUsername != "alice" || found.ShareRole != albums.ShareRoleViewer || found.ItemCount != 1 || found.Cover == nil || found.Cover.RelPath != alicePhoto {
			t.Errorf("bob shared album in %s = %+v, want owner=alice role=viewer count=1 cover=%s", listURL, found, alicePhoto)
		}
	}

	// Bob (viewer) can read album details, items, thumbnail, download, download-token, metadata, and export.
	if w = h.do(http.MethodGet, tripPath, ""); w.Code != http.StatusOK {
		t.Fatalf("bob GET album = %d (%s), want 200", w.Code, w.Body.String())
	} else {
		got := testkit.DecodeJSON[albums.AlbumJSON](t, w)
		if got.OwnerUsername != "alice" || got.ShareRole != albums.ShareRoleViewer || got.ItemCount != 1 {
			t.Errorf("bob GET album = %+v", got)
		}
	}
	if w = h.do(http.MethodGet, tripPath+"/items", ""); w.Code != http.StatusOK {
		t.Fatalf("bob GET items = %d (%s), want 200", w.Code, w.Body.String())
	} else if items := testkit.DecodeJSON[[]albums.AlbumItemJSON](t, w); len(items) != 1 || items[0].RelPath != alicePhoto {
		t.Errorf("bob GET items = %+v, want [%s]", items, alicePhoto)
	}
	if w = h.do(http.MethodGet, "/api/v1/thumbnails/"+alicePhoto+"?size=sm", ""); w.Code != http.StatusOK {
		t.Errorf("bob GET thumbnail for shared album photo = %d (%s), want 200", w.Code, w.Body.String())
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusOK {
		t.Errorf("bob GET download for shared album photo = %d (%s), want 200", w.Code, w.Body.String())
	} else if !bytes.Equal(w.Body.Bytes(), aliceOrigBytes) {
		t.Errorf("bob downloaded bytes did not match original photo")
	}
	if w = h.do(http.MethodPost, "/api/v1/files/download-token?filePath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusOK {
		t.Errorf("bob POST download-token for shared album photo = %d (%s), want 200", w.Code, w.Body.String())
	}
	if w = h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusOK {
		t.Errorf("bob GET photo metadata = %d (%s), want 200", w.Code, w.Body.String())
	} else {
		meta := testkit.DecodeJSON[photos.PhotoMetadataJSON](t, w)
		if meta.CanEditCaption || meta.CanEditDate || meta.CanEditLocation {
			t.Errorf("bob metadata edit flags = caption:%v date:%v loc:%v, want all false", meta.CanEditCaption, meta.CanEditDate, meta.CanEditLocation)
		}
		if len(meta.Albums) != 1 || meta.Albums[0].ID != trip.ID {
			t.Errorf("bob metadata albums = %+v, want [%d]", meta.Albums, trip.ID)
		}
	}
	if w = h.do(http.MethodGet, "/api/v1/photos/export?format=jpeg&relPath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusOK {
		t.Errorf("bob GET photo export = %d (%s), want 200", w.Code, w.Body.String())
	}

	// Bob MUST NOT reach sibling photo in Alice's folder, Alice's folder listing, folder zip, Files Shared-with-me, or All photos!
	if w = h.do(http.MethodGet, "/api/v1/thumbnails/"+aliceSibling+"?size=sm", ""); w.Code != http.StatusNotFound {
		t.Errorf("bob sibling thumbnail = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(aliceSibling), ""); w.Code != http.StatusNotFound {
		t.Errorf("bob sibling download = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/photos/metadata?relPath="+url.QueryEscape(aliceSibling), ""); w.Code != http.StatusNotFound {
		t.Errorf("bob sibling metadata = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/files?rootDir="+url.QueryEscape("users/alice/vacation"), ""); w.Code != http.StatusNotFound {
		t.Errorf("bob list alice folder = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/files?rootDir="+url.QueryEscape("users"), ""); w.Code == http.StatusOK && strings.Contains(w.Body.String(), `"alice"`) {
		t.Errorf("bob list users folder leaked alice: %s", w.Body.String())
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape("users/alice/vacation"), ""); w.Code != http.StatusNotFound {
		t.Errorf("bob zip alice folder = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/access/mine", ""); w.Code != http.StatusOK {
		t.Fatalf("bob GET /access/mine = %d", w.Code)
	} else if mine := testkit.DecodeJSON[accessutil.ListSharedWithMeResult](t, w); len(mine.Items) != 0 {
		t.Errorf("bob GET /access/mine leaked album photo: %+v", mine.Items)
	}
	if w = h.do(http.MethodGet, "/api/v1/photos", ""); w.Code != http.StatusOK {
		t.Fatalf("bob GET /photos = %d", w.Code)
	} else {
		lib := testkit.DecodeJSON[photos.PaginatedPhotosResponse](t, w)
		for _, p := range lib.Photos {
			if p.RelPath == alicePhoto {
				t.Errorf("bob GET /photos library leaked shared album photo %s", alicePhoto)
			}
		}
	}
	// Bob CANNOT write/mutate Alice's photo (caption, rotate, put thumbnail).
	if w = h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"`+alicePhoto+`","caption":"nope"}`); w.Code != http.StatusNotFound && w.Code != http.StatusForbidden {
		t.Errorf("bob PUT caption on shared album photo = %d, want 404 or 403", w.Code)
	}
	if w = h.do(http.MethodPut, "/api/v1/thumbnails/"+alicePhoto, ""); w.Code != http.StatusNotFound && w.Code != http.StatusForbidden {
		t.Errorf("bob PUT thumbnail on shared album photo = %d, want 404 or 403", w.Code)
	}

	// Bob (viewer) gets 403 on all mutating album endpoints and share management.
	for _, req := range []struct {
		method string
		path   string
		body   string
	}{
		{http.MethodPost, tripPath + "/items", `{"deviceSerial":"","relPath":"` + bobPhoto + `"}`},
		{http.MethodDelete, tripPath + "/items", `{"deviceSerial":"","relPath":"` + alicePhoto + `"}`},
		{http.MethodPatch, tripPath + "/rename", `{"name":"Renamed"}`},
		{http.MethodPatch, tripPath + "/move", `{"parentId":null}`},
		{http.MethodPut, tripPath + "/cover", `{"deviceSerial":"","relPath":"` + alicePhoto + `"}`},
		{http.MethodPut, tripPath + "/order", `{"itemIds":[` + strconv.FormatInt(addedItem.ID, 10) + `]}`},
		{http.MethodPut, tripPath + "/auto-add", `{"paused":false}`},
		{http.MethodDelete, tripPath + "/auto-add", ""},
		{http.MethodDelete, tripPath, ""},
		{http.MethodGet, tripPath + "/shares", ""},
		{http.MethodPut, tripPath + "/shares", `{"userId":` + strconv.FormatInt(h.carol.ID, 10) + `}`},
		{http.MethodDelete, tripPath + "/shares/" + strconv.FormatInt(h.bob.ID, 10), ""},
	} {
		resp := h.do(req.method, req.path, req.body)
		if resp.Code != http.StatusForbidden {
			t.Errorf("viewer %s %s = %d (%s), want 403", req.method, req.path, resp.Code, resp.Body.String())
		}
	}

	// Carol (non-member) STILL gets 404 on album AND on thumbnail/download/metadata of alicePhoto.
	h.actAs(h.carol, false)
	for _, u := range []string{
		tripPath,
		tripPath + "/items",
		tripPath + "/shares",
		"/api/v1/thumbnails/" + alicePhoto + "?size=sm",
		"/api/v1/files/download?filePath=" + url.QueryEscape(alicePhoto),
		"/api/v1/photos/metadata?relPath=" + url.QueryEscape(alicePhoto),
	} {
		if resp := h.do(http.MethodGet, u, ""); resp.Code != http.StatusNotFound {
			t.Errorf("carol GET %s = %d, want 404", u, resp.Code)
		}
	}

	// Admin (non-member, per #3437) STILL gets 404 on album endpoints even though album is shared with Bob.
	h.actAs(h.admin, true)
	for _, u := range []string{tripPath, tripPath + "/items", tripPath + "/shares"} {
		if resp := h.do(http.MethodGet, u, ""); resp.Code != http.StatusNotFound {
			t.Errorf("non-member admin GET %s = %d, want 404", u, resp.Code)
		}
	}

	// Alice upgrades Bob to contributor.
	h.actAs(h.alice, false)
	w = h.do(http.MethodPut, tripPath+"/shares", `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`,"role":"contributor"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("upgrade bob = %d (%s), want 200", w.Code, w.Body.String())
	}
	if got := testkit.DecodeJSON[albums.AlbumSharesResponse](t, w); got.Shares[0].Role != albums.ShareRoleContributor {
		t.Fatalf("bob role = %q, want contributor", got.Shares[0].Role)
	}

	// Bob (contributor) can add his own photo, gets 404 adding Carol's unreadable photo, and still gets 403 on owner-only endpoints.
	h.actAs(h.bob, false)
	if w = h.do(http.MethodPost, tripPath+"/items", `{"deviceSerial":"","relPath":"`+carolPhoto+`"}`); w.Code != http.StatusNotFound {
		t.Errorf("contributor add unreadable photo = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodPost, tripPath+"/items", `{"deviceSerial":"","relPath":"`+bobPhoto+`"}`); w.Code != http.StatusCreated {
		t.Fatalf("contributor add own photo = %d (%s), want 201", w.Code, w.Body.String())
	}
	// Duplicate add answers 200 idempotently.
	if w = h.do(http.MethodPost, tripPath+"/items", `{"deviceSerial":"","relPath":"`+bobPhoto+`"}`); w.Code != http.StatusOK {
		t.Errorf("contributor duplicate add = %d, want 200", w.Code)
	}
	for _, req := range []struct {
		method string
		path   string
		body   string
	}{
		{http.MethodPatch, tripPath + "/rename", `{"name":"Nope"}`},
		{http.MethodDelete, tripPath, ""},
		{http.MethodGet, tripPath + "/shares", ""},
		{http.MethodPut, tripPath + "/cover", `{"deviceSerial":"","relPath":"` + bobPhoto + `"}`},
	} {
		if resp := h.do(req.method, req.path, req.body); resp.Code != http.StatusForbidden {
			t.Errorf("contributor %s %s = %d, want 403", req.method, req.path, resp.Code)
		}
	}

	// Alice (owner) can view and download Bob's contributed photo inside her shared album!
	h.actAs(h.alice, false)
	if w = h.do(http.MethodGet, tripPath+"/items", ""); w.Code != http.StatusOK {
		t.Fatalf("alice GET items = %d", w.Code)
	} else if items := testkit.DecodeJSON[[]albums.AlbumItemJSON](t, w); len(items) != 2 {
		t.Errorf("alice items count = %d, want 2 (alice's + bob's contributed)", len(items))
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(bobPhoto), ""); w.Code != http.StatusOK || !bytes.Equal(w.Body.Bytes(), bobOrigBytes) {
		t.Errorf("alice download bob's contributed photo = %d, want 200 matching bytes", w.Code)
	}

	// Owner's private-marked photo is hidden from Bob (items, counts, thumbnail, download).
	if err := h.database.Queries.MarkPhotoVisibility(ctx, db.MarkPhotoVisibilityParams{
		UserID:       h.alice.ID,
		DeviceSerial: "",
		RelPath:      alicePhoto,
		State:        visibilityutil.StatePrivate,
	}); err != nil {
		t.Fatal(err)
	}
	h.actAs(h.bob, false)
	if w = h.do(http.MethodGet, tripPath+"/items", ""); w.Code != http.StatusOK {
		t.Fatalf("bob GET items after alice private = %d", w.Code)
	} else if items := testkit.DecodeJSON[[]albums.AlbumItemJSON](t, w); len(items) != 1 || items[0].RelPath != bobPhoto {
		t.Errorf("bob saw owner's private photo in album items: %+v", items)
	}
	if w = h.do(http.MethodGet, "/api/v1/thumbnails/"+alicePhoto+"?size=sm", ""); w.Code != http.StatusNotFound {
		t.Errorf("bob thumbnail of owner's private photo = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusNotFound {
		t.Errorf("bob download of owner's private photo = %d, want 404", w.Code)
	}
	// Unmark private so we can test removal and revocation.
	if err := h.database.Queries.UnmarkPhotoVisibility(ctx, db.UnmarkPhotoVisibilityParams{
		UserID:       h.alice.ID,
		DeviceSerial: "",
		RelPath:      alicePhoto,
		State:        visibilityutil.StatePrivate,
	}); err != nil {
		t.Fatal(err)
	}

	// Contributor can remove a photo from the album; removing revokes Alice's view of Bob's photo immediately.
	h.actAs(h.bob, false)
	if w = h.do(http.MethodDelete, tripPath+"/items", `{"deviceSerial":"","relPath":"`+bobPhoto+`"}`); w.Code != http.StatusNoContent {
		t.Fatalf("contributor remove photo = %d (%s), want 204", w.Code, w.Body.String())
	}
	h.actAs(h.alice, false)
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(bobPhoto), ""); w.Code != http.StatusNotFound {
		t.Errorf("alice download of removed contributed photo = %d, want 404", w.Code)
	}

	// Alice stops sharing with Bob -> Bob immediately loses album AND photo access.
	h.actAs(h.alice, false)
	h.drainEvents()
	if w = h.do(http.MethodDelete, tripPath+"/shares/"+strconv.FormatInt(h.bob.ID, 10), ""); w.Code != http.StatusOK {
		t.Fatalf("revoke bob share = %d (%s), want 200", w.Code, w.Body.String())
	} else if got := testkit.DecodeJSON[albums.AlbumSharesResponse](t, w); len(got.Shares) != 0 {
		t.Errorf("shares after revoke = %+v, want empty", got.Shares)
	}
	// Verify revoke event included Bob so his open sessions drop the album.
	foundRevokeAudience := false
	for _, e := range h.drainEvents() {
		if e.Kind == eventbus.EventAlbumsChanged {
			if data, ok := e.Data.(eventbus.AlbumsChanged); ok {
				for _, uid := range data.Audience {
					if uid == h.bob.ID {
						foundRevokeAudience = true
					}
				}
			}
		}
	}
	if !foundRevokeAudience {
		t.Errorf("expected revoke albums_changed event audience to include removed user bob")
	}

	h.actAs(h.bob, false)
	for _, u := range []string{
		tripPath,
		tripPath + "/items",
		"/api/v1/thumbnails/" + alicePhoto + "?size=sm",
		"/api/v1/files/download?filePath=" + url.QueryEscape(alicePhoto),
		"/api/v1/photos/metadata?relPath=" + url.QueryEscape(alicePhoto),
	} {
		if resp := h.do(http.MethodGet, u, ""); resp.Code != http.StatusNotFound {
			t.Errorf("after revoke bob GET %s = %d, want 404", u, resp.Code)
		}
	}

	// Verify photo files on disk are completely untouched throughout!
	gotAliceDisk, err := os.ReadFile(filepath.Join(h.storage.FilesPath, filepath.FromSlash(alicePhoto)))
	if err != nil || !bytes.Equal(gotAliceDisk, aliceOrigBytes) {
		t.Fatalf("alice photo on disk changed or missing: err=%v", err)
	}
	gotBobDisk, err := os.ReadFile(filepath.Join(h.storage.FilesPath, filepath.FromSlash(bobPhoto)))
	if err != nil || !bytes.Equal(gotBobDisk, bobOrigBytes) {
		t.Fatalf("bob photo on disk changed or missing: err=%v", err)
	}
}

func TestAlbumSharing_ValidationSystemAlbumsAndAccountDeletion(t *testing.T) {
	h := newShareTestHarness(t)
	ctx := context.Background()

	alicePhoto := "users/alice/keep.jpg"
	origBytes := writeTestJPEG(t, h.storage.FilesPath, alicePhoto, color.RGBA{R: 10, G: 180, B: 90, A: 255})

	// System album (Favorites) and rule-based collections cannot be shared (403).
	fav, err := favorites.EnsureFavoritesAlbum(ctx, h.database.Queries, h.alice.ID)
	if err != nil {
		t.Fatal(err)
	}
	h.actAs(h.alice, false)
	favSharesPath := "/api/v1/albums/" + strconv.FormatInt(fav.ID, 10) + "/shares"
	if w := h.do(http.MethodGet, favSharesPath, ""); w.Code != http.StatusForbidden {
		t.Errorf("GET Favorites shares = %d, want 403", w.Code)
	}
	if w := h.do(http.MethodPut, favSharesPath, `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`}`); w.Code != http.StatusForbidden {
		t.Errorf("PUT Favorites share = %d, want 403", w.Code)
	}

	// Rule-based collection cannot be shared (403).
	w := h.do(http.MethodPost, "/api/v1/albums", `{"preset":"screenshots"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create collection = %d (%s)", w.Code, w.Body.String())
	}
	coll := testkit.DecodeJSON[albums.AlbumJSON](t, w)
	if w = h.do(http.MethodPut, "/api/v1/albums/"+strconv.FormatInt(coll.ID, 10)+"/shares", `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`}`); w.Code != http.StatusForbidden {
		t.Errorf("PUT collection share = %d, want 403", w.Code)
	}

	// Validation on an ordinary album: self-share (400), bad role (400), missing/disabled user (404), revoke missing (404).
	w = h.do(http.MethodPost, "/api/v1/albums", `{"name":"Sunday Dinner"}`)
	if w.Code != http.StatusCreated {
		t.Fatalf("create album = %d", w.Code)
	}
	dinner := testkit.DecodeJSON[albums.AlbumJSON](t, w)
	dinnerPath := "/api/v1/albums/" + strconv.FormatInt(dinner.ID, 10)
	if w = h.do(http.MethodPost, dinnerPath+"/items", `{"deviceSerial":"","relPath":"`+alicePhoto+`"}`); w.Code != http.StatusCreated {
		t.Fatalf("add photo = %d", w.Code)
	}

	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":`+strconv.FormatInt(h.alice.ID, 10)+`}`); w.Code != http.StatusBadRequest {
		t.Errorf("self share = %d, want 400", w.Code)
	}
	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`,"role":"admin"}`); w.Code != http.StatusBadRequest {
		t.Errorf("invalid role = %d, want 400", w.Code)
	}
	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":999999}`); w.Code != http.StatusNotFound {
		t.Errorf("missing user share = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodDelete, dinnerPath+"/shares/"+strconv.FormatInt(h.bob.ID, 10), ""); w.Code != http.StatusNotFound {
		t.Errorf("revoke nonexistent share = %d, want 404", w.Code)
	}

	// Disabled user cannot be shared with.
	disabled := testkit.CreateUser(t, h.database, "disabled_user")
	if _, err := h.database.Queries.SetUserStatus(ctx, db.SetUserStatusParams{
		ToStatus:   "disabled",
		Username:   disabled.Username,
		FromStatus: "active",
	}); err != nil {
		t.Fatal(err)
	}
	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":`+strconv.FormatInt(disabled.ID, 10)+`}`); w.Code != http.StatusNotFound {
		t.Errorf("disabled user share = %d, want 404", w.Code)
	}

	// Deleting a recipient's account automatically removes the share.
	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":`+strconv.FormatInt(h.bob.ID, 10)+`}`); w.Code != http.StatusOK {
		t.Fatalf("share with bob = %d", w.Code)
	}
	if w = h.do(http.MethodPut, dinnerPath+"/shares", `{"userId":`+strconv.FormatInt(h.carol.ID, 10)+`}`); w.Code != http.StatusOK {
		t.Fatalf("share with carol = %d", w.Code)
	}
	if err := h.database.Queries.DeleteUser(ctx, h.bob.ID); err != nil {
		t.Fatal(err)
	}
	if w = h.do(http.MethodGet, dinnerPath+"/shares", ""); w.Code != http.StatusOK {
		t.Fatalf("list shares after bob deleted = %d", w.Code)
	} else {
		got := testkit.DecodeJSON[albums.AlbumSharesResponse](t, w)
		if len(got.Shares) != 1 || got.Shares[0].UserID != h.carol.ID {
			t.Errorf("shares after bob deleted = %+v, want only carol", got.Shares)
		}
	}

	// Deleting the owner's account cascades the album and its shares without touching photos on disk.
	if err := h.database.Queries.DeleteUser(ctx, h.alice.ID); err != nil {
		t.Fatal(err)
	}
	h.actAs(h.carol, false)
	if w = h.do(http.MethodGet, dinnerPath, ""); w.Code != http.StatusNotFound {
		t.Errorf("carol GET album after owner deleted = %d, want 404", w.Code)
	}
	if w = h.do(http.MethodGet, "/api/v1/files/download?filePath="+url.QueryEscape(alicePhoto), ""); w.Code != http.StatusNotFound {
		t.Errorf("carol download photo after owner deleted = %d, want 404", w.Code)
	}
	if diskBytes, err := os.ReadFile(filepath.Join(h.storage.FilesPath, filepath.FromSlash(alicePhoto))); err != nil || !bytes.Equal(diskBytes, origBytes) {
		t.Fatalf("photo file on disk altered after owner deletion: err=%v", err)
	}
}
