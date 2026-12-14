package music

import (
	"testing"
	"time"
)

// TestNowPlayingStore: the position moves on while a track plays and stops at
// its end, holds still while paused, and a report goes away once it is too old
// to trust (#4720).
func TestNowPlayingStore(t *testing.T) {
	clock := time.Date(2026, 12, 14, 9, 0, 0, 0, time.UTC)
	s := NewNowPlayingStore()
	s.now = func() time.Time { return clock }

	if _, ok := s.Get(1); ok {
		t.Fatal("empty store reports a track")
	}
	s.Set(1, NowPlaying{RelPath: "a.flac", PositionMs: 1000, DurationMs: 60_000})
	clock = clock.Add(10 * time.Second)
	if got, ok := s.Get(1); !ok || got.PositionMs != 11_000 {
		t.Errorf("playing: got %+v %v, want position 11000", got, ok)
	}
	if _, ok := s.Get(2); ok {
		t.Error("another account sees the track")
	}
	clock = clock.Add(90 * time.Second)
	if got, _ := s.Get(1); got.PositionMs != 60_000 {
		t.Errorf("past the end: position %d, want 60000", got.PositionMs)
	}
	clock = clock.Add(nowPlayingStalePlaying)
	if _, ok := s.Get(1); ok {
		t.Error("a playing report older than two minutes is still shown")
	}

	s.Set(1, NowPlaying{RelPath: "a.flac", PositionMs: 5000, Paused: true})
	clock = clock.Add(20 * time.Minute)
	if got, ok := s.Get(1); !ok || got.PositionMs != 5000 {
		t.Errorf("paused: got %+v %v, want position 5000", got, ok)
	}
	if !s.Playing(1, "", "/a.flac") || s.Playing(1, "", "b.flac") || s.Playing(1, "usb", "a.flac") {
		t.Error("Playing matches the wrong file")
	}
	clock = clock.Add(11 * time.Minute)
	if _, ok := s.Get(1); ok {
		t.Error("a paused report older than thirty minutes is still shown")
	}

	s.Set(1, NowPlaying{RelPath: "a.flac"})
	s.Clear(1)
	if _, ok := s.Get(1); ok {
		t.Error("Clear left the track")
	}
}
