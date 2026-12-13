package files_test

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"mime/multipart"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// The rules for an upload whose name is taken, so several phones can send
// photos into one Quark without overwriting or losing anything (#4212). One
// test per rule, on the session path; the multipart path is pinned at the end.

func sumOf(content []byte) string {
	sum := sha256.Sum256(content)
	return hex.EncodeToString(sum[:])
}

// seed writes files into the host directory behind a local destination.
func seed(t *testing.T, root string, files map[string]string) {
	t.Helper()
	for name, content := range files {
		full := filepath.Join(root, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// names lists the regular files in dir, sorted.
func names(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, entry := range entries {
		if !entry.IsDir() {
			out = append(out, entry.Name())
		}
	}
	slices.Sort(out)
	return out
}

// keepBoth sends content as name through one session the way phone backup
// does: keepBoth, with its SHA-256 when withSum, in group when it is set.
// It answers with where the file is and whether it was already there.
func keepBoth(
	t *testing.T,
	store *files.SessionStore,
	dest files.Destination,
	params files.CreateSessionParams,
	content []byte,
) (string, bool) {
	t.Helper()
	params.Destination = dest
	params.TotalSize = int64(len(content))
	params.KeepBoth = true
	created, err := store.CreateSession(params)
	if err != nil {
		t.Fatalf("create session for %s: %v", params.FileName, err)
	}
	if created.Existing {
		if created.SessionID != "" {
			t.Errorf("an existing file opened session %q", created.SessionID)
		}
		return created.Path, true
	}
	total := int64(len(content))
	result, err := writeChunk(store, dest, created.SessionID, 0, total-1, total, content)
	if err != nil {
		t.Fatalf("commit %s: %v", params.FileName, err)
	}
	return result.Path, result.Existing
}

// Rule 2: the same name with the same bytes is the file already there. A
// retry answers existing, at session creation when it carries its hash and
// at the commit when it does not, and no copy is made.
func TestARetriedIdenticalUploadAnswersExisting(t *testing.T) {
	t.Parallel()

	content := []byte("the same photo")
	for _, tc := range []struct {
		name    string
		withSum bool
	}{{"with its hash", true}, {"without one", false}} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newTestStore(t)
			dest, root := newLocalDestination(t)
			params := files.CreateSessionParams{RootDir: "backup", FileName: "IMG_0001.HEIC"}
			if tc.withSum {
				params.SHA256 = sumOf(content)
			}

			first, existing := keepBoth(t, store, dest, params, content)
			if first != "backup/IMG_0001.HEIC" || existing {
				t.Fatalf("first upload = %q existing=%v", first, existing)
			}
			again, existing := keepBoth(t, store, dest, params, content)
			if again != first || !existing {
				t.Errorf("retry = %q existing=%v, want %q existing", again, existing, first)
			}
			if got := names(t, filepath.Join(root, "backup")); !slices.Equal(got, []string{"IMG_0001.HEIC"}) {
				t.Errorf("files = %v, want one", got)
			}
			if got := stagedCount(t, store.StagingDir()); got != 0 {
				t.Errorf("%d staged file(s) left behind", got)
			}
		})
	}
}

// Rule 2 reaches past the plain name: a retry of an upload that landed as
// _(1) finds it there rather than making _(2).
func TestARetryFindsItsNumberedCopy(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	seed(t, root, map[string]string{"IMG_0001.HEIC": "another phone's photo"})
	content := []byte("this phone's photo")
	params := files.CreateSessionParams{FileName: "IMG_0001.HEIC", SHA256: sumOf(content)}

	for range 2 {
		if got, _ := keepBoth(t, store, dest, params, content); got != "IMG_0001_(1).HEIC" {
			t.Fatalf("upload landed at %q, want IMG_0001_(1).HEIC", got)
		}
	}
	if got := names(t, root); !slices.Equal(got, []string{"IMG_0001.HEIC", "IMG_0001_(1).HEIC"}) {
		t.Errorf("files = %v", got)
	}
}

// Rule 3: the same name with different bytes keeps both, numbered before the
// extension.
func TestDifferentBytesUnderATakenNameAreNumbered(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	for i, want := range []string{"IMG_0001.HEIC", "IMG_0001_(1).HEIC", "IMG_0001_(2).HEIC"} {
		content := []byte{byte('a' + i)}
		got, existing := keepBoth(t, store, dest, files.CreateSessionParams{
			FileName: "IMG_0001.HEIC", SHA256: sumOf(content),
		}, content)
		if got != want || existing {
			t.Fatalf("upload %d = %q existing=%v, want %q", i, got, existing, want)
		}
	}
	if got := names(t, root); len(got) != 3 {
		t.Errorf("files = %v, want three", got)
	}
}

// Rule 5: a Live Photo's still and video take one number, whichever of
// their names is taken, and whatever order their sessions come in.
func TestALivePhotoGroupLandsUnderOneNumber(t *testing.T) {
	t.Parallel()

	group := []string{"IMG_0001.HEIC", "IMG_0001.MOV"}
	for _, tc := range []struct {
		name  string
		taken string
		// order is the group's files in the order their sessions open.
		order []string
	}{
		{"the still is taken", "IMG_0001.HEIC", group},
		{"only the video is taken", "IMG_0001.MOV", group},
		{"the video is sent first", "IMG_0001.HEIC", []string{"IMG_0001.MOV", "IMG_0001.HEIC"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newTestStore(t)
			dest, root := newLocalDestination(t)
			seed(t, root, map[string]string{tc.taken: "an older photo"})

			// Both sessions open before either commits, as an app sending
			// two files at once does.
			ids := map[string]string{}
			for _, name := range tc.order {
				created, err := store.CreateSession(files.CreateSessionParams{
					Destination: dest, FileName: name, TotalSize: 4, KeepBoth: true,
					Group: "asset-1", GroupNames: group,
				})
				if err != nil {
					t.Fatalf("create %s: %v", name, err)
				}
				ids[name] = created.SessionID
			}
			landed := map[string]string{}
			for _, name := range tc.order {
				result, err := writeChunk(store, dest, ids[name], 0, 3, 4, []byte(name[len(name)-4:]))
				if err != nil {
					t.Fatalf("commit %s: %v", name, err)
				}
				landed[name] = result.Path
			}
			if landed["IMG_0001.HEIC"] != "IMG_0001_(1).HEIC" || landed["IMG_0001.MOV"] != "IMG_0001_(1).MOV" {
				t.Errorf("landed = %v, want both as _(1)", landed)
			}
		})
	}
}

// Rule 5 holds when the group's files are sent one after the other: the
// still has landed under the reserved number by the time the video opens,
// and the video still takes it.
func TestAGroupKeepsItsNumberAcrossSessions(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	seed(t, root, map[string]string{"IMG_0001.HEIC": "an older photo"})
	group := files.CreateSessionParams{Group: "asset-1", GroupNames: []string{"IMG_0001.HEIC", "IMG_0001.MOV"}}

	still := group
	still.FileName = "IMG_0001.HEIC"
	video := group
	video.FileName = "IMG_0001.MOV"
	if got, _ := keepBoth(t, store, dest, still, []byte("still")); got != "IMG_0001_(1).HEIC" {
		t.Fatalf("still landed at %q", got)
	}
	if got, _ := keepBoth(t, store, dest, video, []byte("video")); got != "IMG_0001_(1).MOV" {
		t.Errorf("video landed at %q, want IMG_0001_(1).MOV", got)
	}
}

// Rule 5 and rule 2 together: a group whose still is already there with the
// same bytes reserves that number, so its video joins it.
func TestAGroupFollowsAStillThatIsAlreadyThere(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	seed(t, root, map[string]string{"IMG_0001.HEIC": "an older photo", "IMG_0001_(1).HEIC": "still"})
	group := files.CreateSessionParams{Group: "asset-1", GroupNames: []string{"IMG_0001.HEIC", "IMG_0001.MOV"}}

	still := group
	still.FileName, still.SHA256 = "IMG_0001.HEIC", sumOf([]byte("still"))
	video := group
	video.FileName = "IMG_0001.MOV"
	if got, existing := keepBoth(t, store, dest, still, []byte("still")); got != "IMG_0001_(1).HEIC" || !existing {
		t.Fatalf("still = %q existing=%v", got, existing)
	}
	if got, _ := keepBoth(t, store, dest, video, []byte("video")); got != "IMG_0001_(1).MOV" {
		t.Errorf("video landed at %q, want IMG_0001_(1).MOV", got)
	}
}

// Rule 6: names collide without case and across Unicode forms, on every
// drive, and the file is written under its own spelling in NFC.
func TestNamesCollideWithoutCaseAndInOneUnicodeForm(t *testing.T) {
	t.Parallel()

	const nfc, nfd = "Café.jpg", "Café.jpg"
	for _, tc := range []struct {
		name, taken, upload, want string
	}{
		{"case", "IMG_0001.heic", "IMG_0001.HEIC", "IMG_0001_(1).HEIC"},
		{"an NFD name against its NFC form", nfc, nfd, "Café_(1).jpg"},
		{"an NFC name against its NFD form", nfd, nfc, "Caf\u00e9_(1).jpg"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			store := newTestStore(t)
			dest, root := newLocalDestination(t)
			seed(t, root, map[string]string{tc.taken: "taken"})

			if got, _ := keepBoth(t, store, dest, files.CreateSessionParams{FileName: tc.upload}, []byte("new")); got != tc.want {
				t.Errorf("landed at %q, want %q", got, tc.want)
			}
			// Without keepBoth the name is refused, before a byte is sent.
			_, err := store.CreateSession(files.CreateSessionParams{
				Destination: dest, FileName: tc.upload, TotalSize: 1,
			})
			if !errors.Is(err, vfs.ErrConflict) {
				t.Errorf("opening %q over %q = %v, want a conflict", tc.upload, tc.taken, err)
			}
		})
	}
}

// Rule 6: an NFD name with nothing in its way lands in NFC.
func TestAnNFDNameLandsInNFC(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	if got, _ := keepBoth(t, store, dest, files.CreateSessionParams{FileName: "Café.jpg"}, []byte("x")); got != "Café.jpg" {
		t.Errorf("landed at %q, want the NFC name", got)
	}
	if got := names(t, root); !slices.Equal(got, []string{"Café.jpg"}) {
		t.Errorf("files = %q", got)
	}
}

// Rule 7: a name a USB drive cannot hold is cleaned rather than refused.
func TestAnUnsafeNameIsCleaned(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	got, _ := keepBoth(t, store, dest, files.CreateSessionParams{FileName: `a:b*c?"d<e>f|g\h. `}, []byte("x"))
	if got != "a_b_c__d_e_f_g_h" {
		t.Errorf("landed at %q", got)
	}
	if _, err := os.Stat(filepath.Join(root, got)); err != nil {
		t.Errorf("cleaned file is missing: %v", err)
	}
}

// Rule 8: two phones committing one name at the same moment both succeed,
// under different names. Both sessions are open before either commits, so
// only the commit can tell them apart.
func TestConcurrentCommitsOfOneNameBothLand(t *testing.T) {
	t.Parallel()

	store := newTestStore(t)
	dest, root := newLocalDestination(t)
	const phones = 4
	ids := make([]string, phones)
	for i := range ids {
		created, err := store.CreateSession(files.CreateSessionParams{
			Destination: dest, FileName: "IMG_0001.HEIC", TotalSize: 1, KeepBoth: true,
		})
		if err != nil {
			t.Fatal(err)
		}
		ids[i] = created.SessionID
	}

	paths := make([]string, phones)
	var wg sync.WaitGroup
	for i := range ids {
		wg.Go(func() {
			result, err := writeChunk(store, dest, ids[i], 0, 0, 1, []byte{byte('a' + i)})
			if err != nil {
				t.Errorf("phone %d: %v", i, err)
			}
			paths[i] = result.Path
		})
	}
	wg.Wait()

	slices.Sort(paths)
	if got := slices.Compact(slices.Clone(paths)); len(got) != phones {
		t.Errorf("paths = %v, want %d different names", paths, phones)
	}
	if got := names(t, root); len(got) != phones {
		t.Errorf("files = %v, want %d", got, phones)
	}
}

// Rules 2, 3, 5 and 7 hold for a multipart upload too. Its bytes are hashed
// as they are written, so a part already there is written once and removed.
func TestMultipartFollowsTheCollisionRules(t *testing.T) {
	t.Parallel()

	fsys := vfstest.NewMemVFS("files")
	for name, content := range map[string]string{
		"IMG_0001.HEIC": "an older photo",
		"same.jpg":      "same",
	} {
		if err := fsys.Write(t.Context(), name, bytes.NewReader([]byte(content)), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	var buf bytes.Buffer
	body := multipartWriter(t, &buf, map[string]string{
		"same.jpg":      "same",
		"IMG_0001.heic": "a new still",
		"IMG_0001.MOV":  "a new video",
		"a:b.txt":       "unsafe",
	}, "same.jpg", "IMG_0001.heic", "IMG_0001.MOV", "a:b.txt")

	written, err := files.WriteMultipartVFS(files.WriteMultipartParams{
		Ctx: t.Context(), FS: fsys, Reader: body, KeepBoth: true,
		GroupNames: []string{"IMG_0001.heic", "IMG_0001.MOV"},
	})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, file := range written.Written {
		got = append(got, file.Path)
	}
	want := []string{"same.jpg", "IMG_0001_(1).heic", "IMG_0001_(1).MOV", "a_b.txt"}
	if !slices.Equal(got, want) {
		t.Errorf("paths = %v, want %v", got, want)
	}
	if !written.Written[0].Existing || written.Written[0].Created {
		t.Errorf("same.jpg = %+v, want existing", written.Written[0])
	}
	listed, err := fsys.List(t.Context(), "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(listed) != 5 {
		t.Errorf("namespace holds %d files, want 5: no copy of same.jpg", len(listed))
	}
}

// multipartWriter builds a body with one "files" part for each name in
// order, holding its content in files.
func multipartWriter(t *testing.T, buf *bytes.Buffer, files map[string]string, order ...string) *multipart.Reader {
	t.Helper()
	mw := multipart.NewWriter(buf)
	for _, name := range order {
		part, err := mw.CreateFormFile("files", name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := part.Write([]byte(files[name])); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	return multipart.NewReader(buf, mw.Boundary())
}
