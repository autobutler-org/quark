package usersettingsutil

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// Folder modes a FolderFilter accepts (#4172). The empty mode is
// FolderModeExclude, so a filter written before a mode was chosen leaves out
// its folders.
const (
	// FolderModeExclude lists everything except the filter's folders.
	FolderModeExclude = "exclude"
	// FolderModeInclude lists only what is in the filter's folders.
	FolderModeInclude = "include"
)

// MaxFolderRules caps the folders one FolderFilter names, and
// MaxFolderRulePathBytes the length of each one's path, so an account's
// settings stay small.
const (
	MaxFolderRules         = 100
	MaxFolderRulePathBytes = 1024
)

// ErrInvalidFolderFilter reports a FolderFilter its Validate refuses.
var ErrInvalidFolderFilter = errors.New("invalid photo folders")

// FolderRule names one folder on one device. A rule covers the folder and
// everything beneath it.
type FolderRule struct {
	// Serial is the device, empty for the internal drive.
	Serial string `json:"serial"`
	// Path is the folder, relative to the device's files and without a
	// leading slash. Empty is the whole device.
	Path string `json:"path"`
}

// FolderFilter is the folders one account lets into Photos (#4172): every
// folder except Folders, or only Folders. It shapes All photos, search and
// the month sections; Files, albums and duplicates do not read it. A nil
// filter, or one with no folders, lets everything in, whatever its mode.
type FolderFilter struct {
	// Mode is FolderModeExclude (also the empty string) or FolderModeInclude.
	Mode string `json:"mode,omitempty"`
	// Folders are the rules, each at most once.
	Folders []FolderRule `json:"folders,omitempty"`
}

// Active reports whether the filter leaves anything out of Photos.
func (f *FolderFilter) Active() bool {
	return f != nil && len(f.Folders) > 0
}

// Keeps reports whether the file at relPath on the device serial belongs in
// Photos.
func (f *FolderFilter) Keeps(serial, relPath string) bool {
	if !f.Active() {
		return true
	}
	p := accessutil.Canonical(relPath)
	inside := slices.ContainsFunc(f.Folders, func(r FolderRule) bool {
		return r.Serial == serial && covers(r.Path, p)
	})
	return inside == (f.Mode == FolderModeInclude)
}

// Normalize writes every rule's path the way Keeps compares it: cleaned, with
// no leading or trailing slash. A path that climbs out of the device becomes
// the device's top.
func (f *FolderFilter) Normalize() {
	if f == nil {
		return
	}
	for i := range f.Folders {
		f.Folders[i].Path = accessutil.Canonical(f.Folders[i].Path)
	}
}

// Validate refuses an unknown mode, more than MaxFolderRules folders, a path
// longer than MaxFolderRulePathBytes or not written as Normalize writes it,
// and a folder named twice, each as ErrInvalidFolderFilter. A nil filter is
// valid.
func (f *FolderFilter) Validate() error {
	if f == nil {
		return nil
	}
	if f.Mode != "" && f.Mode != FolderModeExclude && f.Mode != FolderModeInclude {
		return fmt.Errorf("%w: unknown mode %q", ErrInvalidFolderFilter, f.Mode)
	}
	if len(f.Folders) > MaxFolderRules {
		return fmt.Errorf("%w: more than %d folders", ErrInvalidFolderFilter, MaxFolderRules)
	}
	for i, r := range f.Folders {
		if len(r.Path) > MaxFolderRulePathBytes {
			return fmt.Errorf("%w: a folder path is longer than %d bytes", ErrInvalidFolderFilter, MaxFolderRulePathBytes)
		}
		if r.Path != accessutil.Canonical(r.Path) {
			return fmt.Errorf("%w: folder %q is not a clean relative path", ErrInvalidFolderFilter, r.Path)
		}
		if slices.Contains(f.Folders[:i], r) {
			return fmt.Errorf("%w: folder %q is listed twice", ErrInvalidFolderFilter, r.Path)
		}
	}
	return nil
}

// move points every rule on oldPath, or beneath it, at where it went, and
// reports whether any did. A rule that lands on a folder another rule already
// names is dropped.
func (f *FolderFilter) move(oldSerial, oldPath, newSerial, newPath string) bool {
	if f == nil {
		return false
	}
	moved := false
	folders := make([]FolderRule, 0, len(f.Folders))
	for _, r := range f.Folders {
		if r.Serial == oldSerial && covers(oldPath, r.Path) {
			r = FolderRule{Serial: newSerial, Path: strings.TrimPrefix(newPath+strings.TrimPrefix(r.Path, oldPath), "/")}
			moved = true
		}
		if !slices.Contains(folders, r) {
			folders = append(folders, r)
		}
	}
	f.Folders = folders
	return moved
}

// covers reports whether the folder dir is p or holds it. The empty dir is a
// device's top, which holds everything.
func covers(dir, p string) bool {
	return dir == "" || p == dir || strings.HasPrefix(p, dir+"/")
}

// PhotoFoldersSettingsKey is the field of an account's settings row, in the
// user_settings table, that holds its FolderFilter. usersettingsutil.Settings
// names its field after it.
const PhotoFoldersSettingsKey = "photoFolders"

// MoveFolderRulesParams describes a file or folder that moved.
type MoveFolderRulesParams struct {
	Ctx     context.Context
	Queries db.Querier
	// OldSerial and NewSerial are the devices, empty for the internal one.
	OldSerial string
	OldPath   string
	NewSerial string
	NewPath   string
}

// MoveFolderRulesResult counts the accounts whose filter changed.
type MoveFolderRulesResult struct {
	Accounts int
}

// MoveFolderRules keeps every account's photo folders pointed at a folder
// that was moved or renamed in Files (#4172). Only each row's photoFolders
// field is rewritten; the rest is written back as it was stored, fields a
// newer build wrote included.
func MoveFolderRules(params MoveFolderRulesParams) (MoveFolderRulesResult, error) {
	oldPath, newPath := accessutil.Canonical(params.OldPath), accessutil.Canonical(params.NewPath)
	if params.Queries == nil || oldPath == "" || newPath == "" ||
		(params.OldSerial == params.NewSerial && oldPath == newPath) {
		return MoveFolderRulesResult{}, nil
	}
	rows, err := params.Queries.ListUserSettings(params.Ctx)
	if err != nil {
		return MoveFolderRulesResult{}, fmt.Errorf("list user settings: %w", err)
	}
	result := MoveFolderRulesResult{}
	for _, row := range rows {
		var fields map[string]json.RawMessage
		if err := json.Unmarshal([]byte(row.Settings), &fields); err != nil {
			continue
		}
		raw, ok := fields[PhotoFoldersSettingsKey]
		if !ok {
			continue
		}
		var filter FolderFilter
		if err := json.Unmarshal(raw, &filter); err != nil ||
			!filter.move(params.OldSerial, oldPath, params.NewSerial, newPath) {
			continue
		}
		if fields[PhotoFoldersSettingsKey], err = json.Marshal(filter); err != nil {
			return result, fmt.Errorf("marshal photo folders: %w", err)
		}
		data, err := json.Marshal(fields)
		if err != nil {
			return result, fmt.Errorf("marshal user settings: %w", err)
		}
		if err := params.Queries.SetUserSettings(params.Ctx, db.SetUserSettingsParams{UserID: row.UserID, Settings: string(data)}); err != nil {
			return result, fmt.Errorf("write user settings: %w", err)
		}
		result.Accounts++
	}
	return result, nil
}
