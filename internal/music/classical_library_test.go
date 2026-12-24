package music_test

// cspell:ignore Karajan Kleiber Bernstein Berliner Philharmoniker Wiener
// cspell:ignore Zauberflöte Argerich Mutter Symphonie COMPOSERSORT MOVEMENTNAME
// cspell:ignore MOVEMENTNUMBER MOVEMENTTOTAL MUSICBRAINZ WORKID ALBUMARTIST
// cspell:ignore moto MBID Frédéric Trauermarsch rescanning Böhm

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
)

func indexFLAC(ctx context.Context, t *testing.T, h musicHarness, relPath string, comments ...string) {
	t.Helper()
	write(t, h.files, relPath, flacFile(180, nil, comments...))
	res, err := music.IndexTrack(music.IndexTrackParams{
		Ctx: ctx, DB: h.database.Db, FS: h.files, Serial: "", RelPath: relPath,
	})
	if err != nil {
		t.Fatalf("IndexTrack(%q): %v", relPath, err)
	}
	if !res.Indexed {
		t.Fatalf("IndexTrack(%q) was not indexed", relPath)
	}
}

func doJSON[T any](t *testing.T, h musicHarness, path string, wantCode int) T {
	t.Helper()
	req := httptest.NewRequest(http.MethodGet, path, nil)
	rec := httptest.NewRecorder()
	h.engine.ServeHTTP(rec, req)
	if rec.Code != wantCode {
		t.Fatalf("GET %s = %d (%s), want %d", path, rec.Code, rec.Body.String(), wantCode)
	}
	var out T
	if wantCode == http.StatusOK {
		if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
			t.Fatalf("decode GET %s: %v\nbody=%s", path, err, rec.Body.String())
		}
	}
	return out
}

func TestClassicalEndToEnd_IndexingGroupingBrowseSearchAndAccess(t *testing.T) {
	h := newMusicHarness(t)
	ctx := context.Background()
	const mbSym5 = "12345678-1234-4123-8123-1234567890ab"

	// Non-classical baseline: hasClassical must be false before classical files arrive.
	h.as(h.admin)
	st0 := doJSON[music.StatusResult](t, h, "/api/v0/music/status", http.StatusOK)
	if st0.HasClassical {
		t.Fatalf("status.hasClassical = true on pop-only library, want false")
	}

	// Recording 1 (shared): Beethoven Symphony No. 5, Karajan 1963 (2 movements).
	indexFLAC(ctx, t, h, "shared/beethoven-karajan/01.flac",
		"TITLE=I. Allegro con brio", "ARTIST=Berliner Philharmoniker",
		"ALBUMARTIST=Herbert von Karajan", "ALBUM=Beethoven: Symphonies 5 & 7",
		"DATE=1963", "TRACKNUMBER=1", "DISCNUMBER=1",
		"COMPOSER=Ludwig van Beethoven", "COMPOSERSORT=Beethoven, Ludwig van",
		"WORK=Symphony No. 5 in C minor, Op. 67",
		"MOVEMENTNAME=I. Allegro con brio", "MOVEMENTNUMBER=1", "MOVEMENTTOTAL=4",
		"CONDUCTOR=Herbert von Karajan", "ENSEMBLE=Berliner Philharmoniker",
		"MUSICBRAINZ_WORKID="+mbSym5,
	)
	indexFLAC(ctx, t, h, "shared/beethoven-karajan/02.flac",
		"TITLE=II. Andante con moto", "ARTIST=Berliner Philharmoniker",
		"ALBUMARTIST=Herbert von Karajan", "ALBUM=Beethoven: Symphonies 5 & 7",
		"DATE=1963", "TRACKNUMBER=2", "DISCNUMBER=1",
		"COMPOSER=Ludwig van Beethoven", "COMPOSERSORT=Beethoven, Ludwig van",
		"WORK=Symphony No. 5 in C minor, Op. 67",
		"MOVEMENTNAME=II. Andante con moto", "MOVEMENTNUMBER=2", "MOVEMENTTOTAL=4",
		"CONDUCTOR=Herbert von Karajan", "ENSEMBLE=Berliner Philharmoniker",
		"MUSICBRAINZ_WORKID="+mbSym5,
	)

	// Recording 2 (shared): Same work in German spelling matched via MBID, Kleiber 1975.
	indexFLAC(ctx, t, h, "shared/beethoven-kleiber/01.flac",
		"TITLE=I. Allegro con brio", "ARTIST=Wiener Philharmoniker",
		"ALBUMARTIST=Carlos Kleiber", "ALBUM=Symphonie Nr. 5",
		"DATE=1975", "TRACKNUMBER=1", "DISCNUMBER=1",
		"COMPOSER=Ludwig van Beethoven",
		"WORK=Symphonie Nr. 5 c-Moll, op. 67",
		"MOVEMENTNAME=I. Allegro con brio", "MOVEMENTNUMBER=1", "MOVEMENTTOTAL=4",
		"CONDUCTOR=Carlos Kleiber", "ENSEMBLE=Wiener Philharmoniker",
		"MUSICBRAINZ_WORKID="+mbSym5,
	)

	// Composer-only track with NO WORK tag (shared): must appear under composer without empty page.
	indexFLAC(ctx, t, h, "shared/chopins/01.flac",
		"TITLE=Nocturne in E-flat major, Op. 9 No. 2", "ARTIST=Martha Argerich",
		"ALBUMARTIST=Martha Argerich", "ALBUM=Chopin Nocturnes",
		"DATE=1980", "TRACKNUMBER=1",
		"COMPOSER=Frédéric Chopin", "COMPOSERSORT=Chopin, Frédéric",
		"SOLOIST=Martha Argerich (piano)",
	)

	// Multi-role person (shared): Leonard Bernstein as composer AND conductor.
	indexFLAC(ctx, t, h, "shared/bernstein/ws.flac",
		"TITLE=Prologue", "ARTIST=New York Philharmonic",
		"ALBUMARTIST=Leonard Bernstein", "ALBUM=West Side Story",
		"DATE=1961", "TRACKNUMBER=1",
		"COMPOSER=Leonard Bernstein", "COMPOSERSORT=Bernstein, Leonard",
		"WORK=West Side Story: Symphonic Dances",
		"CONDUCTOR=Leonard Bernstein", "ENSEMBLE=New York Philharmonic",
	)

	// Grouping fallback (shared): 2 tracks with COMPOSER + shared GROUPING, no WORK tag.
	indexFLAC(ctx, t, h, "shared/grouping/01.flac",
		"TITLE=Prelude", "ARTIST=Soloist", "ALBUMARTIST=Soloist", "ALBUM=Bach Cello Suites",
		"TRACKNUMBER=1", "COMPOSER=Johann Sebastian Bach", "COMPOSERSORT=Bach, Johann Sebastian",
		"GROUPING=Cello Suite No. 1, BWV 1007",
	)
	indexFLAC(ctx, t, h, "shared/grouping/02.flac",
		"TITLE=Allemande", "ARTIST=Soloist", "ALBUMARTIST=Soloist", "ALBUM=Bach Cello Suites",
		"TRACKNUMBER=2", "COMPOSER=Johann Sebastian Bach", "COMPOSERSORT=Bach, Johann Sebastian",
		"GROUPING=Cello Suite No. 1, BWV 1007",
	)

	// Private-only composer and work: member must NEVER see them.
	indexFLAC(ctx, t, h, "private/mahler/01.flac",
		"TITLE=Trauermarsch", "ARTIST=New York Philharmonic",
		"ALBUMARTIST=Leonard Bernstein", "ALBUM=Mahler 5",
		"DATE=1963", "TRACKNUMBER=1",
		"COMPOSER=Gustav Mahler", "COMPOSERSORT=Mahler, Gustav",
		"WORK=Symphony No. 5 in C-sharp minor",
		"CONDUCTOR=Leonard Bernstein",
	)

	// Idempotency: rescanning the device must leave counts identical.
	if _, err := music.BackfillDevice(music.BackfillDeviceParams{
		Ctx: ctx, DB: h.database.Db, FS: h.files, Serial: "",
	}); err != nil {
		t.Fatalf("BackfillDevice: %v", err)
	}

	// Admin status reports hasClassical=true.
	stAdmin := doJSON[music.StatusResult](t, h, "/api/v0/music/status", http.StatusOK)
	if !stAdmin.HasClassical {
		t.Fatalf("admin status.hasClassical = false, want true")
	}

	// Admin composers sorted by COMPOSERSORT: Bach, Beethoven, Bernstein, Chopin, Mahler.
	compAdmin := doJSON[music.ComposersResponse](t, h, "/api/v0/music/composers", http.StatusOK)
	wantOrder := []string{"Johann Sebastian Bach", "Ludwig van Beethoven", "Leonard Bernstein", "Frédéric Chopin", "Gustav Mahler"}
	if len(compAdmin.Composers) != len(wantOrder) {
		t.Fatalf("admin composers = %+v, want %d", compAdmin.Composers, len(wantOrder))
	}
	for i, want := range wantOrder {
		if compAdmin.Composers[i].Name != want {
			t.Errorf("composer[%d] = %q, want %q", i, compAdmin.Composers[i].Name, want)
		}
	}
	// Beethoven: 1 work (MBID unified), 2 recordings, 3 tracks.
	beet := compAdmin.Composers[1]
	if beet.WorkCount != 1 || beet.RecordingCount != 2 || beet.TrackCount != 3 {
		t.Errorf("Beethoven counts = %+v, want 1 work / 2 recordings / 3 tracks", beet)
	}
	// Chopin: 0 works, 1 track (still listed!).
	chopin := compAdmin.Composers[3]
	if chopin.WorkCount != 0 || chopin.TrackCount != 1 {
		t.Errorf("Chopin counts = %+v, want 0 works / 1 track", chopin)
	}
	// Bach: promoted via shared GROUPING to 1 work, 1 recording, 2 tracks.
	bach := compAdmin.Composers[0]
	if bach.WorkCount != 1 || bach.RecordingCount != 1 || bach.TrackCount != 2 {
		t.Errorf("Bach grouping-promoted counts = %+v, want 1 work / 1 recording / 2 tracks", bach)
	}

	// GET /music/works/mb:<uuid> returns 2 recordings ordered 1963 then 1975.
	workDetail := doJSON[music.WorkDetail](t, h, "/api/v0/music/works/"+url.PathEscape("mb:"+mbSym5), http.StatusOK)
	if len(workDetail.Recordings) != 2 {
		t.Fatalf("Symphony 5 recordings = %d, want 2", len(workDetail.Recordings))
	}
	if workDetail.Recordings[0].Year != 1963 || len(workDetail.Recordings[0].Movements) != 2 {
		t.Errorf("recording[0] = %+v, want 1963 with 2 movements", workDetail.Recordings[0])
	}
	if workDetail.Recordings[1].Year != 1975 || len(workDetail.Recordings[1].Movements) != 1 {
		t.Errorf("recording[1] = %+v, want 1975 with 1 movement", workDetail.Recordings[1])
	}

	// Multi-role person: Leonard Bernstein is composer, conductor, and albumArtist.
	person := doJSON[music.PersonDetail](t, h, "/api/v0/music/people/"+url.PathEscape("Leonard Bernstein"), http.StatusOK)
	if len(person.WorksComposed) != 1 || len(person.RecordingsPerformed) != 2 {
		t.Errorf("admin Bernstein detail = %+v", person)
	}

	// Full-text search supports classical fields and column filters.
	sr := doJSON[music.SearchResponse](t, h, "/api/v0/music/search?q="+url.QueryEscape("composer:beethoven"), http.StatusOK)
	if len(sr.Results) != 3 {
		t.Errorf("search composer:beethoven = %d hits, want 3", len(sr.Results))
	}
	srCat := doJSON[music.SearchResponse](t, h, "/api/v0/music/search?q="+url.QueryEscape("catalog:1007"), http.StatusOK)
	if len(srCat.Results) != 2 {
		t.Errorf("search catalog:1007 = %d hits, want 2", len(srCat.Results))
	}

	// Member access isolation: Mahler is in private/ and MUST NOT leak anywhere!
	h.as(h.member)
	stMember := doJSON[music.StatusResult](t, h, "/api/v0/music/status", http.StatusOK)
	if !stMember.HasClassical {
		t.Fatalf("member status.hasClassical = false, want true")
	}
	compMember := doJSON[music.ComposersResponse](t, h, "/api/v0/music/composers", http.StatusOK)
	for _, c := range compMember.Composers {
		if c.Name == "Gustav Mahler" {
			t.Fatalf("member composers leaked private composer Gustav Mahler")
		}
	}
	if len(compMember.Composers) != 4 {
		t.Fatalf("member composers = %d, want 4", len(compMember.Composers))
	}
	worksAdmin := doJSON[music.WorksResponse](t, h, "/api/v0/music/works", http.StatusOK)
	if len(worksAdmin.Works) != 3 {
		t.Fatalf("member works = %d, want 3 (no private Mahler work)", len(worksAdmin.Works))
	}
	// Member requesting admin-only Mahler work gets 404.
	h.as(h.admin)
	mahlerWorks := doJSON[music.WorksResponse](t, h, "/api/v0/music/works?composer="+url.QueryEscape("Gustav Mahler"), http.StatusOK)
	if len(mahlerWorks.Works) != 1 {
		t.Fatalf("admin Mahler works = %d, want 1", len(mahlerWorks.Works))
	}
	mahlerKey := mahlerWorks.Works[0].WorkKey
	h.as(h.member)
	doJSON[struct{}](t, h, "/api/v0/music/works/"+url.PathEscape(mahlerKey), http.StatusNotFound)

	// Member viewing Leonard Bernstein sees only shared recordings (no private Mahler 5).
	memberBernstein := doJSON[music.PersonDetail](t, h, "/api/v0/music/people/"+url.PathEscape("Leonard Bernstein"), http.StatusOK)
	if len(memberBernstein.RecordingsPerformed) != 1 {
		t.Fatalf("member Bernstein recordingsPerformed = %d, want 1 (private Mahler hidden)", len(memberBernstein.RecordingsPerformed))
	}

	// MovePath recomputes recording_key without disk reads, keeping CD1/CD2 together.
	h.as(h.admin)
	indexFLAC(ctx, t, h, "shared/opera/CD1/01.flac",
		"TITLE=Act I", "ALBUMARTIST=Karl Böhm", "ALBUM=Die Zauberflöte",
		"DISCNUMBER=1", "TRACKNUMBER=1",
		"COMPOSER=Wolfgang Amadeus Mozart", "WORK=Die Zauberflöte, K. 620",
	)
	indexFLAC(ctx, t, h, "shared/opera/CD2/01.flac",
		"TITLE=Act II", "ALBUMARTIST=Karl Böhm", "ALBUM=Die Zauberflöte",
		"DISCNUMBER=2", "TRACKNUMBER=1",
		"COMPOSER=Wolfgang Amadeus Mozart", "WORK=Die Zauberflöte, K. 620",
	)
	if _, err := music.MovePath(music.MovePathParams{
		Ctx: ctx, DB: h.database.Db, Serial: "", OldPath: "shared/opera", NewPath: "shared/opera-moved",
	}); err != nil {
		t.Fatalf("MovePath: %v", err)
	}
	mozartWorks := doJSON[music.WorksResponse](t, h, "/api/v0/music/works?composer="+url.QueryEscape("Wolfgang Amadeus Mozart"), http.StatusOK)
	if len(mozartWorks.Works) != 1 || mozartWorks.Works[0].RecordingCount != 1 || mozartWorks.Works[0].TrackCount != 2 {
		t.Fatalf("after MovePath Mozart opera = %+v, want 1 recording across CD1/CD2", mozartWorks.Works)
	}

	// DeletePath cascades cleanly to music_track_credits.
	if err := music.DeletePath(music.DeletePathParams{
		Ctx: ctx, DB: h.database.Db, Serial: "", RelPath: "shared/opera-moved",
	}); err != nil {
		t.Fatalf("DeletePath: %v", err)
	}
	afterDel := doJSON[music.WorksResponse](t, h, "/api/v0/music/works?composer="+url.QueryEscape("Wolfgang Amadeus Mozart"), http.StatusOK)
	if len(afterDel.Works) != 0 {
		t.Fatalf("after DeletePath Mozart works = %+v, want empty", afterDel.Works)
	}
}
