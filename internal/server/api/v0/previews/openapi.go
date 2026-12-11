package v0_previews

import (
	"github.com/autobutler-org/quark/pkg/util/docpropsutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /previews/document": {
		Summary:     "Preview a word-processing document",
		Description: "Streams a .docx, .docm or .odt document as NDJSON, one block per line, for the read-only document viewer: a meta line, then headings, paragraphs, list items, tables, images (naming the part GET /previews/part serves), page breaks and omitted markers, then an end line with word, character and paragraph counts, warnings, and truncated set when a limit stopped the document early. The end line is always last: a stream without one was cut off by a server error. Nothing the document contains is executed or fetched. A file that is not what its name says is a 400. Needs read access on the document.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the document"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: "NDJSON block stream",
		Response:     "",
		ResponseType: "application/x-ndjson",
		Errors:       []int{400, 404, 500, 503},
	},
	"GET /previews/part": {
		Summary:     "Get an image from inside a document",
		Description: "Streams one image a document preview's image block names. This is not a general zip browser: only a PNG, JPEG, GIF, WebP or BMP entry under the document's media folder (word/media/ for .docx and .docm, ppt/media/ for .pptx, .pptm and .ppsx, Pictures/ for .odt), named without any climbing, is served, and anything else is a 404. Needs read access on the document.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the document"},
			{Name: "part", In: "query", Required: true, Description: "The image's entry inside the document, e.g. word/media/image1.png"},
			{Name: "serial", In: "query", Description: "Device serial number"},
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
		Response: docpropsutil.Properties{},
		Errors:   []int{400, 404, 500},
	},
	"GET /previews/slides": {
		Summary:     "Preview a presentation",
		Description: "Converts a .pptx, .pptm or .ppsx presentation to .qslide JSON for the read-only presentation viewer: what \"Open as Quark slides\" would write, but stored nowhere. A picture is named by its entry in the package, as part:ppt/media/image3.png, which GET /previews/part serves. Macros are never opened. The import's warnings are counted in the X-Quark-Import-Warnings header, so the viewer can say that some things were not shown. A file that is not what its name says is a 400. Needs read access on the presentation.",
		Tags:        []string{"previews"},
		Params: []serverutil.ParamSpec{
			{Name: "filePath", In: "query", Required: true, Description: "Path to the presentation"},
			{Name: "serial", In: "query", Description: "Device serial number"},
		},
		ResponseDesc: ".qslide JSON",
		Response:     "",
		Errors:       []int{400, 404, 500, 503},
	},
}
