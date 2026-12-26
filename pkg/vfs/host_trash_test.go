package vfs

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func writeFile(t *testing.T, filesDir, rel, content string) {
	t.Helper()
	full := filepath.Join(filesDir, filepath.FromSlash(rel))
	require.NoError(t, os.MkdirAll(filepath.Dir(full), 0o700))
	require.NoError(t, os.WriteFile(full, []byte(content), 0o600))
}

func trash(t *testing.T, filesDir, rootDir string, paths ...string) {
	t.Helper()
	_, err := hostTrash(filesDir, paths, TrashOptions{RootDir: rootDir})
	require.NoError(t, err)
}

func listTrash(t *testing.T, filesDir string) []storageutil.TrashItem {
	t.Helper()
	items, err := hostListTrash(filesDir)
	require.NoError(t, err)
	return items
}

// trashNameFor finds the trash name of the item trashed from originalPath.
func trashNameFor(t *testing.T, filesDir, originalPath string) string {
	t.Helper()
	for _, item := range listTrash(t, filesDir) {
		if item.OriginalPath == originalPath {
			return item.TrashName
		}
	}
	t.Fatalf("no trash item for %s", originalPath)
	return ""
}

// refs addresses whole trashed items by name.
func refs(names ...string) []storageutil.TrashRef {
	out := make([]storageutil.TrashRef, len(names))
	for i, name := range names {
		out[i] = storageutil.TrashRef{TrashName: name}
	}
	return out
}

func TestHostTrash_CoreBehaviors(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name string
		run  func(t *testing.T, filesDir string)
	}{
		{
			name: "moves file to trash",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "docs/notes.txt", "hello")
				result, err := hostTrash(filesDir, []string{"notes.txt"}, TrashOptions{RootDir: "docs"})
				require.NoError(t, err)
				assert.Equal(t, []TrashedItem{{OriginalPath: "docs/notes.txt", TrashName: result[0].TrashName}}, result)
				_, err = os.Stat(filepath.Join(filesDir, "docs", "notes.txt"))
				assert.True(t, os.IsNotExist(err), "original file should no longer exist")
				entries, err := os.ReadDir(storageutil.TrashRoot(filesDir))
				require.NoError(t, err)
				assert.Len(t, entries, 2)
				items := listTrash(t, filesDir)
				require.Len(t, items, 1)
				assert.Equal(t, "docs/notes.txt", items[0].OriginalPath)
				assert.Equal(t, "notes.txt", items[0].Name)
				assert.Equal(t, int64(5), items[0].Size)
				assert.False(t, items[0].IsDir)
				assert.Equal(t, items[0].TrashedAt.AddDate(0, 0, storageutil.TrashRetentionDays), items[0].ExpiresAt)
			},
		},
		{
			// Two files sharing a base name, trashed within the same second, used to map
			// to the same trash name, and the second rename overwrote the first.
			name: "same base name does not collide",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "a/x.txt", "from a")
				writeFile(t, filesDir, "b/x.txt", "from b")
				trash(t, filesDir, "", "a/x.txt", "b/x.txt")
				items := listTrash(t, filesDir)
				require.Len(t, items, 2)
				assert.NotEqual(t, items[0].TrashName, items[1].TrashName)
				for _, item := range items {
					assert.Equal(t, "x.txt", item.Name)
					assert.True(t, strings.HasSuffix(item.TrashName, "_x.txt"), item.TrashName)
				}
			},
		},
		{
			name: "missing path is skipped",
			run: func(t *testing.T, filesDir string) {
				trash(t, filesDir, "", "never-existed.txt")
				assert.Empty(t, listTrash(t, filesDir))
			},
		},
		{
			name: "refuses the trash and the root",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "a.txt", "x")
				trash(t, filesDir, "", "a.txt")
				for _, p := range []string{".trash", ".trash/" + trashNameFor(t, filesDir, "a.txt"), "", ".", "../escape"} {
					_, err := hostTrash(filesDir, []string{p}, TrashOptions{})
					assert.Error(t, err, "path %q", p)
				}
			},
		},
		{
			name: "long name fits",
			run: func(t *testing.T, filesDir string) {
				long := strings.Repeat("é", 120) + ".txt" // 244 bytes
				writeFile(t, filesDir, long, "x")
				trash(t, filesDir, "", long)
				items := listTrash(t, filesDir)
				require.Len(t, items, 1)
				assert.Equal(t, long, items[0].Name)
				assert.LessOrEqual(t, len(items[0].TrashName+".meta.json"), 255)
			},
		},
		{
			// ListTrash used to skip every entry ending in .json, hiding trashed JSON files.
			name: "lists trashed json files",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "config.json", "{}")
				writeFile(t, filesDir, "x.meta.json", "{}")
				trash(t, filesDir, "", "config.json", "x.meta.json")
				items := listTrash(t, filesDir)
				require.Len(t, items, 2)
				assert.ElementsMatch(t, []string{"config.json", "x.meta.json"}, []string{items[0].Name, items[1].Name})
			},
		},
		{
			name: "item without sidecar",
			run: func(t *testing.T, filesDir string) {
				trashRoot := storageutil.TrashRoot(filesDir)
				require.NoError(t, os.MkdirAll(filepath.Join(trashRoot, "20240102T030405Z_abcd_folder"), 0o700))
				writeFile(t, trashRoot, "20240102T030405Z_abcd_folder/inner.txt", "12345")
				// A .meta.json with no item beside it is not a sidecar; it is listed.
				writeFile(t, trashRoot, "orphan.meta.json", "{}")
				items := listTrash(t, filesDir)
				require.Len(t, items, 2)
				byName := map[string]storageutil.TrashItem{}
				for _, item := range items {
					byName[item.TrashName] = item
				}
				folder := byName["20240102T030405Z_abcd_folder"]
				assert.True(t, folder.IsDir)
				assert.Equal(t, int64(5), folder.Size)
				assert.Empty(t, folder.OriginalPath)
				assert.Equal(t, time.Date(2024, 1, 2, 3, 4, 5, 0, time.UTC), folder.TrashedAt)
				assert.Contains(t, byName, "orphan.meta.json")
			},
		},
		{
			name: "empty list is not nil",
			run: func(t *testing.T, filesDir string) {
				items, err := hostListTrash(filesDir)
				require.NoError(t, err)
				assert.NotNil(t, items)
				assert.Empty(t, items)
			},
		},
		{
			name: "restores file and folder",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "media/photo.jpg", "img")
				writeFile(t, filesDir, "album/one.jpg", "1")
				trash(t, filesDir, "media", "photo.jpg")
				trash(t, filesDir, "", "album")
				// The folder the file lived in is gone too; restore recreates it.
				require.NoError(t, os.Remove(filepath.Join(filesDir, "media")))
				photoName, albumName := trashNameFor(t, filesDir, "media/photo.jpg"), trashNameFor(t, filesDir, "album")
				result, err := hostRestoreTrash(filesDir, refs(photoName, albumName))
				require.NoError(t, err)
				assert.Equal(t, []storageutil.RestoredItem{
					{Path: "media/photo.jpg", IsDir: false, Source: storageutil.TrashPath(photoName, "")},
					{Path: "album", IsDir: true, Source: storageutil.TrashPath(albumName, "")},
				}, result)
				_, err = os.Stat(filepath.Join(filesDir, "media", "photo.jpg"))
				assert.NoError(t, err)
				_, err = os.Stat(filepath.Join(filesDir, "album", "one.jpg"))
				assert.NoError(t, err)
				entries, err := os.ReadDir(storageutil.TrashRoot(filesDir))
				require.NoError(t, err)
				assert.Empty(t, entries)
			},
		},
		{
			name: "occupied path conflicts",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "a.txt", "old")
				trash(t, filesDir, "", "a.txt")
				writeFile(t, filesDir, "a.txt", "new")
				_, err := hostRestoreTrash(filesDir, refs(trashNameFor(t, filesDir, "a.txt")))
				require.ErrorIs(t, err, storageutil.ErrRestoreConflict)
				got, err := os.ReadFile(filepath.Join(filesDir, "a.txt"))
				require.NoError(t, err)
				assert.Equal(t, "new", string(got), "restore must never overwrite")
				assert.Len(t, listTrash(t, filesDir), 1)
			},
		},
		{
			name: "same target twice conflicts and restores nothing",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, filesDir, "a.txt", "first")
				trash(t, filesDir, "", "a.txt")
				writeFile(t, filesDir, "a.txt", "second")
				trash(t, filesDir, "", "a.txt")
				items := listTrash(t, filesDir)
				require.Len(t, items, 2)
				_, err := hostRestoreTrash(filesDir, refs(items[0].TrashName, items[1].TrashName))
				require.ErrorIs(t, err, storageutil.ErrRestoreConflict)
				_, err = os.Stat(filepath.Join(filesDir, "a.txt"))
				assert.True(t, os.IsNotExist(err), "a conflicting batch restores nothing")
			},
		},
		{
			name: "without sidecar conflicts",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, storageutil.TrashRoot(filesDir), "20240102T030405Z_abcd_lost.txt", "x")
				_, err := hostRestoreTrash(filesDir, refs("20240102T030405Z_abcd_lost.txt"))
				require.ErrorIs(t, err, storageutil.ErrRestoreConflict)
			},
		},
		{
			name: "sidecar pointing outside is refused",
			run: func(t *testing.T, filesDir string) {
				writeFile(t, storageutil.TrashRoot(filesDir), "evil", "x")
				for _, original := range []string{"../outside", ".trash/nested", ""} {
					meta, _ := json.Marshal(storageutil.TrashEntry{OriginalPath: original, TrashedAt: time.Now()})
					require.NoError(t, os.WriteFile(filepath.Join(storageutil.TrashRoot(filesDir), "evil.meta.json"), meta, 0o600))
					_, err := hostRestoreTrash(filesDir, refs("evil"))
					require.ErrorIs(t, err, storageutil.ErrRestoreConflict, "original %q", original)
				}
			},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			tc.run(t, t.TempDir())
		})
	}
}

func TestTrashNames_AreValidated(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	writeFile(t, filesDir, "a.txt", "x")
	writeFile(t, filesDir, "secret.txt", "keep me")
	trash(t, filesDir, "", "a.txt")
	sidecar := trashNameFor(t, filesDir, "a.txt") + ".meta.json"

	cases := map[string]error{
		"":                 storageutil.ErrInvalidTrashName,
		".":                storageutil.ErrInvalidTrashName,
		"..":               storageutil.ErrInvalidTrashName,
		"../secret.txt":    storageutil.ErrInvalidTrashName,
		"sub/name":         storageutil.ErrInvalidTrashName,
		"does-not-exist":   storageutil.ErrTrashItemNotFound,
		sidecar:            storageutil.ErrTrashItemNotFound,
		"secret.txt":       storageutil.ErrTrashItemNotFound,
		"/etc/passwd":      storageutil.ErrInvalidTrashName,
		"..\\secret.txt\\": storageutil.ErrTrashItemNotFound, // backslash is an ordinary character here
	}
	for name, want := range cases {
		_, err := hostRestoreTrash(filesDir, refs(name))
		assert.ErrorIs(t, err, want, "restore %q", name)
		_, err = hostDeleteTrash(filesDir, refs(name))
		assert.ErrorIs(t, err, want, "delete %q", name)
	}

	_, err := os.Stat(filepath.Join(filesDir, "secret.txt"))
	assert.NoError(t, err)
	assert.Len(t, listTrash(t, filesDir), 1, "nothing was touched")
}

func TestHostDeleteTrash_DeletesNamedItemsOnly(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	writeFile(t, filesDir, "a.txt", "a")
	writeFile(t, filesDir, "b.txt", "b")
	writeFile(t, filesDir, "c.txt", "c")
	trash(t, filesDir, "", "a.txt", "b.txt", "c.txt")

	result, err := hostDeleteTrash(filesDir, refs(trashNameFor(t, filesDir, "a.txt"), trashNameFor(t, filesDir, "b.txt")))
	require.NoError(t, err)
	assert.Equal(t, 2, len(result))

	items := listTrash(t, filesDir)
	require.Len(t, items, 1)
	assert.Equal(t, "c.txt", items[0].OriginalPath)
	entries, err := os.ReadDir(storageutil.TrashRoot(filesDir))
	require.NoError(t, err)
	assert.Len(t, entries, 2, "the deleted items' sidecars are gone too")
}

func TestHostEmptyTrash_DeletesEverything(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	writeFile(t, filesDir, "a.txt", "a")
	writeFile(t, filesDir, "dir/b.txt", "b")
	trash(t, filesDir, "", "a.txt", "dir")

	removed, err := hostEmptyTrash(filesDir)
	require.NoError(t, err)
	assert.Len(t, removed, 2)

	entries, err := os.ReadDir(storageutil.TrashRoot(filesDir))
	require.NoError(t, err)
	assert.Empty(t, entries)

	removed, err = hostEmptyTrash(t.TempDir())
	require.NoError(t, err)
	assert.Empty(t, removed, "a device with no trash yet is already empty")
}

func TestHostPurgeExpiredTrash_DeletesOldItems(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	writeFile(t, filesDir, "old.txt", "old")
	writeFile(t, filesDir, "new.txt", "new")
	trash(t, filesDir, "", "old.txt", "new.txt")

	// Backdate the old item's sidecar past the retention period.
	oldName := trashNameFor(t, filesDir, "old.txt")
	meta, _ := json.Marshal(storageutil.TrashEntry{
		OriginalPath: "old.txt",
		TrashedAt:    time.Now().UTC().AddDate(0, 0, -(storageutil.TrashRetentionDays + 1)),
	})
	require.NoError(t, os.WriteFile(filepath.Join(storageutil.TrashRoot(filesDir), oldName+".meta.json"), meta, 0o600))

	// A sidecar-less item falls back to its trash-name stamp, not its mtime.
	stamped := filepath.Join(storageutil.TrashRoot(filesDir), "20200101T000000Z_abcd_ancient.txt")
	require.NoError(t, os.WriteFile(stamped, []byte("x"), 0o600))
	recentMtimeButOldStamp := time.Now()
	require.NoError(t, os.Chtimes(stamped, recentMtimeButOldStamp, recentMtimeButOldStamp))

	purged, err := hostPurgeExpiredTrash(filesDir, time.Now().UTC())
	require.NoError(t, err)
	assert.Len(t, purged, 2)

	items := listTrash(t, filesDir)
	require.Len(t, items, 1)
	assert.Equal(t, "new.txt", items[0].OriginalPath)
	_, err = os.Stat(filepath.Join(storageutil.TrashRoot(filesDir), oldName+".meta.json"))
	assert.True(t, os.IsNotExist(err), "the purged item's sidecar is gone")
}

// trashAlbum trashes a folder with a file at its root and one in a subfolder,
// returning its trash name.
func trashAlbum(t *testing.T, filesDir string) string {
	t.Helper()
	writeFile(t, filesDir, "pics/album/cover.jpg", "cover")
	writeFile(t, filesDir, "pics/album/2024/one.jpg", "1")
	writeFile(t, filesDir, "pics/album/2024/two.jpg", "22")
	trash(t, filesDir, "pics", "album")
	return trashNameFor(t, filesDir, "pics/album")
}

func TestHostListTrashContents_RootAndSubfolder(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	name := trashAlbum(t, filesDir)
	expires := listTrash(t, filesDir)[0].ExpiresAt

	root, err := hostListTrashContents(filesDir, storageutil.TrashRef{TrashName: name})
	require.NoError(t, err)
	assert.Equal(t, "pics/album", root.OriginalPath)
	assert.Equal(t, expires, root.ExpiresAt)
	require.Len(t, root.Items, 2)
	assert.Equal(t, "2024", root.Items[0].Name)
	assert.Equal(t, "2024", root.Items[0].Path)
	assert.True(t, root.Items[0].IsDir)
	assert.Equal(t, int64(3), root.Items[0].Size, "a folder's size sums its files")
	assert.Equal(t, "cover.jpg", root.Items[1].Path)
	assert.Equal(t, int64(5), root.Items[1].Size)
	assert.False(t, root.Items[1].ModifiedAt.IsZero())

	sub, err := hostListTrashContents(filesDir, storageutil.TrashRef{TrashName: name, Path: "2024"})
	require.NoError(t, err)
	assert.Equal(t, "pics/album/2024", sub.OriginalPath)
	assert.Equal(t, expires, sub.ExpiresAt, "a nested folder expires with its trashed item")
	require.Len(t, sub.Items, 2)
	assert.Equal(t, "2024/one.jpg", sub.Items[0].Path)
	assert.Equal(t, "2024/two.jpg", sub.Items[1].Path)
}

func TestHostListTrashContents_Rejects(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	name := trashAlbum(t, filesDir)
	writeFile(t, filesDir, "secret/key.txt", "keep")
	writeFile(t, filesDir, "note.txt", "x")
	trash(t, filesDir, "", "note.txt")
	fileItem := trashNameFor(t, filesDir, "note.txt")
	// A symlink inside the trashed folder that leads out of it.
	require.NoError(t, os.Symlink(filepath.Join(filesDir, "secret"), filepath.Join(storageutil.TrashRoot(filesDir), name, "escape")))

	cases := []struct {
		name, path string
		want       error
	}{
		{name, "..", storageutil.ErrInvalidTrashPath},
		{name, "2024/../../..", storageutil.ErrInvalidTrashPath},
		{name, "/etc", storageutil.ErrInvalidTrashPath},
		{name, "escape", storageutil.ErrNotATrashFolder},
		{name, "escape/inner", storageutil.ErrInvalidTrashPath},
		{name, "cover.jpg", storageutil.ErrNotATrashFolder},
		{name, "missing", storageutil.ErrTrashItemNotFound},
		{fileItem, "", storageutil.ErrNotATrashFolder},
		{fileItem, "x", storageutil.ErrTrashItemNotFound},
		{"unknown", "", storageutil.ErrTrashItemNotFound},
		{"../secret", "", storageutil.ErrInvalidTrashName},
	}
	for _, tc := range cases {
		_, err := hostListTrashContents(filesDir, storageutil.TrashRef{TrashName: tc.name, Path: tc.path})
		assert.ErrorIs(t, err, tc.want, "%s %q", tc.name, tc.path)
	}

	// Restore and delete refuse the same escape.
	escape := []storageutil.TrashRef{{TrashName: name, Path: "escape/key.txt"}}
	_, err := hostRestoreTrash(filesDir, escape)
	assert.ErrorIs(t, err, storageutil.ErrInvalidTrashPath)
	_, err = hostDeleteTrash(filesDir, escape)
	assert.ErrorIs(t, err, storageutil.ErrInvalidTrashPath)
	_, err = os.Stat(filepath.Join(filesDir, "secret", "key.txt"))
	assert.NoError(t, err, "nothing outside the trash was touched")
}

func TestHostRestoreTrash_NestedItemRecreatesParents(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	name := trashAlbum(t, filesDir)
	require.NoError(t, os.Remove(filepath.Join(filesDir, "pics")))

	result, err := hostRestoreTrash(filesDir, []storageutil.TrashRef{{TrashName: name, Path: "2024/one.jpg"}, {TrashName: name, Path: "cover.jpg"}})
	require.NoError(t, err)
	assert.Equal(t, []storageutil.RestoredItem{
		{Path: "pics/album/2024/one.jpg", Source: storageutil.TrashPath(name, "2024/one.jpg")},
		{Path: "pics/album/cover.jpg", Source: storageutil.TrashPath(name, "cover.jpg")},
	}, result)
	got, err := os.ReadFile(filepath.Join(filesDir, "pics", "album", "2024", "one.jpg"))
	require.NoError(t, err)
	assert.Equal(t, "1", string(got))

	// The trashed folder stays, with its sidecar and the rest of its contents.
	items := listTrash(t, filesDir)
	require.Len(t, items, 1)
	assert.Equal(t, "pics/album", items[0].OriginalPath)
	rest, err := hostListTrashContents(filesDir, storageutil.TrashRef{TrashName: name, Path: "2024"})
	require.NoError(t, err)
	require.Len(t, rest.Items, 1)
	assert.Equal(t, "2024/two.jpg", rest.Items[0].Path)

	// The rest of the folder can still go back, next to what already did.
	result, err = hostRestoreTrash(filesDir, []storageutil.TrashRef{{TrashName: name, Path: "2024/two.jpg"}})
	require.NoError(t, err)
	assert.Equal(t, "pics/album/2024/two.jpg", result[0].Path)
}

func TestHostRestoreTrash_NestedConflicts(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	name := trashAlbum(t, filesDir)
	writeFile(t, filesDir, "pics/album/cover.jpg", "new cover")

	cases := map[string][]storageutil.TrashRef{
		"occupied":         {{TrashName: name, Path: "2024/one.jpg"}, {TrashName: name, Path: "cover.jpg"}},
		"same path twice":  {{TrashName: name, Path: "2024"}, {TrashName: name, Path: "2024/"}},
		"one inside other": {{TrashName: name, Path: "2024/one.jpg"}, {TrashName: name, Path: "2024"}},
		"whole and nested": {{TrashName: name}, {TrashName: name, Path: "2024"}},
	}
	for label, items := range cases {
		_, err := hostRestoreTrash(filesDir, items)
		assert.ErrorIs(t, err, storageutil.ErrRestoreConflict, label)
	}
	_, err := os.Stat(filepath.Join(filesDir, "pics", "album", "2024"))
	assert.True(t, os.IsNotExist(err), "a conflicting batch restores nothing")

	// A file now where a parent folder was is a conflict, not a failed mkdir.
	require.NoError(t, os.RemoveAll(filepath.Join(filesDir, "pics")))
	writeFile(t, filesDir, "pics", "a file")
	_, err = hostRestoreTrash(filesDir, []storageutil.TrashRef{{TrashName: name, Path: "cover.jpg"}})
	assert.ErrorIs(t, err, storageutil.ErrRestoreConflict)
}

func TestHostDeleteTrash_NestedItem(t *testing.T) {
	t.Parallel()
	filesDir := t.TempDir()
	name := trashAlbum(t, filesDir)

	result, err := hostDeleteTrash(filesDir, []storageutil.TrashRef{{TrashName: name, Path: "2024"}})
	require.NoError(t, err)
	assert.Equal(t, 1, len(result))

	rest, err := hostListTrashContents(filesDir, storageutil.TrashRef{TrashName: name})
	require.NoError(t, err)
	require.Len(t, rest.Items, 1)
	assert.Equal(t, "cover.jpg", rest.Items[0].Path)
	assert.Equal(t, "pics/album", rest.OriginalPath, "the sidecar stays with the folder")
}

// The trash is a visible folder beside the files directory, not a hidden one
// inside it (#2173).
func TestHostTrash_TrashSitsBesideFilesDir(t *testing.T) {
	t.Parallel()
	dataDir := t.TempDir()
	filesDir := filepath.Join(dataDir, "files")
	writeFile(t, filesDir, "a.txt", "x")

	trash(t, filesDir, "", "a.txt")

	entries, err := os.ReadDir(filepath.Join(dataDir, "trash"))
	require.NoError(t, err)
	assert.Len(t, entries, 2, "the item and its sidecar")
	_, err = os.Lstat(filepath.Join(filesDir, ".trash"))
	assert.True(t, os.IsNotExist(err), "nothing is left hidden inside the files directory")
}

// A trash written before #2173 sits hidden at <filesDir>/.trash. The first
// look at the trash moves it, sidecars included, and it still restores to
// where it came from.
func TestHostListTrash_MovesTheOldHiddenTrash(t *testing.T) {
	t.Parallel()
	dataDir := t.TempDir()
	filesDir := filepath.Join(dataDir, "files")
	const name = "20240102T030405Z_abcd_notes.txt"
	writeFile(t, storageutil.TrashRoot(filesDir), ""+name, "hello")
	meta, _ := json.Marshal(storageutil.TrashEntry{OriginalPath: "docs/notes.txt", TrashedAt: time.Now().UTC()})
	writeFile(t, storageutil.TrashRoot(filesDir), ""+name+".meta.json", string(meta))

	items := listTrash(t, filesDir)
	require.Len(t, items, 1)
	assert.Equal(t, name, items[0].TrashName)
	assert.Equal(t, "docs/notes.txt", items[0].OriginalPath)

	_, err := os.Lstat(filepath.Join(filesDir, ".trash"))
	assert.True(t, os.IsNotExist(err), "the old hidden trash is gone")
	for _, moved := range []string{name, name + ".meta.json"} {
		_, err := os.Stat(filepath.Join(dataDir, "trash", moved))
		assert.NoError(t, err, "%s moved beside the files directory", moved)
	}

	_, err = hostRestoreTrash(filesDir, refs(name))
	require.NoError(t, err)
	restored, err := os.ReadFile(filepath.Join(filesDir, "docs", "notes.txt"))
	require.NoError(t, err)
	assert.Equal(t, "hello", string(restored))
}
