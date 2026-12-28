package photos_test

// cspell:ignore xpacket xmpmeta Cehi Hzre Tczkc IPTC iptc Lightroom Ünïcode ÜBER Wolken über

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"image/jpeg"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/bep/imagemeta"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// captionJPEG is a JPEG carrying the caption fields given, each left out
// when empty: EXIF ImageDescription, XMP dc:description and IPTC
// Caption-Abstract, each in its own segment as Lightroom writes them.
func captionJPEG(t *testing.T, exifDesc, xmpDesc, iptcCaption string) []byte {
	t.Helper()
	var enc bytes.Buffer
	if err := jpeg.Encode(&enc, fixturePixels(), &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	out := []byte{0xFF, 0xD8}
	if exifDesc != "" {
		tiff := buildTIFF(binary.BigEndian, [][]tiffEntry{{withTag(0x010E, ascii(exifDesc))}})
		out = append(out, jpegSegment(0xE1, append([]byte("Exif\x00\x00"), tiff...))...)
	}
	if xmpDesc != "" {
		xmp := `<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>` +
			`<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">` +
			`<rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">` +
			`<dc:description><rdf:Alt><rdf:li xml:lang="x-default">` + xmpDesc + `</rdf:li></rdf:Alt></dc:description>` +
			`</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>`
		out = append(out, jpegSegment(0xE1, append([]byte("http://ns.adobe.com/xap/1.0/\x00"), xmp...))...)
	}
	if iptcCaption != "" {
		// IPTC-IIM dataset 2:120, inside a Photoshop image resource 0x0404.
		iim := []byte{0x1C, 2, 120, 0, 0}
		binary.BigEndian.PutUint16(iim[3:], uint16(len(iptcCaption)))
		iim = append(iim, iptcCaption...)
		if len(iim)%2 == 1 {
			iim = append(iim, 0)
		}
		res := []byte("Photoshop 3.0\x008BIM\x04\x04\x00\x00")
		res = binary.BigEndian.AppendUint32(res, uint32(len(iim)))
		res = append(res, iim...)
		out = append(out, jpegSegment(0xED, res)...)
	}
	return append(out, enc.Bytes()[2:]...)
}

func TestDecodeExif_ReadsEachEmbeddedCaption(t *testing.T) {
	t.Parallel()
	cases := map[string]struct {
		exif, xmp, iptc string
		want            string
	}{
		"EXIF ImageDescription":        {exif: "Receipt for the washing machine", want: "Receipt for the washing machine"},
		"XMP dc:description":           {xmp: "Grandma's 90th, back garden", want: "Grandma's 90th, back garden"},
		"IPTC Caption-Abstract":        {iptc: "Harbour at dawn", want: "Harbour at dawn"},
		"XMP over IPTC and EXIF":       {exif: "old", xmp: "Ünïcode wins", iptc: "older", want: "Ünïcode wins"},
		"IPTC over EXIF":               {exif: "old", iptc: "newer", want: "newer"},
		"a camera placeholder is none": {exif: "OLYMPUS DIGITAL CAMERA", want: ""},
		"blank padding is none":        {exif: "        ", want: ""},
		"a placeholder falls through":  {exif: "Kept", xmp: "  ", want: "Kept"},
	}
	for name, tc := range cases {
		t.Run(name, func(t *testing.T) {
			got := exifOf(t, captionJPEG(t, tc.exif, tc.xmp, tc.iptc), imagemeta.JPEG).Caption
			if got != tc.want {
				t.Errorf("Caption = %q, want %q", got, tc.want)
			}
		})
	}
}

// A Lightroom-style export, written by imagemeta's own writer as EXIF and
// XMP together, shows its description as the caption.
func TestDecodeExif_LightroomStyleExport(t *testing.T) {
	t.Parallel()
	var plain, tagged bytes.Buffer
	if err := jpeg.Encode(&plain, fixturePixels(), nil); err != nil {
		t.Fatal(err)
	}
	if err := imagemeta.Write(imagemeta.WriteOptions{
		R: &plain, W: &tagged, ImageFormat: imagemeta.JPEG,
		Meta: imagemeta.Meta{Description: "Fjord at sunset", Title: "Norway"},
	}); err != nil {
		t.Fatal(err)
	}
	if got := exifOf(t, tagged.Bytes(), imagemeta.JPEG).Caption; got != "Fjord at sunset" {
		t.Errorf("Caption = %q, want the description", got)
	}
}

func TestStorePhotoHashes_StoresTheEmbeddedCaption(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	if _, err := photos.StorePhotoHashes(photos.StorePhotoHashesParams{
		Ctx: ctx, Queries: database.Queries, RelPath: "/photos/a.jpg",
		Source: bytes.NewReader(captionJPEG(t, "Washing machine receipt", "", "")),
	}); err != nil {
		t.Fatal(err)
	}
	rows, err := database.Queries.ListPhotoCaptionTexts(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 1 || rows[0].RelPath != "photos/a.jpg" || rows[0].Caption != "Washing machine receipt" {
		t.Errorf("ListPhotoCaptionTexts = %+v, want the embedded caption under photos/a.jpg", rows)
	}
}

func TestSaveCaption(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	q := database.Queries
	save := func(caption string) (string, error) {
		return photos.SaveCaption(photos.SaveCaptionParams{
			Ctx: ctx, Queries: q, Serial: "USB", RelPath: "/trip//beach.jpg", Caption: caption,
		})
	}
	got, err := save("  Beach day \n")
	if err != nil || got != "Beach day" {
		t.Fatalf("SaveCaption = %q, %v, want it trimmed", got, err)
	}
	stored, err := q.GetPhotoCaption(ctx, db.GetPhotoCaptionParams{DeviceSerial: "USB", RelPath: "trip/beach.jpg"})
	if err != nil || stored != "Beach day" {
		t.Fatalf("stored = %q, %v, want it under the canonical path", stored, err)
	}
	if _, err := save(strings.Repeat("é", photos.MaxCaptionRunes+1)); !errors.Is(err, photos.ErrCaptionTooLong) {
		t.Errorf("an overlong caption = %v, want ErrCaptionTooLong", err)
	}
	if _, err := save(strings.Repeat("é", photos.MaxCaptionRunes)); err != nil {
		t.Errorf("a caption at the limit = %v", err)
	}
	if _, err := save("   "); err != nil {
		t.Fatal(err)
	}
	if _, err := q.GetPhotoCaption(ctx, db.GetPhotoCaptionParams{DeviceSerial: "USB", RelPath: "trip/beach.jpg"}); !errors.Is(err, sql.ErrNoRows) {
		t.Errorf("a blank caption left a row: %v", err)
	}
}

func TestSearchText_MatchesNameCaptionAndOwnTags(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	ctx := context.Background()
	q := database.Queries
	alice, err := q.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	bob, err := q.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	embed := func(rel, caption string) {
		t.Helper()
		if err := q.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: rel, TakenChecked: true, EmbeddedCaption: sql.NullString{String: caption, Valid: true},
		}); err != nil {
			t.Fatal(err)
		}
	}
	embed("p/typed.jpg", "Embedded GARDEN text")
	embed("p/embedded.jpg", "Grandma in the Garden")
	if _, err := photos.SaveCaption(photos.SaveCaptionParams{
		Ctx: ctx, Queries: q, RelPath: "p/typed.jpg", Caption: "Washing machine receipt",
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := photos.SaveCaption(photos.SaveCaptionParams{
		Ctx: ctx, Queries: q, Serial: "USB", RelPath: "p/clouds.jpg", Caption: "ÜBER den Wolken",
	}); err != nil {
		t.Fatal(err)
	}
	tag, err := q.CreatePhotoTag(ctx, db.CreatePhotoTagParams{UserID: bob.ID, Name: "Gardening", NameKey: "gardening"})
	if err != nil {
		t.Fatal(err)
	}
	if err := q.AddPhotoTagItem(ctx, db.AddPhotoTagItemParams{TagID: tag.ID, RelPath: "p/bobs.jpg"}); err != nil {
		t.Fatal(err)
	}

	search := func(userID int64, query string) photos.SearchTextResult {
		t.Helper()
		r, err := photos.SearchText(photos.SearchTextParams{Ctx: ctx, Queries: q, UserID: userID, Query: query})
		if err != nil {
			t.Fatal(err)
		}
		return r
	}
	cases := []struct {
		name          string
		user          int64
		query, serial string
		relPath       string
		want          bool
	}{
		{"a word of a typed caption", alice.ID, "washing", "", "p/typed.jpg", true},
		{"a typed caption hides the embedded one", alice.ID, "garden", "", "p/typed.jpg", false},
		{"an embedded caption, ignoring case", alice.ID, "GARDEN", "", "p/embedded.jpg", true},
		{"case folds beyond ASCII", alice.ID, "über", "USB", "p/clouds.jpg", true},
		{"the same path on another drive", alice.ID, "über", "", "p/clouds.jpg", false},
		{"the file name", alice.ID, "BOBS", "", "/p/bobs.jpg", true},
		{"the searcher's own tag", bob.ID, "garden", "", "/p/bobs.jpg", true},
		{"another account's tag", alice.ID, "garden", "", "p/bobs.jpg", false},
		{"a blank query matches all", alice.ID, "  ", "", "p/none.jpg", true},
		{"nothing matches", alice.ID, "zebra", "", "p/typed.jpg", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := search(tc.user, tc.query).Matches(tc.serial, tc.relPath); got != tc.want {
				t.Errorf("Matches(%q, %q) for %q = %v, want %v", tc.serial, tc.relPath, tc.query, got, tc.want)
			}
		})
	}
}

// The index pass stores a new photo's caption with its hashes, and reads it
// for a photo hashed before captions were stored, without hashing it again.
func TestBackfillHashes_ReadsEmbeddedCaptions(t *testing.T) {
	t.Parallel()
	params := backfillLibrary(t, map[string][]byte{"trip/fjord.jpg": captionJPEG(t, "", "Fjord at sunset", "")})
	database := dbtest.NewDB(t)
	params.Queries = database.Queries
	captions := func() []db.ListPhotoCaptionTextsRow {
		t.Helper()
		rows, err := database.Queries.ListPhotoCaptionTexts(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		return rows
	}
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}
	if rows := captions(); len(rows) != 1 || rows[0].Caption != "Fjord at sunset" || rows[0].DeviceSerial != "USB-PHOTOS" {
		t.Fatalf("after the first pass captions = %+v", rows)
	}

	// A row from before migration 074 has never been read for a caption.
	if _, err := database.Db.Exec(`UPDATE photo_hashes SET embedded_caption = NULL`); err != nil {
		t.Fatal(err)
	}
	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if res.Hashed != 0 {
		t.Errorf("Hashed = %d, want the photo's headers read and nothing hashed again", res.Hashed)
	}
	if rows := captions(); len(rows) != 1 || rows[0].Caption != "Fjord at sunset" {
		t.Fatalf("after re-reading captions = %+v", rows)
	}
}

// searchNames answers GET /photos?q=query plus extra, as file names, sorted.
func (h photoHarness) searchNames(t *testing.T, query, extra string) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/photos?limit=50&q="+query+extra, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos?q=%s%s = %d %s", query, extra, w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, p := range page.Photos {
		names = append(names, p.RelPath)
	}
	slices.Sort(names)
	if page.Total != len(names) {
		t.Errorf("total = %d for %d photos listed", page.Total, len(names))
	}
	return names
}

// A caption belongs to the photo (#4176): the account that can write to it
// saves one, an account that can only read sees it and is refused, and
// search finds the photo by a word of it.
func TestPhotoCaption_SaveShowAndSearch(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "shared/sub", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	// Read access: the caption cannot be changed.
	if w := h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"shared/a.jpg","caption":"Mine now"}`); w.Code != http.StatusForbidden {
		t.Errorf("PUT caption with read access = %d, want 403: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"private/c.jpg","caption":"Hidden"}`); w.Code != http.StatusNotFound {
		t.Errorf("PUT caption on an unreadable photo = %d, want 404: %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/a.jpg"); meta.CanEditCaption || meta.Caption != "" {
		t.Errorf("read-only metadata = caption %q, canEdit %v; want none and false", meta.Caption, meta.CanEditCaption)
	}

	// Write access: saved, trimmed, shown.
	w := h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":"  Grandma's 90th, back garden  "}`)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"caption":"Grandma's 90th, back garden"`) {
		t.Fatalf("PUT caption = %d %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); !meta.CanEditCaption || meta.Caption != "Grandma's 90th, back garden" {
		t.Errorf("metadata = caption %q, canEdit %v", meta.Caption, meta.CanEditCaption)
	}
	long := strings.Repeat("a", photos.MaxCaptionRunes+1)
	if w := h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":"`+long+`"}`); w.Code != http.StatusBadRequest {
		t.Errorf("an overlong caption = %d, want 400", w.Code)
	}

	// Another account with read access sees the same caption.
	alice, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{RelPath: "shared", UserID: sql.NullInt64{Int64: alice.ID, Valid: true}, Level: accessutil.Read.String()}); err != nil {
		t.Fatal(err)
	}
	*h.principal = accessutil.Principal{UserID: alice.ID}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); meta.CanEditCaption || meta.Caption != "Grandma's 90th, back garden" {
		t.Errorf("alice's metadata = caption %q, canEdit %v; want bob's caption and false", meta.Caption, meta.CanEditCaption)
	}

	// Search: a word of the caption, ignoring case, in All photos and in the
	// Favorites view; a photo the caller cannot read is never found.
	if got := h.searchNames(t, "GARDEN", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden = %v", got)
	}
	if err := h.database.Queries.UpsertPhotoCaption(ctx, db.UpsertPhotoCaptionParams{RelPath: "private/c.jpg", Caption: "Garden party"}); err != nil {
		t.Fatal(err)
	}
	if got := h.searchNames(t, "garden", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden with an unreadable match = %v", got)
	}
	if err := h.database.Queries.AddFavorite(ctx, db.AddFavoriteParams{UserID: alice.ID, RelPath: "shared/sub/b.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := h.searchNames(t, "garden", "&favorite=true"); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden among favorites = %v", got)
	}
	if got := h.searchNames(t, "b.jpg", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search by file name = %v", got)
	}

	// Clearing it removes the typed caption.
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPut, "/api/v1/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":""}`); w.Code != http.StatusOK {
		t.Fatalf("clear caption = %d %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); meta.Caption != "" {
		t.Errorf("after clearing caption = %q", meta.Caption)
	}
	if got := h.searchNames(t, "garden", ""); len(got) != 0 {
		t.Errorf("search garden after clearing = %v", got)
	}
}
