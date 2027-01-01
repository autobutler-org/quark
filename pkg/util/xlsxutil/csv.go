package xlsxutil

import (
	"encoding/csv"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"strconv"
	"strings"
)

// ErrNoTab reports a CSV export asked for a tab the .qsheet does not have.
// The sheet is fine; the request names something missing, so callers answer
// 404 for it.
var ErrNoTab = errors.New("xlsxutil: no such tab")

// utf8BOM starts the CSV so Excel reads it as UTF-8. Without it Excel on
// Windows opens the file in the system's legacy code page and garbles every
// accented letter; Numbers, LibreOffice and Google Sheets skip it.
const utf8BOM = "\xef\xbb\xbf"

// ExportCSVParams is one tab of a .qsheet on its way to becoming a CSV.
type ExportCSVParams struct {
	// Source is the .qsheet JSON envelope. It is read once, front to back, and
	// no further than the tab asked for.
	Source io.Reader
	// Tab is the position of the tab to write, 0 for the first, in the order
	// the editor shows them.
	Tab int
	// Out receives the CSV. Nothing is written to it until the tab has been
	// read and checked, so a source that is not a .qsheet, or has no such
	// tab, fails with Out untouched.
	Out io.Writer
}

// ExportCSVResult reports the tab that was written.
type ExportCSVResult struct {
	// Name is the tab's name, as the editor shows it.
	Name string
	// Rows and Columns are the extent written: through the last row and
	// column that show anything.
	Rows    int
	Columns int
}

// ExportQsheetCSV reads the .qsheet in params.Source and writes the tab at
// params.Tab to params.Out as UTF-8 CSV (#6095).
//
// A cell is written as it shows: text as typed, and a formula as the result
// the editor saved beside it, or its error code (#DIV/0!), never the formula
// itself. A formula with no saved result — a sheet saved before #5892 — is
// left empty rather than written as a formula the reader would recalculate
// or show as text. Formatting and the other tabs are left out. Empty rows and
// columns past the last one that shows anything are trimmed, since the
// editor saves a grid larger than what it holds.
//
// Quoting is encoding/csv's: a cell holding a comma, a quote or a line break
// is quoted, and its quotes doubled. Lines end in CRLF, as RFC 4180 has it.
//
// Only the chosen tab is held in memory; the tabs before it are skipped
// without decoding their cells, and nothing after it is read. Errors wrap
// [ErrNotQsheet] for a source that is not a .qsheet, [ErrTooLarge] past
// [MaxQsheetBytes], and [ErrNoTab] when params.Tab is out of range.
func ExportQsheetCSV(params ExportCSVParams) (ExportCSVResult, error) {
	if params.Source == nil || params.Out == nil {
		return ExportCSVResult{}, errors.New("xlsxutil: Source and Out are required")
	}
	if params.Tab < 0 {
		return ExportCSVResult{}, fmt.Errorf("%w: %d", ErrNoTab, params.Tab)
	}
	dec := json.NewDecoder(&cappedReader{r: params.Source, remaining: MaxQsheetBytes})
	dec.UseNumber()
	tab, err := findTab(dec, params.Tab)
	if err != nil {
		return ExportCSVResult{}, err
	}
	return writeCSV(params.Out, tab)
}

// skippedTab decodes a tab the export does not write, an object, reading past
// its cells without keeping them.
type skippedTab struct{}

// findTab steps through the envelope and decodes the tab at index, skipping
// the ones before it. It returns as soon as that tab is read.
func findTab(dec *json.Decoder, index int) (qsheetTab, error) {
	if err := expectDelim(dec, '{'); err != nil {
		return qsheetTab{}, err
	}
	for dec.More() {
		key, err := dec.Token()
		if err != nil {
			return qsheetTab{}, qsheetError(err)
		}
		if key != "tabs" {
			var skip json.RawMessage
			if err := dec.Decode(&skip); err != nil {
				return qsheetTab{}, qsheetError(err)
			}
			continue
		}
		if err := expectDelim(dec, '['); err != nil {
			return qsheetTab{}, err
		}
		for i := 0; dec.More(); i++ {
			if i < index {
				var skip skippedTab
				if err := dec.Decode(&skip); err != nil {
					return qsheetTab{}, qsheetError(err)
				}
				continue
			}
			var tab qsheetTab
			if err := dec.Decode(&tab); err != nil {
				return qsheetTab{}, qsheetError(err)
			}
			return tab, nil
		}
		// The editor opens a sheet with no tabs as one blank one, so the
		// first tab of such a sheet is there, and empty.
		if index == 0 {
			return qsheetTab{}, nil
		}
		return qsheetTab{}, fmt.Errorf("%w: %d", ErrNoTab, index)
	}
	if err := expectDelim(dec, '}'); err != nil {
		return qsheetTab{}, err
	}
	if index == 0 {
		return qsheetTab{}, nil
	}
	return qsheetTab{}, fmt.Errorf("%w: %d", ErrNoTab, index)
}

// writeCSV writes tab's shown values to w.
func writeCSV(w io.Writer, tab qsheetTab) (ExportCSVResult, error) {
	result := ExportCSVResult{Name: tab.Name}
	results := make(map[[2]int]qsheetResult, len(tab.Results))
	for _, r := range tab.Results {
		results[[2]int{r.Row, r.Col}] = r
	}
	shown := func(r, c int) string {
		text := cellText(tab.Data.Rows[r][c])
		if !strings.HasPrefix(text, "=") {
			return text
		}
		return shownResult(results[[2]int{r, c}])
	}

	// The extent is what shows: a formula that came to nothing widens it no
	// more than an empty cell does.
	for r, row := range tab.Data.Rows {
		for c := range row {
			if shown(r, c) != "" {
				result.Rows = r + 1
				result.Columns = max(result.Columns, c+1)
			}
		}
	}

	if _, err := io.WriteString(w, utf8BOM); err != nil {
		return result, err
	}
	out := csv.NewWriter(w)
	out.UseCRLF = true
	record := make([]string, result.Columns)
	for r := range result.Rows {
		row := tab.Data.Rows[r]
		for c := range record {
			record[c] = ""
			if c < len(row) {
				record[c] = shown(r, c)
			}
		}
		if err := out.Write(record); err != nil {
			return result, err
		}
	}
	out.Flush()
	return result, out.Error()
}

// shownResult is what a formula's saved result shows as: its error code, its
// value as the editor shows it (TRUE or FALSE for a boolean, a number as
// [shownNumber] has it), or nothing when no result was saved.
func shownResult(result qsheetResult) string {
	if result.Error != "" {
		return result.Error
	}
	kind, value := resultValue(result)
	switch kind {
	case "":
		return ""
	case "b":
		return strings.ToUpper(cellText(result.Value))
	case "n":
		return shownNumber(value)
	}
	return value
}

// displayPrecision is how many significant digits the editor shows of a
// number that is not whole (FormulaValue.toText in quark_formula).
const displayPrecision = 10

// shownNumber is a saved formula result as the editor shows it: a whole number
// without a decimal point (the app saves 3 as 3.0), and any other rounded to
// [displayPrecision] significant digits, so 0.1+0.2 reads 0.3.
func shownNumber(value string) string {
	f, err := strconv.ParseFloat(value, 64)
	if err != nil {
		return value
	}
	if f == math.Trunc(f) {
		return strconv.FormatFloat(f, 'f', 0, 64)
	}
	rounded, err := strconv.ParseFloat(strconv.FormatFloat(f, 'g', displayPrecision, 64), 64)
	if err != nil {
		return value
	}
	return strconv.FormatFloat(rounded, 'f', -1, 64)
}
