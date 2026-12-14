package versions

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// autoHistory gives the file at p a named version and then n auto versions,
// each AutoSnapshotInterval after the last.
func (f *fixture) autoHistory(t *testing.T, p string, n int) {
	t.Helper()
	f.write(t, p, "named")
	f.snapshot(t, p, KindNamed, "Keep")
	for i := range n {
		f.now = f.now.Add(AutoSnapshotInterval)
		f.write(t, p, strings.Repeat("x", i+1))
		f.snapshot(t, p, KindAuto, "")
	}
}

func (f *fixture) setRetention(t *testing.T, dir string, policy Policy) {
	t.Helper()
	if err := f.store.SetRetention(SetRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: dir, Policy: policy}); err != nil {
		t.Fatalf("SetRetention(%q, %+v): %v", dir, policy, err)
	}
}

func (f *fixture) restorable(t *testing.T) func(string) bool {
	t.Helper()
	restorable, err := sidecarutil.Restorable(f.ctx, f.fs.(vfs.Trasher))
	if err != nil {
		t.Fatal(err)
	}
	return restorable
}

func countKind(versions []Version, kind Kind) int {
	n := 0
	for _, v := range versions {
		if v.Kind == kind {
			n++
		}
	}
	return n
}

func TestRetention_AFolderPolicyBoundsItsFilesSnapshots(t *testing.T) {
	f := newFixture(t)
	f.write(t, "docs/a.qdoc", "")
	f.setRetention(t, "docs", Policy{MaxVersions: 3, MaxAgeDays: 30})
	f.autoHistory(t, "docs/a.qdoc", 6)
	f.autoHistory(t, "other/b.qdoc", 6)

	if got := countKind(f.list(t, "docs/a.qdoc"), KindAuto); got != 3 {
		t.Errorf("docs keeps %d autos, want its own 3", got)
	}
	if got := countKind(f.list(t, "other/b.qdoc"), KindAuto); got != 6 {
		t.Errorf("a folder without a policy kept %d autos, want all 6 under the default", got)
	}
	// The policy is a reserved file in the folder's store directory.
	if !f.exists("docs/" + storageutil.VersionsDirName + "/" + storageutil.VersionPolicyFileName) {
		t.Error("the policy is not stored beside the folder's versions")
	}
}

func TestRetention_PreviewCountsAndRemovesNothing_ApplyRemovesIt(t *testing.T) {
	f := newFixture(t)
	f.autoHistory(t, "docs/a.qdoc", 5)
	f.autoHistory(t, "docs/b.qdoc", 2)
	before := f.list(t, "docs/a.qdoc")

	policy := Policy{MaxVersions: 1, MaxAgeDays: 30}
	preview, err := f.store.PreviewRetention(PreviewRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs", Policy: policy})
	if err != nil {
		t.Fatal(err)
	}
	// a.qdoc loses 4 of its 5 autos and b.qdoc 1 of its 2: sizes 1..4 and 1.
	want := Usage{Files: 2, Versions: 5, Bytes: 1 + 2 + 3 + 4 + 1}
	if preview != want {
		t.Fatalf("preview = %+v, want %+v", preview, want)
	}
	if len(f.list(t, "docs/a.qdoc")) != len(before) {
		t.Fatal("a preview removed versions")
	}

	// Setting the policy removes nothing either: the job does.
	f.setRetention(t, "docs", policy)
	if len(f.list(t, "docs/a.qdoc")) != len(before) {
		t.Fatal("setting a policy removed versions in the request")
	}
	removed, err := f.store.ApplyRetention(ApplyRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs"})
	if err != nil {
		t.Fatal(err)
	}
	if removed != want {
		t.Errorf("applied = %+v, want what the preview said, %+v", removed, want)
	}
	after := f.list(t, "docs/a.qdoc")
	if len(after) != 2 || after[0].ID != before[0].ID || countKind(after, KindNamed) != 1 {
		t.Errorf("after = %+v, want the newest and the named version", after)
	}
}

func TestRetention_NeverRemovesTheNewestOrANamedVersion(t *testing.T) {
	f := newFixture(t)
	f.autoHistory(t, "a.qdoc", 3)
	newest := f.list(t, "a.qdoc")[0]
	f.now = f.now.Add(MaxAutoAge * 4)
	f.setRetention(t, "", Policy{MaxVersions: 1, MaxAgeDays: 1})
	if _, err := f.store.ApplyRetention(ApplyRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: ""}); err != nil {
		t.Fatal(err)
	}
	after := f.list(t, "a.qdoc")
	if len(after) != 2 || after[0].ID != newest.ID || after[1].Kind != KindNamed {
		t.Errorf("after = %+v, want the newest, though it is past the age, and the named", after)
	}
}

func TestRetention_KeepsATrashedFilesHistoryAndFreesAnOrphans(t *testing.T) {
	f := newFixture(t)
	f.autoHistory(t, "docs/trashed.qdoc", 2)
	f.autoHistory(t, "docs/gone.qdoc", 2)
	if _, err := f.fs.(vfs.Trasher).Trash(f.ctx, []string{"docs/trashed.qdoc"}, vfs.TrashOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(f.filesDir, "docs", "gone.qdoc")); err != nil {
		t.Fatal(err)
	}
	gone := f.list(t, "docs/gone.qdoc")
	restorable := f.restorable(t)

	removed, err := f.store.ApplyRetention(ApplyRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs", Restorable: restorable})
	if err != nil {
		t.Fatal(err)
	}
	if removed.Files != 1 || removed.DeletedFiles != 1 || removed.Versions != len(gone) {
		t.Errorf("removed = %+v, want the %d versions of the one file gone for good", removed, len(gone))
	}
	if len(f.list(t, "docs/gone.qdoc")) != 0 {
		t.Error("the history of a file gone for good was kept")
	}
	if len(f.list(t, "docs/trashed.qdoc")) != 3 {
		t.Error("the history of a file in the trash was touched")
	}

	// Once the trash is emptied the next run frees it as well.
	if _, err := trash.Empty(trash.EmptyParams{Device: trash.Device{Registry: f.registry}}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.store.ApplyRetention(ApplyRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs", Restorable: f.restorable(t)}); err != nil {
		t.Fatal(err)
	}
	if len(f.list(t, "docs/trashed.qdoc")) != 0 {
		t.Error("emptying the trash left the file's history behind")
	}
}

func TestRetention_ReportsUsageAndTheDefault(t *testing.T) {
	f := newFixture(t)
	f.autoHistory(t, "docs/a.qdoc", 2)
	f.autoHistory(t, "docs/b.qdoc", 1)
	res, err := f.store.Retention(RetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "/docs/"})
	if err != nil {
		t.Fatal(err)
	}
	want := Usage{Files: 2, Versions: 5, Bytes: 5 + 1 + 2 + 5 + 1}
	if res.Custom || res.Policy != DefaultPolicy || res.Usage != want {
		t.Fatalf("retention = %+v, want the default and %+v", res, want)
	}

	f.setRetention(t, "docs", Policy{MaxVersions: 10, MaxAgeDays: 7})
	if res, _ := f.store.Retention(RetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs"}); !res.Custom || res.Policy.MaxVersions != 10 {
		t.Errorf("retention = %+v, want the folder's own", res)
	}
	// Setting the default back removes the file, so the folder follows it.
	f.setRetention(t, "docs", DefaultPolicy)
	if f.exists("docs/" + storageutil.VersionsDirName + "/" + storageutil.VersionPolicyFileName) {
		t.Error("the default left a policy file behind")
	}
}

func TestRetention_RefusesBadPoliciesAndPaths(t *testing.T) {
	f := newFixture(t)
	f.write(t, "docs/a.qdoc", "a")
	for _, policy := range []Policy{
		{MaxVersions: 0, MaxAgeDays: 30},
		{MaxVersions: MaxPolicyVersions + 1, MaxAgeDays: 30},
		{MaxVersions: 5, MaxAgeDays: 0},
		{MaxVersions: 5, MaxAgeDays: MaxPolicyAgeDays + 1},
	} {
		if err := f.store.SetRetention(SetRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs", Policy: policy}); !errors.Is(err, ErrInvalidPolicy) {
			t.Errorf("SetRetention(%+v) = %v, want ErrInvalidPolicy", policy, err)
		}
	}
	good := Policy{MaxVersions: 5, MaxAgeDays: 5}
	for dir, want := range map[string]error{
		"docs/a.qdoc":                         ErrNotAFolder,
		"missing":                             ErrNotFound,
		"docs/" + storageutil.VersionsDirName: ErrInvalidPath,
		"../outside":                          ErrNotFound,
	} {
		if err := f.store.SetRetention(SetRetentionParams{Ctx: f.ctx, FS: f.fs, Dir: dir, Policy: good}); !errors.Is(err, want) {
			t.Errorf("SetRetention(%q) = %v, want %v", dir, err, want)
		}
	}

	// A policy file nobody could have written is ignored for the default.
	f.setRetention(t, "docs", good)
	body, _ := json.Marshal(Policy{MaxVersions: -4, MaxAgeDays: 9})
	if err := os.WriteFile(filepath.Join(f.filesDir, "docs", storageutil.VersionsDirName, storageutil.VersionPolicyFileName), body, 0o644); err != nil {
		t.Fatal(err)
	}
	if res, _ := f.store.Retention(RetentionParams{Ctx: f.ctx, FS: f.fs, Dir: "docs"}); res.Custom || res.Policy != DefaultPolicy {
		t.Errorf("retention = %+v, want the default for a bad file", res)
	}
}
