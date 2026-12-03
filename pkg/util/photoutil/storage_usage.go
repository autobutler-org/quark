package photoutil

import (
	"context"
	"errors"
	"fmt"
	"path"
	"sort"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MediaUsage is how much space photos and videos take on one drive.
type MediaUsage struct {
	// Serial names the drive, empty for the internal one.
	Serial     string `json:"serial"`
	PhotoBytes int64  `json:"photoBytes"`
	PhotoCount int    `json:"photoCount"`
	VideoBytes int64  `json:"videoBytes"`
	VideoCount int    `json:"videoCount"`
}

// AccountMediaUsage is the space photos and videos take in the folders one
// account or group owns, drive by drive.
type AccountMediaUsage struct {
	// Name is the account or group that owns the folders, empty for folders
	// nobody owns, which only an admin can reach.
	Name   string       `json:"name"`
	Drives []MediaUsage `json:"drives"`
}

// TrashUsage is how much one drive's trash holds, counting only what the
// caller can see in it.
type TrashUsage struct {
	Serial string `json:"serial"`
	Bytes  int64  `json:"bytes"`
	Count  int    `json:"count"`
}

// StorageUsageParams asks where a caller's photo and video space went.
type StorageUsageParams struct {
	Ctx context.Context
	// Registry lists through the VFS, one namespace per device, and reads
	// each device's trash.
	Registry vfs.Registry
	// Access counts only the files the caller can read. An admin's access
	// also splits the totals by owner.
	Access accessutil.Access
	// Queries reads which photos hold an embedded video, and, for an admin,
	// who owns each folder. Nil leaves Accounts empty.
	Queries db.Querier
	// Index answers from memory when one has been built; nil walks the VFS.
	Index *indexutil.FileIndex
}

// StorageUsageResult is where the space went.
type StorageUsageResult struct {
	// Drives totals what the caller can read, one entry per drive holding
	// any, ordered by serial so the internal drive comes first.
	Drives []MediaUsage
	// Accounts splits the same files by the owner of the folder each sits
	// in, for an admin only (#4189). Ordered by name, nobody's last.
	Accounts []AccountMediaUsage
	// Trash is what the caller can see in each drive's trash, one entry per
	// drive whose trash holds any. Like Drives, never nil.
	Trash []TrashUsage
}

// StorageUsage totals the space photos and videos take, for the Photos
// storage view (#4189). "Photos" is what ListPhotos lists; "videos" is every
// video in the same folders, a Live Photo's companion included, since it takes
// space even though it is not listed on its own. The trash is counted apart.
func StorageUsage(params StorageUsageParams) (StorageUsageResult, error) {
	items, err := libraryItems(ListPhotosParams{
		Ctx:           params.Ctx,
		Registry:      params.Registry,
		Access:        params.Access,
		Queries:       params.Queries,
		Index:         params.Index,
		IncludeVideos: true,
	}, true)
	if err != nil {
		return StorageUsageResult{}, err
	}

	result := StorageUsageResult{Drives: tallyMedia(items)}
	if params.Access.Principal().IsAdmin && params.Queries != nil {
		result.Accounts, err = usageByOwner(params.Ctx, params.Queries, items)
		if err != nil {
			return StorageUsageResult{}, err
		}
	}
	result.Trash, err = trashUsage(params)
	if err != nil {
		return StorageUsageResult{}, err
	}
	return result, nil
}

// tallyMedia sums items drive by drive, ordered by serial.
func tallyMedia(items []PhotoSummary) []MediaUsage {
	bySerial := map[string]*MediaUsage{}
	for _, item := range items {
		usage, ok := bySerial[item.Serial]
		if !ok {
			usage = &MediaUsage{Serial: item.Serial}
			bySerial[item.Serial] = usage
		}
		if item.IsVideo {
			usage.VideoBytes += item.Size
			usage.VideoCount++
		} else {
			usage.PhotoBytes += item.Size
			usage.PhotoCount++
		}
	}
	drives := make([]MediaUsage, 0, len(bySerial))
	for _, usage := range bySerial {
		drives = append(drives, *usage)
	}
	sort.Slice(drives, func(i, j int) bool { return drives[i].Serial < drives[j].Serial })
	return drives
}

// usageByOwner splits items by the owner of the folder each sits in: the
// owner row nearest it on the folder or any folder holding it, the earliest
// grant when a folder has two. Who can read a file plays no part.
func usageByOwner(ctx context.Context, queries db.Querier, items []PhotoSummary) ([]AccountMediaUsage, error) {
	rows, err := queries.ListPathOwners(ctx)
	if err != nil {
		return nil, fmt.Errorf("list path owners: %w", err)
	}
	owners := map[DuplicatePhoto]string{}
	for _, row := range rows {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		if _, seen := owners[key]; !seen {
			owners[key] = row.Name
		}
	}

	byOwner := map[string][]PhotoSummary{}
	for _, item := range items {
		owner := folderOwner(owners, item.Serial, item.RelPath)
		byOwner[owner] = append(byOwner[owner], item)
	}
	accounts := make([]AccountMediaUsage, 0, len(byOwner))
	for name, owned := range byOwner {
		accounts = append(accounts, AccountMediaUsage{Name: name, Drives: tallyMedia(owned)})
	}
	sort.Slice(accounts, func(i, j int) bool {
		a, b := accounts[i].Name, accounts[j].Name
		if (a == "") != (b == "") {
			return b == ""
		}
		return a < b
	})
	return accounts, nil
}

// folderOwner is the owner of the folder holding relPath, read from the
// nearest folder up the tree that has an owner row, and empty when none does.
func folderOwner(owners map[DuplicatePhoto]string, serial, relPath string) string {
	dir := path.Dir(accessutil.Canonical(relPath))
	for {
		if dir == "." || dir == "/" {
			dir = ""
		}
		if name, ok := owners[DuplicatePhoto{DeviceSerial: serial, RelPath: dir}]; ok {
			return name
		}
		if dir == "" {
			return ""
		}
		dir = path.Dir(dir)
	}
}

// trashUsage totals what the caller can see in each device's trash. A
// namespace without a trash is skipped.
func trashUsage(params StorageUsageParams) ([]TrashUsage, error) {
	var serials []string
	for serial := range vfs.FilesNamespaces(params.Registry) {
		serials = append(serials, serial)
	}
	sort.Strings(serials)

	usage := []TrashUsage{}
	for _, serial := range serials {
		listed, err := trashutil.List(trashutil.ListParams{Device: trashutil.Device{
			Ctx: params.Ctx, Registry: params.Registry, Serial: serial,
		}})
		if errors.Is(err, trashutil.ErrNoTrash) {
			continue
		}
		if err != nil {
			return nil, fmt.Errorf("list trash (serial=%q): %w", serial, err)
		}
		visible := accessutil.VisibleTrash(accessutil.VisibleTrashParams{
			Access: params.Access, DeviceSerial: serial, Items: listed.Items,
		})
		total := TrashUsage{Serial: serial, Count: len(visible.Items)}
		for _, item := range visible.Items {
			total.Bytes += item.Size
		}
		if total.Count > 0 {
			usage = append(usage, total)
		}
	}
	return usage, nil
}
