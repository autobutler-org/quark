package albums_test

import (
	"bytes"
	"context"
	"fmt"
	"io/fs"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// roomVFS is the test drive with a made-up size: free is what it had to spare
// before anything was written to dir.
type roomVFS struct {
	vfs.VFS
	dir  string
	free atomic.Int64
	// reads counts how often the free space was read, and onRead runs on each.
	reads   atomic.Int64
	onRead  func(read int64)
	freeErr atomic.Pointer[error]
}

func (f *roomVFS) FreeSpace(context.Context) (uint64, error) {
	if f.onRead != nil {
		f.onRead(f.reads.Add(1))
	} else {
		f.reads.Add(1)
	}
	if errPtr := f.freeErr.Load(); errPtr != nil && *errPtr != nil {
		return 0, *errPtr
	}
	return uint64(max(f.free.Load()-f.written(), 0)), nil
}

// written is the size of everything in dir, unfinished uploads included.
func (f *roomVFS) written() int64 {
	var total int64
	_ = filepath.WalkDir(f.dir, func(_ string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return nil
		}
		if info, err := entry.Info(); err == nil {
			total += info.Size()
		}
		return nil
	})
	return total
}

// newRoomHarness serves guest uploads onto a drive with room bytes to spare
// past the margin it keeps.
func newRoomHarness(t *testing.T, room int64, opts ...func(*albums.Deps)) (*guestHarness, *roomVFS) {
	t.Helper()
	drive := &roomVFS{}
	drive.free.Store(int64(vfs.FreeMargin("")) + room)
	h := newGuestHarness(t, append(opts, func(d *albums.Deps) {
		files, err := vfs.FilesFS(d.VFSRegistry, "")
		if err != nil {
			t.Fatal(err)
		}
		drive.VFS = files
		d.VFSRegistry = vfs.NewRegistry()
		if err := d.VFSRegistry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, drive); err != nil {
			t.Fatal(err)
		}
	})...)
	drive.dir = h.filesDir
	return h, drive
}

func jpegOfSize(size int) []byte {
	data := make([]byte, size)
	copy(data, validJPEGBytes)
	return data
}

// filesIn lists what is in the link's folder, finished or not.
func (h *guestHarness) filesIn(t *testing.T, link albums.GuestUploadLinkJSON) []string {
	t.Helper()
	entries, err := os.ReadDir(filepath.Join(h.filesDir, filepath.FromSlash(link.RelPath)))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	names := []string{}
	for _, entry := range entries {
		names = append(names, entry.Name())
	}
	return names
}

func wantNoRoom(t *testing.T, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusInsufficientStorage || !strings.Contains(w.Body.String(), "out of room") {
		t.Errorf("upload = %d %s, want 507 saying the Quark is out of room", w.Code, w.Body.String())
	}
}

func TestGuestUpload_KeepsTheDrivesFreeMargin(t *testing.T) {
	t.Parallel()
	const room = 5 << 20
	h, drive := newRoomHarness(t, room)
	link := h.createLink(t, nil)
	token := tokenOf(link.Path)

	if w := h.uploadFile(t, token, "fits.jpg", "", jpegOfSize(room/2), "application/json"); w.Code != http.StatusCreated {
		t.Fatalf("upload that fits = %d %s", w.Code, w.Body.String())
	}

	// Another app fills the drive while the file streams in.
	drive.onRead = func(read int64) {
		if read > 1 {
			drive.free.Store(int64(vfs.FreeMargin("")))
		}
	}
	wantNoRoom(t, h.uploadFile(t, token, "cut-off.jpg", "", jpegOfSize(room), "application/json"))
	if drive.reads.Load() < 2 {
		t.Error("free space was not read again while the file streamed in")
	}

	// Nothing to spare from the start.
	wantNoRoom(t, h.uploadFile(t, token, "refused.jpg", "", validJPEGBytes, "application/json"))
	wantNoRoom(t, h.uploadFile(t, token, "refused.jpg", "", validJPEGBytes, "text/html"))

	if got := h.filesIn(t, link); len(got) != 1 || got[0] != "fits.jpg" {
		t.Errorf("files = %v, want only fits.jpg", got)
	}

	// Room again: a refused upload holds on to none of it.
	drive.onRead = nil
	drive.free.Store(int64(vfs.FreeMargin("")) + drive.written() + room)
	if w := h.uploadFile(t, token, "later.jpg", "", jpegOfSize(room-1), "application/json"); w.Code != http.StatusCreated {
		t.Errorf("upload once there is room = %d %s", w.Code, w.Body.String())
	}
}

func TestGuestUpload_FailsClosedWhenFreeSpaceErrors(t *testing.T) {
	t.Parallel()
	const room = 5 << 20
	h, drive := newRoomHarness(t, room)
	link := h.createLink(t, nil)
	token := tokenOf(link.Path)

	// Initial FreeSpace failure rejects before writing anything.
	statErr := fmt.Errorf("statfs failed")
	drive.freeErr.Store(&statErr)
	if w := h.uploadFile(t, token, "initial-err.jpg", "", validJPEGBytes, "application/json"); w.Code != http.StatusInternalServerError {
		t.Errorf("upload on initial FreeSpace error = %d %s, want 500", w.Code, w.Body.String())
	}
	if got := h.filesIn(t, link); len(got) != 0 {
		t.Errorf("files after initial FreeSpace error = %v, want empty", got)
	}

	// Mid-stream FreeSpace failure on the second chunk fails closed, removes
	// the unfinished write, and releases the first chunk's claim.
	drive.freeErr.Store(nil)
	drive.reads.Store(0)
	drive.onRead = func(read int64) {
		if read > 1 {
			drive.freeErr.Store(&statErr)
		}
	}
	if w := h.uploadFile(t, token, "midstream-err.jpg", "", jpegOfSize(room), "application/json"); w.Code != http.StatusInternalServerError {
		t.Errorf("upload on mid-stream FreeSpace error = %d %s, want 500", w.Code, w.Body.String())
	}
	if drive.reads.Load() < 2 {
		t.Errorf("reads = %d, want >= 2", drive.reads.Load())
	}
	if got := h.filesIn(t, link); len(got) != 0 {
		t.Errorf("files after mid-stream FreeSpace error = %v, want empty", got)
	}

	// Recovery proves the aborted upload returned its claimed chunk.
	drive.onRead = nil
	drive.freeErr.Store(nil)
	if w := h.uploadFile(t, token, "recovered.jpg", "", jpegOfSize(room-1), "application/json"); w.Code != http.StatusCreated {
		t.Errorf("upload after FreeSpace recovery = %d %s, want 201", w.Code, w.Body.String())
	}
}

// Two uploads that each fit, but not together, cannot both be accepted.
func TestGuestUpload_UploadsTogetherShareTheRoom(t *testing.T) {
	t.Parallel()
	const room = 5 << 20
	h, drive := newRoomHarness(t, room)
	link := h.createLink(t, nil)

	// Both have claimed their first chunk before either goes on.
	var claimed sync.WaitGroup
	claimed.Add(2)
	drive.onRead = func(read int64) {
		if read <= 2 {
			claimed.Done()
			return
		}
		claimed.Wait()
	}
	codes := make([]int, 2)
	var done sync.WaitGroup
	for i := range codes {
		done.Go(func() {
			codes[i] = h.uploadFile(t, tokenOf(link.Path), fmt.Sprintf("together-%d.jpg", i), "", jpegOfSize(room-1), "application/json").Code
		})
	}
	done.Wait()
	refused := 0
	for _, code := range codes {
		if code == http.StatusInsufficientStorage {
			refused++
		}
	}
	if refused == 0 {
		t.Errorf("uploads = %v, want at least one refused", codes)
	}
	if got := h.filesIn(t, link); len(got) != 2-refused {
		t.Errorf("files = %v after %d refusals", got, refused)
	}
	if written := drive.written(); written > room {
		t.Errorf("wrote %d bytes, want at most %d", written, room)
	}
}

func (h *guestHarness) postForm(t *testing.T, token string, write func(*multipart.Writer) error) *httptest.ResponseRecorder {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	if err := write(mw); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/u/"+token+"/upload", &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("Accept", "application/json")
	return testkit.Serve(h.engine, req)
}

func TestGuestUpload_BoundsTheWholeRequest(t *testing.T) {
	t.Parallel()
	const fileLimit = 1 << 10
	h := newGuestHarness(t, func(d *albums.Deps) { d.MaxGuestFileBytes = fileLimit })
	link := h.createLink(t, nil)
	token := tokenOf(link.Path)

	w := h.postForm(t, token, func(mw *multipart.Writer) error {
		for range 11 {
			if err := mw.WriteField("other", "x"); err != nil {
				return err
			}
		}
		return nil
	})
	if w.Code != http.StatusBadRequest || !strings.Contains(w.Body.String(), "form fields") {
		t.Errorf("too many fields = %d %s, want 400", w.Code, w.Body.String())
	}

	w = h.postForm(t, token, func(mw *multipart.Writer) error {
		return mw.WriteField("other", strings.Repeat("x", 2<<20))
	})
	if w.Code != http.StatusRequestEntityTooLarge || !strings.Contains(w.Body.String(), "fewer photos") {
		t.Errorf("oversized request = %d %s, want 413", w.Code, w.Body.String())
	}

	// The most photos, each as large as one may be, still go through at once.
	w = h.postForm(t, token, func(mw *multipart.Writer) error {
		if err := mw.WriteField("guestName", "Aunt May"); err != nil {
			return err
		}
		for range 25 {
			part, err := mw.CreateFormFile("files", "photo.jpg")
			if err != nil {
				return err
			}
			if _, err := part.Write(jpegOfSize(fileLimit)); err != nil {
				return err
			}
		}
		return nil
	})
	if w.Code != http.StatusCreated || len(h.filesIn(t, link)) != 25 {
		t.Errorf("25 full-size photos = %d %s, %d files", w.Code, w.Body.String(), len(h.filesIn(t, link)))
	}
}
