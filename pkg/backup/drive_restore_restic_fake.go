package backup

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// The fake repository models restic's key slots, so a fixture drive opens
// only with a password it was given: each slot is a file under keys/ named by
// the SHA-256 of its password. It also carries the files a real repository
// is recognized by (config, keys/, snapshots/).

// fakeResticPassword is the password of the slot every fake repository starts
// with, standing in for the Quark's own restic.key.
const fakeResticPassword = "fake-restic-key"

const fakeSnapshotsDir = ResticRepoDir + "/snapshots"

func (f *FakeResticRunner) initMarkers(ctx context.Context, target vfs.VFS) error {
	for _, dir := range []string{fakeKeysDir, fakeSnapshotsDir} {
		if err := target.MkdirAll(ctx, dir); err != nil {
			return err
		}
	}
	for _, file := range []string{resticConfigPath, fakeKeyPath(fakeResticPassword)} {
		if err := target.Write(ctx, file, strings.NewReader("fake"), vfs.WriteOptions{}); err != nil {
			return err
		}
	}
	return nil
}

// ReadOnly reads the fake repository with the password in passwordFile.
func (f *FakeResticRunner) ReadOnly(passwordFile string) ResticReader {
	return &fakeResticReader{fake: f, passwordFile: passwordFile}
}

type fakeResticReader struct {
	fake         *FakeResticRunner
	passwordFile string
}

// unlock refuses a password no slot was made for.
func (r *fakeResticReader) unlock(ctx context.Context, target vfs.VFS) error {
	password, err := os.ReadFile(r.passwordFile)
	if err != nil {
		return err
	}
	if _, err := target.Stat(ctx, fakeKeyPath(strings.TrimSpace(string(password)))); err != nil {
		return ErrDriveRestoreWrongKey
	}
	return nil
}

func (r *fakeResticReader) Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error) {
	if err := r.unlock(ctx, target); err != nil {
		return nil, err
	}
	return r.fake.Snapshots(ctx, target)
}

func (r *fakeResticReader) DumpDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (string, error) {
	if err := r.unlock(ctx, target); err != nil {
		return "", err
	}
	return r.fake.RestoreDB(ctx, target, run, destDir)
}

func (r *fakeResticReader) FolderSizes(ctx context.Context, target vfs.VFS, run Run) (map[string]int64, error) {
	if err := r.unlock(ctx, target); err != nil {
		return nil, err
	}
	rec, err := r.fake.readIndex(ctx, target, path.Join(fakeIndexDir, run.SnapshotID+".json"))
	if err != nil {
		return nil, err
	}
	sizes := map[string]int64{}
	for rel, file := range rec.Files {
		folder, _, _ := strings.Cut(rel, "/")
		sizes[folder] += file.Size
	}
	return sizes, nil
}

func (r *fakeResticReader) StreamChatAttachments(ctx context.Context, target vfs.VFS, run Run, visit func(DriveRestoreEntry) error) error {
	return r.StreamFolder(ctx, target, run, chatAttachmentsFolder, visit)
}

func (r *fakeResticReader) StreamFolder(ctx context.Context, target vfs.VFS, run Run, folder string, visit func(DriveRestoreEntry) error) error {
	if err := r.unlock(ctx, target); err != nil {
		return err
	}
	rec, err := r.fake.readIndex(ctx, target, path.Join(fakeIndexDir, run.SnapshotID+".json"))
	if err != nil {
		return err
	}
	names := make([]string, 0, len(rec.Files))
	for rel := range rec.Files {
		if strings.HasPrefix(rel, folder+"/") {
			names = append(names, rel)
		}
	}
	slices.Sort(names)
	for _, rel := range names {
		if err := ctx.Err(); err != nil {
			return err
		}
		file, err := target.Open(ctx, path.Join(fakeDataDir, rec.ID, rel))
		if errors.Is(err, vfs.ErrNotFound) {
			return fmt.Errorf("read the backup: %s is missing from the drive", rel)
		}
		if err != nil {
			return err
		}
		err = visit(DriveRestoreEntry{Path: strings.TrimPrefix(rel, folder+"/"), Size: rec.Files[rel].Size, Content: io.Reader(file)})
		_ = file.Close()
		if err != nil {
			return err
		}
	}
	return nil
}

// DataDir is the data directory the fake's backups read their Backup Key
// from, for a test that needs the key a drive was enrolled with.
func (f *FakeResticRunner) DataDir() string { return f.dataDir() }

// storeChatAttachments copies the host directory's files into the snapshot
// under [chatAttachmentsFolder]. A directory that does not exist stores none.
func (f *FakeResticRunner) storeChatAttachments(ctx context.Context, target vfs.VFS, id, dir string, rec *fakeSnapshotRecord) error {
	if _, err := os.Stat(dir); err != nil {
		return nil
	}
	rec.ChatDir = dir
	return fs.WalkDir(os.DirFS(dir), ".", func(name string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		file, err := os.Open(filepath.Join(dir, filepath.FromSlash(name)))
		if err != nil {
			return err
		}
		defer func() { _ = file.Close() }()
		info, err := file.Stat()
		if err != nil {
			return err
		}
		rel := path.Join(chatAttachmentsFolder, name)
		dst := path.Join(fakeDataDir, id, rel)
		if err := target.MkdirAll(ctx, path.Dir(dst)); err != nil {
			return err
		}
		sum := sha256.New()
		if err := target.Write(ctx, dst, io.TeeReader(file, sum), vfs.WriteOptions{}); err != nil {
			return err
		}
		rec.Files[rel] = fakeFileRecord{SHA256: hex.EncodeToString(sum.Sum(nil)), Size: info.Size()}
		rec.SizeBytes += info.Size()
		return nil
	})
}
