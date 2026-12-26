package opensubsonic_test

// cspell:ignore opensubsonic OpenSubsonic subsonic Subsonic Symfonium Amperfy unstar starred2 userRating playCount albumList2 scrobble

import (
	"context"
	"database/sql"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

type slice2JSONResp struct {
	SubsonicResponse struct {
		Status string `json:"status"`
		Error  *struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
		Artists *struct {
			Index []struct {
				Name   string `json:"name"`
				Artist []struct {
					ID         string `json:"id"`
					Name       string `json:"name"`
					Starred    string `json:"starred"`
					UserRating int    `json:"userRating"`
				} `json:"artist"`
			} `json:"index"`
		} `json:"artists"`
		Artist *struct {
			ID         string `json:"id"`
			Name       string `json:"name"`
			Starred    string `json:"starred"`
			UserRating int    `json:"userRating"`
			Album      []struct {
				ID         string `json:"id"`
				Name       string `json:"name"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"album"`
		} `json:"artist"`
		AlbumList2 *struct {
			Album []struct {
				ID         string `json:"id"`
				Name       string `json:"name"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"album"`
		} `json:"albumList2"`
		Album *struct {
			ID         string `json:"id"`
			Name       string `json:"name"`
			Starred    string `json:"starred"`
			UserRating int    `json:"userRating"`
			Song       []struct {
				ID         string `json:"id"`
				Title      string `json:"title"`
				PlayCount  int64  `json:"playCount"`
				Played     string `json:"played"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"song"`
		} `json:"album"`
		Song *struct {
			ID         string `json:"id"`
			Title      string `json:"title"`
			PlayCount  int64  `json:"playCount"`
			Played     string `json:"played"`
			Starred    string `json:"starred"`
			UserRating int    `json:"userRating"`
		} `json:"song"`
		Playlists *struct {
			Playlist []struct {
				ID        string `json:"id"`
				Name      string `json:"name"`
				Owner     string `json:"owner"`
				Public    bool   `json:"public"`
				SongCount int    `json:"songCount"`
			} `json:"playlist"`
		} `json:"playlists"`
		Playlist *struct {
			ID        string `json:"id"`
			Name      string `json:"name"`
			Owner     string `json:"owner"`
			Public    bool   `json:"public"`
			SongCount int    `json:"songCount"`
			Entry     []struct {
				ID         string `json:"id"`
				Title      string `json:"title"`
				PlayCount  int64  `json:"playCount"`
				Played     string `json:"played"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"entry"`
		} `json:"playlist"`
		Starred2 *struct {
			Artist []struct {
				ID         string `json:"id"`
				Name       string `json:"name"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"artist"`
			Album []struct {
				ID         string `json:"id"`
				Name       string `json:"name"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"album"`
			Song []struct {
				ID         string `json:"id"`
				Title      string `json:"title"`
				PlayCount  int64  `json:"playCount"`
				Played     string `json:"played"`
				Starred    string `json:"starred"`
				UserRating int    `json:"userRating"`
			} `json:"song"`
		} `json:"starred2"`
	} `json:"subsonic-response"`
}

func decodeSlice2JSON(t *testing.T, w *httptest.ResponseRecorder) slice2JSONResp {
	t.Helper()
	if w.Code != http.StatusOK {
		t.Fatalf("HTTP status = %d, want 200 (body: %s)", w.Code, w.Body.String())
	}
	var out slice2JSONResp
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
		t.Fatalf("unmarshal subsonic json: %v (body: %s)", err, w.Body.String())
	}
	return out
}

func drainEvents(ch <-chan eventbus.Event) []eventbus.Event {
	var out []eventbus.Event
	for {
		select {
		case evt := <-ch:
			out = append(out, evt)
		default:
			return out
		}
	}
}

func hasEventKind(published []eventbus.Event, kind eventbus.EventKind) bool {
	for _, e := range published {
		if e.Kind == kind {
			return true
		}
	}
	return false
}

func TestOpenSubsonicPlaylistsCRUDAndQuarkParity(t *testing.T) {
	f := newSubsonicFixture(t)
	events, unsub := f.eventBus.Subscribe("test")
	defer unsub()

	aliceSong := fmt.Sprintf("tr-%d", f.aliceTrackID)
	shared1 := fmt.Sprintf("tr-%d", f.sharedTrack1ID)
	shared2 := fmt.Sprintf("tr-%d", f.sharedTrack2ID)

	// 1. Symfonium-shaped POST formPost JSON createPlaylist.
	w := doSubsonicPOST(f.engine, "/rest/createPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"name":   {"Road Trip"},
		"songId": {aliceSong, shared1},
	}), "")
	created := decodeSlice2JSON(t, w)
	if created.SubsonicResponse.Status != "ok" || created.SubsonicResponse.Playlist == nil {
		t.Fatalf("createPlaylist = %+v", created.SubsonicResponse)
	}
	pl := created.SubsonicResponse.Playlist
	if pl.Name != "Road Trip" || pl.Owner != "alice" || pl.Public || pl.SongCount != 2 || len(pl.Entry) != 2 {
		t.Fatalf("created playlist = %+v", pl)
	}
	if pl.Entry[0].ID != aliceSong || pl.Entry[1].ID != shared1 {
		t.Fatalf("created playlist entries = %+v, want [%s, %s]", pl.Entry, aliceSong, shared1)
	}
	published := drainEvents(events)
	if !hasEventKind(published, eventbus.EventUpload) || !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("createPlaylist events = %+v, want EventUpload + EventMusicLibraryChanged", published)
	}

	// Verify Quark's own /api/v1/music/playlists sees the playlist immediately.
	w = testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/music/playlists/Road%20Trip", f.aliceToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/music/playlists/Road Trip status = %d (%s)", w.Code, w.Body.String())
	}
	quarkPL := testkit.DecodeJSON[music.Playlist](t, w)
	if quarkPL.Name != "Road Trip" || len(quarkPL.Tracks) != 2 {
		t.Fatalf("quark playlist = %+v", quarkPL)
	}

	// 2. Amperfy-shaped GET .view XML getPlaylists and getPlaylist.
	w = doSubsonicGET(f.engine, "/rest/getPlaylists.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", nil), "")
	if w.Code != http.StatusOK {
		t.Fatalf("getPlaylists.view status = %d", w.Code)
	}
	var xmlPlaylists struct {
		XMLName   xml.Name `xml:"subsonic-response"`
		Status    string   `xml:"status,attr"`
		Playlists struct {
			Playlist []struct {
				ID        string `xml:"id,attr"`
				Name      string `xml:"name,attr"`
				SongCount int    `xml:"songCount,attr"`
			} `xml:"playlist"`
		} `xml:"playlists"`
	}
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlPlaylists); err != nil {
		t.Fatalf("unmarshal getPlaylists XML: %v (%s)", err, w.Body.String())
	}
	if xmlPlaylists.Status != "ok" || len(xmlPlaylists.Playlists.Playlist) != 2 {
		t.Fatalf("xmlPlaylists = %+v, want Alice Mix + Road Trip", xmlPlaylists)
	}

	w = doSubsonicGET(f.engine, "/rest/getPlaylist.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id": {pl.ID},
	}), "")
	var xmlPlaylist struct {
		XMLName  xml.Name `xml:"subsonic-response"`
		Status   string   `xml:"status,attr"`
		Playlist struct {
			ID    string `xml:"id,attr"`
			Name  string `xml:"name,attr"`
			Entry []struct {
				ID    string `xml:"id,attr"`
				Title string `xml:"title,attr"`
			} `xml:"entry"`
		} `xml:"playlist"`
	}
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlPlaylist); err != nil {
		t.Fatalf("unmarshal getPlaylist XML: %v (%s)", err, w.Body.String())
	}
	if xmlPlaylist.Status != "ok" || len(xmlPlaylist.Playlist.Entry) != 2 || xmlPlaylist.Playlist.Entry[0].ID != aliceSong {
		t.Fatalf("xmlPlaylist = %+v", xmlPlaylist)
	}

	// 3. Amperfy-shaped GET .view XML updatePlaylist: rename, remove index 0, add shared2, ignore comment & public=true.
	w = doSubsonicGET(f.engine, "/rest/updatePlaylist.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"playlistId":        {pl.ID},
		"name":              {"Road Trip Deluxe"},
		"comment":           {"Long highway drive"},
		"public":            {"true"},
		"songIndexToRemove": {"0"},
		"songIdToAdd":       {shared2},
	}), "")
	var xmlOK struct {
		XMLName xml.Name `xml:"subsonic-response"`
		Status  string   `xml:"status,attr"`
	}
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlOK); err != nil || xmlOK.Status != "ok" {
		t.Fatalf("updatePlaylist.view err=%v resp=%+v body=%s", err, xmlOK, w.Body.String())
	}
	published = drainEvents(events)
	if !hasEventKind(published, eventbus.EventMove) || !hasEventKind(published, eventbus.EventUpload) || !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("updatePlaylist events = %+v, want EventMove + EventUpload + EventMusicLibraryChanged", published)
	}

	// Find updated playlist via getPlaylists and verify its new order & privacy.
	w = doSubsonicGET(f.engine, "/rest/getPlaylists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	listed := decodeSlice2JSON(t, w)
	var deluxeID string
	for _, p := range listed.SubsonicResponse.Playlists.Playlist {
		if p.Name == "Road Trip Deluxe" {
			deluxeID = p.ID
			if p.Public {
				t.Fatalf("expected playlist to remain private (public=false)")
			}
		}
	}
	if deluxeID == "" {
		t.Fatalf("Road Trip Deluxe not found in %+v", listed.SubsonicResponse.Playlists)
	}
	w = doSubsonicGET(f.engine, "/rest/getPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id": {deluxeID},
	}), "")
	gotDeluxe := decodeSlice2JSON(t, w)
	if gotDeluxe.SubsonicResponse.Playlist == nil || len(gotDeluxe.SubsonicResponse.Playlist.Entry) != 2 {
		t.Fatalf("getPlaylist(Deluxe) = %+v", gotDeluxe.SubsonicResponse.Playlist)
	}
	if gotDeluxe.SubsonicResponse.Playlist.Entry[0].ID != shared1 || gotDeluxe.SubsonicResponse.Playlist.Entry[1].ID != shared2 {
		t.Fatalf("updated entries = %+v, want [%s, %s]", gotDeluxe.SubsonicResponse.Playlist.Entry, shared1, shared2)
	}

	// 4. Symfonium-shaped POST createPlaylist with playlistId replaces tracks cleanly.
	w = doSubsonicPOST(f.engine, "/rest/createPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"playlistId": {deluxeID},
		"songId":     {aliceSong},
	}), "")
	replaced := decodeSlice2JSON(t, w)
	if replaced.SubsonicResponse.Status != "ok" || replaced.SubsonicResponse.Playlist == nil || len(replaced.SubsonicResponse.Playlist.Entry) != 1 || replaced.SubsonicResponse.Playlist.Entry[0].ID != aliceSong {
		t.Fatalf("createPlaylist(replace) = %+v", replaced.SubsonicResponse)
	}
	_ = drainEvents(events)

	// 5. Validation errors: duplicate name, out-of-range songIndexToRemove, missing params.
	w = doSubsonicPOST(f.engine, "/rest/createPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"name": {"road trip deluxe"},
	}), "")
	dup := decodeSlice2JSON(t, w)
	if dup.SubsonicResponse.Status != "failed" || dup.SubsonicResponse.Error == nil || dup.SubsonicResponse.Error.Code != 0 {
		t.Fatalf("duplicate playlist = %+v, want error 0", dup.SubsonicResponse)
	}

	w = doSubsonicPOST(f.engine, "/rest/updatePlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"playlistId":        {deluxeID},
		"songIndexToRemove": {"9"},
	}), "")
	oob := decodeSlice2JSON(t, w)
	if oob.SubsonicResponse.Status != "failed" || oob.SubsonicResponse.Error == nil || oob.SubsonicResponse.Error.Code != 0 {
		t.Fatalf("oob songIndexToRemove = %+v, want error 0", oob.SubsonicResponse)
	}

	// 6. Amperfy-shaped GET .view XML deletePlaylist.
	w = doSubsonicGET(f.engine, "/rest/deletePlaylist.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id": {deluxeID},
	}), "")
	xmlOK.Status = ""
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlOK); err != nil || xmlOK.Status != "ok" {
		t.Fatalf("deletePlaylist.view err=%v resp=%+v body=%s", err, xmlOK, w.Body.String())
	}
	published = drainEvents(events)
	if !hasEventKind(published, eventbus.EventDelete) || !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("deletePlaylist events = %+v, want EventDelete + EventMusicLibraryChanged", published)
	}
	w = testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/music/playlists/Road%20Trip%20Deluxe", f.aliceToken, nil)
	if w.Code != http.StatusNotFound {
		t.Fatalf("deleted playlist still exists in Quark API: status = %d", w.Code)
	}
}

func TestOpenSubsonicStarUnstarGetStarred2AndSetRating(t *testing.T) {
	f := newSubsonicFixture(t)
	events, unsub := f.eventBus.Subscribe("test")
	defer unsub()

	// Discover Alice's artist IDs via getArtists.
	w := doSubsonicGET(f.engine, "/rest/getArtists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	artistsResp := decodeSlice2JSON(t, w)
	aliceArtistID := artistsResp.SubsonicResponse.Artists.Index[0].Artist[0].ID // The Private Band
	sharedSong := fmt.Sprintf("tr-%d", f.sharedTrack1ID)
	aliceSong := fmt.Sprintf("tr-%d", f.aliceTrackID)
	aliceAlbum := "al-" + f.aliceAlbumKey
	sharedAlbum := "al-" + f.sharedAlbumKey

	// 1. Symfonium-shaped POST formPost JSON star across song, album, and artist.
	w = doSubsonicPOST(f.engine, "/rest/star", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":       {aliceSong, sharedSong},
		"albumId":  {aliceAlbum},
		"artistId": {aliceArtistID},
	}), "")
	if resp := decodeSlice2JSON(t, w); resp.SubsonicResponse.Status != "ok" {
		t.Fatalf("star = %+v", resp.SubsonicResponse)
	}
	if published := drainEvents(events); !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("star events = %+v, want EventMusicLibraryChanged", published)
	}

	// 2. Symfonium-shaped POST formPost JSON setRating on song (5), album (4), artist (3), and shared track (2).
	for _, tc := range []struct {
		id     string
		rating string
	}{
		{aliceSong, "5"},
		{aliceAlbum, "4"},
		{aliceArtistID, "3"},
		{sharedSong, "2"},
	} {
		w := doSubsonicPOST(f.engine, "/rest/setRating", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
			"id":     {tc.id},
			"rating": {tc.rating},
		}), "")
		if resp := decodeSlice2JSON(t, w); resp.SubsonicResponse.Status != "ok" {
			t.Fatalf("setRating(%s=%s) = %+v", tc.id, tc.rating, resp.SubsonicResponse)
		}
		if published := drainEvents(events); !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
			t.Fatalf("setRating(%s) events = %+v, want EventMusicLibraryChanged", tc.id, published)
		}
	}

	// 3. Amperfy-shaped GET .view XML getStarred2.
	w = doSubsonicGET(f.engine, "/rest/getStarred2.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", nil), "")
	if w.Code != http.StatusOK {
		t.Fatalf("getStarred2.view status = %d", w.Code)
	}
	var xmlStarred struct {
		XMLName  xml.Name `xml:"subsonic-response"`
		Status   string   `xml:"status,attr"`
		Starred2 struct {
			Artist []struct {
				ID         string `xml:"id,attr"`
				Starred    string `xml:"starred,attr"`
				UserRating int    `xml:"userRating,attr"`
			} `xml:"artist"`
			Album []struct {
				ID         string `xml:"id,attr"`
				Starred    string `xml:"starred,attr"`
				UserRating int    `xml:"userRating,attr"`
			} `xml:"album"`
			Song []struct {
				ID         string `xml:"id,attr"`
				Starred    string `xml:"starred,attr"`
				UserRating int    `xml:"userRating,attr"`
			} `xml:"song"`
		} `xml:"starred2"`
	}
	if err := xml.Unmarshal(w.Body.Bytes(), &xmlStarred); err != nil {
		t.Fatalf("unmarshal getStarred2 XML: %v (%s)", err, w.Body.String())
	}
	if xmlStarred.Status != "ok" ||
		len(xmlStarred.Starred2.Artist) != 1 || xmlStarred.Starred2.Artist[0].ID != aliceArtistID || xmlStarred.Starred2.Artist[0].UserRating != 3 || xmlStarred.Starred2.Artist[0].Starred == "" ||
		len(xmlStarred.Starred2.Album) != 1 || xmlStarred.Starred2.Album[0].ID != aliceAlbum || xmlStarred.Starred2.Album[0].UserRating != 4 || xmlStarred.Starred2.Album[0].Starred == "" ||
		len(xmlStarred.Starred2.Song) != 2 {
		t.Fatalf("xmlStarred = %+v", xmlStarred)
	}

	// 4. Verify starred + userRating surface across getSong, getAlbum, getArtist, getAlbumList2?type=starred & highest.
	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {aliceSong}}), "")
	songResp := decodeSlice2JSON(t, w)
	if songResp.SubsonicResponse.Song == nil || songResp.SubsonicResponse.Song.Starred == "" || songResp.SubsonicResponse.Song.UserRating != 5 {
		t.Fatalf("getSong decorated = %+v", songResp.SubsonicResponse.Song)
	}

	w = doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"type": {"starred"}}), "")
	starredAlbums := decodeSlice2JSON(t, w)
	if starredAlbums.SubsonicResponse.AlbumList2 == nil || len(starredAlbums.SubsonicResponse.AlbumList2.Album) != 1 || starredAlbums.SubsonicResponse.AlbumList2.Album[0].ID != aliceAlbum {
		t.Fatalf("getAlbumList2(starred) = %+v", starredAlbums.SubsonicResponse.AlbumList2)
	}

	// getAlbumList2?type=highest orders Alice Private (direct album rating 4) ahead of Shared Classics (track rating avg 2).
	w = doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"type": {"highest"}}), "")
	highestAlbums := decodeSlice2JSON(t, w)
	if highestAlbums.SubsonicResponse.AlbumList2 == nil || len(highestAlbums.SubsonicResponse.AlbumList2.Album) != 2 {
		t.Fatalf("getAlbumList2(highest) = %+v", highestAlbums.SubsonicResponse.AlbumList2)
	}
	if highestAlbums.SubsonicResponse.AlbumList2.Album[0].ID != aliceAlbum || highestAlbums.SubsonicResponse.AlbumList2.Album[1].ID != sharedAlbum {
		t.Fatalf("getAlbumList2(highest) order = %+v, want [%s, %s]", highestAlbums.SubsonicResponse.AlbumList2.Album, aliceAlbum, sharedAlbum)
	}

	// 5. Amperfy-shaped GET .view XML setRating=0 clears rating and unstar clears favorites.
	w = doSubsonicGET(f.engine, "/rest/setRating.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id":     {aliceSong},
		"rating": {"0"},
	}), "")
	if w.Code != http.StatusOK {
		t.Fatalf("setRating.view(0) status = %d", w.Code)
	}
	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {aliceSong}}), "")
	if cleared := decodeSlice2JSON(t, w); cleared.SubsonicResponse.Song.UserRating != 0 {
		t.Fatalf("rating not cleared: %+v", cleared.SubsonicResponse.Song)
	}

	_ = drainEvents(events)
	w = doSubsonicGET(f.engine, "/rest/unstar.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id":       {aliceSong, sharedSong},
		"albumId":  {aliceAlbum},
		"artistId": {aliceArtistID},
	}), "")
	if w.Code != http.StatusOK {
		t.Fatalf("unstar.view status = %d", w.Code)
	}
	if published := drainEvents(events); !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("unstar events = %+v, want EventMusicLibraryChanged", published)
	}

	w = doSubsonicPOST(f.engine, "/rest/getStarred2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	emptyStar := decodeSlice2JSON(t, w)
	if emptyStar.SubsonicResponse.Starred2 == nil ||
		len(emptyStar.SubsonicResponse.Starred2.Artist) != 0 ||
		len(emptyStar.SubsonicResponse.Starred2.Album) != 0 ||
		len(emptyStar.SubsonicResponse.Starred2.Song) != 0 {
		t.Fatalf("expected empty starred2 after unstar, got %+v", emptyStar.SubsonicResponse.Starred2)
	}

	// 6. Validation errors on star / unstar / setRating.
	w = doSubsonicPOST(f.engine, "/rest/star", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Error == nil || r.SubsonicResponse.Error.Code != 10 {
		t.Fatalf("star missing params = %+v, want error 10", r.SubsonicResponse)
	}
	w = doSubsonicPOST(f.engine, "/rest/setRating", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":     {aliceSong},
		"rating": {"6"},
	}), "")
	if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Error == nil || r.SubsonicResponse.Error.Code != 0 {
		t.Fatalf("setRating out of range = %+v, want error 0", r.SubsonicResponse)
	}
}

func TestOpenSubsonicScrobblePlayCountsAndLastPlayed(t *testing.T) {
	f := newSubsonicFixture(t)
	events, unsub := f.eventBus.Subscribe("test")
	defer unsub()

	shared1 := fmt.Sprintf("tr-%d", f.sharedTrack1ID)
	shared2 := fmt.Sprintf("tr-%d", f.sharedTrack2ID)

	t1 := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	t2 := time.Date(2026, 12, 21, 14, 30, 0, 0, time.UTC)
	tOlder := time.Date(2026, 12, 19, 8, 0, 0, 0, time.UTC)

	// 1. Symfonium-shaped POST formPost JSON batch scrobble with Unix ms timestamps.
	w := doSubsonicPOST(f.engine, "/rest/scrobble", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":         {shared1, shared2},
		"time":       {fmt.Sprintf("%d", t1.UnixMilli()), fmt.Sprintf("%d", t1.UnixMilli())},
		"submission": {"true"},
	}), "")
	if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Status != "ok" {
		t.Fatalf("batch scrobble = %+v", r.SubsonicResponse)
	}
	if published := drainEvents(events); !hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("scrobble submission=true events = %+v, want EventMusicLibraryChanged", published)
	}

	// 2. Amperfy-shaped GET .view XML scrobble (newer play + older offline scrobble).
	w = doSubsonicGET(f.engine, "/rest/scrobble.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id":         {shared1},
		"time":       {fmt.Sprintf("%d", t2.UnixMilli())},
		"submission": {"true"},
	}), "")
	if w.Code != http.StatusOK {
		t.Fatalf("Amperfy scrobble.view status = %d", w.Code)
	}
	w = doSubsonicGET(f.engine, "/rest/scrobble.view", tokenParams("alice", f.aliceSubPW, "Amperfy", "", url.Values{
		"id":         {shared1},
		"time":       {fmt.Sprintf("%d", tOlder.UnixMilli())},
		"submission": {"true"},
	}), "")
	if w.Code != http.StatusOK {
		t.Fatalf("Amperfy offline scrobble.view status = %d", w.Code)
	}
	_ = drainEvents(events)

	// 3. submission=false updates NowPlaying without incrementing play count or publishing EventMusicLibraryChanged.
	w = doSubsonicPOST(f.engine, "/rest/scrobble", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id":         {shared1},
		"submission": {"false"},
	}), "")
	if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Status != "ok" {
		t.Fatalf("scrobble now playing = %+v", r.SubsonicResponse)
	}
	if published := drainEvents(events); hasEventKind(published, eventbus.EventMusicLibraryChanged) {
		t.Fatalf("submission=false should not publish EventMusicLibraryChanged, got %+v", published)
	}

	// 4. Verify OpenSubsonic getSong reports playCount=3 and played=t2 (not regressed by tOlder).
	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id": {shared1},
	}), "")
	song := decodeSlice2JSON(t, w).SubsonicResponse.Song
	if song == nil || song.PlayCount != 3 || song.Played != t2.Format(time.RFC3339) {
		t.Fatalf("getSong after scrobbles = %+v, want playCount=3 played=%s", song, t2.Format(time.RFC3339))
	}

	// 5. Verify Quark's own /api/v1/music/history reflects the exact playCount and lastPlayedAt.
	w = testkit.DoBearer(f.engine, http.MethodGet, "/api/v1/music/history?sort=most", f.aliceToken, nil)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/music/history status = %d (%s)", w.Code, w.Body.String())
	}
	hist := testkit.DecodeJSON[music.HistoryResponse](t, w)
	if len(hist.Tracks) != 2 || hist.Tracks[0].PlayCount != 3 || !hist.Tracks[0].LastPlayedAt.Equal(t2) {
		t.Fatalf("quark history = %+v, want top entry playCount=3 lastPlayedAt=%s", hist.Tracks, t2)
	}
}

func TestOpenSubsonicSlice2PerAccountIsolation(t *testing.T) {
	f := newSubsonicFixture(t)
	ctx := context.Background()

	aliceSong := fmt.Sprintf("tr-%d", f.aliceTrackID)
	shared1 := fmt.Sprintf("tr-%d", f.sharedTrack1ID)
	bobSong := fmt.Sprintf("tr-%d", f.bobTrackID)
	aliceAlbum := "al-" + f.aliceAlbumKey
	sharedAlbum := "al-" + f.sharedAlbumKey

	// Discover Alice's private artist ID and Shared artist ID.
	w := doSubsonicGET(f.engine, "/rest/getArtists", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	artistsResp := decodeSlice2JSON(t, w)
	aliceArtistID := artistsResp.SubsonicResponse.Artists.Index[0].Artist[0].ID
	sharedArtistID := artistsResp.SubsonicResponse.Artists.Index[1].Artist[0].ID

	// Alice creates a playlist, stars/rates private + shared items, and scrobbles shared1.
	w = doSubsonicPOST(f.engine, "/rest/createPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"name":   {"Alice Secret Mix"},
		"songId": {aliceSong, shared1},
	}), "")
	alicePlID := decodeSlice2JSON(t, w).SubsonicResponse.Playlist.ID

	for _, call := range []struct {
		method string
		params url.Values
	}{
		{"star", url.Values{"id": {aliceSong, shared1}, "albumId": {aliceAlbum, sharedAlbum}, "artistId": {aliceArtistID, sharedArtistID}}},
		{"setRating", url.Values{"id": {aliceSong}, "rating": {"5"}}},
		{"setRating", url.Values{"id": {shared1}, "rating": {"5"}}},
		{"setRating", url.Values{"id": {sharedAlbum}, "rating": {"4"}}},
		{"scrobble", url.Values{"id": {shared1}, "submission": {"true"}}},
	} {
		w := doSubsonicPOST(f.engine, "/rest/"+call.method, tokenParams("alice", f.aliceSubPW, "Symfonium", "json", call.params), "")
		if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Status != "ok" {
			t.Fatalf("alice %s failed: %+v", call.method, r.SubsonicResponse)
		}
	}

	// --- 1. Playlist isolation: Bob cannot see, modify, replace, or delete Alice's playlist ---
	w = doSubsonicGET(f.engine, "/rest/getPlaylists", tokenParams("bob", f.bobSubPW, "Amperfy", "json", nil), "")
	bobPlaylists := decodeSlice2JSON(t, w)
	if len(bobPlaylists.SubsonicResponse.Playlists.Playlist) != 0 {
		t.Fatalf("Bob saw playlists: %+v, want none", bobPlaylists.SubsonicResponse.Playlists.Playlist)
	}

	for _, tc := range []struct {
		method string
		params url.Values
	}{
		{"getPlaylist", url.Values{"id": {alicePlID}}},
		{"updatePlaylist", url.Values{"playlistId": {alicePlID}, "name": {"Hijacked"}}},
		{"updatePlaylist", url.Values{"playlistId": {alicePlID}, "songIndexToRemove": {"0"}}},
		{"updatePlaylist", url.Values{"playlistId": {alicePlID}, "songIdToAdd": {bobSong}}},
		{"createPlaylist", url.Values{"playlistId": {alicePlID}, "songId": {bobSong}}},
		{"deletePlaylist", url.Values{"id": {alicePlID}}},
		{"createPlaylist", url.Values{"name": {"Bob Sneaky"}, "songId": {aliceSong}}},
	} {
		w := doSubsonicPOST(f.engine, "/rest/"+tc.method, tokenParams("bob", f.bobSubPW, "Amperfy", "json", tc.params), "")
		r := decodeSlice2JSON(t, w)
		if r.SubsonicResponse.Status != "failed" || r.SubsonicResponse.Error == nil || r.SubsonicResponse.Error.Code != 70 {
			t.Errorf("Bob %s(%v) = %+v, want error 70", tc.method, tc.params, r.SubsonicResponse)
		}
	}

	// Bob creating and deleting a playlist with the exact same name stays isolated to Bob's folder.
	w = doSubsonicPOST(f.engine, "/rest/createPlaylist", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{
		"name":   {"Alice Secret Mix"},
		"songId": {bobSong},
	}), "")
	bobSameName := decodeSlice2JSON(t, w)
	if bobSameName.SubsonicResponse.Status != "ok" || bobSameName.SubsonicResponse.Playlist == nil {
		t.Fatalf("Bob same-name createPlaylist = %+v", bobSameName.SubsonicResponse)
	}
	w = doSubsonicPOST(f.engine, "/rest/deletePlaylist", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{
		"id": {bobSameName.SubsonicResponse.Playlist.ID},
	}), "")
	if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Status != "ok" {
		t.Fatalf("Bob delete own same-name playlist = %+v", r.SubsonicResponse)
	}
	// Alice's playlist is completely intact!
	w = doSubsonicGET(f.engine, "/rest/getPlaylist", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{
		"id": {alicePlID},
	}), "")
	alicePL := decodeSlice2JSON(t, w).SubsonicResponse.Playlist
	if alicePL == nil || alicePL.Name != "Alice Secret Mix" || len(alicePL.Entry) != 2 {
		t.Fatalf("Alice's playlist was altered by Bob: %+v", alicePL)
	}

	// --- 2. Favorites, ratings, and play-count isolation ---
	w = doSubsonicGET(f.engine, "/rest/getStarred2", tokenParams("bob", f.bobSubPW, "Amperfy", "json", nil), "")
	bobStarred := decodeSlice2JSON(t, w).SubsonicResponse.Starred2
	if bobStarred == nil || len(bobStarred.Artist) != 0 || len(bobStarred.Album) != 0 || len(bobStarred.Song) != 0 {
		t.Fatalf("Bob saw Alice's starred2 items: %+v", bobStarred)
	}

	for _, listType := range []string{"starred", "highest", "recent", "frequent"} {
		w := doSubsonicGET(f.engine, "/rest/getAlbumList2", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"type": {listType}}), "")
		al := decodeSlice2JSON(t, w).SubsonicResponse.AlbumList2
		if al == nil || len(al.Album) != 0 {
			t.Fatalf("Bob getAlbumList2(type=%s) leaked Alice's state: %+v", listType, al)
		}
	}

	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("bob", f.bobSubPW, "Amperfy", "json", url.Values{"id": {shared1}}), "")
	bobSharedSong := decodeSlice2JSON(t, w).SubsonicResponse.Song
	if bobSharedSong == nil || bobSharedSong.Starred != "" || bobSharedSong.UserRating != 0 || bobSharedSong.PlayCount != 0 || bobSharedSong.Played != "" {
		t.Fatalf("Bob getSong(shared1) leaked Alice's state: %+v", bobSharedSong)
	}

	// Bob cannot star, unstar, rate, or scrobble Alice's private items (all return error 70).
	for _, tc := range []struct {
		method string
		params url.Values
	}{
		{"star", url.Values{"id": {aliceSong}}},
		{"star", url.Values{"albumId": {aliceAlbum}}},
		{"star", url.Values{"artistId": {aliceArtistID}}},
		{"unstar", url.Values{"id": {aliceSong}}},
		{"unstar", url.Values{"albumId": {aliceAlbum}}},
		{"unstar", url.Values{"artistId": {aliceArtistID}}},
		{"setRating", url.Values{"id": {aliceSong}, "rating": {"1"}}},
		{"setRating", url.Values{"id": {aliceAlbum}, "rating": {"1"}}},
		{"setRating", url.Values{"id": {aliceArtistID}, "rating": {"1"}}},
		{"scrobble", url.Values{"id": {aliceSong}, "submission": {"true"}}},
	} {
		w := doSubsonicPOST(f.engine, "/rest/"+tc.method, tokenParams("bob", f.bobSubPW, "Amperfy", "json", tc.params), "")
		r := decodeSlice2JSON(t, w)
		if r.SubsonicResponse.Status != "failed" || r.SubsonicResponse.Error == nil || r.SubsonicResponse.Error.Code != 70 {
			t.Errorf("Bob %s(%v) = %+v, want error 70", tc.method, tc.params, r.SubsonicResponse)
		}
	}

	// Bob starring, rating, then unstarring/clearing the shared track does not touch Alice's favorite or rating.
	for _, call := range []struct {
		method string
		params url.Values
	}{
		{"star", url.Values{"id": {shared1}}},
		{"setRating", url.Values{"id": {shared1}, "rating": {"2"}}},
		{"unstar", url.Values{"id": {shared1}}},
		{"setRating", url.Values{"id": {shared1}, "rating": {"0"}}},
	} {
		w := doSubsonicPOST(f.engine, "/rest/"+call.method, tokenParams("bob", f.bobSubPW, "Amperfy", "json", call.params), "")
		if r := decodeSlice2JSON(t, w); r.SubsonicResponse.Status != "ok" {
			t.Fatalf("bob %s(shared1) = %+v", call.method, r.SubsonicResponse)
		}
	}
	w = doSubsonicGET(f.engine, "/rest/getSong", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", url.Values{"id": {shared1}}), "")
	aliceSharedAfter := decodeSlice2JSON(t, w).SubsonicResponse.Song
	if aliceSharedAfter == nil || aliceSharedAfter.Starred == "" || aliceSharedAfter.UserRating != 5 || aliceSharedAfter.PlayCount != 1 {
		t.Fatalf("Alice's state on shared1 was mutated by Bob: %+v", aliceSharedAfter)
	}

	// --- 3. Revoking read access hides previously starred shared items from getStarred2 ---
	if _, err := f.database.Queries.DeleteUserPathAccess(ctx, db.DeleteUserPathAccessParams{
		UserID:       sql.NullInt64{Int64: f.alice.ID, Valid: true},
		DeviceSerial: "",
		RelPath:      "shared",
	}); err != nil {
		t.Fatalf("revoke alice shared grant: %v", err)
	}
	w = doSubsonicGET(f.engine, "/rest/getStarred2", tokenParams("alice", f.aliceSubPW, "Symfonium", "json", nil), "")
	afterRevoke := decodeSlice2JSON(t, w).SubsonicResponse.Starred2
	if afterRevoke == nil || len(afterRevoke.Song) != 1 || afterRevoke.Song[0].ID != aliceSong ||
		len(afterRevoke.Album) != 1 || afterRevoke.Album[0].ID != aliceAlbum ||
		len(afterRevoke.Artist) != 1 || afterRevoke.Artist[0].ID != aliceArtistID {
		t.Fatalf("getStarred2 after revoking shared access = %+v, want only Alice's private items", afterRevoke)
	}
}
