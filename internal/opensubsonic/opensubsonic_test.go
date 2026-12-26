package opensubsonic_test

// cspell:ignore opensubsonic OpenSubsonic subsonic Subsonic Symfonium Amperfy DSub formPost apiKeyAuthentication openSubsonic serverVersion jsonp JSONP coverArt albumList2 searchResult3 bitRate playCount tokenInfo scrobble

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/opensubsonic"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// buildFLAC creates a minimal valid FLAC file with STREAMINFO, VORBIS_COMMENT,
// optional embedded JPEG PICTURE block, and trailing audio bytes so tagging,
// cover decoding, and Range streaming all exercise the real production pipeline.
func buildFLAC(t *testing.T, durationSec uint64, withCover bool, comments ...string) []byte {
	t.Helper()
	be16 := func(n uint16) []byte { return binary.BigEndian.AppendUint16(nil, n) }
	be32 := func(n uint32) []byte { return binary.BigEndian.AppendUint32(nil, n) }
	le32 := func(n uint32) []byte { return binary.LittleEndian.AppendUint32(nil, n) }
	cat := func(parts ...[]byte) []byte { return bytes.Join(parts, nil) }

	block := func(typ byte, last bool, body []byte) []byte {
		if last {
			typ |= 0x80
		}
		return cat([]byte{typ, byte(len(body) >> 16), byte(len(body) >> 8), byte(len(body))}, body)
	}

	const rate = 44100
	streamInfo := make([]byte, 34)
	copy(streamInfo, cat(be16(4096), be16(4096)))
	packed := uint64(rate)<<44 | uint64(1)<<41 | uint64(15)<<36 | (durationSec * rate)
	binary.BigEndian.PutUint64(streamInfo[10:18], packed)

	vc := cat(le32(4), []byte("test"), le32(uint32(len(comments))))
	for _, c := range comments {
		vc = cat(vc, le32(uint32(len(c))), []byte(c))
	}

	blocks := [][]byte{block(4, !withCover, vc)}
	if withCover {
		img := image.NewRGBA(image.Rect(0, 0, 500, 500))
		for y := range 500 {
			for x := range 500 {
				img.Set(x, y, color.RGBA{R: 30, G: 110, B: 190, A: 255})
			}
		}
		var jpg bytes.Buffer
		if err := jpeg.Encode(&jpg, img, &jpeg.Options{Quality: 85}); err != nil {
			t.Fatalf("encode jpeg: %v", err)
		}
		mimeType := "image/jpeg"
		pic := cat(
			be32(3),
			be32(uint32(len(mimeType))), []byte(mimeType),
			be32(0),
			make([]byte, 16),
			be32(uint32(jpg.Len())),
			jpg.Bytes(),
		)
		blocks = append(blocks, block(6, true, pic))
	}

	out := cat([]byte("fLaC"), block(0, false, streamInfo))
	for _, b := range blocks {
		out = append(out, b...)
	}
	// Append deterministic audio payload bytes for byte-range assertions.
	payload := make([]byte, 2048)
	for i := range payload {
		payload[i] = byte(i % 251)
	}
	return append(out, payload...)
}

type subsonicFixture struct {
	engine        *gin.Engine
	database      *db.DatabaseSqlc
	store         testkit.Storage
	settings      *settingsutil.Store
	nowPlaying    *music.NowPlayingStore
	eventBus      *eventbus.Bus
	loginGuard    *ratelimitutil.LoginGuard
	subsonicGuard *ratelimitutil.LoginGuard

	alice      db.User
	aliceToken string
	aliceSubPW string
	bob        db.User
	bobToken   string
	bobSubPW   string

	aliceTrackID  int64
	aliceAlbumKey string
	aliceBytes    []byte

	sharedTrack1ID int64
	sharedTrack2ID int64
	sharedAlbumKey string
	sharedBytes    []byte

	bobTrackID  int64
	bobAlbumKey string
}

func newSubsonicFixture(t *testing.T) *subsonicFixture {
	t.Helper()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	store := testkit.NewSystemStorage(t)
	settingsStore := settingsutil.NewStore(database.Queries)
	nowPlaying := music.NewNowPlayingStore()
	eventBus := eventbus.New()

	// Admin completes setup; Alice and Bob are two separate household members.
	testkit.CreateAdmin(t, database, "owner", "owner-pw", nil)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-pw")
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pw")

	aliceLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "alice",
		AuthKey:  dbtest.AuthKey("alice-pw"),
	})
	if err != nil {
		t.Fatalf("alice login: %v", err)
	}
	bobLogin, err := authutil.Login(ctx, database.Queries, authutil.LoginParams{
		Username: "bob",
		AuthKey:  dbtest.AuthKey("bob-pw"),
	})
	if err != nil {
		t.Fatalf("bob login: %v", err)
	}

	testkit.GrantPathAccess(t, database, alice.ID, "users/alice", accessutil.Owner)
	testkit.GrantPathAccess(t, database, alice.ID, "shared", accessutil.Read)
	testkit.GrantPathAccess(t, database, bob.ID, "users/bob", accessutil.Owner)
	testkit.GrantPathAccess(t, database, bob.ID, "shared", accessutil.Read)

	writeAndIndex := func(relPath string, data []byte) db.MusicTrack {
		t.Helper()
		if err := store.Files.Write(ctx, relPath, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatalf("write %s: %v", relPath, err)
		}
		if _, err := music.IndexTrack(music.IndexTrackParams{
			Ctx: ctx, DB: database.Db, FS: store.Files, Serial: "", RelPath: relPath,
		}); err != nil {
			t.Fatalf("index %s: %v", relPath, err)
		}
		row, err := database.Queries.GetMusicTrack(ctx, db.GetMusicTrackParams{Serial: "", RelPath: relPath})
		if err != nil {
			t.Fatalf("GetMusicTrack %s: %v", relPath, err)
		}
		return row
	}

	aliceBytes := buildFLAC(t, 180, true,
		"TITLE=Alice Secret Song",
		"ARTIST=The Private Band",
		"ALBUMARTIST=The Private Band",
		"ALBUM=Alice Private",
		"GENRE=Synthwave",
		"TRACKNUMBER=1",
		"DATE=2023",
	)
	aliceRow := writeAndIndex("users/alice/Music/The Private Band/Alice Private/01.flac", aliceBytes)

	sharedBytes := buildFLAC(t, 210, true,
		"TITLE=Shared Anthem",
		"ARTIST=Shared Artist",
		"ALBUMARTIST=Shared Artist",
		"ALBUM=Shared Classics",
		"GENRE=Jazz",
		"TRACKNUMBER=1",
		"DATE=1995",
	)
	sharedRow1 := writeAndIndex("shared/music/Shared Artist/Shared Classics/01.flac", sharedBytes)
	sharedBytes2 := buildFLAC(t, 195, false,
		"TITLE=Shared Encore",
		"ARTIST=Shared Artist",
		"ALBUMARTIST=Shared Artist",
		"ALBUM=Shared Classics",
		"GENRE=Jazz",
		"TRACKNUMBER=2",
		"DATE=1995",
	)
	sharedRow2 := writeAndIndex("shared/music/Shared Artist/Shared Classics/02.flac", sharedBytes2)

	bobBytes := buildFLAC(t, 150, true,
		"TITLE=Bob Only Track",
		"ARTIST=Bob Artist",
		"ALBUMARTIST=Bob Artist",
		"ALBUM=Bob Private",
		"GENRE=Rock",
		"TRACKNUMBER=1",
		"DATE=2010",
	)
	bobRow := writeAndIndex("users/bob/Music/Bob Artist/Bob Private/01.flac", bobBytes)

	// Create one playlist for Alice referencing her private track and a shared track.
	aliceAccessRes, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   store.Service,
		Principal: accessutil.Principal{UserID: alice.ID},
	})
	if err != nil {
		t.Fatalf("load alice access: %v", err)
	}
	if _, err := music.CreatePlaylist(music.CreatePlaylistParams{
		Ctx:      ctx,
		DB:       database.Db,
		Registry: store.Registry,
		Access:   aliceAccessRes.Access,
		Username: "alice",
		Name:     "Alice Mix",
		Tracks: []music.PlaylistTrackRef{
			{RelPath: aliceRow.RelPath},
			{RelPath: sharedRow1.RelPath},
		},
	}); err != nil {
		t.Fatalf("CreatePlaylist: %v", err)
	}

	loginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{Database: database})
	subsonicGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "subsonic",
	})

	osDeps := opensubsonic.Deps{
		Database:      database,
		EventBus:      eventBus,
		LoginGuard:    subsonicGuard,
		NowPlaying:    nowPlaying,
		Settings:      settingsStore,
		Storage:       store.Service,
		VFSRegistry:   store.Registry,
		ServerVersion: "1.2.3-test",
		LANAddresses:  func() []string { return []string{"quark.local", "192.168.1.42"} },
		RemoteURL:     func() string { return "https://quark.tail.ts.net" },
		ProbeLimiter:  ratelimitutil.NewWithRate(1000, 1000),
		BrowseLimiter: ratelimitutil.NewWithRate(1000, 1000),
		SearchLimiter: ratelimitutil.NewWithRate(1000, 1000),
	}

	authRouter := auth.NewRouter(auth.Deps{
		Database:        database,
		Settings:        settingsStore,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      loginGuard,
	})
	musicRouter := music.NewRouter(music.Deps{
		Database:    database,
		EventBus:    eventBus,
		NowPlaying:  nowPlaying,
		Storage:     store.Service,
		VFSRegistry: store.Registry,
	})
	engine := testkit.NewAuthEngine(t, middleware.Config{
		Database:        database,
		AuthRateLimiter: ratelimitutil.NewWithRate(1000, 1000),
		LoginGuard:      loginGuard,
	}, authRouter, musicRouter, opensubsonic.NewRouter(osDeps))
	opensubsonic.Register(engine, osDeps)

	// Mint music:subsonic device passwords through the real shared device-passwords API.
	mintSubsonicPW := func(sessionToken, authKey, label string) string {
		t.Helper()
		w := testkit.DoBearer(engine, http.MethodPost, "/api/v1/auth/device-passwords", sessionToken, map[string]string{
			"label":    label,
			"scope":    authutil.ScopeMusicSubsonic,
			"password": authKey,
		})
		if w.Code != http.StatusCreated {
			t.Fatalf("mint %s device password status = %d (%s)", label, w.Code, w.Body.String())
		}
		var resp struct {
			Password string `json:"password"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatalf("decode device password: %v", err)
		}
		return resp.Password
	}

	return &subsonicFixture{
		engine:         engine,
		database:       database,
		store:          store,
		settings:       settingsStore,
		nowPlaying:     nowPlaying,
		eventBus:       eventBus,
		loginGuard:     loginGuard,
		subsonicGuard:  subsonicGuard,
		alice:          alice,
		aliceToken:     aliceLogin.SessionToken,
		aliceSubPW:     mintSubsonicPW(aliceLogin.SessionToken, dbtest.AuthKey("alice-pw"), "Symfonium"),
		bob:            bob,
		bobToken:       bobLogin.SessionToken,
		bobSubPW:       mintSubsonicPW(bobLogin.SessionToken, dbtest.AuthKey("bob-pw"), "Amperfy"),
		aliceTrackID:   aliceRow.ID,
		aliceAlbumKey:  aliceRow.AlbumKey,
		aliceBytes:     aliceBytes,
		sharedTrack1ID: sharedRow1.ID,
		sharedTrack2ID: sharedRow2.ID,
		sharedAlbumKey: sharedRow1.AlbumKey,
		sharedBytes:    sharedBytes,
		bobTrackID:     bobRow.ID,
		bobAlbumKey:    bobRow.AlbumKey,
	}
}

func tokenParams(username, password, client, format string, extra url.Values) url.Values {
	salt := "s9a8b7"
	sum := md5.Sum([]byte(password + salt))
	vals := url.Values{
		"u": {username},
		"t": {hex.EncodeToString(sum[:])},
		"s": {salt},
		"v": {"1.16.1"},
		"c": {client},
	}
	if format != "" {
		vals.Set("f", format)
	}
	for k, vs := range extra {
		vals[k] = vs
	}
	return vals
}

func doSubsonicGET(engine *gin.Engine, path string, vals url.Values, remoteAddr string) *httptest.ResponseRecorder {
	target := path
	if len(vals) > 0 {
		target += "?" + vals.Encode()
	}
	req := httptest.NewRequest(http.MethodGet, target, nil)
	if remoteAddr == "" {
		remoteAddr = "192.168.1.50:54321"
	}
	req.RemoteAddr = remoteAddr
	return testkit.Serve(engine, req)
}

func doSubsonicPOST(engine *gin.Engine, path string, vals url.Values, remoteAddr string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, path, strings.NewReader(vals.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	if remoteAddr == "" {
		remoteAddr = "192.168.1.50:54321"
	}
	req.RemoteAddr = remoteAddr
	return testkit.Serve(engine, req)
}

type jsonSubsonicResp struct {
	SubsonicResponse struct {
		Status        string `json:"status"`
		Version       string `json:"version"`
		Type          string `json:"type"`
		ServerVersion string `json:"serverVersion"`
		OpenSubsonic  bool   `json:"openSubsonic"`
		Error         *struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
		License *struct {
			Valid bool `json:"valid"`
		} `json:"license"`
		Extensions []struct {
			Name     string `json:"name"`
			Versions []int  `json:"versions"`
		} `json:"openSubsonicExtensions"`
		TokenInfo *struct {
			Username string `json:"username"`
		} `json:"tokenInfo"`
		MusicFolders *struct {
			MusicFolder []struct {
				ID   int    `json:"id"`
				Name string `json:"name"`
			} `json:"musicFolder"`
		} `json:"musicFolders"`
		Genres *struct {
			Genre []struct {
				SongCount  int    `json:"songCount"`
				AlbumCount int    `json:"albumCount"`
				Value      string `json:"value"`
			} `json:"genre"`
		} `json:"genres"`
		Artists *struct {
			IgnoredArticles string `json:"ignoredArticles"`
			Index           []struct {
				Name   string `json:"name"`
				Artist []struct {
					ID         string `json:"id"`
					Name       string `json:"name"`
					CoverArt   string `json:"coverArt"`
					AlbumCount int    `json:"albumCount"`
				} `json:"artist"`
			} `json:"index"`
		} `json:"artists"`
		Artist *struct {
			ID    string `json:"id"`
			Name  string `json:"name"`
			Album []struct {
				ID   string `json:"id"`
				Name string `json:"name"`
			} `json:"album"`
		} `json:"artist"`
		Indexes *struct {
			LastModified int64 `json:"lastModified"`
			Index        []struct {
				Name   string `json:"name"`
				Artist []struct {
					ID   string `json:"id"`
					Name string `json:"name"`
				} `json:"artist"`
			} `json:"index"`
		} `json:"indexes"`
		Directory *struct {
			ID    string `json:"id"`
			Name  string `json:"name"`
			Child []struct {
				ID    string `json:"id"`
				IsDir bool   `json:"isDir"`
				Title string `json:"title"`
			} `json:"child"`
		} `json:"directory"`
		AlbumList2 *struct {
			Album []struct {
				ID        string `json:"id"`
				Name      string `json:"name"`
				Artist    string `json:"artist"`
				CoverArt  string `json:"coverArt"`
				SongCount int    `json:"songCount"`
				Year      int    `json:"year"`
				Genre     string `json:"genre"`
			} `json:"album"`
		} `json:"albumList2"`
		Album *struct {
			ID   string `json:"id"`
			Name string `json:"name"`
			Song []struct {
				ID          string `json:"id"`
				Title       string `json:"title"`
				CoverArt    string `json:"coverArt"`
				ContentType string `json:"contentType"`
				PlayCount   int64  `json:"playCount"`
			} `json:"song"`
		} `json:"album"`
		Song *struct {
			ID          string `json:"id"`
			Title       string `json:"title"`
			AlbumID     string `json:"albumId"`
			ArtistID    string `json:"artistId"`
			ContentType string `json:"contentType"`
			Suffix      string `json:"suffix"`
			Size        int64  `json:"size"`
			PlayCount   int64  `json:"playCount"`
		} `json:"song"`
		SearchResult3 *struct {
			Artist []struct {
				ID   string `json:"id"`
				Name string `json:"name"`
			} `json:"artist"`
			Album []struct {
				ID   string `json:"id"`
				Name string `json:"name"`
			} `json:"album"`
			Song []struct {
				ID    string `json:"id"`
				Title string `json:"title"`
			} `json:"song"`
		} `json:"searchResult3"`
		Playlists *struct {
			Playlist []struct {
				ID        string `json:"id"`
				Name      string `json:"name"`
				Owner     string `json:"owner"`
				SongCount int    `json:"songCount"`
			} `json:"playlist"`
		} `json:"playlists"`
		Playlist *struct {
			ID    string `json:"id"`
			Name  string `json:"name"`
			Entry []struct {
				ID    string `json:"id"`
				Title string `json:"title"`
			} `json:"entry"`
		} `json:"playlist"`
	} `json:"subsonic-response"`
}

func decodeSubsonicJSON(t *testing.T, w *httptest.ResponseRecorder) jsonSubsonicResp {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("HTTP status = %d, want 200 (body: %s)", w.Code, w.Body.String())
	}
	var out jsonSubsonicResp
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatalf("unmarshal subsonic json: %v (body: %s)", err, w.Body.String())
	}
	return out
}

func TestOpenSubsonicClientFlowsAndBrowse(t *testing.T) {
	f := newSubsonicFixture(t)

	// 1. Unauthenticated getOpenSubsonicExtensions (Symfonium initial probe).
	w := doSubsonicGET(f.engine, "/rest/getOpenSubsonicExtensions", url.Values{"f": {"json"}}, "")
	ext := decodeSubsonicJSON(t, w)
	if ext.SubsonicResponse.Status != "ok" || !ext.SubsonicResponse.OpenSubsonic || ext.SubsonicResponse.ServerVersion != "1.2.3-test" {
		t.Fatalf("extensions envelope = %+v", ext.SubsonicResponse)
	}
	if len(ext.SubsonicResponse.Extensions) != 2 {
		t.Fatalf("extensions = %+v, want formPost + apiKeyAuthentication", ext.SubsonicResponse.Extensions)
	}

	// 2. Symfonium-shaped POST formPost + JSON + u/t/s ping & getLicense.
	w = doSubsonicPOST(f.engine, "/rest/ping", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	ping := decodeSubsonicJSON(t, w)
	if ping.SubsonicResponse.Status != "ok" || ping.SubsonicResponse.Type != "quark" || ping.SubsonicResponse.Version != "1.16.1" {
		t.Fatalf("ping = %+v", ping.SubsonicResponse)
	}
	w = doSubsonicPOST(f.engine, "/rest/getLicense", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	lic := decodeSubsonicJSON(t, w)
	if lic.SubsonicResponse.License == nil || !lic.SubsonicResponse.License.Valid {
		t.Fatalf("license = %+v", lic.SubsonicResponse.License)
	}

	// 3. OpenSubsonic apiKeyAuthentication + tokenInfo (Symfonium modern auth).
	w = doSubsonicGET(f.engine, "/rest/tokenInfo", url.Values{
		"apiKey": {strings.ToLower(strings.ReplaceAll(f.aliceSubPW, "-", ""))},
		"v":      {"1.16.1"},
		"c":      {"Symfonium"},
		"f":      {"json"},
	}, "")
	ti := decodeSubsonicJSON(t, w)
	if ti.SubsonicResponse.Status != "ok" || ti.SubsonicResponse.TokenInfo == nil || ti.SubsonicResponse.TokenInfo.Username != "alice" {
		t.Fatalf("tokenInfo = %+v", ti.SubsonicResponse)
	}

	// 4. Amperfy-shaped GET XML request with .view suffix and u/t/s token+salt.
	w = doSubsonicGET(f.engine, "/rest/ping.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", nil), "")
	if w.Code != http.StatusOK || !strings.Contains(w.Header().Get("Content-Type"), "application/xml") {
		t.Fatalf("Amperfy XML ping status=%d ct=%q body=%s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
	var xmlPing struct {
		XMLName      xml.Name `xml:"subsonic-response"`
		Status       string   `xml:"status,attr"`
		Version      string   `xml:"version,attr"`
		OpenSubsonic bool     `xml:"openSubsonic,attr"`
	}
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlPing); err != nil {
		t.Fatalf("unmarshal XML ping: %v (%s)", err, w.Body.String())
	}
	if xmlPing.Status != "ok" || xmlPing.Version != "1.16.1" || !xmlPing.OpenSubsonic {
		t.Fatalf("xmlPing = %+v", xmlPing)
	}

	// 5. getMusicFolders, getGenres, getArtists (verifies ignoredArticles "The "), getArtist.
	w = doSubsonicGET(f.engine, "/rest/getMusicFolders", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	mf := decodeSubsonicJSON(t, w)
	if mf.SubsonicResponse.MusicFolders == nil || len(mf.SubsonicResponse.MusicFolders.MusicFolder) != 1 || mf.SubsonicResponse.MusicFolders.MusicFolder[0].ID != 1 {
		t.Fatalf("musicFolders = %+v", mf.SubsonicResponse.MusicFolders)
	}

	w = doSubsonicGET(f.engine, "/rest/getGenres", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	gr := decodeSubsonicJSON(t, w)
	if gr.SubsonicResponse.Genres == nil || len(gr.SubsonicResponse.Genres.Genre) != 2 {
		t.Fatalf("alice genres = %+v, want Jazz + Synthwave", gr.SubsonicResponse.Genres)
	}

	w = doSubsonicGET(f.engine, "/rest/getArtists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	ar := decodeSubsonicJSON(t, w)
	if ar.SubsonicResponse.Artists == nil || len(ar.SubsonicResponse.Artists.Index) != 2 {
		t.Fatalf("alice artists = %+v, want P (The Private Band) + S (Shared Artist)", ar.SubsonicResponse.Artists)
	}
	if ar.SubsonicResponse.Artists.Index[0].Name != "P" || ar.SubsonicResponse.Artists.Index[0].Artist[0].Name != "The Private Band" {
		t.Fatalf("expected 'The Private Band' under bucket P, got %+v", ar.SubsonicResponse.Artists.Index[0])
	}
	aliceArtistID := ar.SubsonicResponse.Artists.Index[0].Artist[0].ID

	w = doSubsonicGET(f.engine, "/rest/getArtist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {aliceArtistID}}), "")
	artistDetail := decodeSubsonicJSON(t, w)
	if artistDetail.SubsonicResponse.Artist == nil || len(artistDetail.SubsonicResponse.Artist.Album) != 1 || artistDetail.SubsonicResponse.Artist.Album[0].Name != "Alice Private" {
		t.Fatalf("getArtist = %+v", artistDetail.SubsonicResponse.Artist)
	}

	// 6. getIndexes + getMusicDirectory folder drill-down.
	w = doSubsonicGET(f.engine, "/rest/getIndexes", tokenParams("alice", f.aliceSubPW, "DSub", "json", nil), "")
	idx := decodeSubsonicJSON(t, w)
	if idx.SubsonicResponse.Indexes == nil || len(idx.SubsonicResponse.Indexes.Index) != 2 {
		t.Fatalf("getIndexes = %+v, want shared + users buckets", idx.SubsonicResponse.Indexes)
	}
	sharedTopDirID := idx.SubsonicResponse.Indexes.Index[0].Artist[0].ID
	w = doSubsonicGET(f.engine, "/rest/getMusicDirectory", tokenParams("alice", f.aliceSubPW, "DSub", "json", url.Values{"id": {sharedTopDirID}}), "")
	dir1 := decodeSubsonicJSON(t, w)
	if dir1.SubsonicResponse.Directory == nil || len(dir1.SubsonicResponse.Directory.Child) != 1 || !dir1.SubsonicResponse.Directory.Child[0].IsDir {
		t.Fatalf("getMusicDirectory(shared) = %+v", dir1.SubsonicResponse.Directory)
	}

	// 7. getAlbumList2, getAlbum, getSong, search3 (filtered + empty full sync).
	w = doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"type": {"alphabeticalByName"}}), "")
	al2 := decodeSubsonicJSON(t, w)
	if al2.SubsonicResponse.AlbumList2 == nil || len(al2.SubsonicResponse.AlbumList2.Album) != 2 {
		t.Fatalf("getAlbumList2 = %+v", al2.SubsonicResponse.AlbumList2)
	}

	w = doSubsonicGET(f.engine, "/rest/getAlbum", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {"al-" + f.sharedAlbumKey}}), "")
	alb := decodeSubsonicJSON(t, w)
	if alb.SubsonicResponse.Album == nil || len(alb.SubsonicResponse.Album.Song) != 2 {
		t.Fatalf("getAlbum = %+v", alb.SubsonicResponse.Album)
	}

	aliceSongWireID := fmt.Sprintf("tr-%d", f.aliceTrackID)
	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {aliceSongWireID}}), "")
	sng := decodeSubsonicJSON(t, w)
	if sng.SubsonicResponse.Song == nil || sng.SubsonicResponse.Song.Title != "Alice Secret Song" || sng.SubsonicResponse.Song.Suffix != "flac" || sng.SubsonicResponse.Song.ContentType != "audio/flac" {
		t.Fatalf("getSong = %+v", sng.SubsonicResponse.Song)
	}

	w = doSubsonicPOST(f.engine, "/rest/search3", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"query": {`""`}}), "")
	s3 := decodeSubsonicJSON(t, w)
	if s3.SubsonicResponse.SearchResult3 == nil || len(s3.SubsonicResponse.SearchResult3.Artist) != 2 || len(s3.SubsonicResponse.SearchResult3.Album) != 2 || len(s3.SubsonicResponse.SearchResult3.Song) != 3 {
		t.Fatalf("search3 empty sync = %+v", s3.SubsonicResponse.SearchResult3)
	}

	// 8. Scrobble (submission=false -> NowPlaying; submission=true -> play history & recent/frequent).
	w = doSubsonicPOST(f.engine, "/rest/scrobble", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":         {aliceSongWireID},
		"submission": {"false"},
	}), "")
	if resp := decodeSubsonicJSON(t, w); resp.SubsonicResponse.Status != "ok" {
		t.Fatalf("scrobble nowPlaying = %+v", resp.SubsonicResponse)
	}
	if np, ok := f.nowPlaying.Get(f.alice.ID); !ok || np.Title != "Alice Secret Song" {
		t.Fatalf("NowPlayingStore = (%+v, %v), want Alice Secret Song", np, ok)
	}
	w = doSubsonicPOST(f.engine, "/rest/scrobble", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":         {aliceSongWireID},
		"submission": {"true"},
	}), "")
	if resp := decodeSubsonicJSON(t, w); resp.SubsonicResponse.Status != "ok" {
		t.Fatalf("scrobble submission = %+v", resp.SubsonicResponse)
	}
	w = doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"type": {"recent"}}), "")
	recent := decodeSubsonicJSON(t, w)
	if recent.SubsonicResponse.AlbumList2 == nil || len(recent.SubsonicResponse.AlbumList2.Album) != 1 || recent.SubsonicResponse.AlbumList2.Album[0].Name != "Alice Private" {
		t.Fatalf("recent albums after scrobble = %+v", recent.SubsonicResponse.AlbumList2)
	}

	// 9. Playlists (Alice sees her own playlist with readable tracks).
	w = doSubsonicGET(f.engine, "/rest/getPlaylists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	pls := decodeSubsonicJSON(t, w)
	if pls.SubsonicResponse.Playlists == nil || len(pls.SubsonicResponse.Playlists.Playlist) != 1 || pls.SubsonicResponse.Playlists.Playlist[0].Name != "Alice Mix" {
		t.Fatalf("getPlaylists = %+v", pls.SubsonicResponse.Playlists)
	}
	alicePlID := pls.SubsonicResponse.Playlists.Playlist[0].ID
	w = doSubsonicGET(f.engine, "/rest/getPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {alicePlID}}), "")
	pl := decodeSubsonicJSON(t, w)
	if pl.SubsonicResponse.Playlist == nil || len(pl.SubsonicResponse.Playlist.Entry) != 2 {
		t.Fatalf("getPlaylist = %+v", pl.SubsonicResponse.Playlist)
	}

	// 10. Setup info endpoint under /api/v1/opensubsonic/info.
	w = testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/opensubsonic/info", f.aliceToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/opensubsonic/info status = %d (%s)", w.Code, w.Body.String())
	}
	info := testkit.DecodeJSON[opensubsonic.SetupInfo](t, w)
	if info.Scope != authutil.ScopeMusicSubsonic || info.Username != "alice" || len(info.Addresses) < 2 || len(info.Guides) < 2 {
		t.Fatalf("setup info = %+v", info)
	}
}

func TestOpenSubsonicStreamingAndCoverArt(t *testing.T) {
	f := newSubsonicFixture(t)
	trackWireID := fmt.Sprintf("tr-%d", f.sharedTrack1ID)

	// Full stream returns exact original FLAC bytes (no transcoding, zero mutation).
	w := doSubsonicGET(f.engine, "/rest/stream", tokenParams("alice", f.aliceSubPW, "Symfonium", "", url.Values{"id": {trackWireID}, "maxBitRate": {"128"}}), "")
	if w.Code != http.StatusOK {
		t.Fatalf("stream status = %d", w.Code)
	}
	if w.Header().Get("Content-Type") != "audio/flac" || w.Header().Get("Accept-Ranges") != "bytes" {
		t.Fatalf("stream headers ct=%q ar=%q", w.Header().Get("Content-Type"), w.Header().Get("Accept-Ranges"))
	}
	if !bytes.Equal(w.Body.Bytes(), f.sharedBytes) {
		t.Fatalf("streamed %d bytes, want exact %d original FLAC bytes", w.Body.Len(), len(f.sharedBytes))
	}

	// RFC 7233 Range request returns 206 Partial Content with exact byte slice.
	vals := tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{"id": {trackWireID}})
	req := httptest.NewRequest(http.MethodGet, "/rest/stream.view?"+vals.Encode(), nil)
	req.RemoteAddr = "192.168.1.50:54321"
	req.Header.Set("Range", "bytes=100-199")
	w = testkit.Serve(f.engine, req)
	if w.Code != http.StatusPartialContent {
		t.Fatalf("Range stream status = %d, want 206", w.Code)
	}
	if got := w.Header().Get("Content-Range"); !strings.HasPrefix(got, "bytes 100-199/") {
		t.Fatalf("Content-Range = %q", got)
	}
	if !bytes.Equal(w.Body.Bytes(), f.sharedBytes[100:200]) {
		t.Fatalf("Range bytes mismatch")
	}

	// HEAD returns 200 with Content-Length and empty body; download sets Content-Disposition.
	headReq := httptest.NewRequest(http.MethodHead, "/rest/download?"+vals.Encode(), nil)
	headReq.RemoteAddr = "192.168.1.50:54321"
	w = testkit.Serve(f.engine, headReq)
	if w.Code != http.StatusOK || w.Body.Len() != 0 || !strings.Contains(w.Header().Get("Content-Disposition"), "attachment") {
		t.Fatalf("HEAD download status=%d len=%d disp=%q", w.Code, w.Body.Len(), w.Header().Get("Content-Disposition"))
	}

	// getCoverArt serves safe re-encoded cached JPEGs clamped to size tiers.
	coverWireID := fmt.Sprintf("co-tr-%d", f.sharedTrack1ID)
	for _, tc := range []struct {
		sizeParam string
		maxDim    int
	}{
		{"80", 96},
		{"200", 240},
		{"9999", 400},
	} {
		w := doSubsonicGET(f.engine, "/rest/getCoverArt", tokenParams("alice", f.aliceSubPW, "Symfonium", "", url.Values{
			"id":   {coverWireID},
			"size": {tc.sizeParam},
		}), "")
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "image/jpeg" {
			t.Fatalf("getCoverArt(size=%s) status=%d ct=%q body=%s", tc.sizeParam, w.Code, w.Header().Get("Content-Type"), w.Body.String())
		}
		cfg, err := jpeg.DecodeConfig(bytes.NewReader(w.Body.Bytes()))
		if err != nil {
			t.Fatalf("decode cover JPEG(size=%s): %v", tc.sizeParam, err)
		}
		if cfg.Width > tc.maxDim || cfg.Height > tc.maxDim {
			t.Errorf("cover(size=%s) dimensions = %dx%d, want <= %d", tc.sizeParam, cfg.Width, cfg.Height, tc.maxDim)
		}
	}

	// Track with no cover returns Subsonic error 70.
	w = doSubsonicGET(f.engine, "/rest/getCoverArt", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id": {fmt.Sprintf("co-tr-%d", f.sharedTrack2ID)},
	}), "")
	noCov := decodeSubsonicJSON(t, w)
	if noCov.SubsonicResponse.Status != "failed" || noCov.SubsonicResponse.Error == nil || noCov.SubsonicResponse.Error.Code != 70 {
		t.Fatalf("no cover response = %+v, want error 70", noCov.SubsonicResponse)
	}
}

func TestOpenSubsonicPerAccountVisibility(t *testing.T) {
	f := newSubsonicFixture(t)

	// Fetch Alice's IDs so Bob can attempt direct probing against every endpoint.
	w := doSubsonicGET(f.engine, "/rest/getArtists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	aliceArtists := decodeSubsonicJSON(t, w)
	aliceArtistID := aliceArtists.SubsonicResponse.Artists.Index[0].Artist[0].ID

	w = doSubsonicGET(f.engine, "/rest/getIndexes", tokenParams("alice", f.aliceSubPW, "DSub", "json", nil), "")
	aliceIndexes := decodeSubsonicJSON(t, w)
	var aliceDirID string
	for _, idx := range aliceIndexes.SubsonicResponse.Indexes.Index {
		for _, a := range idx.Artist {
			if a.Name == "users" {
				aliceDirID = a.ID
			}
		}
	}
	// Drill into users -> alice so we have Alice's private directory ID.
	w = doSubsonicGET(f.engine, "/rest/getMusicDirectory", tokenParams("alice", f.aliceSubPW, "DSub", "json", url.Values{"id": {aliceDirID}}), "")
	usersDir := decodeSubsonicJSON(t, w)
	aliceHomeDirID := usersDir.SubsonicResponse.Directory.Child[0].ID

	w = doSubsonicGET(f.engine, "/rest/getPlaylists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	alicePlaylistID := decodeSubsonicJSON(t, w).SubsonicResponse.Playlists.Playlist[0].ID

	// Account B (Bob) browses artists, albums, genres, and search3: zero trace of Alice's library.
	w = doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"type": {"alphabeticalByName"}}), "")
	bobAlbums := decodeSubsonicJSON(t, w)
	for _, a := range bobAlbums.SubsonicResponse.AlbumList2.Album {
		if a.Name == "Alice Private" {
			t.Fatalf("Bob saw Alice's private album: %+v", a)
		}
	}
	if len(bobAlbums.SubsonicResponse.AlbumList2.Album) != 2 {
		t.Fatalf("Bob albums = %+v, want Bob Private + Shared Classics", bobAlbums.SubsonicResponse.AlbumList2.Album)
	}

	w = doSubsonicGET(f.engine, "/rest/search3", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"query": {"Alice"}}), "")
	bobSearch := decodeSubsonicJSON(t, w)
	if len(bobSearch.SubsonicResponse.SearchResult3.Artist) != 0 ||
		len(bobSearch.SubsonicResponse.SearchResult3.Album) != 0 ||
		len(bobSearch.SubsonicResponse.SearchResult3.Song) != 0 {
		t.Fatalf("Bob search3 leaked Alice's music: %+v", bobSearch.SubsonicResponse.SearchResult3)
	}

	// Bob directly probes Alice's track, album, artist, directory, stream, cover, scrobble, and playlist: all must fail with error 70.
	aliceTrackWireID := fmt.Sprintf("tr-%d", f.aliceTrackID)
	aliceAlbumWireID := "al-" + f.aliceAlbumKey
	aliceCoverWireID := fmt.Sprintf("co-tr-%d", f.aliceTrackID)
	for _, tc := range []struct {
		method string
		id     string
	}{
		{"getSong", aliceTrackWireID},
		{"getAlbum", aliceAlbumWireID},
		{"getArtist", aliceArtistID},
		{"getMusicDirectory", aliceHomeDirID},
		{"stream", aliceTrackWireID},
		{"download", aliceTrackWireID},
		{"getCoverArt", aliceCoverWireID},
		{"getCoverArt", aliceAlbumWireID},
		{"getCoverArt", aliceArtistID},
		{"scrobble", aliceTrackWireID},
		{"getPlaylist", alicePlaylistID},
	} {
		w := doSubsonicGET(f.engine, "/rest/"+tc.method, tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"id": {tc.id}}), "")
		resp := decodeSubsonicJSON(t, w)
		if resp.SubsonicResponse.Status != "failed" || resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 70 {
			t.Errorf("Bob %s(%s) = %+v, want error 70", tc.method, tc.id, resp.SubsonicResponse)
		}
	}

	// Bob asking for Alice's playlists by username gets error 50 (not authorized).
	w = doSubsonicGET(f.engine, "/rest/getPlaylists", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"username": {"alice"}}), "")
	resp := decodeSubsonicJSON(t, w)
	if resp.SubsonicResponse.Status != "failed" || resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 50 {
		t.Fatalf("Bob getPlaylists?username=alice = %+v, want error 50", resp.SubsonicResponse)
	}
}

func TestOpenSubsonicAuthIsolationAndSecurity(t *testing.T) {
	f := newSubsonicFixture(t)
	ctx := context.Background()

	// 1. Public IP is refused with 403 Forbidden (no Subsonic envelope).
	w := doSubsonicGET(f.engine, "/rest/ping", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "203.0.113.42:12345")
	if w.Code != http.StatusForbidden {
		t.Fatalf("public IP status = %d, want 403", w.Code)
	}

	// 2. JSONP is rejected with error 0.
	w = doSubsonicGET(f.engine, "/rest/ping", tokenParams("alice", f.aliceSubPW, "Symfonium", "jsonp", nil), "")
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `code="0"`) {
		t.Fatalf("jsonp response status=%d body=%s", w.Code, w.Body.String())
	}

	// 3. Plaintext p= / p=enc: is refused with OpenSubsonic error 42.
	w = doSubsonicGET(f.engine, "/rest/ping", url.Values{
		"u": {"alice"}, "p": {f.aliceSubPW}, "v": {"1.16.1"}, "c": {"Legacy"}, "f": {"json"},
	}, "")
	resp := decodeSubsonicJSON(t, w)
	if resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 42 {
		t.Fatalf("legacy p= response = %+v, want error 42", resp.SubsonicResponse)
	}

	// 4. Conflicting apiKey + u returns error 43; invalid apiKey returns error 44.
	w = doSubsonicGET(f.engine, "/rest/ping", url.Values{
		"apiKey": {f.aliceSubPW}, "u": {"alice"}, "v": {"1.16.1"}, "c": {"Symfonium"}, "f": {"json"},
	}, "")
	resp = decodeSubsonicJSON(t, w)
	if resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 43 {
		t.Fatalf("conflicting auth = %+v, want error 43", resp.SubsonicResponse)
	}
	w = doSubsonicGET(f.engine, "/rest/ping", url.Values{
		"apiKey": {"0000-0000-0000-0000-0000"}, "v": {"1.16.1"}, "c": {"Symfonium"}, "f": {"json"},
	}, "")
	resp = decodeSubsonicJSON(t, w)
	if resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 44 {
		t.Fatalf("invalid apiKey = %+v, want error 44", resp.SubsonicResponse)
	}

	// 5. Account password, authKey, session cookie/Bearer, and books:opds password are all refused on /rest/*.
	opdsPW, err := authutil.CreateDevicePassword(ctx, authutil.CreateDevicePasswordParams{
		Queries: f.database.Queries,
		UserID:  f.alice.ID,
		Label:   "Paperwhite",
		Scope:   authutil.ScopeBooksOPDS,
	})
	if err != nil {
		t.Fatalf("create opds pw: %v", err)
	}
	for _, secret := range []string{"alice-pw", dbtest.AuthKey("alice-pw"), f.aliceToken, opdsPW.Password} {
		w := doSubsonicGET(f.engine, "/rest/ping", tokenParams("alice", secret, "Symfonium", "json", nil), "10.0.0.10:12345")
		r := decodeSubsonicJSON(t, w)
		if r.SubsonicResponse.Status != "failed" || r.SubsonicResponse.Error == nil || r.SubsonicResponse.Error.Code != 40 {
			t.Errorf("non-subsonic secret %q accepted or wrong error: %+v", secret, r.SubsonicResponse)
		}
	}
	// Bearer token / session cookie alone cannot authenticate /rest/*.
	req := httptest.NewRequest(http.MethodGet, "/rest/ping?v=1.16.1&c=Symfonium&f=json", nil)
	req.RemoteAddr = "10.0.0.11:12345"
	req.Header.Set("Authorization", "Bearer "+f.aliceToken)
	req.AddCookie(&http.Cookie{Name: "session", Value: f.aliceToken})
	w = testkit.Serve(f.engine, req)
	r := decodeSubsonicJSON(t, w)
	if r.SubsonicResponse.Status != "failed" {
		t.Fatalf("session cookie/Bearer authenticated /rest/ping: %+v", r.SubsonicResponse)
	}

	// 6. music:subsonic device password cannot open /api/v1/* routes.
	apiReq := httptest.NewRequest(http.MethodGet, "/api/v1/music/tracks", nil)
	apiReq.SetBasicAuth("alice", f.aliceSubPW)
	w = testkit.Serve(f.engine, apiReq)
	if w.Code != http.StatusUpgradeRequired && w.Code != http.StatusUnauthorized {
		t.Fatalf("subsonic password on /api/v1/music/tracks status = %d, want 401/426", w.Code)
	}

	// 7. Isolated SubsonicLoginGuard: 5 failures lock out /rest/* (429 + Retry-After)
	// without locking Alice out of /api/v1/auth/login!
	lockIP := "10.0.0.99:5555"
	for range 5 {
		w := doSubsonicGET(f.engine, "/rest/ping", tokenParams("alice", "0000-0000-0000-0000-0000", "Symfonium", "json", nil), lockIP)
		_ = decodeSubsonicJSON(t, w)
	}
	w = doSubsonicGET(f.engine, "/rest/ping", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), lockIP)
	if w.Code != http.StatusTooManyRequests || w.Header().Get("Retry-After") == "" {
		t.Fatalf("expected 429 + Retry-After after 5 subsonic failures, got %d (Retry-After=%q)", w.Code, w.Header().Get("Retry-After"))
	}
	// Main /api/v1/auth/login from the same IP still succeeds!
	loginReq := httptest.NewRequest(http.MethodPost, "/api/v1/auth/login", strings.NewReader(fmt.Sprintf(`{"username":"alice","authKey":%q}`, dbtest.AuthKey("alice-pw"))))
	loginReq.Header.Set("Content-Type", "application/json")
	loginReq.RemoteAddr = lockIP
	w = testkit.Serve(f.engine, loginReq)
	if w.Code != http.StatusOK {
		t.Fatalf("main login locked out by SubsonicLoginGuard! status = %d (%s)", w.Code, w.Body.String())
	}

	// 8. Revoked music:subsonic password fails immediately with error 40 and never
	// trips SubsonicLoginGuard (90-day revoked grace window).
	if err := authutil.RevokeAllDevicePasswords(ctx, f.database.Queries, f.bob.ID, authutil.ScopeMusicSubsonic); err != nil {
		t.Fatalf("revoke bob subsonic password: %v", err)
	}
	revokedIP := "10.0.0.77:5555"
	for range 10 {
		w := doSubsonicGET(f.engine, "/rest/ping", tokenParams("bob", f.bobSubPW, "Amperfy", "json", nil), revokedIP)
		resp := decodeSubsonicJSON(t, w)
		if resp.SubsonicResponse.Status != "failed" || resp.SubsonicResponse.Error == nil || resp.SubsonicResponse.Error.Code != 40 {
			t.Fatalf("revoked password response = %+v, want error 40 (never 429)", resp.SubsonicResponse)
		}
	}
}
