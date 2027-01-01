package files

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/docwriteutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/odputil"
	"github.com/autobutler-org/quark/pkg/util/odsutil"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/xlsutil"
	"github.com/autobutler-org/quark/pkg/util/xlsxutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"log/slog"
	"path"
	"path/filepath"
	"strings"
)

// ConvertDocumentParams converts one word-processing document into the .qdoc
// the document editor opens, written beside the document it came from.
type ConvertDocumentParams struct {
	// Ctx bounds the read and the write.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the file that appeared.
	EventBus *eventbus.Bus
	// FilePath is the files-relative path of the document.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Overwrite lets the conversion replace a .qdoc that is already there.
	// Without it an existing file is reported as [vfs.ErrConflict] and left
	// alone.
	Overwrite bool
	// BeforeOverwrite, when set, is called with the .qdoc's path just before
	// the conversion replaces it, while the old content is still there to
	// snapshot.
	BeforeOverwrite BeforeOverwriteFunc
}

// ConvertDocumentResult reports the .qdoc that was written and what the
// conversion left out.
type ConvertDocumentResult struct {
	// Path is where the new document landed, files-relative.
	Path string
	// Replaced is true when an existing .qdoc was overwritten, so nothing new
	// was created.
	Replaced bool
	// Truncated reports that the document was longer than a conversion
	// reads, so the .qdoc holds only its beginning.
	Truncated bool
	// Words counts the words that were converted.
	Words int
	// Warnings names what the .qdoc does not hold, in sentences a user can
	// read.
	Warnings []string
}

// ConvertDocumentToQdoc reads the document at params.FilePath and writes it
// as a sibling .qdoc ("Open as Quark doc"). The document itself is left
// untouched.
//
// As [ConvertXlsxToQsheet] does, the conversion streams: the document is read
// in place, the Delta is piped into a temporary file beside it, and that file
// is moved into place only once the whole document has converted, so a
// document that fails halfway leaves nothing behind.
func ConvertDocumentToQdoc(params ConvertDocumentParams) (ConvertDocumentResult, error) {
	format, ok := docreadutil.FormatForName(params.FilePath)
	if !ok {
		return ConvertDocumentResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a document Quark can convert: %s", filepath.Base(params.FilePath)),
		}
	}

	done, target, replaced, err := stageSibling(siblingStage{
		ctx: params.Ctx, registry: params.Registry, bus: params.EventBus,
		filePath: params.FilePath, serial: params.Serial, overwrite: params.Overwrite,
		beforeOverwrite: params.BeforeOverwrite, ext: ".qdoc",
	}, func(source io.ReaderAt, size int64, out io.Writer) (docreadutil.ConvertResult, error) {
		return docreadutil.Convert(docreadutil.ConvertParams{
			Ctx: params.Ctx, Source: source, Size: size, Format: format,
			Output: docreadutil.OutputDelta, Out: out,
		})
	}, documentError)
	if err != nil {
		return ConvertDocumentResult{}, err
	}
	warnings := done.Warnings
	if done.Truncated {
		warnings = append(warnings, "The document is too long to convert whole; only its beginning was converted")
	}
	return ConvertDocumentResult{
		Path: target, Replaced: replaced, Truncated: done.Truncated, Words: done.Words, Warnings: warnings,
	}, nil
}

// documentError maps what docreadutil reports onto the errors handlers
// derive status codes from. A document that is malformed, past a limit, or
// not what its name says is the caller's file, not a server fault.
func documentError(err error) error {
	if errors.Is(err, docreadutil.ErrMalformed) || errors.Is(err, docreadutil.ErrTooLarge) ||
		errors.Is(err, docreadutil.ErrUnsupportedFormat) {
		return &UnsupportedError{Err: err}
	}
	return err
}

// ConvertXlsxParams converts one workbook (.xlsx, .xlsm, .ods or .xls) into
// the .qsheet the Sheets editor opens, written beside the workbook it came
// from.
type ConvertXlsxParams struct {
	// Ctx bounds the read and the write.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the file that appeared. Required, as it is for
	// every other mutation here.
	EventBus *eventbus.Bus
	// FilePath is the files-relative path of the workbook.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Overwrite lets the conversion replace a .qsheet that is already there.
	// Without it an existing file is reported as [vfs.ErrConflict] and left
	// alone, so a conversion never silently destroys earlier work.
	Overwrite bool
	// BeforeOverwrite, when set, is called with the .qsheet's path just before
	// the conversion replaces it, while the old content is still there to
	// snapshot (#2992).
	BeforeOverwrite BeforeOverwriteFunc
}

// ConvertXlsxResult reports the .qsheet that was written and what it holds.
type ConvertXlsxResult struct {
	// Path is where the new spreadsheet landed, files-relative.
	Path string
	// Replaced is true when an existing .qsheet was overwritten, so nothing
	// new was created.
	Replaced bool
	// Tabs, Rows and Cells are what the workbook came to.
	Tabs  int
	Rows  int
	Cells int
}

// ConvertXlsxToQsheet reads the workbook at params.FilePath and writes it back
// as a sibling .qsheet, the format the Sheets editor already understands
// (#1741). The original workbook is left untouched.
//
// The conversion streams: the workbook is read in place, and the .qsheet is
// piped into the destination as its rows are produced rather than assembled in
// memory first. It lands on a temporary name and is moved into place only once
// the whole workbook has converted, so a workbook that fails halfway leaves
// nothing behind — least of all a half-written file where the user's own
// spreadsheet used to be.
func ConvertXlsxToQsheet(params ConvertXlsxParams) (ConvertXlsxResult, error) {
	read, ok := workbookReaderFor(params.FilePath)
	if !ok {
		return ConvertXlsxResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a spreadsheet Quark can convert: %s", filepath.Base(params.FilePath)),
		}
	}

	done, target, replaced, err := stageSibling(siblingStage{
		ctx: params.Ctx, registry: params.Registry, bus: params.EventBus,
		filePath: params.FilePath, serial: params.Serial, overwrite: params.Overwrite,
		beforeOverwrite: params.BeforeOverwrite, ext: ".qsheet",
	}, func(source io.ReaderAt, size int64, out io.Writer) (xlsxutil.ConvertToQsheetResult, error) {
		return read(params.Ctx, source, size, out)
	}, convertError)
	if err != nil {
		return ConvertXlsxResult{}, err
	}
	return ConvertXlsxResult{Path: target, Replaced: replaced, Tabs: done.Tabs, Rows: done.Rows, Cells: done.Cells}, nil
}

type siblingStage struct {
	ctx             context.Context
	registry        vfs.Registry
	bus             *eventbus.Bus
	filePath        string
	serial          string
	overwrite       bool
	beforeOverwrite BeforeOverwriteFunc
	ext             string
}

func stageSibling[T any](s siblingStage, produce func(io.ReaderAt, int64, io.Writer) (T, error), mapErr func(error) error) (T, string, bool, error) {
	var zero T
	dir := path.Dir(cleanRelPath(s.filePath))
	if dir == "." || dir == "/" {
		dir = ""
	}
	base := path.Base(cleanRelPath(s.filePath))
	stem := strings.TrimSuffix(base, filepath.Ext(base))
	target := path.Join(dir, stem+s.ext)

	fsys, err := FilesVFS(s.registry, s.serial)
	if err != nil {
		return zero, "", false, err
	}
	existed, err := exists(s.ctx, fsys, target)
	if err != nil {
		return zero, "", false, err
	}
	if existed && !s.overwrite {
		return zero, "", false, fmt.Errorf("%w: %s already exists", vfs.ErrConflict, target)
	}

	source, size, closer, err := openZip(s.ctx, fsys, s.filePath)
	if err != nil {
		return zero, "", false, err
	}
	defer closer.Close()

	dest := Destination{Registry: s.registry, EventBus: nil}
	// Unique temp name carrying WriteTempPrefix so concurrent conversions of
	// one file never collide, listings skip it, and the periodic stale temp
	// reaper cleans up any crash leftovers (#2968).
	tempName := storageutil.WriteTempPrefix + "convert-" + rand.Text() + s.ext
	pr, pw := io.Pipe()
	type outcome struct {
		result T
		err    error
	}
	doneCh := make(chan outcome, 1)
	go func() {
		result, err := produce(source, size, pw)
		pw.CloseWithError(err)
		doneCh <- outcome{result, err}
	}()
	_, writeErr := dest.WriteFile(WriteFileParams{
		Ctx: s.ctx, Reader: pr, RootDir: dir, FileName: tempName, Serial: s.serial, Overwrite: true,
	})
	pr.CloseWithError(writeErr)
	done := <-doneCh

	tempPath := path.Join(dir, tempName)
	if done.err != nil {
		discardTemp(s.ctx, fsys, tempPath)
		return zero, "", false, mapErr(done.err)
	}
	if writeErr != nil {
		discardTemp(s.ctx, fsys, tempPath)
		return zero, "", false, writeErr
	}
	if err := MoveFile(MoveFileParams{
		Ctx: s.ctx, Registry: s.registry, EventBus: s.bus,
		OldFilePath: tempPath, NewFilePath: target,
		OldDeviceSerial: s.serial, NewDeviceSerial: s.serial,
		BeforeOverwrite: s.beforeOverwrite,
	}); err != nil {
		discardTemp(s.ctx, fsys, tempPath)
		return zero, "", false, err
	}
	return done.result, target, existed, nil
}

// workbookReader writes the workbook in source to out as a .qsheet envelope.
type workbookReader func(ctx context.Context, source io.ReaderAt, size int64, out io.Writer) (xlsxutil.ConvertToQsheetResult, error)

// workbookReaderFor picks the reader for a workbook by its extension: the one
// choice the preview and the conversion share (#3271).
func workbookReaderFor(filePath string) (workbookReader, bool) {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".xlsx", ".xlsm":
		return func(ctx context.Context, source io.ReaderAt, size int64, out io.Writer) (xlsxutil.ConvertToQsheetResult, error) {
			// xlsxutil takes no context, so the writer is where a deadline
			// stops it.
			return xlsxutil.ConvertToQsheet(xlsxutil.ConvertToQsheetParams{
				Source: source, Size: size, Out: ctxWriter{ctx: ctx, w: out},
			})
		}, true
	case ".ods":
		return func(ctx context.Context, source io.ReaderAt, size int64, out io.Writer) (xlsxutil.ConvertToQsheetResult, error) {
			result, err := odsutil.ConvertToQsheet(odsutil.ConvertToQsheetParams{
				Ctx: ctx, Source: source, Size: size, Out: out,
			})
			return xlsxutil.ConvertToQsheetResult(result), err
		}, true
	case ".xls":
		return func(ctx context.Context, source io.ReaderAt, size int64, out io.Writer) (xlsxutil.ConvertToQsheetResult, error) {
			// xlsutil takes no context either.
			result, err := xlsutil.ConvertToQsheet(xlsutil.ConvertToQsheetParams{
				Source: source, Size: size, Out: ctxWriter{ctx: ctx, w: out},
			})
			return xlsxutil.ConvertToQsheetResult(result), err
		}, true
	}
	return nil, false
}

// IsWorkbookPath reports whether a path names a workbook this can preview and
// convert: .xlsx, .xlsm, .ods or .xls.
func IsWorkbookPath(filePath string) bool {
	_, ok := workbookReaderFor(filePath)
	return ok
}

// convertError maps what the workbook readers report onto the errors the
// handler already derives status codes from. A workbook that is malformed,
// password-protected or past the conversion limits is the caller's file, not a
// server fault.
func convertError(err error) error {
	for _, fault := range []error{
		xlsxutil.ErrNotSpreadsheet, xlsxutil.ErrNotQsheet, xlsxutil.ErrTooLarge,
		odsutil.ErrMalformed, odsutil.ErrTooLarge, odsutil.ErrEncrypted,
		xlsutil.ErrNotSpreadsheet, xlsutil.ErrTooLarge, xlsutil.ErrEncrypted,
		docwriteutil.ErrNotDocument, docwriteutil.ErrTooLarge,
	} {
		if errors.Is(err, fault) {
			return &UnsupportedError{Err: err}
		}
	}
	return err
}

// cleanRelPath normalizes a files-relative path to the forward-slash form the
// VFS and the storage service both address files by.
func cleanRelPath(filePath string) string {
	return strings.TrimPrefix(path.Clean("/"+filepath.ToSlash(filePath)), "/")
}

// discardTemp removes the half-written conversion. It is best effort: the
// error that got us here is the one worth reporting, and a leftover temporary
// file is a smaller problem than losing it.
func discardTemp(ctx context.Context, fsys vfs.VFS, tempPath string) {
	err := fsys.Delete(ctx, tempPath, vfs.DeleteOptions{})
	if err != nil && !errors.Is(err, vfs.ErrNotFound) {
		slog.Warn("xlsx: could not remove the partial conversion", "path", tempPath, "err", err)
	}
}

// The central directory sits at the end of the file, so the reader has to seek.
func openZip(ctx context.Context, fsys vfs.VFS, filePath string) (io.ReaderAt, int64, io.Closer, error) {
	f, err := fsys.Open(ctx, filePath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		return nil, 0, nil, &UnsupportedError{Err: fmt.Errorf("not a file: %s", filePath)}
	}
	if err != nil {
		return nil, 0, nil, notFound(err)
	}
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		f.Close()
		return nil, 0, nil, err
	}
	return f, size, f, nil
}

// ExportXlsxParams is one .qsheet to stream out as an .xlsx.
type ExportXlsxParams struct {
	// Ctx bounds the read.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the .qsheet.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Out receives the workbook as each tab is read. Nothing is written to it
	// before the first tab has been read and checked, so a source that is
	// missing, not a .qsheet, or whose first tab is past the limits fails
	// with Out untouched.
	Out io.Writer
}

// ExportXlsxResult reports the workbook that was written.
type ExportXlsxResult struct {
	// Tabs, Rows and Cells are what the sheet came to.
	Tabs  int
	Rows  int
	Cells int
}

// ExportQsheetToXlsx streams the .qsheet at params.FilePath to params.Out as
// an .xlsx that Excel, Numbers, LibreOffice and Google Sheets open, every tab
// a worksheet (#2696). It only reads: nothing is written beside the sheet, so
// the file tree does not change and there is no event to publish. What carries
// across, and how formulas do, is [xlsxutil.ExportQsheet]'s to say.
//
// The .qsheet is read front to back one tab at a time and the workbook is
// written as it goes, so neither is held whole.
func ExportQsheetToXlsx(params ExportXlsxParams) (ExportXlsxResult, error) {
	if !strings.EqualFold(filepath.Ext(params.FilePath), ".qsheet") {
		return ExportXlsxResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a Quark spreadsheet: %s", filepath.Base(params.FilePath)),
		}
	}

	source, _, err := openExportFile(params.Ctx, params.Registry, params.FilePath, params.Serial)
	if err != nil {
		return ExportXlsxResult{}, err
	}
	defer source.Close()

	exported, err := xlsxutil.ExportQsheet(xlsxutil.ExportQsheetParams{Source: source, Out: params.Out})
	return ExportXlsxResult{Tabs: exported.Tabs, Rows: exported.Rows, Cells: exported.Cells}, convertError(err)
}

// XlsxExportName is the name to offer the export of the .qsheet at filePath
// under: the sheet's own, with .xlsx in place of .qsheet.
func XlsxExportName(filePath string) string {
	return DocumentExportName(filePath, ".xlsx")
}

// ExportCSVParams is one tab of a .qsheet to stream out as a CSV.
type ExportCSVParams struct {
	// Ctx bounds the read.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the .qsheet.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Tab is the position of the tab to write, 0 for the first.
	Tab int
	// Out receives the CSV. Nothing is written to it before the tab has been
	// read, so a source that is missing, not a .qsheet, or without that tab
	// fails with Out untouched.
	Out io.Writer
}

// ExportQsheetToCSV streams one tab of the .qsheet at params.FilePath to
// params.Out as UTF-8 CSV, each cell as it shows (#6095). It only reads:
// nothing is written beside the sheet, so there is no event to publish. What
// a cell comes to is [xlsxutil.ExportQsheetCSV]'s to say. A tab the sheet does
// not have is a [NotFoundError].
func ExportQsheetToCSV(params ExportCSVParams) error {
	if !strings.EqualFold(filepath.Ext(params.FilePath), ".qsheet") {
		return &UnsupportedError{
			Err: fmt.Errorf("not a Quark spreadsheet: %s", filepath.Base(params.FilePath)),
		}
	}
	source, _, err := openExportFile(params.Ctx, params.Registry, params.FilePath, params.Serial)
	if err != nil {
		return err
	}
	defer source.Close()
	_, err = xlsxutil.ExportQsheetCSV(xlsxutil.ExportCSVParams{Source: source, Tab: params.Tab, Out: params.Out})
	if errors.Is(err, xlsxutil.ErrNoTab) {
		return notFound(err)
	}
	return convertError(err)
}

// ExportDocumentParams is one .qdoc to stream out in another format.
type ExportDocumentParams struct {
	// Ctx bounds the read.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the .qdoc.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Write is the format, such as [docwriteutil.WriteDocx] or
	// [docwriteutil.WriteText], which say what carries across.
	Write func(docwriteutil.Params) (docwriteutil.Result, error)
	// Out receives the export as the document is read.
	Out io.Writer
}

// ExportQdoc streams the .qdoc at params.FilePath to params.Out as params.Write
// has it (#5874). It only reads: nothing is written beside the document, so
// there is no event to publish.
func ExportQdoc(params ExportDocumentParams) error {
	if !strings.EqualFold(filepath.Ext(params.FilePath), ".qdoc") {
		return &UnsupportedError{
			Err: fmt.Errorf("not a Quark document: %s", filepath.Base(params.FilePath)),
		}
	}
	source, _, err := openExportFile(params.Ctx, params.Registry, params.FilePath, params.Serial)
	if err != nil {
		return err
	}
	defer source.Close()
	_, err = params.Write(docwriteutil.Params{
		Source: source, Out: params.Out, Title: DocumentExportName(params.FilePath, ""),
	})
	return convertError(err)
}

// DocumentExportName is the name to offer the export of the .qdoc at filePath
// under: the document's own, with ext in place of .qdoc.
func DocumentExportName(filePath, ext string) string {
	base := filepath.Base(filePath)
	return strings.TrimSuffix(base, filepath.Ext(base)) + ext
}

// openExportFile opens the file an export reads, as a stream, with its size
// in bytes, from the namespace of the device serial names.
func openExportFile(ctx context.Context, registry vfs.Registry, filePath, serial string) (io.ReadCloser, int64, error) {
	fsys, err := FilesVFS(registry, serial)
	if err != nil {
		return nil, 0, err
	}
	info, err := fsys.Stat(ctx, filePath)
	if err != nil {
		return nil, 0, notFound(err)
	}
	if info.IsDir {
		return nil, 0, &UnsupportedError{Err: fmt.Errorf("not a file: %s", filePath)}
	}
	r, err := fsys.Open(ctx, filePath)
	if err != nil {
		return nil, 0, notFound(err)
	}
	return r, info.Size, nil
}

// ExportPptxParams is one .qslide to stream out as a .pptx.
type ExportPptxParams struct {
	// Ctx bounds the reads.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the .qslide.
	FilePath string
	// Serial identifies the device, empty for the internal one. Pictures are
	// read from the same device.
	Serial string
	// CanRead reports whether the caller may read a picture the presentation
	// shows, by its files-relative path. A picture it refuses is left out as
	// one that is missing would be, so an export never carries a file its
	// caller could not download. Nil refuses every picture.
	CanRead func(filePath string) bool
	// Out receives the presentation as each slide is read. Nothing is written
	// to it before the first slide has been read, so a source that is
	// missing or not a .qslide fails with Out untouched.
	Out io.Writer
}

// ExportPptxResult reports the presentation that was written.
type ExportPptxResult struct {
	// Slides is the number of slides written.
	Slides int
	// Pictures is the number of distinct pictures embedded.
	Pictures int
	// MissingPictures is the number of distinct pictures left as
	// placeholders: missing, unreadable to the caller, or not a format
	// PowerPoint shows.
	MissingPictures int
}

// ExportQslideToPptx streams the .qslide at params.FilePath to params.Out as
// a .pptx that PowerPoint, Keynote, LibreOffice and Google Slides open
// (#1172). Pictures are read from the files they name and copied into the
// package as it is written. It only reads: nothing is written beside the
// presentation, so the file tree does not change and there is no event to
// publish. What carries across is [pptxutil.ExportQslide]'s to say.
func ExportQslideToPptx(params ExportPptxParams) (ExportPptxResult, error) {
	if !strings.EqualFold(filepath.Ext(params.FilePath), ".qslide") {
		return ExportPptxResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a Quark presentation: %s", filepath.Base(params.FilePath)),
		}
	}

	source, _, err := openExportFile(params.Ctx, params.Registry, params.FilePath, params.Serial)
	if err != nil {
		return ExportPptxResult{}, err
	}
	defer source.Close()

	exported, err := pptxutil.ExportQslide(pptxutil.ExportQslideParams{
		Source: source,
		Out:    params.Out,
		OpenImage: func(ref string) (io.ReadCloser, int64, error) {
			imagePath, ok := slideImagePath(ref)
			if !ok || params.CanRead == nil || !params.CanRead(imagePath) {
				return nil, 0, errNoSlideImage
			}
			return openExportFile(params.Ctx, params.Registry, imagePath, params.Serial)
		},
	})
	if errors.Is(err, pptxutil.ErrNotQslide) || errors.Is(err, pptxutil.ErrTooLarge) {
		err = &UnsupportedError{Err: err}
	}
	return ExportPptxResult{
		Slides:          exported.Slides,
		Pictures:        exported.Pictures,
		MissingPictures: exported.MissingPictures,
	}, err
}

// PptxExportName is the name to offer the export of the .qslide at filePath
// under: the presentation's own, with .pptx in place of .qslide.
func PptxExportName(filePath string) string {
	base := filepath.Base(filePath)
	return strings.TrimSuffix(base, filepath.Ext(base)) + ".pptx"
}

// errNoSlideImage is a picture the export leaves out.
var errNoSlideImage = errors.New("picture not available to export")

// slideImagePath is the files-relative path a picture reference names, as the
// slide editor reads it: leading slashes dropped. An uploaded-asset reference
// (asset:<id>) names no file, and a path that climbs out of the files root
// names none the caller may read.
func slideImagePath(ref string) (string, bool) {
	ref = strings.TrimLeft(strings.TrimSpace(ref), "/")
	if ref == "" || strings.HasPrefix(ref, "asset:") {
		return "", false
	}
	cleaned := path.Clean(ref)
	if cleaned == ".." || strings.HasPrefix(cleaned, "../") {
		return "", false
	}
	return cleaned, true
}

// ImportPptxParams imports one PowerPoint file as a .qslide the Slides editor
// opens.
type ImportPptxParams struct {
	// Ctx bounds the read and the writes.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the files that appeared. Required, as it is for
	// every other mutation here.
	EventBus *eventbus.Bus
	// FilePath is the files-relative path of the .pptx.
	FilePath string
	// RootDir is the folder the .qslide is written into, files-relative; ""
	// is the files root.
	RootDir string
	// Serial identifies the device, empty for the internal one. The .pptx is
	// read from it and the presentation written to it.
	Serial string
}

// ImportPptxResult reports the .qslide that was written.
type ImportPptxResult struct {
	// Path is where the presentation landed, files-relative. A name already
	// taken is kept, and the import lands beside it as Talk_(1).qslide.
	Path string
	// MediaDir is the folder its pictures and fonts were stored in, "" when
	// it has none.
	MediaDir string
	// MediaDirCreated is true when the import created MediaDir.
	MediaDirCreated bool
	// Media lists the pictures and fonts stored, files-relative.
	Media []string
	// Slides and Pictures are what the presentation came to, and Fonts the
	// embedded font styles carried across.
	Slides   int
	Pictures int
	Fonts    int
	// Warnings lists what was left out or approximated, slide by slide.
	Warnings []pptxutil.ImportWarning
}

// ImportPptxToQslide reads the PowerPoint file at params.FilePath and writes
// it as a .qslide in params.RootDir, named after it (#1171). Its pictures, and
// the embedded fonts whose licenses allow it (#3657), are copied into a
// <name>_media folder beside the presentation, which names them by those
// paths. The .pptx itself is left untouched.
//
// Nothing is written over: the presentation and each picture land under a
// free numbered name when theirs is taken, as an upload that keeps both does.
// The import streams: the package is read in place, each picture is copied
// straight from the archive, and the .qslide is piped into its file a slide
// at a time. A package that fails partway leaves nothing behind.
func ImportPptxToQslide(params ImportPptxParams) (ImportPptxResult, error) {
	if !IsPptxPath(params.FilePath) {
		return ImportPptxResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a PowerPoint file Quark can import: %s", filepath.Base(params.FilePath)),
		}
	}
	staged, produced, err := importSlidesToQslide(slideImportStage{
		ctx: params.Ctx, registry: params.Registry, bus: params.EventBus,
		filePath: params.FilePath, rootDir: params.RootDir, serial: params.Serial,
	}, func(source io.ReaderAt, size int64, out io.Writer, title string, storeMedia pptxutil.StoreMediaFunc) (pptxutil.ImportPptxResult, error) {
		return pptxutil.ImportPptx(pptxutil.ImportPptxParams{
			Source:     source,
			Size:       size,
			Out:        out,
			StoreMedia: storeMedia,
			// Fonts land beside the pictures, so the folder that already
			// belongs to the presentation carries them.
			StoreFont: storeMedia,
			Title:     title,
		})
	})
	if err != nil {
		return ImportPptxResult{}, err
	}
	return ImportPptxResult{
		Path:            staged.path,
		MediaDir:        staged.mediaDir,
		MediaDirCreated: staged.mediaDirCreated,
		Media:           staged.media,
		Slides:          produced.Slides,
		Pictures:        produced.Pictures,
		Fonts:           produced.Fonts,
		Warnings:        produced.Warnings,
	}, nil
}

// ImportOdpParams imports one OpenDocument presentation (.odp) as a .qslide
// the Slides editor opens (#3274).
type ImportOdpParams struct {
	// Ctx bounds the read and the writes.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told about the files that appeared.
	EventBus *eventbus.Bus
	// FilePath is the files-relative path of the .odp.
	FilePath string
	// RootDir is the folder the .qslide is written into, files-relative; ""
	// is the files root.
	RootDir string
	// Serial identifies the device, empty for the internal one. The .odp is
	// read from it and the presentation written to it.
	Serial string
}

// ImportOdpResult reports the .qslide that was written from an .odp.
type ImportOdpResult struct {
	// Path is where the presentation landed, files-relative. A name already
	// taken is kept, and the import lands beside it as Talk_(1).qslide.
	Path string
	// MediaDir is the folder its pictures were stored in, "" when it has
	// none.
	MediaDir string
	// MediaDirCreated is true when the import created MediaDir.
	MediaDirCreated bool
	// Media lists the pictures stored, files-relative.
	Media []string
	// Slides and Pictures are what the presentation came to.
	Slides   int
	Pictures int
	// Warnings lists what was left out or approximated, slide by slide.
	Warnings []odputil.ImportWarning
}

// ImportOdpToQslide reads the OpenDocument presentation at params.FilePath and
// writes it as a .qslide in params.RootDir, named after it (#3274). Its
// pictures are copied into a <name>_media folder beside the presentation,
// leaving the .odp untouched, numbering taken names, cleaning up on failure,
// and publishing upload events as [ImportPptxToQslide] does.
func ImportOdpToQslide(params ImportOdpParams) (ImportOdpResult, error) {
	if !IsOdpPath(params.FilePath) {
		return ImportOdpResult{}, &UnsupportedError{
			Err: fmt.Errorf("not an OpenDocument presentation Quark can import: %s", filepath.Base(params.FilePath)),
		}
	}
	staged, produced, err := importSlidesToQslide(slideImportStage{
		ctx: params.Ctx, registry: params.Registry, bus: params.EventBus,
		filePath: params.FilePath, rootDir: params.RootDir, serial: params.Serial,
	}, func(source io.ReaderAt, size int64, out io.Writer, title string, storeMedia pptxutil.StoreMediaFunc) (odputil.ImportOdpResult, error) {
		return odputil.ImportOdp(odputil.ImportOdpParams{
			Ctx:        params.Ctx,
			Source:     source,
			Size:       size,
			Out:        out,
			StoreMedia: odputil.StoreMediaFunc(storeMedia),
			Title:      title,
		})
	})
	if err != nil {
		return ImportOdpResult{}, err
	}
	return ImportOdpResult{
		Path:            staged.path,
		MediaDir:        staged.mediaDir,
		MediaDirCreated: staged.mediaDirCreated,
		Media:           staged.media,
		Slides:          produced.Slides,
		Pictures:        produced.Pictures,
		Warnings:        produced.Warnings,
	}, nil
}

type slideImportStage struct {
	ctx      context.Context
	registry vfs.Registry
	bus      *eventbus.Bus
	filePath string
	rootDir  string
	serial   string
}

type stagedSlides struct {
	path            string
	mediaDir        string
	mediaDirCreated bool
	media           []string
}

func importSlidesToQslide[T any](
	s slideImportStage,
	produce func(source io.ReaderAt, size int64, out io.Writer, title string, storeMedia pptxutil.StoreMediaFunc) (T, error),
) (stagedSlides, T, error) {
	var zero T
	if climbsOut(s.rootDir) {
		return stagedSlides{}, zero, invalidPath(s.rootDir)
	}
	rootDir := cleanRelPath(s.rootDir)
	if rootDir == "." {
		rootDir = ""
	}
	base := path.Base(cleanRelPath(s.filePath))
	stem := strings.TrimSuffix(base, filepath.Ext(base))
	mediaDir := pptxutil.MediaDir(rootDir, stem)
	fsys, err := FilesVFS(s.registry, s.serial)
	if err != nil {
		return stagedSlides{}, zero, err
	}
	mediaDirExisted, err := exists(s.ctx, fsys, mediaDir)
	if err != nil {
		return stagedSlides{}, zero, err
	}

	source, size, closer, err := openZip(s.ctx, fsys, s.filePath)
	if err != nil {
		return stagedSlides{}, zero, err
	}
	defer closer.Close()

	// Each file announces itself once the import has finished, so a client
	// never opens a presentation whose pictures are still arriving.
	dest := Destination{Registry: s.registry}
	var media []string
	storeMedia := func(_, name string, r io.Reader) (string, error) {
		written, err := dest.WriteFile(WriteFileParams{
			Ctx:      s.ctx,
			Reader:   r,
			RootDir:  mediaDir,
			FileName: name,
			Serial:   s.serial,
			KeepBoth: true,
		})
		if err != nil {
			return "", err
		}
		media = append(media, written.Path)
		return written.Path, nil
	}

	type importOutcome struct {
		result T
		err    error
	}
	pr, pw := io.Pipe()
	imported := make(chan importOutcome, 1)
	go func() {
		result, err := produce(source, size, pw, stem, storeMedia)
		// Closing with the error is what stops the destination from storing a
		// truncated presentation as if it were whole.
		pw.CloseWithError(err)
		imported <- importOutcome{result: result, err: err}
	}()

	written, writeErr := dest.WriteFile(WriteFileParams{
		Ctx:      s.ctx,
		Reader:   pr,
		RootDir:  rootDir,
		FileName: stem + ".qslide",
		Serial:   s.serial,
		KeepBoth: true,
	})
	// Unblocks the import if the destination gave up first.
	pr.CloseWithError(writeErr)
	outcome := <-imported

	if outcome.err != nil || writeErr != nil {
		discardSlideImport(s.ctx, s.filePath, fsys, media, mediaDir, mediaDirExisted)
		if outcome.err != nil {
			return stagedSlides{}, zero, importError(outcome.err)
		}
		return stagedSlides{}, zero, writeErr
	}
	if len(media) > 0 {
		if err := photos.MarkDocumentMedia(s.ctx, fsys, mediaDir); err != nil {
			discardTemp(s.ctx, fsys, written.Path)
			discardSlideImport(s.ctx, s.filePath, fsys, media, mediaDir, mediaDirExisted)
			return stagedSlides{}, zero, err
		}
	}

	publish := func(dir string) {
		if s.bus != nil {
			s.bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dir, DeviceSerial: s.serial})
		}
	}
	publish(rootDir)
	staged := stagedSlides{
		path:  written.Path,
		media: media,
	}
	if len(media) > 0 {
		staged.mediaDir = mediaDir
		staged.mediaDirCreated = !mediaDirExisted
		publish(mediaDir)
	}
	return staged, outcome.result, nil
}

// IsPptxPath reports whether a path names a PowerPoint presentation this can
// import: a .pptx, or the macro-enabled .pptm and slide-show .ppsx that share
// its format. The legacy binary .ppt does not.
func IsPptxPath(filePath string) bool {
	switch strings.ToLower(filepath.Ext(filePath)) {
	case ".pptx", ".pptm", ".ppsx":
		return true
	}
	return false
}

// IsOdpPath reports whether a path names an OpenDocument presentation (.odp)
// this can preview and import (#3274).
func IsOdpPath(filePath string) bool {
	return strings.EqualFold(filepath.Ext(filePath), ".odp")
}

// importError makes a package that is malformed, password-protected or past
// the import limits the caller's file, not a server fault.
func importError(err error) error {
	if errors.Is(err, pptxutil.ErrNotPptx) || errors.Is(err, pptxutil.ErrTooLarge) ||
		errors.Is(err, odputil.ErrMalformed) || errors.Is(err, odputil.ErrTooLarge) ||
		errors.Is(err, odputil.ErrEncrypted) {
		return &UnsupportedError{Err: err}
	}
	return err
}

// discardSlideImport removes the pictures an import that failed had stored,
// and their folder when the import created it. The .qslide itself is written
// atomically, so a failed one never lands. It is best effort: the error that
// got us here is the one worth reporting.
func discardSlideImport(ctx context.Context, filePath string, fsys vfs.VFS, media []string, mediaDir string, mediaDirExisted bool) {
	for _, p := range media {
		discardTemp(ctx, fsys, p)
	}
	if len(media) > 0 && !mediaDirExisted {
		discardTemp(ctx, fsys, mediaDir)
	}
	if len(media) > 0 {
		slog.Info("slides: removed the pictures of a failed import", "path", filePath, "count", len(media))
	}
}
