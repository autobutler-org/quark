package versions

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"path"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Bounds on a folder's own retention. The defaults are MaxAutoVersions and
// MaxAutoAge; a folder may keep fewer or more, inside these. MaxStoreBytes
// bounds every store whatever its folder says.
const (
	// MaxPolicyVersions is the most automatic versions a folder may keep per
	// file.
	MaxPolicyVersions = 200
	// MaxPolicyAgeDays is the longest, in days, a folder may keep an
	// automatic version.
	MaxPolicyAgeDays = 5 * 365
	// maxPolicyBytes bounds what is read of a policy file; the store writes a
	// few dozen bytes.
	maxPolicyBytes = 4 << 10
)

// ErrInvalidPolicy reports a retention outside the bounds a folder may set.
var ErrInvalidPolicy error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: invalid retention")

// Policy is how many automatic versions of each file a folder keeps, and for
// how long. Named versions are never pruned, and neither is a file's newest
// version.
type Policy struct {
	// MaxVersions is how many automatic versions each file keeps.
	MaxVersions int `json:"maxVersions"`
	// MaxAgeDays is how many days an automatic version is kept.
	MaxAgeDays int `json:"maxAgeDays"`
}

// DefaultPolicy is the retention of a folder that has not set its own.
var DefaultPolicy = Policy{MaxVersions: MaxAutoVersions, MaxAgeDays: int(MaxAutoAge / (24 * time.Hour))}

// Valid reports whether p is inside the bounds a folder may set.
func (p Policy) Valid() bool {
	return p.MaxVersions >= 1 && p.MaxVersions <= MaxPolicyVersions &&
		p.MaxAgeDays >= 1 && p.MaxAgeDays <= MaxPolicyAgeDays
}

func (p Policy) maxAge() time.Duration {
	return time.Duration(p.MaxAgeDays) * 24 * time.Hour
}

// Usage is what a folder's version history holds, or what retention removes
// from it.
type Usage struct {
	// Files is how many files the versions belong to.
	Files int `json:"files"`
	// Versions is how many versions.
	Versions int `json:"versions"`
	// Bytes is their size on disk.
	Bytes int64 `json:"bytes"`
	// DeletedFiles is how many of Files are gone for good, neither in their
	// folder nor in the trash. A removal takes such a file's whole history,
	// named versions included. Only a removal counts them.
	DeletedFiles int `json:"deletedFiles"`
}

func (u *Usage) add(versions []Version) {
	if len(versions) == 0 {
		return
	}
	u.Files++
	u.Versions += len(versions)
	for _, v := range versions {
		u.Bytes += v.Size
	}
}

// RetentionParams names a folder whose version retention is read or set.
type RetentionParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Dir is the folder, namespace-relative; "" is the root.
	Dir string
}

// RetentionResult is a folder's retention and what its versions use.
type RetentionResult struct {
	Policy Policy
	// Custom is false when the folder keeps DefaultPolicy because it set none.
	Custom bool
	// Usage counts every store in the folder, a trashed file's included:
	// it is all space on the disk.
	Usage Usage
}

// Retention reads a folder's retention and adds up its version stores.
func (s *Store) Retention(params RetentionParams) (RetentionResult, error) {
	dir, err := cleanFolder(params.Ctx, params.FS, params.Dir)
	if err != nil {
		return RetentionResult{}, err
	}
	policy, custom := readPolicy(params.Ctx, params.FS, dir)
	var usage Usage
	err = eachStore(params.Ctx, params.FS, dir, func(file string) error {
		versions, err := readIndex(params.Ctx, params.FS, storeDir(file))
		usage.add(versions)
		return err
	})
	return RetentionResult{Policy: policy, Custom: custom, Usage: usage}, err
}

// SetRetentionParams sets a folder's retention.
type SetRetentionParams struct {
	Ctx    context.Context
	FS     vfs.VFS
	Dir    string
	Policy Policy
}

// SetRetention writes a folder's retention beside its version stores. A
// policy equal to DefaultPolicy removes the file, so the folder follows the
// default if it ever changes. It deletes no version: ApplyRetention does,
// from the job queue.
func (s *Store) SetRetention(params SetRetentionParams) error {
	if !params.Policy.Valid() {
		return ErrInvalidPolicy
	}
	dir, err := cleanFolder(params.Ctx, params.FS, params.Dir)
	if err != nil {
		return err
	}
	file := policyPath(dir)
	if params.Policy == DefaultPolicy {
		if err := params.FS.Delete(params.Ctx, file, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return err
		}
		sidecarutil.RemoveIfEmpty(params.Ctx, params.FS, path.Dir(file))
		return nil
	}
	body, err := json.Marshal(params.Policy)
	if err != nil {
		return err
	}
	return params.FS.Write(params.Ctx, file, bytes.NewReader(body), vfs.WriteOptions{})
}

// PreviewRetentionParams asks what a retention would remove from a folder.
type PreviewRetentionParams struct {
	Ctx    context.Context
	FS     vfs.VFS
	Dir    string
	Policy Policy
	// Restorable reports whether the trash holds an item that would restore
	// to a path. Nil holds nothing.
	Restorable func(p string) bool
}

// PreviewRetention reports what ApplyRetention would remove under Policy,
// and removes nothing.
func (s *Store) PreviewRetention(params PreviewRetentionParams) (Usage, error) {
	if !params.Policy.Valid() {
		return Usage{}, ErrInvalidPolicy
	}
	return s.retain(retainRequest{
		ctx: params.Ctx, fsys: params.FS, dir: params.Dir, restorable: params.Restorable,
		policy: func(string) Policy { return params.Policy },
	})
}

// ApplyRetentionParams applies a folder's retention.
type ApplyRetentionParams struct {
	Ctx        context.Context
	FS         vfs.VFS
	Dir        string
	Restorable func(p string) bool
}

// ApplyRetention removes from every store in a folder what the folder's
// retention no longer keeps: auto versions past its count or its age, never a
// named version or a file's newest. A store whose file is gone for good,
// neither in the folder nor waiting in the trash, is removed whole. A store
// whose file is in the trash is left alone, so the file comes back with its
// history. The policy is read when the job runs, not when it was queued.
func (s *Store) ApplyRetention(params ApplyRetentionParams) (Usage, error) {
	return s.retain(retainRequest{
		ctx: params.Ctx, fsys: params.FS, dir: params.Dir, restorable: params.Restorable, apply: true,
		policy: func(dir string) Policy {
			policy, _ := readPolicy(params.Ctx, params.FS, dir)
			return policy
		},
	})
}

type retainRequest struct {
	ctx        context.Context
	fsys       vfs.VFS
	dir        string
	restorable func(p string) bool
	policy     func(dir string) Policy
	apply      bool
}

// retain walks the stores in a folder and counts, and when apply is set
// removes, what the policy does not keep. Each store is read and changed under
// its file's lock, so a save or a restore never sees half of it.
func (s *Store) retain(req retainRequest) (Usage, error) {
	ctx, fsys := req.ctx, req.fsys
	dir, err := cleanFolder(ctx, fsys, req.dir)
	if err != nil {
		return Usage{}, err
	}
	policy := req.policy(dir)
	now := s.now()
	var removed Usage
	err = eachStore(ctx, fsys, dir, func(file string) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		unlock := s.sidecar.Lock(file)
		defer unlock()
		store := storeDir(file)
		versions, err := readIndex(ctx, fsys, store)
		if err != nil {
			return err
		}
		if !sidecarutil.Exists(ctx, fsys, file) {
			if req.restorable != nil && req.restorable(file) {
				return nil
			}
			removed.add(versions)
			removed.DeletedFiles++
			if !req.apply {
				return nil
			}
			return commit(ctx, fsys, store, nil, versions)
		}
		kept, gone := prune(versions, now, "", policy)
		removed.add(gone)
		if !req.apply || len(gone) == 0 {
			return nil
		}
		return commit(ctx, fsys, store, kept, gone)
	})
	return removed, err
}

// eachStore calls fn with the file each store in dir belongs to.
func eachStore(ctx context.Context, fsys vfs.VFS, dir string, fn func(file string) error) error {
	entries, err := fsys.List(ctx, path.Join(dir, storageutil.VersionsDirName), nil)
	if errors.Is(err, vfs.ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		file := path.Join(dir, entry.Name)
		if _, err := cleanPath(file); err != nil || !entry.IsDir {
			continue
		}
		if err := fn(file); err != nil {
			return err
		}
	}
	return nil
}

// cleanFolder normalizes a folder path and checks it names a folder: the root,
// or a directory outside Quark's own bookkeeping.
func cleanFolder(ctx context.Context, fsys vfs.VFS, dir string) (string, error) {
	clean := sidecarutil.CleanDir(dir)
	if clean == "" {
		return "", nil
	}
	if _, err := cleanPath(clean); err != nil {
		return "", err
	}
	info, err := fsys.Stat(ctx, clean)
	if err != nil {
		return "", notFound(err)
	}
	if !info.IsDir {
		return "", ErrNotAFolder
	}
	return clean, nil
}

// ErrNotAFolder reports a retention asked of a path that is a file.
var ErrNotAFolder error = serverutil.NewHttpError(http.StatusBadRequest, "fileversionutil: not a folder")

func policyPath(dir string) string {
	return path.Join(dir, storageutil.VersionsDirName, storageutil.VersionPolicyFileName)
}

// readPolicy reads a folder's retention. A folder with none, or with one the
// store would not have written, keeps DefaultPolicy.
func readPolicy(ctx context.Context, fsys vfs.VFS, dir string) (Policy, bool) {
	rc, err := fsys.Open(ctx, policyPath(dir))
	if err != nil {
		if !errors.Is(err, vfs.ErrNotFound) {
			slog.Warn("versions: could not read a folder's retention", "dir", dir, "err", err)
		}
		return DefaultPolicy, false
	}
	defer func() { _ = rc.Close() }()
	var policy Policy
	if err := json.NewDecoder(io.LimitReader(rc, maxPolicyBytes)).Decode(&policy); err != nil || !policy.Valid() {
		slog.Warn("versions: ignoring an unreadable folder retention", "dir", dir)
		return DefaultPolicy, false
	}
	return policy, true
}
