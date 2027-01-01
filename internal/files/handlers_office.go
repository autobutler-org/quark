package files

import (
	"errors"
	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/docwriteutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
	"log/slog"
	"path"
	"strconv"
)

func (r *router) convertDocument(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, path.Dir(filePath)); resp != nil {
		return resp
	}

	result, err := ConvertDocumentToQdoc(ConvertDocumentParams{
		Ctx:             c.Request.Context(),
		Registry:        r.deps.VFSRegistry,
		EventBus:        r.deps.EventBus,
		FilePath:        filePath,
		Serial:          serial,
		Overwrite:       c.Query("overwrite") == "true",
		BeforeOverwrite: r.beforeSave(c, serial),
	})
	if err != nil {
		slog.Error("convert: document conversion failed", "path", filePath, "err", err)
		if errors.Is(err, vfs.ErrConflict) {
			return serverutil.Conflict(err)
		}
		return serverutil.ErrorResponse(err)
	}
	if !result.Replaced {
		accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.Path)
	}

	warnings := result.Warnings
	if warnings == nil {
		warnings = []string{}
	}
	return serverutil.Ok().WithData(ConvertDocumentJSON{
		Path:      result.Path,
		Truncated: result.Truncated,
		Words:     result.Words,
		Warnings:  warnings,
	})
}

func (r *router) convertXlsx(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, path.Dir(filePath)); resp != nil {
		return resp
	}

	result, err := ConvertXlsxToQsheet(ConvertXlsxParams{
		Ctx:       c.Request.Context(),
		Registry:  r.deps.VFSRegistry,
		EventBus:  r.deps.EventBus,
		FilePath:  filePath,
		Serial:    serial,
		Overwrite: c.Query("overwrite") == "true",
		// A conversion over a .qsheet snapshots it first (#2992).
		BeforeOverwrite: r.beforeSave(c, serial),
	})
	if err != nil {
		// A conversion runs for as long as the workbook is large, and the
		// access log only carries the status code, so a failure part-way
		// through is otherwise undiagnosable from the server logs (#1705).
		slog.Error("convert: xlsx conversion failed", "path", filePath, "err", err)
		if errors.Is(err, vfs.ErrConflict) {
			return serverutil.Conflict(err)
		}
		return serverutil.ErrorResponse(err)
	}
	if !result.Replaced {
		accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.Path)
	}

	return serverutil.Ok().WithData(ConvertXlsxJSON{
		Path:  result.Path,
		Tabs:  result.Tabs,
		Rows:  result.Rows,
		Cells: result.Cells,
	})
}

// xlsxContentType is the media type of an .xlsx workbook.
const xlsxContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

func (r *router) exportXlsx(c *gin.Context) *serverutil.Response {
	filePath, serial, resp := r.sheetExportSource(c)
	if resp != nil {
		return resp
	}
	return writeExport(c, filePath, xlsxContentType, XlsxExportName(filePath), "export: xlsx export stopped partway", func() error {
		_, err := ExportQsheetToXlsx(ExportXlsxParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			Out:      c.Writer,
		})
		return err
	})
}

func (r *router) exportCSV(c *gin.Context) *serverutil.Response {
	tab := 0
	if raw := c.Query("tab"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 0 {
			return serverutil.BadRequest(errors.New("tab must be a tab's position, 0 for the first"))
		}
		tab = n
	}
	filePath, serial, resp := r.sheetExportSource(c)
	if resp != nil {
		return resp
	}
	return writeExport(c, filePath, "text/csv; charset=utf-8", DocumentExportName(filePath, ".csv"), "export: csv export stopped partway", func() error {
		return ExportQsheetToCSV(ExportCSVParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			Tab:      tab,
			Out:      c.Writer,
		})
	})
}

// sheetExportSource checks a request to export a .qsheet: the filePath it
// names, the Sheets grant for one, and read access on it. It returns the path
// and serial, or the response that refuses the request.
func (r *router) sheetExportSource(c *gin.Context) (filePath, serial string, resp *serverutil.Response) {
	filePath = c.Query("filePath")
	if filePath == "" {
		return "", "", serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := requireExportApp(c, r.deps.Database, filePath, storageutil.FileTypeQsheet, authutil.AppSheets); resp != nil {
		return "", "", resp
	}
	serial = c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return "", "", resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return "", "", serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	return filePath, serial, nil
}

// docxContentType is the media type of a .docx document.
const docxContentType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

func (r *router) exportDocx(c *gin.Context) *serverutil.Response {
	return r.exportDocument(c, docxContentType, ".docx", docwriteutil.WriteDocx)
}

func (r *router) exportTxt(c *gin.Context) *serverutil.Response {
	return r.exportDocument(c, "text/plain; charset=utf-8", ".txt", docwriteutil.WriteText)
}

func (r *router) exportMarkdown(c *gin.Context) *serverutil.Response {
	return r.exportDocument(c, "text/markdown; charset=utf-8", ".md", docwriteutil.WriteMarkdown)
}

func (r *router) exportHTML(c *gin.Context) *serverutil.Response {
	return r.exportDocument(c, "text/html; charset=utf-8", ".html", docwriteutil.WriteHTML)
}

func (r *router) exportDocument(
	c *gin.Context, contentType, ext string,
	write func(docwriteutil.Params) (docwriteutil.Result, error),
) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := requireExportApp(c, r.deps.Database, filePath, storageutil.FileTypeQdoc, authutil.AppDocs); resp != nil {
		return resp
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	return writeExport(c, filePath, contentType, DocumentExportName(filePath, ext), "export: document export stopped partway", func() error {
		return ExportQdoc(ExportDocumentParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			Write:    write,
			Out:      c.Writer,
		})
	})
}

// pptxContentType is the media type of a .pptx presentation.
const pptxContentType = "application/vnd.openxmlformats-officedocument.presentationml.presentation"

func (r *slidesRouter) exportPptx(c *gin.Context) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := requireExportApp(c, r.deps.Database, filePath, storageutil.FileTypeQslide, authutil.AppSlides); resp != nil {
		return resp
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if !access.Check(serial, filePath, accessutil.Read).Readable {
		return serverutil.NotFound(apiutil.ErrFileNotFound)
	}
	return writeExport(c, filePath, pptxContentType, PptxExportName(filePath), "export: pptx export stopped partway", func() error {
		_, err := ExportQslideToPptx(ExportPptxParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			FilePath: filePath,
			Serial:   serial,
			CanRead: func(imagePath string) bool {
				return access.Check(serial, imagePath, accessutil.Read).Readable
			},
			Out: c.Writer,
		})
		return err
	})
}

type importedSlidesOwner struct {
	path            string
	mediaDir        string
	mediaDirCreated bool
	media           []string
	data            any
}

func (r *slidesRouter) importSlides(
	c *gin.Context,
	logMsg string,
	run func(filePath, rootDir, serial string) (importedSlidesOwner, error),
) *serverutil.Response {
	filePath := c.Query("filePath")
	if filePath == "" {
		return serverutil.BadRequest(errors.New("filePath query parameter is required"))
	}
	if resp := apiutil.RequireApp(c, r.deps.Database, authutil.AppFiles); resp != nil {
		return resp
	}
	rootDir, ok := c.GetQuery("rootDir")
	if !ok {
		rootDir = path.Dir(filePath)
	}
	if rootDir == "." {
		rootDir = ""
	}
	serial := c.Query("serial")

	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if resp := gateReadWrite(access, serial, filePath, rootDir); resp != nil {
		return resp
	}

	result, err := run(filePath, rootDir, serial)
	if err != nil {
		// An import runs for as long as the package is large, and the access
		// log only carries the status code (#1705).
		slog.Error(logMsg, "path", filePath, "err", err)
		return serverutil.ErrorResponse(err)
	}
	accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.path)
	if result.mediaDirCreated {
		accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, result.mediaDir)
	} else {
		for _, p := range result.media {
			accessutil.RecordOwner(c.Request.Context(), r.deps.Database, access, serial, p)
		}
	}
	return serverutil.Ok().WithData(result.data)
}

func (r *slidesRouter) importPptx(c *gin.Context) *serverutil.Response {
	return r.importSlides(c, "import: pptx import failed", func(filePath, rootDir, serial string) (importedSlidesOwner, error) {
		result, err := ImportPptxToQslide(ImportPptxParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			EventBus: r.deps.EventBus,
			FilePath: filePath,
			RootDir:  rootDir,
			Serial:   serial,
		})
		if err != nil {
			return importedSlidesOwner{}, err
		}
		warnings := make([]ImportWarningJSON, 0, len(result.Warnings))
		for _, w := range result.Warnings {
			warnings = append(warnings, ImportWarningJSON{Slide: w.Slide, Message: w.Message})
		}
		return importedSlidesOwner{
			path:            result.Path,
			mediaDir:        result.MediaDir,
			mediaDirCreated: result.MediaDirCreated,
			media:           result.Media,
			data: ImportPptxJSON{
				Path:     result.Path,
				MediaDir: result.MediaDir,
				Slides:   result.Slides,
				Pictures: result.Pictures,
				Fonts:    result.Fonts,
				Warnings: warnings,
			},
		}, nil
	})
}

func (r *slidesRouter) importOdp(c *gin.Context) *serverutil.Response {
	return r.importSlides(c, "import: odp import failed", func(filePath, rootDir, serial string) (importedSlidesOwner, error) {
		result, err := ImportOdpToQslide(ImportOdpParams{
			Ctx:      c.Request.Context(),
			Registry: r.deps.VFSRegistry,
			EventBus: r.deps.EventBus,
			FilePath: filePath,
			RootDir:  rootDir,
			Serial:   serial,
		})
		if err != nil {
			return importedSlidesOwner{}, err
		}
		warnings := make([]ImportWarningJSON, 0, len(result.Warnings))
		for _, w := range result.Warnings {
			warnings = append(warnings, ImportWarningJSON{Slide: w.Slide, Message: w.Message})
		}
		return importedSlidesOwner{
			path:            result.Path,
			mediaDir:        result.MediaDir,
			mediaDirCreated: result.MediaDirCreated,
			media:           result.Media,
			data: ImportOdpJSON{
				Path:     result.Path,
				MediaDir: result.MediaDir,
				Slides:   result.Slides,
				Pictures: result.Pictures,
				Warnings: warnings,
			},
		}, nil
	})
}
