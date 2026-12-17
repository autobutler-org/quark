package music_test

import (
	"bytes"
	"context"
	"errors"
	"io"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func TestRelativeAndResolvePlaylistPath(t *testing.T) {
	dir := "users/alice/Playlists"
	cases := []struct {
		target  string
		wantRel string
	}{
		{"users/alice/Music/Album/01 Song.flac", "../Music/Album/01 Song.flac"},
		{"shared/mixed/1.flac", "../../../shared/mixed/1.flac"},
		{"users/alice/Playlists/local.mp3", "local.mp3"},
		{"users/alice/Playlists/sub/nested.mp3", "sub/nested.mp3"},
	}
	for _, tc := range cases {
		gotRel := music.RelativePlaylistPath(dir, tc.target)
		if gotRel != tc.wantRel {
			t.Errorf("RelativePlaylistPath(%q, %q) = %q, want %q", dir, tc.target, gotRel, tc.wantRel)
		}
		resolved, ok := music.ResolvePlaylistPath(dir, gotRel)
		if !ok || resolved != tc.target {
			t.Errorf("ResolvePlaylistPath(%q, %q) = (%q, %v), want (%q, true)", dir, gotRel, resolved, ok, tc.target)
		}
	}

	// Windows backslashes normalize to POSIX slashes.
	if got, ok := music.ResolvePlaylistPath(dir, `..\Music\01.mp3`); !ok || got != "users/alice/Music/01.mp3" {
		t.Errorf("backslash resolve = (%q, %v), want (users/alice/Music/01.mp3, true)", got, ok)
	}

	// Escapes above files root, absolute paths, drive letters, and URLs are rejected.
	for _, bad := range []string{
		"",
		"   ",
		"../../../../etc/passwd",
		"/etc/passwd",
		`C:\Music\song.mp3`,
		"https://example.com/stream.mp3",
		"file:///etc/passwd",
		"../../..",
	} {
		if got, ok := music.ResolvePlaylistPath(dir, bad); ok {
			t.Errorf("ResolvePlaylistPath(%q, %q) = (%q, true), want false", dir, bad, got)
		}
	}
}

func TestParseAndFormatM3U8RoundTrip(t *testing.T) {
	dir := "users/alice/Playlists"
	raw := "\xef\xbb\xbf#EXTM3U\r\n" +
		"# A user comment\r\n" +
		"#EXTINF:245.4,Nina Simone - Feeling Good\r\n" +
		"../../../shared/mixed/1.flac\r\n" +
		"\r\n" +
		"#EXTINF:180 tvg-id=\"x\",Local Track\r\n" +
		"../Music/Track Two.mp3\r\n" +
		"#EXTINF:-1,USB Track\r\n" +
		"#EXT-QUARK-SERIAL:USB-42\r\n" +
		"Albums/usb.flac\r\n" +
		"#EXTINF:90,Unresolvable\r\n" +
		"../../../../outside.mp3\r\n"

	entries, err := music.ParseM3U8(strings.NewReader(raw), dir)
	if err != nil {
		t.Fatalf("ParseM3U8: %v", err)
	}
	want := []music.M3U8Entry{
		{
			RawPath:     "../../../shared/mixed/1.flac",
			RelPath:     "shared/mixed/1.flac",
			Title:       "Nina Simone - Feeling Good",
			DurationSec: 245,
		},
		{
			RawPath:     "../Music/Track Two.mp3",
			RelPath:     "users/alice/Music/Track Two.mp3",
			Title:       "Local Track",
			DurationSec: 180,
		},
		{
			RawPath:     "Albums/usb.flac",
			Serial:      "USB-42",
			RelPath:     "Albums/usb.flac",
			Title:       "USB Track",
			DurationSec: -1,
		},
		{
			RawPath:     "../../../../outside.mp3",
			RelPath:     "",
			Title:       "Unresolvable",
			DurationSec: 90,
		},
	}
	if !reflect.DeepEqual(entries, want) {
		t.Fatalf("ParseM3U8 =\n%+v\nwant:\n%+v", entries, want)
	}

	var buf bytes.Buffer
	if err := music.FormatM3U8(&buf, dir, entries); err != nil {
		t.Fatalf("FormatM3U8: %v", err)
	}
	parsedAgain, err := music.ParseM3U8(bytes.NewReader(buf.Bytes()), dir)
	if err != nil {
		t.Fatalf("parse formatted M3U8 again: %v", err)
	}
	if !reflect.DeepEqual(parsedAgain, want) {
		t.Fatalf("round-trip =\n%+v\nwant:\n%+v", parsedAgain, want)
	}
	formatted := buf.String()
	if !strings.HasPrefix(formatted, "#EXTM3U\n") {
		t.Errorf("formatted missing #EXTM3U header:\n%s", formatted)
	}
	if !strings.Contains(formatted, "\n../../../shared/mixed/1.flac\n") {
		t.Errorf("formatted missing relative path:\n%s", formatted)
	}
}

func TestParseM3U8Limits(t *testing.T) {
	// Long comment lines exceed MaxPlaylistBytes without hitting MaxPlaylistEntries.
	longLine := "# " + strings.Repeat("x", 1024) + "\n"
	oversized := strings.Repeat(longLine, music.MaxPlaylistBytes/len(longLine)+2)
	if _, err := music.ParseM3U8(strings.NewReader(oversized), "users/a/Playlists"); !errors.Is(err, music.ErrPlaylistTooLarge) {
		t.Errorf("oversized err = %v, want ErrPlaylistTooLarge", err)
	}

	tooMany := strings.Repeat("a\n", music.MaxPlaylistEntries+1)
	if _, err := music.ParseM3U8(strings.NewReader(tooMany), "users/a/Playlists"); !errors.Is(err, music.ErrTooManyPlaylistEntries) {
		t.Errorf("too many entries err = %v, want ErrTooManyPlaylistEntries", err)
	}
}

func TestValidatePlaylistNameAndIsPlaylistPath(t *testing.T) {
	for _, valid := range []string{"Road Trip", "  Chill Mix  ", "90s Rock & Roll", "Café"} {
		if _, err := music.ValidatePlaylistName(valid); err != nil {
			t.Errorf("ValidatePlaylistName(%q) = %v, want nil", valid, err)
		}
	}
	for _, invalid := range []string{
		"",
		"   ",
		".",
		"..",
		".hidden",
		"a/b",
		`a\b`,
		"bad\x00name",
		"line\nbreak",
		strings.Repeat("a", music.MaxPlaylistNameRunes+1),
	} {
		if _, err := music.ValidatePlaylistName(invalid); !errors.Is(err, music.ErrInvalidPlaylistName) {
			t.Errorf("ValidatePlaylistName(%q) = %v, want ErrInvalidPlaylistName", invalid, err)
		}
	}

	if !music.IsPlaylistPath("users/alice/Playlists/Road Trip.m3u8") {
		t.Error("IsPlaylistPath returned false for valid playlist path")
	}
	for _, nonPlaylist := range []string{
		"users/alice/Playlists/.hidden.m3u8",
		"users/alice/Playlists/sub/nested.m3u8",
		"users/alice/Music/mix.m3u8",
		"shared/mix.m3u8",
		"users/alice/Playlists/song.mp3",
	} {
		if music.IsPlaylistPath(nonPlaylist) {
			t.Errorf("IsPlaylistPath(%q) = true, want false", nonPlaylist)
		}
	}
}

func TestPlaylistsDomain_VFS(t *testing.T) {
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	for _, p := range []string{"shared/a.flac", "shared/b.flac", "shared/c.flac"} {
		if err := store.Files.Write(ctx, p, strings.NewReader("audio"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	adminRes, err := accessutil.Load(accessutil.LoadParams{Ctx: ctx, Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	adminAccess := adminRes.Access

	// Empty list before any playlist is created.
	list, err := music.ListPlaylists(music.ListPlaylistsParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice",
	})
	if err != nil || len(list) != 0 {
		t.Fatalf("empty ListPlaylists = (%+v, %v)", list, err)
	}

	// Create playlist for alice.
	created, err := music.CreatePlaylist(music.CreatePlaylistParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice",
		Name: "Chill",
		Tracks: []music.PlaylistTrackRef{
			{RelPath: "shared/a.flac"},
			{RelPath: "shared/b.flac"},
		},
	})
	if err != nil {
		t.Fatalf("CreatePlaylist: %v", err)
	}
	if created.Name != "Chill" || created.TrackCount != 2 || created.MissingCount != 0 {
		t.Fatalf("created = %+v", created)
	}

	// Verify M3U8 written on disk uses relative paths valid in external players.
	f, err := store.Files.Open(ctx, "users/alice/Playlists/Chill.m3u8")
	if err != nil {
		t.Fatal(err)
	}
	rawBytes, err := io.ReadAll(f)
	_ = f.Close()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(rawBytes), "../../../shared/a.flac\n") {
		t.Errorf("disk M3U8 missing relative path:\n%s", string(rawBytes))
	}

	// Per-user isolation: bob sees none of alice's playlists and cannot open them.
	bobList, err := music.ListPlaylists(music.ListPlaylistsParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "bob",
	})
	if err != nil || len(bobList) != 0 {
		t.Errorf("bob ListPlaylists = (%+v, %v), want empty", bobList, err)
	}
	if _, err := music.GetPlaylist(music.GetPlaylistParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "bob", Name: "Chill",
	}); !errors.Is(err, music.ErrPlaylistNotFound) {
		t.Errorf("bob GetPlaylist err = %v, want ErrPlaylistNotFound", err)
	}

	// Case-insensitive duplicate rejected.
	if _, err := music.CreatePlaylist(music.CreatePlaylistParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice", Name: "chill",
	}); !errors.Is(err, music.ErrPlaylistExists) {
		t.Errorf("duplicate create err = %v, want ErrPlaylistExists", err)
	}

	// Add track, then delete one audio file and verify missing entry is kept.
	afterAdd, err := music.AddPlaylistTracks(music.AddPlaylistTracksParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice",
		Name:   "Chill",
		Tracks: []music.PlaylistTrackRef{{RelPath: "shared/c.flac"}},
	})
	if err != nil || afterAdd.TrackCount != 3 {
		t.Fatalf("AddPlaylistTracks = (%+v, %v)", afterAdd, err)
	}
	if err := store.Files.Delete(ctx, "shared/b.flac", vfs.DeleteOptions{}); err != nil {
		t.Fatal(err)
	}
	withMissing, err := music.GetPlaylist(music.GetPlaylistParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice", Name: "Chill",
	})
	if err != nil || withMissing.TrackCount != 3 || withMissing.MissingCount != 1 || !withMissing.Tracks[1].Missing {
		t.Fatalf("withMissing = (%+v, %v)", withMissing, err)
	}

	// Reorder and rename while preserving the missing track.
	reordered := []music.PlaylistTrackRef{
		{RelPath: "shared/c.flac"},
		{RelPath: "shared/b.flac"},
	}
	updated, err := music.UpdatePlaylist(music.UpdatePlaylistParams{
		Ctx: ctx, Registry: store.Registry, Access: adminAccess, Username: "alice",
		Name: "Chill", NewName: "Evening Chill", Tracks: &reordered,
	})
	if err != nil {
		t.Fatalf("UpdatePlaylist: %v", err)
	}
	if updated.Name != "Evening Chill" || updated.TrackCount != 2 || updated.MissingCount != 1 || !updated.Tracks[1].Missing {
		t.Fatalf("updated = %+v", updated)
	}

	// Delete removes the playlist without deleting audio files.
	if err := music.DeletePlaylist(music.DeletePlaylistParams{
		Ctx: ctx, Registry: store.Registry, Username: "alice", Name: "Evening Chill",
	}); err != nil {
		t.Fatalf("DeletePlaylist: %v", err)
	}
	if _, err := store.Files.Stat(ctx, "shared/c.flac"); err != nil {
		t.Errorf("audio file deleted with playlist: %v", err)
	}
}
