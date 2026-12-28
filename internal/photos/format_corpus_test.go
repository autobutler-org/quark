package photos

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// formatCorpusDir holds one real file per photo format and camera brand, and
// the SOURCE.md that says where each came from.
const formatCorpusDir = "testdata/formats"

// formatCorpusFile is one row of the table in SOURCE.md.
type formatCorpusFile struct {
	// Path is relative to formatCorpusDir, with forward slashes.
	Path    string
	Tool    string
	Source  string
	License string
	Bytes   int64
	SHA256  string
}

// readFormatCorpus parses the table in SOURCE.md. A row is any table line
// whose first cell is a path in backticks; the header and separator are not.
func readFormatCorpus(t *testing.T) []formatCorpusFile {
	t.Helper()
	f, err := os.Open(filepath.Join(formatCorpusDir, "SOURCE.md"))
	if err != nil {
		t.Fatalf("open SOURCE.md: %v", err)
	}
	defer func() { _ = f.Close() }()

	var files []formatCorpusFile
	scanner := bufio.NewScanner(f)
	for line := 1; scanner.Scan(); line++ {
		text := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(text, "| `") {
			continue
		}
		cells := strings.Split(strings.Trim(text, "|"), "|")
		if len(cells) != 6 {
			t.Fatalf("SOURCE.md:%d: %d cells, want 6 (file, camera or tool, source, license, bytes, SHA-256)", line, len(cells))
		}
		for i := range cells {
			cells[i] = strings.TrimSpace(cells[i])
		}
		size, err := strconv.ParseInt(cells[4], 10, 64)
		if err != nil {
			t.Fatalf("SOURCE.md:%d: bytes %q is not a number", line, cells[4])
		}
		files = append(files, formatCorpusFile{
			Path:    strings.Trim(cells[0], "`"),
			Tool:    cells[1],
			Source:  cells[2],
			License: cells[3],
			Bytes:   size,
			SHA256:  strings.Trim(cells[5], "`"),
		})
	}
	if err := scanner.Err(); err != nil {
		t.Fatalf("read SOURCE.md: %v", err)
	}
	return files
}

// TestFormatCorpus holds the corpus to its SOURCE.md: every listed file is
// present with the recorded size and SHA-256, every row names a source and a
// license, and no file sits in the directory without a row. The RAW samples
// under raw/ are downloaded rather than committed, and one that was not fetched
// fails too.
func TestFormatCorpus(t *testing.T) {
	t.Parallel()
	files := readFormatCorpus(t)
	if len(files) == 0 {
		t.Fatal("SOURCE.md lists no files")
	}

	listed := make(map[string]bool, len(files))
	for _, file := range files {
		t.Run(file.Path, func(t *testing.T) {
			if listed[file.Path] {
				t.Fatal("listed twice in SOURCE.md")
			}
			listed[file.Path] = true
			if file.Tool == "" || file.Source == "" || file.License == "" {
				t.Errorf("row needs a camera or tool, a source and a license: %+v", file)
			}

			f, err := os.Open(filepath.Join(formatCorpusDir, filepath.FromSlash(file.Path)))
			if errors.Is(err, fs.ErrNotExist) && strings.HasPrefix(file.Path, "raw/") {
				t.Fatal("RAW sample not fetched: run `make setup/raw-samples`")
			}
			if err != nil {
				t.Fatalf("listed in SOURCE.md but not readable: %v", err)
			}
			defer func() { _ = f.Close() }()
			hash := sha256.New()
			size, err := io.Copy(hash, f)
			if err != nil {
				t.Fatalf("read: %v", err)
			}
			if size != file.Bytes {
				t.Errorf("size = %d bytes, SOURCE.md says %d", size, file.Bytes)
			}
			if got := hex.EncodeToString(hash.Sum(nil)); got != file.SHA256 {
				t.Errorf("SHA-256 = %s, SOURCE.md says %s", got, file.SHA256)
			}
		})
	}

	err := filepath.WalkDir(formatCorpusDir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		rel, err := filepath.Rel(formatCorpusDir, path)
		if err != nil {
			return err
		}
		if rel = filepath.ToSlash(rel); rel != "SOURCE.md" && !listed[rel] {
			t.Errorf("%s has no row in SOURCE.md: add its source, license, size and SHA-256", rel)
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk %s: %v", formatCorpusDir, err)
	}
}
