package photopresetutil

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"path"
	"reflect"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func newFiles(t *testing.T, homes ...string) *vfstest.LocalVFS {
	t.Helper()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), "files")
	if err != nil {
		t.Fatal(err)
	}
	for _, username := range homes {
		if err := fsys.MkdirAll(context.Background(), "users/"+username); err != nil {
			t.Fatal(err)
		}
	}
	return fsys
}

func readAll(t *testing.T, fsys vfs.VFS, p string) []byte {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = f.Close() }()
	data, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

var warm = photoadjustutil.Adjustments{Shadows: 0.3, Vibrance: 0.2, Tint: 0.1}

func TestPresetsBelongToOneAccount(t *testing.T) {
	ctx := context.Background()
	files := newFiles(t, "ada", "bob")
	store := NewStore()

	created, err := store.Create(CreateParams{Ctx: ctx, Files: files, Username: "ada", Name: "  Warm  ", Adjustments: warm})
	if err != nil {
		t.Fatal(err)
	}
	if created.Preset.Name != "Warm" || created.Preset.ID == "" || !reflect.DeepEqual(created.Preset.Adjustments, warm) {
		t.Fatalf("created = %+v", created.Preset)
	}

	// A second store reads the same file, as a second client would.
	ada, err := NewStore().List(ListParams{Ctx: ctx, Files: files, Username: "ada"})
	if err != nil || len(ada.Presets) != 1 || !reflect.DeepEqual(ada.Presets[0], created.Preset) {
		t.Fatalf("ada's presets = %+v, %v", ada.Presets, err)
	}
	bob, err := store.List(ListParams{Ctx: ctx, Files: files, Username: "bob"})
	if err != nil || len(bob.Presets) != 0 {
		t.Fatalf("bob's presets = %+v, %v; want none", bob.Presets, err)
	}
	if _, err := store.Rename(RenameParams{Ctx: ctx, Files: files, Username: "bob", ID: created.Preset.ID, Name: "Mine"}); !errors.Is(err, ErrNotFound) {
		t.Fatalf("bob renaming ada's preset = %v, want ErrNotFound", err)
	}
	if _, err := store.Delete(DeleteParams{Ctx: ctx, Files: files, Username: "bob", ID: created.Preset.ID}); !errors.Is(err, ErrNotFound) {
		t.Fatalf("bob deleting ada's preset = %v, want ErrNotFound", err)
	}
}

func TestRenameAndDelete(t *testing.T) {
	ctx := context.Background()
	files := newFiles(t, "ada")
	store := NewStore()
	a, _ := store.Create(CreateParams{Ctx: ctx, Files: files, Username: "ada", Name: "Warm", Adjustments: warm})
	b, err := store.Create(CreateParams{Ctx: ctx, Files: files, Username: "ada", Name: "Cool", Adjustments: photoadjustutil.Adjustments{Tint: -0.2}})
	if err != nil {
		t.Fatal(err)
	}

	if _, err := store.Rename(RenameParams{Ctx: ctx, Files: files, Username: "ada", ID: b.Preset.ID, Name: "warm"}); !errors.Is(err, ErrNameTaken) {
		t.Fatalf("rename onto another's name = %v, want ErrNameTaken", err)
	}
	renamed, err := store.Rename(RenameParams{Ctx: ctx, Files: files, Username: "ada", ID: a.Preset.ID, Name: "WARM"})
	if err != nil || renamed.Preset.Name != "WARM" || !reflect.DeepEqual(renamed.Preset.Adjustments, warm) {
		t.Fatalf("rename to its own name in capitals = %+v, %v", renamed.Preset, err)
	}
	if _, err := store.Delete(DeleteParams{Ctx: ctx, Files: files, Username: "ada", ID: a.Preset.ID}); err != nil {
		t.Fatal(err)
	}
	left, _ := store.List(ListParams{Ctx: ctx, Files: files, Username: "ada"})
	if len(left.Presets) != 1 || left.Presets[0].ID != b.Preset.ID {
		t.Fatalf("after delete = %+v", left.Presets)
	}
}

func TestCreateRefuses(t *testing.T) {
	ctx := context.Background()
	files := newFiles(t, "ada")
	store := NewStore()
	create := func(username, name string, adj photoadjustutil.Adjustments) error {
		_, err := store.Create(CreateParams{Ctx: ctx, Files: files, Username: username, Name: name, Adjustments: adj})
		return err
	}
	for _, tc := range []struct {
		name     string
		username string
		preset   string
		adj      photoadjustutil.Adjustments
		want     error
	}{
		{"blank name", "ada", "   ", warm, ErrInvalidName},
		{"long name", "ada", strings.Repeat("é", MaxNameRunes+1), warm, ErrInvalidName},
		{"nothing set", "ada", "Plain", photoadjustutil.Adjustments{}, photoadjustutil.ErrInvalidAdjustments},
		{"out of range", "ada", "Loud", photoadjustutil.Adjustments{Tint: 2}, photoadjustutil.ErrInvalidAdjustments},
		{"no home", "carol", "Warm", warm, ErrNoHome},
	} {
		if err := create(tc.username, tc.preset, tc.adj); !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", tc.name, err, tc.want)
		}
	}
	if err := create("ada", strings.Repeat("é", MaxNameRunes), warm); err != nil {
		t.Fatalf("a name of exactly %d characters: %v", MaxNameRunes, err)
	}
	for i := 1; i < MaxPresets; i++ {
		if err := create("ada", fmt.Sprint("p", i), warm); err != nil {
			t.Fatal(err)
		}
	}
	if err := create("ada", "one too many", warm); !errors.Is(err, ErrTooMany) {
		t.Fatalf("preset %d = %v, want ErrTooMany", MaxPresets+1, err)
	}
}

func TestConcurrentCreatesKeepEveryPreset(t *testing.T) {
	ctx := context.Background()
	files := newFiles(t, "ada")
	store := NewStore()
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := store.Create(CreateParams{Ctx: ctx, Files: files, Username: "ada", Name: fmt.Sprint("p", i), Adjustments: warm}); err != nil {
				t.Error(err)
			}
		}()
	}
	wg.Wait()
	list, _ := store.List(ListParams{Ctx: ctx, Files: files, Username: "ada"})
	if len(list.Presets) != 20 {
		t.Fatalf("kept %d presets, want 20", len(list.Presets))
	}
}

func TestPresetsFileIsHidden(t *testing.T) {
	if !storageutil.IsInternalName(storageutil.PhotoPresetsFileName) {
		t.Fatal("the presets file would show in listings")
	}
}

func photoJPEG(t *testing.T, seed int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 24, 16))
	for y := range 16 {
		for x := range 24 {
			img.Set(x, y, color.RGBA{uint8(x*10 + seed), uint8(y * 15), uint8(seed * 3), 255})
		}
	}
	var b bytes.Buffer
	if err := jpeg.Encode(&b, img, nil); err != nil {
		t.Fatal(err)
	}
	return b.Bytes()
}

func registryWith(t *testing.T, fsys vfs.VFS) vfs.Registry {
	t.Helper()
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	return registry
}

func systemAccess(t *testing.T) accessutil.Access {
	t.Helper()
	loaded, err := accessutil.Load(accessutil.LoadParams{Ctx: context.Background(), Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	return loaded.Access
}

// TestApplyToFiftyPhotos is the ticket's acceptance criterion: a preset
// applied to 50 photos edits all 50, each original is kept byte for byte,
// and each reverts on its own.
func TestApplyToFiftyPhotos(t *testing.T) {
	ctx := context.Background()
	fsys := newFiles(t)
	sums := map[string][32]byte{}
	var photos []ApplyPhoto
	for i := range 50 {
		p := fmt.Sprintf("Trip/IMG_%02d.jpg", i)
		data := photoJPEG(t, i)
		if err := fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
		sums[p] = sha256.Sum256(data)
		photos = append(photos, ApplyPhoto{RelPath: p})
	}
	edits := photoeditutil.NewStore()
	var reported []float64
	result, err := Apply(ApplyParams{
		Ctx: ctx, Registry: registryWith(t, fsys), Access: systemAccess(t), Edits: edits,
		Job:    ApplyJobParams{PresetName: "Warm", Photos: photos, Adjustments: warm},
		Report: func(p float64) { reported = append(reported, p) },
	})
	if err != nil || result.Saved != 50 || result.Copied != 0 {
		t.Fatalf("Apply = %+v, %v; want 50 saved", result, err)
	}
	if len(reported) != 50 || reported[49] != 1 {
		t.Fatalf("progress = %v", reported)
	}
	for p, sum := range sums {
		if sha256.Sum256(readAll(t, fsys, p)) == sum {
			t.Fatalf("%s was not edited", p)
		}
		kept := path.Join(path.Dir(p), storageutil.OriginalsDirName, path.Base(p))
		if sha256.Sum256(readAll(t, fsys, kept)) != sum {
			t.Fatalf("%s: the kept original's SHA-256 changed", p)
		}
	}
	// Reverting one leaves the others edited.
	if _, err := edits.Revert(photoeditutil.RevertParams{Ctx: ctx, FS: fsys, Path: "Trip/IMG_07.jpg"}); err != nil {
		t.Fatal(err)
	}
	if sha256.Sum256(readAll(t, fsys, "Trip/IMG_07.jpg")) != sums["Trip/IMG_07.jpg"] {
		t.Fatal("revert did not restore the original")
	}
	if sha256.Sum256(readAll(t, fsys, "Trip/IMG_08.jpg")) == sums["Trip/IMG_08.jpg"] {
		t.Fatal("reverting one photo reverted another")
	}
}

func TestApplyAsCopiesLeavesThePhotos(t *testing.T) {
	ctx := context.Background()
	fsys := newFiles(t)
	data := photoJPEG(t, 1)
	if err := fsys.Write(ctx, "a.jpg", bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	result, err := Apply(ApplyParams{
		Ctx: ctx, Registry: registryWith(t, fsys), Access: systemAccess(t), Edits: photoeditutil.NewStore(),
		Job: ApplyJobParams{Photos: []ApplyPhoto{{RelPath: "a.jpg"}}, Adjustments: warm, AsCopies: true},
	})
	if err != nil || result.Copied != 1 || result.Saved != 0 {
		t.Fatalf("Apply = %+v, %v", result, err)
	}
	if !bytes.Equal(readAll(t, fsys, "a.jpg"), data) {
		t.Fatal("a copy changed the photo")
	}
	if _, err := fsys.Stat(ctx, "a (edited).jpg"); err != nil {
		t.Fatalf("no copy: %v", err)
	}
}

func TestApplyGoesOnPastAFailure(t *testing.T) {
	ctx := context.Background()
	fsys := newFiles(t)
	if err := fsys.Write(ctx, "a.jpg", bytes.NewReader(photoJPEG(t, 2)), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	result, err := Apply(ApplyParams{
		Ctx: ctx, Registry: registryWith(t, fsys), Access: systemAccess(t), Edits: photoeditutil.NewStore(),
		Job: ApplyJobParams{Photos: []ApplyPhoto{{RelPath: "gone.jpg"}, {RelPath: "a.jpg"}}, Adjustments: warm},
	})
	var partial *PartialError
	if !errors.As(err, &partial) || partial.Failed != 1 || partial.Total != 2 {
		t.Fatalf("err = %v, want 1 of 2 failed", err)
	}
	if result.Saved != 1 || len(result.Failures) != 1 || result.Failures[0].Photo.RelPath != "gone.jpg" {
		t.Fatalf("result = %+v", result)
	}
}

func TestJobName(t *testing.T) {
	for _, tc := range []struct {
		job  ApplyJobParams
		want string
	}{
		{ApplyJobParams{PresetName: "Warm", Photos: make([]ApplyPhoto, 3)}, `Apply "Warm" to 3 photos`},
		{ApplyJobParams{PresetName: "Warm", Photos: make([]ApplyPhoto, 1)}, `Apply "Warm" to 1 photo`},
		{ApplyJobParams{Photos: make([]ApplyPhoto, 2)}, "Edit 2 photos"},
	} {
		if got := jobName(tc.job); got != tc.want {
			t.Errorf("jobName = %q, want %q", got, tc.want)
		}
	}
}

func TestApplyHandlerRefusesRetryAndRedactsPhotos(t *testing.T) {
	handler := NewApplyHandler(NewApplyHandlerParams{})
	raw, err := json.Marshal(ApplyJobParams{
		PresetName:  "Warm",
		Photos:      []ApplyPhoto{{Serial: "sd1", RelPath: "private/secret.jpg"}, {RelPath: "shared/a.jpg"}},
		Adjustments: warm,
		AsCopies:    true,
	})
	if err != nil {
		t.Fatal(err)
	}
	retryErr := handler.Validate(raw)
	if !errors.Is(retryErr, jobutil.ErrJobNotRetryable) || !errors.Is(retryErr, ErrRetryNotSupported) {
		t.Fatalf("Validate = %v, want ErrJobNotRetryable and ErrRetryNotSupported", retryErr)
	}
	if handler.RedactParams == nil {
		t.Fatal("RedactParams is nil")
	}
	redacted := handler.RedactParams(raw)
	if strings.Contains(string(redacted), "secret.jpg") || strings.Contains(string(redacted), `"photos"`) {
		t.Fatalf("RedactParams leaked photo paths: %s", redacted)
	}
	var got map[string]any
	if err := json.Unmarshal(redacted, &got); err != nil {
		t.Fatalf("decode redacted %s: %v", redacted, err)
	}
	if got["presetName"] != "Warm" || got["photoCount"] != float64(2) || got["asCopies"] != true {
		t.Fatalf("redacted = %+v", got)
	}
	if malformed := handler.RedactParams(json.RawMessage("not-json")); string(malformed) != "{}" {
		t.Fatalf("RedactParams on malformed JSON = %s, want {}", malformed)
	}
}
