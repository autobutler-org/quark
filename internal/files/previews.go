package files

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/odputil"
	"github.com/autobutler-org/quark/pkg/util/officezip"
	"github.com/autobutler-org/quark/pkg/util/pptxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/xlsxutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"io"
	"log/slog"
	"net/http"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func (r *previewsRouter) getPart(c *gin.Context) *serverutil.Response {
	part := c.Query("part")
	if part == "" {
		return serverutil.BadRequest(errors.New("part query parameter is required"))
	}
	source, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}

	opened, err := OpenDocumentPart(OpenDocumentPartParams{
		Ctx:    c.Request.Context(),
		Source: source,
		Part:   part,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	defer func() {
		if err := opened.Close(); err != nil {
			slog.Warn("previews: closing a document part failed", "path", source.FilePath, "part", part, "err", err)
		}
	}()

	c.Header("X-Content-Type-Options", "nosniff")
	c.DataFromReader(http.StatusOK, -1, opened.ContentType, opened.Reader, nil)
	return nil
}

func (r *previewsRouter) getProperties(c *gin.Context) *serverutil.Response {
	filePath, serial := c.Query("filePath"), c.Query("serial")
	if refusal := r.checkRead(c, filePath, serial); refusal != nil {
		return refusal
	}
	result, err := Read(ReadParams{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		FilePath: filePath,
		Serial:   serial,
	})
	if err != nil {
		slog.Warn("previews: reading document properties failed", "path", filePath, "err", err)
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(result.Properties)
}

// readableDocument reads the request's filePath, serial and version and
// checks that the caller may read the document. A response is returned when
// they may not, or the request is incomplete. Reading a version needs the
// same read access as the file it is a version of.
func (r *previewsRouter) readableDocument(c *gin.Context) (DocumentSource, *serverutil.Response) {
	source := DocumentSource{
		Registry: r.deps.VFSRegistry,
		FilePath: c.Query("filePath"),
		Serial:   c.Query("serial"),
		Versions: r.deps.FileVersions,
		Version:  c.Query("version"),
	}
	return source, r.checkRead(c, source.FilePath, source.Serial)
}

// checkRead answers with a refusal unless filePath is set and the caller may
// read it on the device serial.
func (r *previewsRouter) checkRead(c *gin.Context, filePath, serial string) *serverutil.Response {
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	return apiutil.CheckAccess(access, serial, filePath, accessutil.Read, apiutil.ErrFileNotFound)
}

// acquireDecode takes an IO semaphore Decode slot for a conversion, so a
// burst of opens queues rather than stacking parsers. It answers 503 when no
// slot frees up in time; otherwise the caller calls release when done.
func (r *previewsRouter) acquireDecode(c *gin.Context) (release func(), busy *serverutil.Response) {
	sem := r.deps.IOSemaphore.For(iosemutil.Decode)
	if sem == nil {
		return func() {}, nil
	}
	if !sem.AcquireDefault(c.Request.Context()) {
		slog.Warn("previews: IO semaphore timed out", "path", c.Query("filePath"), "available", sem.Available(), "cap", sem.Cap())
		c.Header("Retry-After", "5")
		return nil, serverutil.ServiceUnavailable(errors.New("server busy, please retry"))
	}
	return sem.Release, nil
}

var previewsRouteOps = map[string]serverutil.OperationSpec{
	"GET /previews/document": {
		Summary:     "Preview a word-processing document",
		Description: "Streams a .docx, .docm or .odt document as NDJSON, one block per line, for the read-only document viewer: a meta line, then headings, paragraphs, list items, tables, images (naming the part GET /previews/part serves), page breaks and omitted markers, then an end line with word, character and paragraph counts, warnings, and truncated set when a limit stopped the document early. The end line is always last: a stream without one was cut off by a server error. Nothing the document contains is executed or fetched. A file that is not what its name says is a 400. Needs read access on the document.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the document"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "version", In: "query", Description: "A version id from GET /versions: preview that version of the file instead of the file as it is now. Versions are kept on the internal drive only, so this takes no serial"},
		},
		ResponseDesc: "NDJSON block stream",
		Response:     "",
		ResponseType: "application/x-ndjson",
		Errors:       []int{400, 404, 500, 503},
	},
	"GET /previews/part": {
		Summary:     "Get an image from inside a document",
		Description: "Streams one image a document preview's image block names. This is not a general zip browser: only a PNG, JPEG, GIF, WebP or BMP entry under the document's media folder (word/media/ for .docx and .docm, ppt/media/ for .pptx, .pptm and .ppsx, Pictures/ for .odt and .odp), named without any climbing, is served, and anything else is a 404. Needs read access on the document.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the document"},
			{Name: "part", In: "query", Required: true, Description: "The image's entry inside the document, e.g. word/media/image1.png"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "version", In: "query", Description: "A version id from GET /versions: preview that version of the file instead of the file as it is now. Versions are kept on the internal drive only, so this takes no serial"},
		},
		ResponseDesc: "Image content",
		ResponseType: "image/png",
		Errors:       []int{400, 404, 500},
	},
	"GET /previews/properties": {
		Summary:     "Get a document's properties",
		Description: "Returns what a document says about itself: title, author, subject, created and modified dates, and the page, word, character, slide and sheet counts its authoring application last saved, as {title, author, subject, created, modified, pages, words, characters, slides, sheets, application, countsSource}. Fields the document does not carry are left out, and countsSource is always \"saved\": the counts are not recounted, and pages cannot be, since that needs a layout engine. Only the small metadata entry is read (docProps for DOCX, PPTX and XLSX, meta.xml for ODT, ODP and ODS, the \\info group for RTF), never the body. A file that is not what its name says, or whose metadata is oversize, is a 400. Needs read access on the document.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the document"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		Response: Properties{},
		Errors:   []int{400, 404, 500},
	},
	"GET /previews/sheet": {
		Summary:     "Preview a workbook",
		Description: "Converts an .xlsx or .xlsm workbook to .qsheet JSON for the read-only sheet viewer: what \"Open as Quark sheet\" would write, but stored nowhere. Each cell carries what the workbook displays, a formula its cached result. The JSON is streamed as the rows are read, within xlsxutil's import limits; a workbook that passes them partway ends the stream early, so a body that is not whole JSON was cut off. Macros are never opened. A file that is not what its name says is a 400. Needs read access on the workbook.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the workbook"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "version", In: "query", Description: "A version id from GET /versions: preview that version of the file instead of the file as it is now. Versions are kept on the internal drive only, so this takes no serial"},
		},
		ResponseDesc: ".qsheet JSON",
		Response:     "",
		Errors:       []int{400, 404, 500, 503},
	},
	"GET /previews/slides": {
		Summary:     "Preview a presentation",
		Description: "Converts a .pptx, .pptm, .ppsx or .odp presentation to .qslide JSON for the read-only presentation viewer: what \"Open as Quark slides\" would write, but stored nowhere. A picture is named by its entry in the package, as part:ppt/media/image3.png or part:Pictures/image1.png, which GET /previews/part serves. Macros are never opened. The import's warnings are counted in the X-Quark-Import-Warnings header, so the viewer can say that some things were not shown. A file that is not what its name says, or an encrypted presentation, is a 400. Needs read access on the presentation.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the presentation"},
			{Name: "serial", In: "query", Description: "Device serial number"},
			{Name: "version", In: "query", Description: "A version id from GET /versions: preview that version of the file instead of the file as it is now. Versions are kept on the internal drive only, so this takes no serial"},
		},
		ResponseDesc: ".qslide JSON",
		Response:     "",
		Errors:       []int{400, 404, 500, 503},
	},
}

func (r *previewsRouter) previewDocument(c *gin.Context) *serverutil.Response {
	source, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	ctx, cancel := context.WithTimeout(c.Request.Context(), previewDeadline)
	defer cancel()
	_, err := PreviewDocument(PreviewDocumentParams{
		Ctx:    ctx,
		Source: source,
		Out:    streamWriter{c: c, contentType: docreadutil.NDJSONContentType},
	})
	if err == nil {
		return nil
	}
	if c.Writer.Written() {
		// The status is committed; the missing end line tells the client.
		slog.Warn("previews: document stream stopped partway", "path", source.FilePath, "err", err)
		return nil
	}
	slog.Error("previews: document preview failed", "path", source.FilePath, "err", err)
	return serverutil.ErrorResponse(err)
}

func (r *previewsRouter) previewSlides(c *gin.Context) *serverutil.Response {
	source, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	ctx, cancel := context.WithTimeout(c.Request.Context(), previewDeadline)
	defer cancel()
	// The .qslide is held until the import returns, because the warning
	// count is a header and is known only after the last slide. It is the
	// text and layout of the deck, bounded by pptxutil's import limits; the
	// package and its pictures still stream and are never held.
	var qslide bytes.Buffer
	result, err := PreviewSlides(PreviewSlidesParams{
		Ctx:    ctx,
		Source: source,
		Out:    &qslide,
	})
	if err != nil {
		slog.Error("previews: slides preview failed", "path", source.FilePath, "err", err)
		return serverutil.ErrorResponse(err)
	}
	c.Header(importWarningsHeader, strconv.Itoa(len(result.Warnings)))
	c.Header("X-Content-Type-Options", "nosniff")
	c.Data(http.StatusOK, "application/json", qslide.Bytes())
	return nil
}

func (r *previewsRouter) previewSheet(c *gin.Context) *serverutil.Response {
	source, refusal := r.readableDocument(c)
	if refusal != nil {
		return refusal
	}
	release, busy := r.acquireDecode(c)
	if busy != nil {
		return busy
	}
	defer release()

	ctx, cancel := context.WithTimeout(c.Request.Context(), previewDeadline)
	defer cancel()
	_, err := PreviewSheet(PreviewSheetParams{
		Ctx:    ctx,
		Source: source,
		Out:    streamWriter{c: c, contentType: "application/json"},
	})
	if err == nil {
		return nil
	}
	if c.Writer.Written() {
		// The status is committed; the unfinished JSON tells the client.
		slog.Warn("previews: sheet stream stopped partway", "path", source.FilePath, "err", err)
		return nil
	}
	slog.Error("previews: sheet preview failed", "path", source.FilePath, "err", err)
	return serverutil.ErrorResponse(err)
}

// PreviewsDeps holds the dependencies required by the previews previewsRouter.
type PreviewsDeps struct {
	Database *db.DatabaseSqlc
	// FileVersions serves the version a request's version parameter names.
	FileVersions *versions.Store
	IOSemaphore  *iosemutil.Semaphore
	Storage      *storageutil.StorageService
	VFSRegistry  vfs.Registry
}

func NewPreviewsRouter(deps PreviewsDeps) serverutil.Router {
	if deps.FileVersions == nil {
		deps.FileVersions = versions.NewStore(versions.NewStoreParams{})
	}
	return &previewsRouter{deps: deps}
}

type previewsRouter struct {
	deps PreviewsDeps
}

func (r *previewsRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/previews/document", r.previewDocument),
		serverutil.ApiRoute("GET", "/previews/part", r.getPart),
		serverutil.ApiRoute("GET", "/previews/properties", r.getProperties),
		serverutil.ApiRoute("GET", "/previews/sheet", r.previewSheet),
		serverutil.ApiRoute("GET", "/previews/slides", r.previewSlides),
	}, previewsRouteOps)
}

// previewDeadline bounds one conversion, so a hostile document costs one
// failed request rather than a parser that runs until the client gives up.
const previewDeadline = 30 * time.Second

// importWarningsHeader counts what a slides preview left out or
// approximated.
const importWarningsHeader = "X-Quark-Import-Warnings"

// streamWriter writes a streamed response, setting its Content-Type only
// when the first byte goes out. A conversion that fails before then answers
// with an ordinary JSON error instead.
type streamWriter struct {
	c           *gin.Context
	contentType string
}

func (w streamWriter) Write(p []byte) (int, error) {
	if !w.c.Writer.Written() {
		w.c.Header("Content-Type", w.contentType)
		w.c.Header("X-Content-Type-Options", "nosniff")
	}
	return w.c.Writer.Write(p)
}

// MaxDocumentPartBytes bounds one image served out of a document, the same
// bound pptxutil puts on an imported picture.
const MaxDocumentPartBytes = 100 << 20 // 100 MiB

// DocumentSource names the document a preview reads: the file at FilePath
// on the device Serial as it is now, or, when Version is set, that version
// of it from its history.
type DocumentSource struct {
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the document.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
	// Versions is the version history Version is read from.
	Versions *versions.Store
	// Version is a version id, empty for the file as it is now. Versions
	// are kept on the internal drive only, so it takes no Serial.
	Version string
}

// errVersionOnDevice reports a version asked for on a removable drive,
// where no history is kept.
var errVersionOnDevice = &UnsupportedError{Err: errors.New("version history is kept on the internal drive only")}

// open opens the document for the zip readers, sized and seekable: the file
// itself, or the version's snapshot. Neither is buffered.
func (s DocumentSource) open(ctx context.Context) (io.ReaderAt, int64, io.Closer, error) {
	if s.Version == "" {
		fsys, err := FilesVFS(s.Registry, s.Serial)
		if err != nil {
			return nil, 0, nil, err
		}
		return openZip(ctx, fsys, s.FilePath)
	}
	if s.Serial != "" {
		return nil, 0, nil, errVersionOnDevice
	}
	if s.Versions == nil {
		return nil, 0, nil, errors.New("previews: no version history to read a version from")
	}
	fsys, err := FilesVFS(s.Registry, "")
	if err != nil {
		return nil, 0, nil, err
	}
	opened, err := s.Versions.Open(versions.OpenParams{Ctx: ctx, FS: fsys, Path: s.FilePath, ID: s.Version})
	if err != nil {
		return nil, 0, nil, err
	}
	return opened.File, opened.Version.Size, opened.File, nil
}

// PreviewDocumentParams says which document to preview and where the block
// stream goes.
type PreviewDocumentParams struct {
	// Ctx ends the preview early when it is done.
	Ctx context.Context
	// Source is the document, or a version of it.
	Source DocumentSource
	// Out receives the NDJSON block stream. Nothing is written to it until
	// the document has opened, so a file that cannot be previewed fails
	// before the first byte.
	Out io.Writer
}

// PreviewDocumentResult reports what a preview wrote.

// Truncated reports that a limit stopped the stream before the
// document's end.

// PreviewDocument streams a word-processing document as the NDJSON block
// stream the document viewer draws (docs/architecture/read-only-documents.md,
// Decision 2). The document is read in place and each block is written as it
// is read. A failure before output begins is a [NotFoundError] or an
// [UnsupportedError]; one after it leaves the stream without its end line,
// which is how the client tells a cut-off stream from a whole one.
func PreviewDocument(params PreviewDocumentParams) (bool,

	error) {
	format, ok := docreadutil.FormatForName(params.Source.FilePath)
	if !ok {
		return false, &UnsupportedError{
			Err: fmt.Errorf("not a document Quark can show: %s", filepath.Base(params.Source.FilePath)),
		}
	}
	source, size, closer, err := params.Source.open(params.Ctx)
	if err != nil {
		return false, err
	}
	defer closer.Close()

	result, err := docreadutil.Convert(docreadutil.ConvertParams{
		Ctx:    params.Ctx,
		Source: source,
		Size:   size,
		Format: format,
		Output: docreadutil.OutputNDJSON,
		Out:    params.Out,
	})
	if err != nil {
		return false, documentError(err)
	}
	return result.Truncated, nil
}

// OpenDocumentPartParams names one image inside a document.
type OpenDocumentPartParams struct {
	// Ctx bounds opening the document.
	Ctx context.Context
	// Source is the document, or a version of it.
	Source DocumentSource
	// Part is the image's entry name inside the document, as an image
	// block names it: "word/media/image1.png".
	Part string
}

// OpenDocumentPartResult is an opened image part.
type OpenDocumentPartResult struct {
	// Reader streams the image, failing once it passes
	// [MaxDocumentPartBytes] whatever size the entry declares.
	Reader io.Reader
	// ContentType is the image's media type, from its extension.
	ContentType string
	// Close closes the part and the document it is read from.
	Close func() error
}

// OpenDocumentPart opens one image inside a document for streaming. It is
// not a general zip browser: only an entry under the format's media folder,
// named without any climbing, with an image extension the client decodes,
// and present in the document's directory, is served. Anything else is a
// [NotFoundError].
func OpenDocumentPart(params OpenDocumentPartParams) (OpenDocumentPartResult, error) {
	mediaDir, ok := documentMediaDir(params.Source.FilePath)
	if !ok {
		return OpenDocumentPartResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a document Quark can show: %s", filepath.Base(params.Source.FilePath)),
		}
	}
	contentType, ok := documentPartContentType(mediaDir, params.Part)
	if !ok {
		return OpenDocumentPartResult{}, notFoundf("no image %q in the document", params.Part)
	}
	source, size, closer, err := params.Source.open(params.Ctx)
	if err != nil {
		return OpenDocumentPartResult{}, err
	}
	pkg, err := officezip.Open(source, size, officezip.Limits{
		MaxPartBytes:  MaxDocumentPartBytes,
		MaxTotalBytes: MaxDocumentPartBytes,
	})
	if err != nil {
		closer.Close()
		return OpenDocumentPartResult{}, documentError(err)
	}
	part, err := pkg.Part(params.Part)
	if err != nil {
		closer.Close()
		if errors.Is(err, officezip.ErrMissingPart) {
			return OpenDocumentPartResult{}, notFoundf("no image %q in the document", params.Part)
		}
		return OpenDocumentPartResult{}, documentError(err)
	}
	return OpenDocumentPartResult{
		Reader:      part,
		ContentType: contentType,
		Close: func() error {
			return errors.Join(part.Close(), closer.Close())
		},
	}, nil
}

// documentMediaDir returns the folder, lowercased, that a document of
// filePath's kind keeps its pictures in, "" for one with no media folder
// (RTF), and whether it is a kind Quark previews at all. Each format's media
// folder joins here as its reader lands.
func documentMediaDir(filePath string) (string, bool) {
	if IsPptxPath(filePath) {
		return "ppt/media/", true
	}
	if IsOdpPath(filePath) {
		// Matched lowercased; ODF writes Pictures/.
		return "pictures/", true
	}
	format, ok := docreadutil.FormatForName(filePath)
	switch format {
	case docreadutil.FormatDOCX, docreadutil.FormatDOCM:
		return "word/media/", true
	case docreadutil.FormatODT:
		// Matched lowercased; ODF writes Pictures/.
		return "pictures/", true
	}
	return "", ok
}

// documentPartContentType reports whether part names an image the part
// endpoint may serve from a document whose media folder is mediaDir, and its
// media type: an entry under that folder, already in clean form, with an
// extension the client decodes.
func documentPartContentType(mediaDir, part string) (string, bool) {
	lower := strings.ToLower(part)
	if mediaDir == "" || part == "" || strings.ContainsAny(part, "\\\x00") || path.Clean(part) != part ||
		strings.Contains(part, "..") || !strings.HasPrefix(lower, mediaDir) || len(lower) == len(mediaDir) {
		return "", false
	}
	switch path.Ext(lower) {
	case ".png":
		return "image/png", true
	case ".jpg", ".jpeg":
		return "image/jpeg", true
	case ".gif":
		return "image/gif", true
	case ".webp":
		return "image/webp", true
	case ".bmp":
		// PowerPoint shows BMP, and pptxutil brings it in.
		return "image/bmp", true
	}
	return "", false
}

// PackagePartPrefix starts the picture reference a slides preview writes:
// part:ppt/media/image3.png names an entry GET /previews/part serves.
const PackagePartPrefix = "part:"

// PreviewSlidesParams says which presentation to preview and where its
// .qslide JSON goes.
type PreviewSlidesParams struct {
	// Ctx ends the preview early when it is done, at the next slide or
	// picture.
	Ctx context.Context
	// Source is the presentation, or a version of it.
	Source DocumentSource
	// Out receives the .qslide JSON, a slide at a time. Nothing is written
	// to it until the package has opened, so a file that is not a
	// presentation fails before the first byte.
	Out io.Writer
}

// PreviewSlidesResult reports what a preview wrote.
type PreviewSlidesResult struct {
	// Slides is the number of slides written.
	Slides int
	// Warnings lists what was left out or approximated, slide by slide, as
	// an import reports it.
	Warnings []pptxutil.ImportWarning
}

// PreviewSlides streams a PowerPoint or OpenDocument presentation as the
// .qslide JSON the presentation viewer draws
// (docs/architecture/read-only-documents.md, presentations). It is an import
// that stores nothing: each picture is named by its entry in the package, as
// [PackagePartPrefix] followed by the entry, and the bytes stay in the file.
// The reader each picture comes with is drained to io.Discard rather than
// dropped, because the import checks its size limits against what is read: a
// deck shows the pictures "Open as Quark slides" would bring in, and no
// others. Draining streams; nothing is held.
//
// A failure before output begins is a [NotFoundError] or an
// [UnsupportedError]; one after it leaves the JSON unfinished.
func PreviewSlides(params PreviewSlidesParams) (PreviewSlidesResult, error) {
	isPptx := IsPptxPath(params.Source.FilePath)
	if !isPptx && !IsOdpPath(params.Source.FilePath) {
		return PreviewSlidesResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a presentation Quark can show: %s", filepath.Base(params.Source.FilePath)),
		}
	}
	source, size, closer, err := params.Source.open(params.Ctx)
	if err != nil {
		return PreviewSlidesResult{}, err
	}
	defer closer.Close()

	base := path.Base(cleanRelPath(params.Source.FilePath))
	title := strings.TrimSuffix(base, filepath.Ext(base))
	out := ctxWriter{ctx: params.Ctx, w: params.Out}
	storeMedia := func(part, _ string, r io.Reader) (string, error) {
		if err := params.Ctx.Err(); err != nil {
			return "", err
		}
		if _, err := io.Copy(io.Discard, r); err != nil {
			return "", err
		}
		return PackagePartPrefix + part, nil
	}
	if isPptx {
		result, err := pptxutil.ImportPptx(pptxutil.ImportPptxParams{
			Source: source,
			Size:   size,
			// pptxutil takes no context, so the writer and the picture
			// callback are where a deadline stops it.
			Out:        out,
			StoreMedia: storeMedia,
			Title:      title,
		})
		if err != nil {
			return PreviewSlidesResult{}, importError(err)
		}
		return PreviewSlidesResult{Slides: result.Slides, Warnings: result.Warnings}, nil
	}

	result, err := odputil.ImportOdp(odputil.ImportOdpParams{
		Ctx:        params.Ctx,
		Source:     source,
		Size:       size,
		Out:        out,
		StoreMedia: storeMedia,
		Title:      title,
	})
	if err != nil {
		return PreviewSlidesResult{}, importError(err)
	}
	warnings := make([]pptxutil.ImportWarning, 0, len(result.Warnings))
	for _, w := range result.Warnings {
		warnings = append(warnings, pptxutil.ImportWarning{Slide: w.Slide, Message: w.Message})
	}
	return PreviewSlidesResult{Slides: result.Slides, Warnings: warnings}, nil
}

// PreviewSheetParams says which workbook to preview and where its .qsheet
// JSON goes.
type PreviewSheetParams struct {
	// Ctx ends the preview early when it is done, at the next write.
	Ctx context.Context
	// Source is the workbook, or a version of it.
	Source DocumentSource
	// Out receives the .qsheet JSON as its rows are read. Nothing is
	// written to it until the workbook, its string table and its styles
	// have been read, so a file that is not a workbook fails before the
	// first byte.
	Out io.Writer
}

// PreviewSheet streams an Excel workbook as the .qsheet JSON the read-only
// sheet viewer draws: what [ConvertXlsxToQsheet] would write beside the
// workbook, written to Out instead and stored nowhere. The workbook is read
// in place through its zip directory and the rows go out as they are read,
// so what it costs is bounded by xlsxutil's import limits, not by the file.
//
// A failure before output begins is a [NotFoundError] or an
// [UnsupportedError]; one after it, such as a workbook past
// [xlsxutil.MaxCells], leaves the JSON unfinished.
func PreviewSheet(params PreviewSheetParams) (xlsxutil.ConvertToQsheetResult, error) {
	if !IsXlsxPath(params.Source.FilePath) {
		return xlsxutil.ConvertToQsheetResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a workbook Quark can show: %s", filepath.Base(params.Source.FilePath)),
		}
	}
	source, size, closer, err := params.Source.open(params.Ctx)
	if err != nil {
		return xlsxutil.ConvertToQsheetResult{}, err
	}
	defer closer.Close()

	result, err := xlsxutil.ConvertToQsheet(xlsxutil.ConvertToQsheetParams{
		Source: source,
		Size:   size,
		// xlsxutil takes no context, so the writer is where a deadline
		// stops it.
		Out: ctxWriter{ctx: params.Ctx, w: params.Out},
	})
	if err != nil {
		return xlsxutil.ConvertToQsheetResult{}, convertError(err)
	}
	return result, nil
}

// ctxWriter fails a write once its context is done.
type ctxWriter struct {
	ctx context.Context
	w   io.Writer
}

func (c ctxWriter) Write(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.w.Write(p)
}
