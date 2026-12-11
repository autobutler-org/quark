package files_test

import (
	"context"
	"errors"
	"fmt"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
)

// --- ValidateDeleteFiles ---

func TestValidateDeleteFilesRefusesBadPaths(t *testing.T) {
	cases := []struct {
		name    string
		rootDir string
		paths   []string
	}{
		{"parent", "", []string{".."}},
		{"climbs out", "", []string{"../../etc/passwd"}},
		{"climbs out of rootDir", "photos", []string{"../../etc/passwd"}},
		{"rootDir climbs out", "../..", []string{"etc/passwd"}},
		{"absolute rootDir climbs out", "/photos", []string{"../../etc/passwd"}},
		{"files directory itself", "", []string{"."}},
		{"empty", "", []string{""}},
		{"one bad path among good ones", "", []string{"a.txt", "../b.txt"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := files.ValidateDeleteFiles(files.DeleteFilesParams{RootDir: tc.rootDir, FilePaths: tc.paths})
			var invalid *files.InvalidRequestError
			if !errors.As(err, &invalid) {
				t.Fatalf("ValidateDeleteFiles(%q, %q) = %v, want an InvalidRequestError", tc.rootDir, tc.paths, err)
			}
		})
	}
}

func TestValidateDeleteFilesAcceptsPathsInside(t *testing.T) {
	err := files.ValidateDeleteFiles(files.DeleteFilesParams{
		RootDir:   "/photos",
		FilePaths: []string{"a.jpg", "trip/b.jpg", "trip/../c.jpg"},
	})
	if err != nil {
		t.Fatalf("ValidateDeleteFiles = %v, want nil", err)
	}
}

func TestValidateDeleteFilesCapsTheBatch(t *testing.T) {
	paths := make([]string, files.MaxDeleteFiles+1)
	for i := range paths {
		paths[i] = fmt.Sprintf("f%d.txt", i)
	}
	if err := files.ValidateDeleteFiles(files.DeleteFilesParams{FilePaths: paths[:files.MaxDeleteFiles]}); err != nil {
		t.Fatalf("a batch of exactly MaxDeleteFiles = %v, want nil", err)
	}
	var invalid *files.InvalidRequestError
	if err := files.ValidateDeleteFiles(files.DeleteFilesParams{FilePaths: paths}); !errors.As(err, &invalid) {
		t.Fatalf("a batch over MaxDeleteFiles = %v, want an InvalidRequestError", err)
	}
}

// DeleteFiles validates before it touches storage, so a bad path is refused
// as the caller's mistake rather than reaching the trash and failing there.
func TestDeleteFilesRefusesAnEscapingPath(t *testing.T) {
	err := files.DeleteFiles(files.DeleteFilesParams{FilePaths: []string{"../../etc/passwd"}})
	var invalid *files.InvalidRequestError
	if !errors.As(err, &invalid) {
		t.Fatalf("DeleteFiles = %v, want an InvalidRequestError", err)
	}
}

// MoveFile and ListFiles share the check, so neither hands an escaping path
// to the storage layer to fail there with an error the handler answers 500.
func TestMoveFileRefusesAnEscapingPath(t *testing.T) {
	for _, p := range []files.MoveFileParams{
		{OldFilePath: "../../etc/passwd", NewFilePath: "x"},
		{OldFilePath: "x", NewFilePath: "/a/../../x"},
	} {
		err := files.MoveFile(p)
		var invalid *files.InvalidRequestError
		if !errors.As(err, &invalid) {
			t.Errorf("MoveFile(%q -> %q) = %v, want an InvalidRequestError", p.OldFilePath, p.NewFilePath, err)
		}
	}
}

func TestListFilesRefusesAnEscapingRootDir(t *testing.T) {
	_, err := files.ListFiles(files.ListFilesParams{Ctx: context.Background(), RootDir: "../.."})
	var invalid *files.InvalidRequestError
	if !errors.As(err, &invalid) {
		t.Fatalf("ListFiles = %v, want an InvalidRequestError", err)
	}
}
