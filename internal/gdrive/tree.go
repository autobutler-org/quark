package gdrive

import (
	"fmt"
	"path"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"golang.org/x/text/unicode/norm"
)

const (
	// maxRelativePathBytes bounds the full sanitized relative path inside the
	// import folder so deeply nested Drive trees stay safe on ext4 and exFAT.
	maxRelativePathBytes = 1024
	// shortIDLen is the length of the Drive file ID suffix added when a name is
	// disambiguated or shortened.
	shortIDLen = 8
	// unsafePathChars lists characters rejected on FAT, exFAT, Windows, or
	// POSIX paths.
	unsafePathChars = `/\:*?"<>|`
)

// ShortcutDetails is the Google Drive v3 shortcutDetails metadata object.
type ShortcutDetails struct {
	TargetID       string `json:"targetId"`
	TargetMimeType string `json:"targetMimeType"`
}

// DriveFile is one item returned by Google Drive API v3 files.list.
type DriveFile struct {
	ID              string           `json:"id"`
	Name            string           `json:"name"`
	MimeType        string           `json:"mimeType"`
	Parents         []string         `json:"parents"`
	Size            string           `json:"size"`
	MD5Checksum     string           `json:"md5Checksum"`
	HeadRevisionID  string           `json:"headRevisionId"`
	ModifiedTime    string           `json:"modifiedTime"`
	ShortcutDetails *ShortcutDetails `json:"shortcutDetails"`
}

// SizeBytes returns the parsed integer byte size of f, or 0 when absent.
func (f DriveFile) SizeBytes() int64 {
	if f.Size == "" {
		return 0
	}
	n, err := strconv.ParseInt(f.Size, 10, 64)
	if err != nil || n < 0 {
		return 0
	}
	return n
}

// ExportSpec describes the target MIME type and extension for a Google Workspace
// native file exported via files.download.
type ExportSpec struct {
	TargetMimeType string
	Extension      string
	TypeLabel      string
}

// LookupExportSpec returns the export specification for a Google Workspace file
// MIME type supported by files.download.
func LookupExportSpec(mimeType string) (ExportSpec, bool) {
	switch mimeType {
	case MimeDocument:
		return ExportSpec{TargetMimeType: ExportMimeDocx, Extension: ".docx", TypeLabel: "Google Doc"}, true
	case MimeSpreadsheet:
		return ExportSpec{TargetMimeType: ExportMimeXlsx, Extension: ".xlsx", TypeLabel: "Google Sheet"}, true
	case MimePresentation:
		return ExportSpec{TargetMimeType: ExportMimePptx, Extension: ".pptx", TypeLabel: "Google Slides"}, true
	case MimeDrawing:
		return ExportSpec{TargetMimeType: ExportMimeSvg, Extension: ".svg", TypeLabel: "Google Drawing"}, true
	case MimeVid:
		return ExportSpec{TargetMimeType: ExportMimeMp4, Extension: ".mp4", TypeLabel: "Google Vid"}, true
	default:
		return ExportSpec{}, false
	}
}

// SkippedGoogleTypeLabel reports whether mimeType is a non-exportable Google
// Workspace type that must be skipped and listed in Import report.txt.
func SkippedGoogleTypeLabel(mimeType string) (string, bool) {
	if _, exportable := LookupExportSpec(mimeType); exportable {
		return "", false
	}
	switch mimeType {
	case MimeForm:
		return "Google Form", true
	case MimeSite:
		return "Google Site", true
	case MimeMap:
		return "Google My Maps", true
	case MimeJam:
		return "Google Jamboard", true
	case MimeScript:
		return "Google Apps Script", true
	}
	if strings.HasPrefix(mimeType, MimeGooglePrefix) && mimeType != MimeFolder && mimeType != MimeShortcut {
		return mimeType, true
	}
	return "", false
}

// PlannedFile is one file scheduled for download or Workspace conversion.
type PlannedFile struct {
	File        DriveFile
	RelPath     string
	IsWorkspace bool
	Export      ExportSpec
}

// RenamedItem records a folder or file whose Drive name was rewritten for
// filesystem safety, collision avoidance, or path length.
type RenamedItem struct {
	FileID       string
	OriginalName string
	FinalPath    string
	Reason       string
}

// SkippedItem records a Drive item intentionally skipped during import.
type SkippedItem struct {
	FileID   string
	Name     string
	MimeType string
	Reason   string
}

// ShortcutRecord records a Drive shortcut encountered during import.
type ShortcutRecord struct {
	FileID     string
	Name       string
	TargetID   string
	TargetPath string
	Reason     string
}

// ImportPlan is the complete deterministic tree and transfer plan derived from
// a single paginated files.list response.
type ImportPlan struct {
	Folders        []string
	Files          []PlannedFile
	Renames        []RenamedItem
	Skipped        []SkippedItem
	Shortcuts      []ShortcutRecord
	BlobBytesTotal int64
}

// BuildPlan constructs the deterministic folder tree, transfer list, renames,
// skips, and shortcut records from a flat files.list slice using parent IDs.
func BuildPlan(items []DriveFile) ImportPlan {
	sorted := slices.Clone(items)
	slices.SortFunc(sorted, func(a, b DriveFile) int {
		if c := strings.Compare(a.ID, b.ID); c != 0 {
			return c
		}
		return strings.Compare(a.Name, b.Name)
	})

	byID := make(map[string]DriveFile, len(sorted))
	foldersByID := make(map[string]DriveFile)
	for _, item := range sorted {
		byID[item.ID] = item
		if item.MimeType == MimeFolder {
			foldersByID[item.ID] = item
		}
	}

	// Compute deterministic depth for each folder so parents are placed before
	// children, guarding against cycles.
	folderDepth := func(id string) int {
		seen := map[string]bool{id: true}
		depth := 0
		cur := id
		for {
			f, ok := foldersByID[cur]
			if !ok || len(f.Parents) == 0 {
				return depth
			}
			parentID := f.Parents[0]
			if _, inTree := foldersByID[parentID]; !inTree || seen[parentID] {
				return depth
			}
			seen[parentID] = true
			cur = parentID
			depth++
		}
	}

	folders := make([]DriveFile, 0, len(foldersByID))
	for _, f := range foldersByID {
		folders = append(folders, f)
	}
	slices.SortFunc(folders, func(a, b DriveFile) int {
		if da, db := folderDepth(a.ID), folderDepth(b.ID); da != db {
			return da - db
		}
		if c := strings.Compare(storageutil.FoldName(a.Name), storageutil.FoldName(b.Name)); c != 0 {
			return c
		}
		return strings.Compare(a.ID, b.ID)
	})

	var plan ImportPlan
	folderPaths := make(map[string]string, len(folders))
	usedInDir := map[string]map[string]bool{}
	claimName := func(dir, name string) bool {
		if usedInDir[dir] == nil {
			usedInDir[dir] = map[string]bool{}
		}
		folded := storageutil.FoldName(name)
		if usedInDir[dir][folded] {
			return false
		}
		usedInDir[dir][folded] = true
		return true
	}

	for _, folder := range folders {
		parentPath := ""
		if len(folder.Parents) > 0 {
			if p, ok := folderPaths[folder.Parents[0]]; ok {
				parentPath = p
			}
		}
		finalName, reason := sanitizeComponent(folder.Name, folder.ID, "", parentPath, true, claimName)
		relPath := joinRel(parentPath, finalName)
		folderPaths[folder.ID] = relPath
		plan.Folders = append(plan.Folders, relPath)
		if reason != "" {
			plan.Renames = append(plan.Renames, RenamedItem{
				FileID:       folder.ID,
				OriginalName: folder.Name,
				FinalPath:    relPath,
				Reason:       reason,
			})
		}
	}

	// Process files in deterministic order so collisions always resolve the same
	// way across resumes.
	fileOrder := make([]DriveFile, 0, len(sorted))
	var shortcuts []DriveFile
	for _, item := range sorted {
		switch item.MimeType {
		case MimeFolder:
			continue
		case MimeShortcut:
			shortcuts = append(shortcuts, item)
		default:
			fileOrder = append(fileOrder, item)
		}
	}
	slices.SortFunc(fileOrder, func(a, b DriveFile) int {
		if c := strings.Compare(storageutil.FoldName(a.Name), storageutil.FoldName(b.Name)); c != 0 {
			return c
		}
		return strings.Compare(a.ID, b.ID)
	})

	importedPathByID := make(map[string]string, len(fileOrder)+len(folderPaths))
	for id, p := range folderPaths {
		importedPathByID[id] = p
	}

	for _, item := range fileOrder {
		if label, skipped := SkippedGoogleTypeLabel(item.MimeType); skipped {
			plan.Skipped = append(plan.Skipped, SkippedItem{
				FileID:   item.ID,
				Name:     item.Name,
				MimeType: item.MimeType,
				Reason:   fmt.Sprintf("%s cannot be exported as a file", label),
			})
			continue
		}

		parentPath := ""
		if len(item.Parents) > 0 {
			if p, ok := folderPaths[item.Parents[0]]; ok {
				parentPath = p
			}
		}

		spec, isWorkspace := LookupExportSpec(item.MimeType)
		desiredExt := ""
		if isWorkspace {
			desiredExt = spec.Extension
		}
		finalName, reason := sanitizeComponent(item.Name, item.ID, desiredExt, parentPath, false, claimName)
		relPath := joinRel(parentPath, finalName)
		if reason != "" {
			plan.Renames = append(plan.Renames, RenamedItem{
				FileID:       item.ID,
				OriginalName: item.Name,
				FinalPath:    relPath,
				Reason:       reason,
			})
		}
		pf := PlannedFile{
			File:        item,
			RelPath:     relPath,
			IsWorkspace: isWorkspace,
			Export:      spec,
		}
		plan.Files = append(plan.Files, pf)
		importedPathByID[item.ID] = relPath
		if !isWorkspace {
			plan.BlobBytesTotal += item.SizeBytes()
		}
	}

	// Resolve shortcuts without following outside this import and without ever
	// duplicating a file already in the tree.
	for _, sc := range shortcuts {
		targetID := ""
		if sc.ShortcutDetails != nil {
			targetID = sc.ShortcutDetails.TargetID
		}
		if targetID == "" {
			plan.Shortcuts = append(plan.Shortcuts, ShortcutRecord{
				FileID: sc.ID,
				Name:   sc.Name,
				Reason: "shortcut had no target ID",
			})
			continue
		}
		if targetPath, ok := importedPathByID[targetID]; ok {
			plan.Shortcuts = append(plan.Shortcuts, ShortcutRecord{
				FileID:     sc.ID,
				Name:       sc.Name,
				TargetID:   targetID,
				TargetPath: targetPath,
				Reason:     fmt.Sprintf("resolved to already-imported item %q; not duplicated", targetPath),
			})
			continue
		}
		if _, inListing := byID[targetID]; inListing {
			plan.Shortcuts = append(plan.Shortcuts, ShortcutRecord{
				FileID:   sc.ID,
				Name:     sc.Name,
				TargetID: targetID,
				Reason:   "target was skipped during import",
			})
			continue
		}
		plan.Shortcuts = append(plan.Shortcuts, ShortcutRecord{
			FileID:   sc.ID,
			Name:     sc.Name,
			TargetID: targetID,
			Reason:   "target is outside My Drive (not owned by this account or in Shared drives)",
		})
	}

	return plan
}

func joinRel(dir, name string) string {
	if dir == "" {
		return name
	}
	return dir + "/" + name
}

func shortFileID(id string) string {
	cleaned := strings.Map(func(r rune) rune {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			return r
		}
		return -1
	}, id)
	if cleaned == "" {
		return "id"
	}
	if len(cleaned) > shortIDLen {
		return cleaned[:shortIDLen]
	}
	return cleaned
}

func sanitizeComponent(
	rawName, fileID, requiredExt, parentPath string,
	isDir bool,
	claim func(dir, name string) bool,
) (finalName string, renameReason string) {
	original := norm.NFC.String(rawName)
	var reasons []string

	// Replace characters rejected by filesystems or path separators.
	replaced := false
	cleaned := strings.Map(func(r rune) rune {
		if r < ' ' || r == 0x7f || strings.ContainsRune(unsafePathChars, r) {
			replaced = true
			return '_'
		}
		return r
	}, original)
	if replaced {
		reasons = append(reasons, "invalid filesystem characters")
	}

	// Trim trailing dots and spaces (rejected on FAT/exFAT/Windows).
	trimmed := strings.TrimRight(cleaned, ". ")
	if trimmed != cleaned {
		reasons = append(reasons, "trailing dots or spaces")
		cleaned = trimmed
	}

	// Guard against empty names, "." / "..", and Quark-internal / report names.
	if cleaned == "" || cleaned == "." || cleaned == ".." {
		reasons = append(reasons, "reserved or empty name")
		if isDir {
			cleaned = "folder"
		} else {
			cleaned = "file"
		}
	}
	if storageutil.IsInternalName(cleaned) || (parentPath == "" && strings.EqualFold(cleaned, ReportName)) {
		reasons = append(reasons, "reserved Quark name")
	}

	// Ensure Workspace exports carry the target extension.
	if requiredExt != "" && !strings.HasSuffix(strings.ToLower(cleaned), strings.ToLower(requiredExt)) {
		cleaned += requiredExt
	}

	// Determine maximum byte budget for this component given parentPath length.
	maxBytes := storageutil.MaxFileNameBytes
	if parentPath != "" {
		remaining := maxRelativePathBytes - len(parentPath) - 1
		if remaining < maxBytes {
			maxBytes = max(remaining, 32)
		}
	}

	needsSuffix := len(reasons) > 0
	if len(cleaned) > maxBytes {
		reasons = append(reasons, "path or file name too long")
		needsSuffix = true
	}

	suffix := "_" + shortFileID(fileID)
	candidate := cleaned
	if needsSuffix {
		candidate = appendIDSuffix(cleaned, suffix, requiredExt, maxBytes)
	} else if len(candidate) > maxBytes {
		candidate = appendIDSuffix(cleaned, suffix, requiredExt, maxBytes)
	}

	if claim(parentPath, candidate) {
		if len(reasons) > 0 {
			return candidate, strings.Join(reasons, "; ")
		}
		return candidate, ""
	}

	// Same-folder collision: add short file ID suffix (and numeric counter if
	// two colliding IDs share the same prefix).
	reasons = append(reasons, "same-folder name collision")
	if !needsSuffix {
		candidate = appendIDSuffix(cleaned, suffix, requiredExt, maxBytes)
		if claim(parentPath, candidate) {
			return candidate, strings.Join(reasons, "; ")
		}
	}
	for n := 2; n < 10000; n++ {
		numbered := appendIDSuffix(cleaned, fmt.Sprintf("%s_%d", suffix, n), requiredExt, maxBytes)
		if claim(parentPath, numbered) {
			return numbered, strings.Join(reasons, "; ")
		}
	}
	// Fallback guaranteed unique with full ID.
	fallback := appendIDSuffix("item", "_"+shortFileID(fileID)+"_"+strconv.Itoa(len(fileID)), requiredExt, maxBytes)
	claim(parentPath, fallback)
	return fallback, strings.Join(reasons, "; ")
}

func appendIDSuffix(name, suffix, requiredExt string, maxBytes int) string {
	ext := requiredExt
	if ext == "" {
		ext = path.Ext(name)
		if len(ext) >= maxBytes/2 {
			ext = ""
		}
	}
	stem := name
	if ext != "" && strings.HasSuffix(strings.ToLower(name), strings.ToLower(ext)) {
		stem = name[:len(name)-len(ext)]
	}
	stem = strings.TrimRight(stem, ". ")
	if stem == "" || stem == "." || stem == ".." {
		stem = "file"
	}
	budget := maxBytes - len(suffix) - len(ext)
	if budget < 1 {
		budget = 1
	}
	stem = truncateUTF8(stem, budget)
	return stem + suffix + ext
}

func truncateUTF8(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	n := maxBytes
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	if n == 0 {
		return "f"
	}
	return s[:n]
}
