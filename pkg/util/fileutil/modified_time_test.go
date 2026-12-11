package fileutil_test

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// newDatedRegistry is a registry whose internal namespace is a host directory
// holding photo.jpg and a folder, the way a device's files are kept.
func newDatedRegistry(t *testing.T) (vfs.Registry, vfs.VFS) {
	t.Helper()
	ctx := context.Background()
	fsys, err := vfstest.NewLocalVFS(t.TempDir(), vfs.FilesNamespace(""))
	if err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	if err := fsys.Write(ctx, "photo.jpg", strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(ctx, "folder"); err != nil {
		t.Fatal(err)
	}
	return registry, fsys
}

func TestSetModifiedTimeDatesTheFileAndAnnouncesIt(t *testing.T) {
	ctx := context.Background()
	registry, fsys := newDatedRegistry(t)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	want := time.Date(2015, 6, 1, 9, 30, 0, 0, time.UTC)

	result, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: bus, FilePath: "photo.jpg", ModifiedAt: want,
	})
	if err != nil {
		t.Fatalf("SetModifiedTime: %v", err)
	}
	if !result.Info.ModTime.Equal(want) {
		t.Errorf("result ModTime = %v, want %v", result.Info.ModTime, want)
	}
	info, err := fsys.Stat(ctx, "photo.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !info.ModTime.Equal(want) {
		t.Errorf("stat ModTime = %v, want %v", info.ModTime, want)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "photo.jpg" {
			t.Errorf("event = %+v, want an upload of photo.jpg", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}
}

func TestSetModifiedTimeNormalizesPathAndAllowsNilEventBus(t *testing.T) {
	ctx := context.Background()
	registry, fsys := newDatedRegistry(t)
	bus := eventbus.New()
	events, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()
	want := time.Date(2016, 7, 2, 10, 15, 0, 0, time.UTC)

	if _, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: bus, FilePath: "/photo.jpg", ModifiedAt: want,
	}); err != nil {
		t.Fatalf("SetModifiedTime(/photo.jpg): %v", err)
	}
	select {
	case evt := <-events:
		if evt.Kind != eventbus.EventUpload || evt.Path != "photo.jpg" {
			t.Errorf("event = %+v, want cleaned path photo.jpg", evt)
		}
	case <-time.After(time.Second):
		t.Error("no event published")
	}

	wantNilBus := time.Date(2017, 8, 3, 11, 20, 0, 0, time.UTC)
	if _, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
		Ctx: ctx, Registry: registry, EventBus: nil, FilePath: "photo.jpg", ModifiedAt: wantNilBus,
	}); err != nil {
		t.Fatalf("SetModifiedTime with nil EventBus: %v", err)
	}
	info, err := fsys.Stat(ctx, "photo.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if !info.ModTime.Equal(wantNilBus) {
		t.Errorf("stat ModTime = %v, want %v", info.ModTime, wantNilBus)
	}
}

func TestSetModifiedTimeRefusals(t *testing.T) {
	registry, _ := newDatedRegistry(t)
	memRegistry := vfs.NewRegistry()
	if err := memRegistry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfstest.NewMemVFS(vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	valid := time.Date(2015, 6, 1, 0, 0, 0, 0, time.UTC)
	var invalid *fileutil.InvalidRequestError
	var missing *fileutil.NotFoundError

	for name, tc := range map[string]struct {
		registry vfs.Registry
		path     string
		at       time.Time
		want     func(error) bool
	}{
		"folder":                  {registry, "folder", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"before 1970":             {registry, "photo.jpg", time.Date(1969, 12, 31, 0, 0, 0, 0, time.UTC), func(err error) bool { return errors.As(err, &invalid) }},
		"two days ahead":          {registry, "photo.jpg", time.Now().Add(48 * time.Hour), func(err error) bool { return errors.As(err, &invalid) }},
		"climbs out":              {registry, "../photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"trash":                   {registry, ".trash/x/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"leading slash trash":     {registry, "/.trash/x/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"versions dir":            {registry, ".quark-versions/photo.jpg/v1", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"leading slash originals": {registry, "/.quark-originals/photo.jpg", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"temp write file":         {registry, "folder/.vfs-write-123", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"empty path":              {registry, "", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"root slash":              {registry, "/", valid, func(err error) bool { return errors.As(err, &invalid) }},
		"missing":                 {registry, "gone.jpg", valid, func(err error) bool { return errors.As(err, &missing) }},
		"no mtime":                {memRegistry, "photo.jpg", valid, func(err error) bool { return errors.Is(err, fileutil.ErrModifiedTimeUnsupported) }},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := fileutil.SetModifiedTime(fileutil.SetModifiedTimeParams{
				Ctx: context.Background(), Registry: tc.registry, EventBus: eventbus.New(),
				FilePath: tc.path, ModifiedAt: tc.at,
			})
			if !tc.want(err) {
				t.Errorf("err = %v (%T)", err, err)
			}
		})
	}
}
