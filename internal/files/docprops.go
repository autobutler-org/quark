// Package files owns file browsing, search, upload/download, archives, document previews/properties, and HTTP routes.
package files

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/officezip"
	"github.com/autobutler-org/quark/pkg/vfs"
	"io"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const (
	// MaxMetadataBytes bounds one metadata entry unpacked. Real ones are a
	// few kilobytes; the cap keeps a hostile entry from costing more.
	MaxMetadataBytes = 1 << 20 // 1 MiB
	// MaxRTFHeaderBytes bounds how much of an RTF is scanned for its \info
	// group, which writers put before the body.
	MaxRTFHeaderBytes = 1 << 20 // 1 MiB
	// CountsSourceSaved is [Properties.CountsSource]: the counts are what
	// the authoring application last stored.
	CountsSourceSaved = "saved"
)

// Properties is what a document says about itself. A field the document
// does not carry is its zero value and is left out of the JSON.
type Properties struct {
	Title   string `json:"title,omitempty"`
	Author  string `json:"author,omitempty"`
	Subject string `json:"subject,omitempty"`
	// Created and Modified are RFC 3339 when the document's date parses as
	// one, and the document's own text otherwise.
	Created     string `json:"created,omitempty"`
	Modified    string `json:"modified,omitempty"`
	Pages       int    `json:"pages,omitempty"`
	Words       int    `json:"words,omitempty"`
	Characters  int    `json:"characters,omitempty"`
	Slides      int    `json:"slides,omitempty"`
	Sheets      int    `json:"sheets,omitempty"`
	Application string `json:"application,omitempty"`
	// CountsSource is always [CountsSourceSaved].
	CountsSource string `json:"countsSource"`
}

// ErrUnsupportedFormat is a file name whose extension is no format this
// package reads.
var ErrUnsupportedFormat = errors.New("docpropsutil: unsupported document format")

// ErrMalformed is a file that is not the format its name says, or whose
// metadata entry is not well-formed.
var ErrMalformed = errors.New("docpropsutil: the document is malformed")

// ErrTooLarge is a metadata entry past [MaxMetadataBytes] or the package
// limits.
var ErrTooLarge = errors.New("docpropsutil: the document's metadata is too large")

// ExtractParams is a document already opened for random access.
type ExtractParams struct {
	// Source is the document, read in place.
	Source io.ReaderAt
	// Size is the document's length in bytes.
	Size int64
	// Name is the document's file name; its extension picks the format.
	Name string
}

// ExtractResult is what a document says about itself.
type ExtractResult struct {
	Properties Properties
}

// Extract reads the properties of one document. Metadata the document does
// not carry is not an error: the result is simply empty. A file that is not
// what its name says is [ErrMalformed], and an oversize metadata entry is
// [ErrTooLarge].
func Extract(params ExtractParams) (ExtractResult, error) {
	format, ok := formatForName(params.Name)
	if !ok {
		return ExtractResult{}, fmt.Errorf("%w: %s", ErrUnsupportedFormat, filepath.Base(params.Name))
	}
	var (
		props Properties
		err   error
	)
	switch format {
	case formatOOXML:
		props, err = readOOXML(params.Source, params.Size)
	case formatODF:
		props, err = readODF(params.Source, params.Size, strings.ToLower(path.Ext(params.Name)))
	default:
		props, err = readRTF(io.NewSectionReader(params.Source, 0, params.Size))
	}
	if err != nil {
		return ExtractResult{}, err
	}
	props.CountsSource = CountsSourceSaved
	return ExtractResult{Properties: props}, nil
}

// ReadParams says which document's properties to read.
type ReadParams struct {
	// Ctx bounds opening the document.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// FilePath is the files-relative path of the document.
	FilePath string
	// Serial identifies the device, empty for the internal one.
	Serial string
}

// ReadResult is a document's properties.
type ReadResult struct {
	Properties Properties
}

// Read opens a document through the device's namespace and extracts its
// properties. A missing file is a [fileutil.NotFoundError]; a name no format
// reads, or a file that is not what its name says, is a
// [fileutil.UnsupportedError].
func Read(params ReadParams) (ReadResult, error) {
	if _, ok := formatForName(params.FilePath); !ok {
		return ReadResult{}, &UnsupportedError{
			Err: fmt.Errorf("not a document Quark can read properties from: %s", filepath.Base(params.FilePath)),
		}
	}
	fsys, err := FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return ReadResult{}, err
	}
	f, err := fsys.Open(params.Ctx, params.FilePath)
	if errors.Is(err, vfs.ErrIsDirectory) {
		return ReadResult{}, &UnsupportedError{Err: fmt.Errorf("not a file: %s", params.FilePath)}
	}
	if err != nil {
		return ReadResult{}, &NotFoundError{Err: err}
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return ReadResult{}, err
	}
	out, err := Extract(ExtractParams{Source: f, Size: size, Name: params.FilePath})
	if errors.Is(err, ErrMalformed) || errors.Is(err, ErrTooLarge) || errors.Is(err, ErrUnsupportedFormat) {
		return ReadResult{}, &UnsupportedError{Err: err}
	}
	if err != nil {
		return ReadResult{}, err
	}
	return ReadResult(out), nil
}

// formatForName picks the metadata layout a file extension uses.
func formatForName(name string) (family, bool) {
	switch strings.ToLower(path.Ext(name)) {
	case ".docx", ".docm", ".dotx", ".dotm", ".pptx", ".pptm", ".ppsx", ".potx",
		".xlsx", ".xlsm", ".xltx", ".xltm":
		return formatOOXML, true
	case ".odt", ".ott", ".odp", ".otp", ".ods", ".ots":
		return formatODF, true
	case ".rtf":
		return formatRTF, true
	}
	return 0, false
}

// openPackage opens a zip package with the metadata bounds. The package
// limits are the metadata cap: nothing but a small entry is ever read.
func openPackage(src io.ReaderAt, size int64) (*officezip.Package, error) {
	pkg, err := officezip.Open(src, size, officezip.Limits{
		MaxPartBytes:  MaxMetadataBytes,
		MaxTotalBytes: 2 * MaxMetadataBytes,
		MaxElements:   100_000,
	})
	return pkg, wrapPackageError(err)
}

// decodePart decodes one XML metadata part into v. A part the package lacks
// leaves v untouched and reports false: a document without metadata is not
// an error.
func decodePart(pkg *officezip.Package, name string, v any) (bool, error) {
	if !pkg.Has(name) {
		return false, nil
	}
	dec, err := pkg.XML(name)
	if err != nil {
		return false, wrapPackageError(err)
	}
	defer dec.Close()
	if err := dec.Decode(v); err != nil {
		return false, wrapPackageError(err)
	}
	return true, nil
}

// wrapPackageError maps officezip's and encoding/xml's errors onto this
// package's, so callers match one set.
func wrapPackageError(err error) error {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, officezip.ErrTooLarge):
		return fmt.Errorf("%w: %v", ErrTooLarge, err)
	case errors.Is(err, ErrMalformed), errors.Is(err, ErrTooLarge):
		return err
	}
	return fmt.Errorf("%w: %v", ErrMalformed, err)
}

// count parses a stored count; anything that is not a positive integer is
// absent.
func count(s string) int {
	n, err := strconv.Atoi(strings.TrimSpace(s))
	if err != nil || n < 0 {
		return 0
	}
	return n
}

// date returns an RFC 3339 form of a stored date when it parses as one, and
// the trimmed text otherwise.
func date(s string) string {
	s = strings.TrimSpace(s)
	for _, layout := range []string{time.RFC3339, "2006-01-02T15:04:05.999999999", "2006-01-02T15:04:05Z", "2006-01-02"} {
		if t, err := time.Parse(layout, s); err == nil {
			return t.UTC().Format(time.RFC3339)
		}
	}
	return s
}

// readODF reads meta.xml. ext picks what meta:page-count means: slides in a
// presentation, pages in a text document, nothing in a spreadsheet, where
// meta:table-count is the sheet count.
func readODF(src io.ReaderAt, size int64, ext string) (Properties, error) {
	pkg, err := openPackage(src, size)
	if err != nil {
		return Properties{}, err
	}
	var doc struct {
		Meta xODFMeta `xml:"meta"`
	}
	if _, err := decodePart(pkg, "meta.xml", &doc); err != nil {
		return Properties{}, err
	}
	m := doc.Meta
	author := strings.TrimSpace(m.InitialCreator)
	if author == "" {
		author = strings.TrimSpace(m.Creator)
	}
	props := Properties{
		Title:       strings.TrimSpace(m.Title),
		Author:      author,
		Subject:     strings.TrimSpace(m.Subject),
		Created:     date(m.Created),
		Modified:    date(m.Modified),
		Application: strings.TrimSpace(m.Generator),
		Words:       count(m.Statistic.Words),
		Characters:  count(m.Statistic.Characters),
	}
	switch ext {
	case ".odp", ".otp":
		props.Slides = count(m.Statistic.Pages)
	case ".ods", ".ots":
		props.Sheets = count(m.Statistic.Tables)
	default:
		props.Pages = count(m.Statistic.Pages)
	}
	return props, nil
}

// readOOXML reads docProps/core.xml and docProps/app.xml.
func readOOXML(src io.ReaderAt, size int64) (Properties, error) {
	pkg, err := openPackage(src, size)
	if err != nil {
		return Properties{}, err
	}
	var core xCore
	if _, err := decodePart(pkg, "docProps/core.xml", &core); err != nil {
		return Properties{}, err
	}
	var app xApp
	if _, err := decodePart(pkg, "docProps/app.xml", &app); err != nil {
		return Properties{}, err
	}
	props := Properties{
		Title:       strings.TrimSpace(core.Title),
		Author:      strings.TrimSpace(core.Creator),
		Subject:     strings.TrimSpace(core.Subject),
		Created:     date(core.Created),
		Modified:    date(core.Modified),
		Application: strings.TrimSpace(app.Application),
		Pages:       count(app.Pages),
		Words:       count(app.Words),
		Characters:  count(app.Characters),
		Slides:      count(app.Slides),
	}
	vs := app.HeadingPairs.Variants
	for i := 0; i+1 < len(vs); i++ {
		if strings.TrimSpace(vs[i].Name) == "Worksheets" {
			props.Sheets = count(vs[i+1].Count)
		}
	}
	return props, nil
}

// maxRTFGroupDepth bounds how deeply the scan follows nested groups.
const maxRTFGroupDepth = 256

// rtfScan reads an RTF's header for its \info group and \generator. It reads
// at most [MaxRTFHeaderBytes] and stops at the end of \info, so the body is
// never scanned.
type rtfScan struct {
	r     *bufio.Reader
	props Properties
}

// readRTF extracts properties from an RTF stream.
func readRTF(r io.Reader) (Properties, error) {
	s := &rtfScan{r: bufio.NewReader(io.LimitReader(r, MaxRTFHeaderBytes))}
	head, err := s.r.Peek(5)
	if err != nil || string(head) != `{\rtf` {
		return Properties{}, fmt.Errorf("%w: not an RTF document", ErrMalformed)
	}
	if err := s.scan(); err != nil {
		return Properties{}, err
	}
	return s.props, nil
}

// scan walks the groups of the header. Destinations it does not want are
// skipped by depth counting alone.
func (s *rtfScan) scan() error {
	depth := 0
	// infoDepth is the depth of the \info group while inside it, else 0.
	infoDepth := 0
	var field *rtfField
	for {
		b, err := s.r.ReadByte()
		if err != nil {
			return nil // the cap or the end of the file; either is fine
		}
		switch b {
		case '{':
			depth++
			if depth > maxRTFGroupDepth {
				return fmt.Errorf("%w: RTF groups nest too deeply", ErrMalformed)
			}
		case '}':
			if field != nil && depth == field.depth {
				s.store(field)
				field = nil
			}
			if infoDepth != 0 && depth == infoDepth {
				return nil
			}
			depth--
		case '\\':
			word, arg, hasArg, err := s.control()
			if err != nil {
				return nil
			}
			switch {
			case word == "info" && infoDepth == 0:
				infoDepth = depth
			case word == "generator" && field == nil:
				field = &rtfField{name: word, depth: depth}
			case infoDepth != 0 && depth == infoDepth+1 && field == nil:
				field = newRTFField(word, depth)
			case infoDepth != 0 && depth == infoDepth && hasArg:
				s.storeCount(word, arg)
			case field != nil && field.date != nil && hasArg:
				field.date[word] = arg
			case field != nil && strings.HasPrefix(word, "\\"):
				field.text.WriteString(word[1:])
			case field != nil && word == "'":
				field.text.WriteRune(rune(arg))
			case field != nil && word == "u" && hasArg:
				field.text.WriteRune(rune(uint16(arg)))
				s.skipFallback()
			}
		default:
			if field != nil && field.date == nil && b != '\r' && b != '\n' {
				s.writeText(field, b)
			}
		}
	}
}

// rtfField is one \info destination being collected: text for \title and its
// kin, or a date's \yr \mo \dy \hr \min parts.
type rtfField struct {
	name  string
	depth int
	text  strings.Builder
	date  map[string]int
}

func newRTFField(word string, depth int) *rtfField {
	f := &rtfField{name: word, depth: depth}
	if word == "creatim" || word == "revtim" {
		f.date = map[string]int{}
	}
	return f
}

// control reads a control word or symbol after a backslash, with its numeric
// argument. A symbol such as \{ comes back as the word "\\{" so the caller
// can treat it as text; \'hh as the word "'" with the byte as its argument.
func (s *rtfScan) control() (word string, arg int, hasArg bool, err error) {
	b, err := s.r.ReadByte()
	if err != nil {
		return "", 0, false, err
	}
	switch {
	case b == '\'':
		hi, _ := s.r.ReadByte()
		lo, _ := s.r.ReadByte()
		v, parseErr := strconv.ParseUint(string([]byte{hi, lo}), 16, 8)
		if parseErr != nil {
			return "'", int('?'), true, nil
		}
		return "'", int(v), true, nil
	case b == '{' || b == '}' || b == '\\':
		return "\\" + string(b), 0, false, nil
	case (b < 'a' || b > 'z') && (b < 'A' || b > 'Z'):
		return string(b), 0, false, nil
	}
	var name strings.Builder
	name.WriteByte(b)
	for {
		c, err := s.r.ReadByte()
		if err != nil {
			return name.String(), 0, false, nil
		}
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' {
			name.WriteByte(c)
			continue
		}
		return s.argument(name.String(), c)
	}
}

// argument reads the optional signed number and the one space delimiter that
// follow a control word, c being the first byte after the letters.
func (s *rtfScan) argument(word string, c byte) (string, int, bool, error) {
	var num strings.Builder
	if c == '-' || c >= '0' && c <= '9' {
		num.WriteByte(c)
		for {
			d, err := s.r.ReadByte()
			if err != nil {
				break
			}
			if d >= '0' && d <= '9' && num.Len() < 12 {
				num.WriteByte(d)
				continue
			}
			if d != ' ' {
				_ = s.r.UnreadByte()
			}
			break
		}
		n, err := strconv.Atoi(num.String())
		if err != nil {
			return word, 0, false, nil
		}
		return word, n, true, nil
	}
	if c != ' ' {
		_ = s.r.UnreadByte()
	}
	return word, 0, false, nil
}

// skipFallback drops the ANSI fallback character that follows \uN.
func (s *rtfScan) skipFallback() {
	b, err := s.r.ReadByte()
	if err != nil {
		return
	}
	if b == '\\' { // \'hh fallback
		if nb, err := s.r.ReadByte(); err == nil && nb == '\'' {
			_, _ = s.r.ReadByte()
			_, _ = s.r.ReadByte()
		} else if err == nil {
			_ = s.r.UnreadByte()
			_ = s.r.UnreadByte()
		}
		return
	}
	if b == '{' || b == '}' {
		_ = s.r.UnreadByte()
	}
}

// writeText appends a literal byte of a field's text; bytes outside ASCII
// are taken as the Latin-1 rune they most often are.
func (s *rtfScan) writeText(f *rtfField, b byte) {
	if f.text.Len() > 4096 {
		return
	}
	if b < utf8.RuneSelf {
		f.text.WriteByte(b)
		return
	}
	f.text.WriteRune(rune(b))
}

// store records a closed \info destination.
func (s *rtfScan) store(f *rtfField) {
	text := strings.TrimSpace(f.text.String())
	switch f.name {
	case "title":
		s.props.Title = text
	case "author":
		s.props.Author = text
	case "subject":
		s.props.Subject = text
	case "generator":
		s.props.Application = strings.TrimSpace(strings.TrimSuffix(text, ";"))
	case "creatim":
		s.props.Created = rtfDate(f.date)
	case "revtim":
		s.props.Modified = rtfDate(f.date)
	}
}

// storeCount records \nofpages, \nofwords and \nofchars.
func (s *rtfScan) storeCount(word string, n int) {
	if n < 0 {
		return
	}
	switch word {
	case "nofpages":
		s.props.Pages = n
	case "nofwords":
		s.props.Words = n
	case "nofchars":
		s.props.Characters = n
	}
}

// rtfDate formats a \creatim or \revtim's parts, empty when it has no year.
func rtfDate(d map[string]int) string {
	if d["yr"] <= 0 {
		return ""
	}
	month, day := max(d["mo"], 1), max(d["dy"], 1)
	t := time.Date(d["yr"], time.Month(month), day, d["hr"], d["min"], d["sec"], 0, time.UTC)
	return t.Format(time.RFC3339)
}

// family is which of the three metadata layouts a file extension uses.
type family int

const (
	formatOOXML family = iota
	formatODF
	formatRTF
)

// xCore is docProps/core.xml. Elements match on local name, so the dc:,
// dcterms: and cp: prefixes need no namespace plumbing.
type xCore struct {
	Title    string `xml:"title"`
	Creator  string `xml:"creator"`
	Subject  string `xml:"subject"`
	Created  string `xml:"created"`
	Modified string `xml:"modified"`
}

// xApp is docProps/app.xml.
type xApp struct {
	Application string `xml:"Application"`
	Pages       string `xml:"Pages"`
	Words       string `xml:"Words"`
	Characters  string `xml:"Characters"`
	Slides      string `xml:"Slides"`
	// HeadingPairs is a vector of alternating heading and count, which is
	// where a workbook says how many worksheets it holds.
	HeadingPairs struct {
		Variants []struct {
			Name  string `xml:"lpstr"`
			Count string `xml:"i4"`
		} `xml:"vector>variant"`
	} `xml:"HeadingPairs"`
}

// xODFMeta is meta.xml's office:meta element.
type xODFMeta struct {
	Title          string `xml:"title"`
	Subject        string `xml:"subject"`
	InitialCreator string `xml:"initial-creator"`
	Creator        string `xml:"creator"`
	Created        string `xml:"creation-date"`
	Modified       string `xml:"date"`
	Generator      string `xml:"generator"`
	Statistic      struct {
		Pages      string `xml:"page-count,attr"`
		Words      string `xml:"word-count,attr"`
		Characters string `xml:"character-count,attr"`
		Tables     string `xml:"table-count,attr"`
	} `xml:"document-statistic"`
}
