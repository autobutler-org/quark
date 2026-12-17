package gdrive

import (
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestBuildPlanTreeSanitizationAndShortcuts(t *testing.T) {
	longName := strings.Repeat("a", 270) + ".txt"
	items := []DriveFile{
		{ID: "folder-root-1", Name: "Projects", MimeType: MimeFolder, Parents: []string{"my-drive-root"}},
		// Duplicate folder name in same parent.
		{ID: "folder-root-2", Name: "Projects", MimeType: MimeFolder, Parents: []string{"my-drive-root"}},
		// Nested folder with invalid characters and trailing dots/spaces.
		{ID: "folder-sub", Name: "Q1: Reports.. ", MimeType: MimeFolder, Parents: []string{"folder-root-1"}},
		// Folder named ".." must be sanitized.
		{ID: "folder-parent-dots", Name: "..", MimeType: MimeFolder, Parents: []string{"folder-root-1"}},
		// Two files with the exact same name in the same folder.
		{ID: "file-dup-1", Name: "notes.txt", MimeType: "text/plain", Size: "120", MD5Checksum: "aaa", Parents: []string{"folder-root-1"}},
		{ID: "file-dup-2", Name: "notes.txt", MimeType: "text/plain", Size: "240", MD5Checksum: "bbb", Parents: []string{"folder-root-1"}},
		// Workspace exports.
		{ID: "doc-1", Name: "Roadmap", MimeType: MimeDocument, Parents: []string{"folder-sub"}},
		{ID: "sheet-1", Name: "Budget", MimeType: MimeSpreadsheet, Parents: []string{"folder-sub"}},
		{ID: "slide-1", Name: "Deck", MimeType: MimePresentation, Parents: []string{"folder-sub"}},
		{ID: "draw-1", Name: "Diagram", MimeType: MimeDrawing, Parents: []string{"folder-sub"}},
		{ID: "vid-1", Name: "Demo Reel", MimeType: MimeVid, Parents: []string{"folder-sub"}},
		// Overlong file name.
		{ID: "file-long-9999", Name: longName, MimeType: "text/plain", Size: "50", Parents: []string{"folder-root-1"}},
		// Reserved dot name.
		{ID: "file-dot", Name: ".", MimeType: "text/plain", Size: "10", Parents: []string{"folder-root-1"}},
		// Skipped Google native types.
		{ID: "form-1", Name: "Survey", MimeType: MimeForm, Parents: []string{"folder-root-1"}},
		{ID: "site-1", Name: "Intranet", MimeType: MimeSite, Parents: []string{"folder-root-1"}},
		{ID: "map-1", Name: "Trip Map", MimeType: MimeMap, Parents: []string{"folder-root-1"}},
		{ID: "jam-1", Name: "Whiteboard", MimeType: MimeJam, Parents: []string{"folder-root-1"}},
		{ID: "script-1", Name: "Automation", MimeType: MimeScript, Parents: []string{"folder-root-1"}},
		// Shortcut pointing to a file already in this import (must NOT duplicate).
		{
			ID:       "sc-internal",
			Name:     "Roadmap shortcut",
			MimeType: MimeShortcut,
			Parents:  []string{"folder-root-1"},
			ShortcutDetails: &ShortcutDetails{
				TargetID:       "doc-1",
				TargetMimeType: MimeDocument,
			},
		},
		// Shortcut pointing outside My Drive (must NOT follow).
		{
			ID:       "sc-external",
			Name:     "Shared team doc",
			MimeType: MimeShortcut,
			Parents:  []string{"folder-root-1"},
			ShortcutDetails: &ShortcutDetails{
				TargetID:       "someone-elses-file-id",
				TargetMimeType: MimeDocument,
			},
		},
	}

	plan := BuildPlan(items)

	// 4 folders created, with unique folded paths.
	if len(plan.Folders) != 4 {
		t.Fatalf("len(Folders) = %d, want 4: %v", len(plan.Folders), plan.Folders)
	}
	seenFolders := map[string]bool{}
	for _, f := range plan.Folders {
		folded := storageutil.FoldName(f)
		if seenFolders[folded] {
			t.Fatalf("duplicate folder path %q in %v", f, plan.Folders)
		}
		seenFolders[folded] = true
	}

	// 9 transferable files: 4 blobs + 5 Workspace exports. Shortcuts are NOT duplicated.
	if len(plan.Files) != 9 {
		t.Fatalf("len(Files) = %d, want 9", len(plan.Files))
	}
	if plan.BlobBytesTotal != 120+240+50+10 {
		t.Errorf("BlobBytesTotal = %d, want 420", plan.BlobBytesTotal)
	}

	// Verify Workspace export specs and extensions.
	byID := map[string]PlannedFile{}
	for _, pf := range plan.Files {
		byID[pf.File.ID] = pf
		if len(pf.RelPath) == 0 || strings.ContainsAny(pf.RelPath, `:*?"<>|\`) {
			t.Errorf("unsafe RelPath %q for %s", pf.RelPath, pf.File.ID)
		}
		for _, seg := range strings.Split(pf.RelPath, "/") {
			if len(seg) > storageutil.MaxFileNameBytes {
				t.Errorf("segment %q exceeds %d bytes", seg, storageutil.MaxFileNameBytes)
			}
			if seg == "." || seg == ".." || strings.HasSuffix(seg, ".") || strings.HasSuffix(seg, " ") {
				t.Errorf("invalid segment %q in %q", seg, pf.RelPath)
			}
		}
	}

	for id, want := range map[string]struct {
		ext  string
		mime string
	}{
		"doc-1":   {".docx", ExportMimeDocx},
		"sheet-1": {".xlsx", ExportMimeXlsx},
		"slide-1": {".pptx", ExportMimePptx},
		"draw-1":  {".svg", ExportMimeSvg},
		"vid-1":   {".mp4", ExportMimeMp4},
	} {
		pf, ok := byID[id]
		if !ok || !pf.IsWorkspace {
			t.Fatalf("missing workspace file %s", id)
		}
		if !strings.HasSuffix(pf.RelPath, want.ext) || pf.Export.TargetMimeType != want.mime {
			t.Errorf("%s -> path=%q mime=%q, want ext %s mime %s", id, pf.RelPath, pf.Export.TargetMimeType, want.ext, want.mime)
		}
	}

	// Duplicate notes.txt files must not share a path and second must have a short ID suffix.
	p1, p2 := byID["file-dup-1"].RelPath, byID["file-dup-2"].RelPath
	if p1 == p2 {
		t.Fatalf("duplicate files collided on %q", p1)
	}
	if !strings.Contains(p2, "file-dup") {
		t.Errorf("colliding file path %q should contain short file ID suffix", p2)
	}

	// 5 skipped Google types.
	if len(plan.Skipped) != 5 {
		t.Fatalf("len(Skipped) = %d, want 5: %+v", len(plan.Skipped), plan.Skipped)
	}

	// 2 shortcuts recorded: one resolved (not duplicated), one external (not followed).
	if len(plan.Shortcuts) != 2 {
		t.Fatalf("len(Shortcuts) = %d, want 2: %+v", len(plan.Shortcuts), plan.Shortcuts)
	}
	var foundInternal, foundExternal bool
	for _, sc := range plan.Shortcuts {
		if sc.FileID == "sc-internal" {
			foundInternal = true
			if sc.TargetPath == "" || !strings.Contains(sc.Reason, "not duplicated") {
				t.Errorf("internal shortcut = %+v, want resolved TargetPath and not duplicated reason", sc)
			}
		}
		if sc.FileID == "sc-external" {
			foundExternal = true
			if sc.TargetPath != "" || !strings.Contains(sc.Reason, "outside My Drive") {
				t.Errorf("external shortcut = %+v, want empty TargetPath and outside My Drive reason", sc)
			}
		}
	}
	if !foundInternal || !foundExternal {
		t.Fatalf("missing expected shortcuts: %+v", plan.Shortcuts)
	}

	// Renames recorded for duplicate folder, invalid chars, "..", ".", duplicate file, and overlong name.
	if len(plan.Renames) < 6 {
		t.Errorf("len(Renames) = %d, want >= 6: %+v", len(plan.Renames), plan.Renames)
	}
}
