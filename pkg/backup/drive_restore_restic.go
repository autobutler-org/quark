package backup

import (
	"archive/tar"
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrDriveRestoreWrongKey reports a Backup Key that does not open the backup
// drive's repository.
var ErrDriveRestoreWrongKey = errors.New("those words did not open this backup drive")

// ErrForeignBackupDrive reports a repository this Quark's own key does not
// open: the drive holds another Quark's backups, and nothing here writes to
// it. The text is shown to the user as it is.
var ErrForeignBackupDrive = errors.New("this drive already holds backups from another Quark. Nothing on it was changed")

// resticWrongPassword is what restic prints, with exit code 12, when no key
// slot opens with the password it was given.
const resticWrongPassword = "wrong password or no key found"

// DriveRestoreEntry is one file or folder [ResticReader.StreamFolder] visits.
type DriveRestoreEntry struct {
	// Path is relative to the drive's files root, slash separated.
	Path  string
	IsDir bool
	Size  int64
	// Content streams the file from the repository. It is nil for a folder,
	// and what the visit leaves unread is skipped.
	Content io.Reader
}

// ResticReader reads a backup drive's repository with a password the caller
// holds, the Backup Key a person typed. Every call passes --no-lock, so
// restic writes nothing to the drive and the repository opens on a read-only
// mount (docs/design/backup-drive-restore.md, "Safety rules").
type ResticReader interface {
	// Snapshots lists the complete runs, newest first, and returns
	// [ErrDriveRestoreWrongKey] when the password opens no key slot.
	Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error)
	// DumpDB writes the run's database dump, and its binding when the run has
	// one, into destDir and returns the dump's filename.
	DumpDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (string, error)
	// FolderSizes is the logical size of each drive folder in the run.
	FolderSizes(ctx context.Context, target vfs.VFS, run Run) (map[string]int64, error)
	// StreamFolder visits every file and folder of one drive folder in the
	// run, streaming each file's content out of the repository. Nothing is
	// extracted to disk first.
	StreamFolder(ctx context.Context, target vfs.VFS, run Run, folder string, visit func(DriveRestoreEntry) error) error
	// StreamChatAttachments visits the run's chat attachments as StreamFolder
	// visits a folder, each Path relative to the attachments directory. A
	// run that holds none visits nothing.
	StreamChatAttachments(ctx context.Context, target vfs.VFS, run Run, visit func(DriveRestoreEntry) error) error
}

// chatAttachmentsFolder is the key [ResticReader.FolderSizes] reports the
// chat attachments' size under. A drive's folder never starts with a dot.
const chatAttachmentsFolder = ".chat-attachments"

// ReadOnly returns a reader of the repository that unlocks it with the
// password in passwordFile.
func (r *ExecResticRunner) ReadOnly(passwordFile string) ResticReader {
	reader := *r
	reader.PasswordFile = passwordFile
	return &execResticReader{runner: &reader}
}

type execResticReader struct {
	runner *ExecResticRunner
}

func (e *execResticReader) Snapshots(ctx context.Context, target vfs.VFS) ([]Run, error) {
	runs, err := e.runner.Snapshots(ctx, target)
	if err != nil && strings.Contains(err.Error(), resticWrongPassword) {
		return nil, ErrDriveRestoreWrongKey
	}
	return runs, err
}

// stream runs restic with --no-lock and hands its standard output to read.
// An error from read stops restic and is returned as it is.
func (e *execResticReader) stream(ctx context.Context, target vfs.VFS, args []string, read func(io.Reader) error) error {
	r := e.runner
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return err
	}
	bin, err := r.findBinary()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, append([]string{args[0], "--no-lock"}, args[1:]...)...)
	cmd.Env = append(os.Environ(), r.resticEnv(repoPath, r.PasswordFile)...)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	readErr := read(stdout)
	if readErr != nil {
		cancel() // restic may be blocked writing to a pipe nobody reads
	}
	waitErr := cmd.Wait()
	if readErr != nil {
		return readErr
	}
	if waitErr != nil {
		if strings.Contains(stderr.String(), resticWrongPassword) {
			return ErrDriveRestoreWrongKey
		}
		return formatResticError(args[0], stderr.Bytes(), waitErr)
	}
	return nil
}

func (e *execResticReader) DumpDB(ctx context.Context, target vfs.VFS, run Run, destDir string) (string, error) {
	if run.DBFile == "" || run.DBHostDir == "" {
		return "", fmt.Errorf("database backup not found in snapshot: %w", os.ErrNotExist)
	}
	for _, name := range []string{run.DBFile, run.DBFile + bindingSuffix} {
		dest := filepath.Join(destDir, name)
		out, err := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
		if err != nil {
			return "", err
		}
		err = e.stream(ctx, target, []string{"dump", run.SnapshotID, path.Join(filepath.ToSlash(run.DBHostDir), name)},
			func(src io.Reader) error {
				_, err := io.Copy(out, src)
				return err
			})
		err = errors.Join(err, out.Close())
		if err == nil {
			continue
		}
		_ = os.Remove(dest)
		// A run without a binding is refused by the binding check, which
		// says so; any other failure is the dump's.
		if name == run.DBFile || errors.Is(err, ErrDriveRestoreWrongKey) {
			return "", err
		}
	}
	return run.DBFile, nil
}

func (e *execResticReader) FolderSizes(ctx context.Context, target vfs.VFS, run Run) (map[string]int64, error) {
	sizes := make(map[string]int64, len(run.Drives))
	err := e.stream(ctx, target, []string{"ls", "--json", "--recursive", run.SnapshotID}, func(src io.Reader) error {
		scanner := bufio.NewScanner(src)
		scanner.Buffer(make([]byte, 0, 64*1024), 4*1024*1024)
		for scanner.Scan() {
			var node struct {
				Type string `json:"type"`
				Path string `json:"path"`
				Size int64  `json:"size"`
			}
			if json.Unmarshal(scanner.Bytes(), &node) != nil || node.Type != "file" {
				continue
			}
			for _, d := range run.Drives {
				if d.HostPath != "" && strings.HasPrefix(node.Path, strings.TrimSuffix(filepath.ToSlash(d.HostPath), "/")+"/") {
					sizes[d.Folder] += node.Size
				}
			}
			if chat := run.ChatAttachmentsHostDir; chat != "" && strings.HasPrefix(node.Path, strings.TrimSuffix(filepath.ToSlash(chat), "/")+"/") {
				sizes[chatAttachmentsFolder] += node.Size
			}
		}
		return scanner.Err()
	})
	return sizes, err
}

func (e *execResticReader) StreamFolder(ctx context.Context, target vfs.VFS, run Run, folder string, visit func(DriveRestoreEntry) error) error {
	var hostPath string
	for _, d := range run.Drives {
		if d.Folder == folder {
			hostPath = filepath.ToSlash(d.HostPath)
		}
	}
	if hostPath == "" {
		return fmt.Errorf("the backup holds no folder %q: %w", folder, ErrNoSnapshot)
	}
	return e.streamHostDir(ctx, target, run, hostPath, visit)
}

func (e *execResticReader) StreamChatAttachments(ctx context.Context, target vfs.VFS, run Run, visit func(DriveRestoreEntry) error) error {
	if run.ChatAttachmentsHostDir == "" {
		return nil
	}
	return e.streamHostDir(ctx, target, run, filepath.ToSlash(run.ChatAttachmentsHostDir), visit)
}

// streamHostDir visits everything under hostPath, a slash-separated
// directory in the run's snapshot.
func (e *execResticReader) streamHostDir(ctx context.Context, target vfs.VFS, run Run, hostPath string, visit func(DriveRestoreEntry) error) error {
	// restic names each tar entry by its full path in the snapshot, without
	// the leading slash.
	root := strings.Trim(hostPath, "/") + "/"
	return e.stream(ctx, target, []string{"dump", "--archive", "tar", run.SnapshotID, hostPath}, func(src io.Reader) error {
		archive := tar.NewReader(src)
		for {
			header, err := archive.Next()
			if errors.Is(err, io.EOF) {
				return nil
			}
			if err != nil {
				return fmt.Errorf("read the backup: %w", err)
			}
			rel, inside := strings.CutPrefix(strings.TrimPrefix(path.Clean("/"+header.Name), "/")+"/", root)
			rel = strings.TrimSuffix(rel, "/")
			if !inside || rel == "" {
				continue
			}
			entry := DriveRestoreEntry{Path: rel, Size: header.Size}
			switch header.Typeflag {
			case tar.TypeDir:
				entry.IsDir = true
			case tar.TypeReg:
				entry.Content = archive
			default:
				continue // links and devices are not files a Quark stores
			}
			if err := visit(entry); err != nil {
				return err
			}
		}
	})
}
