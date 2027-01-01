// cspell:ignore hdrl avih strl strh vids IDIT MJPG movi

package photos_test

import (
	"context"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	photospkg "github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// riffList is a LIST chunk of kind holding chunks, each a riffChunk.
func riffList(kind string, chunks ...[]byte) []byte {
	payload := []byte(kind)
	for _, c := range chunks {
		payload = append(payload, c...)
	}
	return riffChunk("LIST", payload)
}

// camcorderAVI is ten seconds of 25 fps, 640x480 AVI whose IDIT says it was
// recorded at idit: the headers alone, as a camera writes them.
func camcorderAVI(idit string) []byte {
	le := binary.LittleEndian
	avih := make([]byte, 56)
	le.PutUint32(avih[0:4], 40000)
	le.PutUint32(avih[16:20], 250)
	le.PutUint32(avih[32:36], 640)
	le.PutUint32(avih[36:40], 480)
	strh := make([]byte, 56)
	copy(strh[0:4], "vids")
	copy(strh[4:8], "MJPG")
	le.PutUint32(strh[20:24], 1)
	le.PutUint32(strh[24:28], 25)
	le.PutUint32(strh[32:36], 250)
	hdrl := riffList("hdrl",
		riffChunk("avih", avih),
		riffList("strl", riffChunk("strh", strh)),
		riffChunk("IDIT", []byte(idit)),
	)
	body := append([]byte("AVI "), hdrl...)
	body = append(body, riffList("movi", riffChunk("00dc", make([]byte, 64)))...)
	return riffChunk("RIFF", body)
}

// TestListPhotos_LegacyVideoDurationAndRecordedDate: an AVI from a camcorder
// was listed with no length and sorted by the day it was copied in, because
// the video library reads neither ASF nor AVI (#6089). Its header gives both,
// so it lists with its length and under the date it was recorded, and that
// date is stored for the next listing.
func TestListPhotos_LegacyVideoDurationAndRecordedDate(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	const serial = "USB-TAPES"
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	// A camera writes its local time, read in the Quark's zone as EXIF is.
	recorded := time.Date(2004, time.July, 3, 10, 20, 30, 0, time.Local)
	files := []struct {
		name     string
		content  []byte
		uploaded time.Time
	}{
		{"photo.jpg", exifJPEG(t, 1, "2019:07:04 12:30:00"), time.Now().Add(-time.Hour)},
		// Copied in just now, so by its date added it would be the newest.
		{"tape.avi", camcorderAVI("SAT JUL 03 10:20:30 2004\n\x00"), time.Now()},
	}
	for _, f := range files {
		p := filepath.Join(filesDir, f.name)
		if err := os.WriteFile(p, f.content, 0o644); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(p, f.uploaded, f.uploaded); err != nil {
			t.Fatal(err)
		}
	}
	registry := deviceRegistry(t, storageutil.NewStorageService(usbDetector{mountPoint: mountPoint, serial: serial}))

	page, err := photospkg.ListPhotos(photospkg.ListPhotosParams{
		Ctx: ctx, Registry: registry, Access: systemAccess(t), Queries: database.Queries,
		Sort: photospkg.SortTaken, Order: photospkg.OrderDesc, Limit: 50, IncludeVideos: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if got, want := summaryNames(page.Photos), []string{"photo.jpg", "tape.avi"}; !equalStrings(got, want) {
		t.Fatalf("taken desc = %v, want %v: the tape was recorded in 2004", got, want)
	}
	tape := page.Photos[1]
	if !tape.IsVideo {
		t.Error("tape.avi is not listed as a video")
	}
	if tape.TakenAt != recorded.Unix() {
		t.Errorf("tape.avi takenAt = %d, want %d", tape.TakenAt, recorded.Unix())
	}
	if tape.DurationMs != 10_000 {
		t.Errorf("tape.avi durationMs = %d, want 10000", tape.DurationMs)
	}
	stored := takenAtRows(t, database.Queries)
	if at, ok := stored["tape.avi"]; !ok || !at.Equal(recorded) {
		t.Errorf("stored capture dates = %v, want tape.avi at %v", stored, recorded)
	}
}
