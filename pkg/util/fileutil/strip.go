package fileutil

import (
	"archive/zip"
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// MetadataRemovedHeader is the response header a download that was asked to
// strip a photo answers with: "true" when what was asked went, "false" when
// the file went out unchanged because its type cannot be stripped yet (#4177).
// A download that strips nothing sends no header.
const MetadataRemovedHeader = "X-Quark-Metadata-Removed"

// StripNoticeName is the file a zip ends with when some photo in it kept its
// metadata, naming each one.
const StripNoticeName = "location-not-removed.txt"

// CarriesLocation reports whether a file is a photo or video, the kinds that
// carry a location. Only those are offered to the stripper, and only those
// count as kept when it cannot rewrite them.
func CarriesLocation(name, mimeType string) bool {
	return strings.HasPrefix(mimeType, "image/") || strings.HasPrefix(mimeType, "video/") || photoutil.IsRawFile(name)
}

// OpenStrippedParams names a file to serve as a copy leaving the Quark.
type OpenStrippedParams struct {
	Ctx      context.Context
	FS       vfs.VFS
	FilePath string
	// Info is the file's stat, from the same namespace.
	Info vfs.FileInfo
	// Options says what the copy loses.
	Options photoutil.StripOptions
}

// OpenStrippedResult is the copy to serve. The stored file is only read.
type OpenStrippedResult struct {
	// File reads the copy, the same length as the stored file.
	File photoutil.StrippedFile
	// Source is the stored file File reads through. Closing it is the
	// caller's.
	Source io.Closer
	// Attempted is true when Options removes something and the file is a
	// photo or video, so the response says whether it went.
	Attempted bool
	// Removed is true when what Options names was removed. Attempted and not
	// Removed is a type the stripper cannot rewrite yet (HEIC, TIFF, RAW, a
	// video): the copy is the stored file unchanged.
	Removed bool
}

// OpenStripped opens a file for download with the metadata Options names
// overlaid away. A JPEG, PNG or WebP the stripper cannot walk is
// photoutil.ErrCannotStrip: serving it unchanged would carry the location the
// caller asked to remove.
func OpenStripped(params OpenStrippedParams) (OpenStrippedResult, error) {
	f, err := params.FS.Open(params.Ctx, params.FilePath)
	if err != nil {
		return OpenStrippedResult{}, notFound(err)
	}
	result := OpenStrippedResult{File: f, Source: f}
	if !params.Options.Any() || !CarriesLocation(params.Info.Name, params.Info.MimeType) {
		return result, nil
	}
	stripped, err := photoutil.StripMetadata(photoutil.StripMetadataParams{
		Src:     f,
		Size:    params.Info.Size,
		Options: params.Options,
	})
	if err != nil {
		f.Close()
		return OpenStrippedResult{}, err
	}
	result.File = stripped.File
	result.Attempted = true
	result.Removed = stripped.Supported
	return result, nil
}

// StripNotice collects, while a zip is built, the photos that went in with
// their metadata and the ones left out because it could not be removed.
type StripNotice struct {
	// Kept are entry names whose type cannot be stripped yet; they went in
	// unchanged.
	Kept []string
	// Omitted are entry names left out: a JPEG, PNG or WebP the stripper
	// could not walk.
	Omitted []string
}

// Record files the outcome of OpenStripped for the zip entry name and
// reports whether the entry goes in. A photo the stripper could not walk
// (photoutil.ErrCannotStrip) is left out; one whose type it cannot rewrite
// goes in unchanged. Both are named in the notice. Any other error is the
// caller's to handle before calling Record.
func (n *StripNotice) Record(name string, opened OpenStrippedResult, err error) bool {
	switch {
	case errors.Is(err, photoutil.ErrCannotStrip):
		n.Omitted = append(n.Omitted, name)
		return false
	case opened.Attempted && !opened.Removed:
		n.Kept = append(n.Kept, name)
	}
	return true
}

// Write ends a zip with StripNoticeName when any photo is in it, and writes
// nothing when every photo was stripped.
func (n *StripNotice) Write(zw *zip.Writer) error {
	if len(n.Kept) == 0 && len(n.Omitted) == 0 {
		return nil
	}
	w, err := zw.CreateHeader(&zip.FileHeader{Name: StripNoticeName, Method: zip.Deflate, Modified: time.Now()})
	if err != nil {
		return fmt.Errorf("failed to create %s: %w", StripNoticeName, err)
	}
	var b strings.Builder
	if len(n.Kept) > 0 {
		b.WriteString("Location could not be removed from this file type, so these files still carry it:\n\n")
		for _, name := range n.Kept {
			b.WriteString(name + "\n")
		}
	}
	if len(n.Omitted) > 0 {
		if b.Len() > 0 {
			b.WriteString("\n")
		}
		b.WriteString("Location could not be removed from these photos, so they were left out:\n\n")
		for _, name := range n.Omitted {
			b.WriteString(name + "\n")
		}
	}
	_, err = io.WriteString(w, b.String())
	return err
}
