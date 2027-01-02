package xlsxutil

import (
	"bytes"
	"encoding/csv"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
	"testing"
)

// exportCSV runs ExportQsheetCSV over a .qsheet document and returns the CSV
// with its byte-order mark removed.
func exportCSV(t *testing.T, doc string, tab int) (string, ExportCSVResult) {
	t.Helper()
	var out bytes.Buffer
	result, err := ExportQsheetCSV(ExportCSVParams{Source: strings.NewReader(doc), Tab: tab, Out: &out})
	if err != nil {
		t.Fatalf("ExportQsheetCSV: %v", err)
	}
	body, ok := strings.CutPrefix(out.String(), utf8BOM)
	if !ok {
		t.Fatalf("the CSV does not start with a UTF-8 byte-order mark: %q", out.String())
	}
	return body, result
}

// records parses body back into its rows.
func records(t *testing.T, body string) [][]string {
	t.Helper()
	r := csv.NewReader(strings.NewReader(body))
	r.FieldsPerRecord = -1
	rows, err := r.ReadAll()
	if err != nil {
		t.Fatalf("the export does not parse as CSV: %v\n%s", err, body)
	}
	return rows
}

func TestExportQsheetCSV_QuotesCommasQuotesAndLineBreaks(t *testing.T) {
	doc := `{"tabs":[{"name":"Notes","data":{"rows":[` +
		`["plain","a, b","say \"hi\"","two\nlines"],` +
		`["Zoë","日本","",""]]}}]}`
	body, _ := exportCSV(t, doc, 0)

	// A line break inside a cell ends in CRLF too, as encoding/csv writes it;
	// a reader takes it back as the one break.
	want := "plain,\"a, b\",\"say \"\"hi\"\"\",\"two\r\nlines\"\r\nZoë,日本,,\r\n"
	if body != want {
		t.Errorf("CSV =\n%q\nwant\n%q", body, want)
	}
	got := records(t, body)
	if !slices.Equal(got[0], []string{"plain", "a, b", `say "hi"`, "two\nlines"}) {
		t.Errorf("row 1 read back as %q", got[0])
	}
}

func TestExportQsheetCSV_WritesFormulaResultsNotFormulas(t *testing.T) {
	doc := `{"tabs":[{"name":"Sums","data":{"rows":[` +
		`["1","2","=A1+B1","=A1/0","=A1>0","=CONCAT(\"x\",A1)","=0.1+0.2","=NEW()","end"]]},` +
		`"results":[` +
		`{"row":0,"col":2,"value":3.0},` +
		`{"row":0,"col":3,"error":"#DIV/0!"},` +
		`{"row":0,"col":4,"value":true},` +
		`{"row":0,"col":5,"value":"x1"},` +
		`{"row":0,"col":6,"value":0.30000000000000004}]}]}`
	body, _ := exportCSV(t, doc, 0)

	got := records(t, body)[0]
	// The last formula has no saved result, so it is left empty rather than
	// written as a formula.
	want := []string{"1", "2", "3", "#DIV/0!", "TRUE", "x1", "0.3", "", "end"}
	if !slices.Equal(got, want) {
		t.Errorf("row = %q, want %q", got, want)
	}
	if strings.Contains(body, "=") {
		t.Errorf("a formula leaked into the CSV: %q", body)
	}
}

func TestExportQsheetCSV_WritesOnlyTheChosenTab(t *testing.T) {
	doc := `{"version":2,"tabs":[` +
		`{"name":"Budget","data":{"rows":[["Rent","1200"]]}},` +
		`{"name":"Notes","data":{"rows":[["hi"]]}},` +
		`{"name":"Later","data":{"rows":[["bye"]]}}]}`

	for tab, want := range map[int]struct{ name, body string }{
		0: {"Budget", "Rent,1200\r\n"},
		1: {"Notes", "hi\r\n"},
		2: {"Later", "bye\r\n"},
	} {
		body, result := exportCSV(t, doc, tab)
		if body != want.body || result.Name != want.name {
			t.Errorf("tab %d = %q named %q, want %q named %q", tab, body, result.Name, want.body, want.name)
		}
	}
}

func TestExportQsheetCSV_TrimsTheEmptyGrid(t *testing.T) {
	// The editor saves a grid wider and taller than what it holds, and a
	// formula that came to nothing shows nothing.
	doc := `{"tabs":[{"name":"S","data":{"rows":[` +
		`["a","","",""],` +
		`["","b","",""],` +
		`["","","","=C1"],` +
		`["","","",""]]},"results":[{"row":2,"col":3,"value":""}]}]}`
	body, result := exportCSV(t, doc, 0)

	if body != "a,\r\n,b\r\n" {
		t.Errorf("CSV = %q", body)
	}
	if result.Rows != 2 || result.Columns != 2 {
		t.Errorf("extent = %d×%d, want 2×2", result.Rows, result.Columns)
	}
}

func TestExportQsheetCSV_FirstTabOfASheetWithNone(t *testing.T) {
	for _, doc := range []string{`{}`, `{"tabs":[]}`} {
		body, _ := exportCSV(t, doc, 0)
		if body != "" {
			t.Errorf("%s: CSV = %q, want empty", doc, body)
		}
	}
}

func TestExportQsheetCSV_RefusesWithOutUntouched(t *testing.T) {
	cases := map[string]struct {
		doc  string
		tab  int
		want error
	}{
		"not JSON":       {"hello", 0, ErrNotQsheet},
		"not an object":  {`[1,2]`, 0, ErrNotQsheet},
		"tabs not list":  {`{"tabs":{}}`, 0, ErrNotQsheet},
		"broken tab":     {`{"tabs":[{"name":`, 0, ErrNotQsheet},
		"past the last":  {`{"tabs":[{"name":"A","data":{"rows":[["a"]]}}]}`, 1, ErrNoTab},
		"no tabs at all": {`{}`, 1, ErrNoTab},
		"negative":       {`{"tabs":[]}`, -1, ErrNoTab},
	}
	for name, tc := range cases {
		var out bytes.Buffer
		_, err := ExportQsheetCSV(ExportCSVParams{Source: strings.NewReader(tc.doc), Tab: tc.tab, Out: &out})
		if !errors.Is(err, tc.want) {
			t.Errorf("%s: err = %v, want %v", name, err, tc.want)
		}
		if out.Len() != 0 {
			t.Errorf("%s: wrote %q before failing", name, out.String())
		}
	}
}

// lazySheet generates a .qsheet on demand: a first tab of firstRows rows,
// then a second tab of restRows rows. It counts what has been read of it.
type lazySheet struct {
	firstRows, restRows int
	pending             []byte
	stage, row          int
	read                int64
}

func (l *lazySheet) Read(p []byte) (int, error) {
	n := 0
	for n < len(p) {
		if err := l.refill(); err != nil {
			if n > 0 {
				return n, nil
			}
			return 0, err
		}
		c := copy(p[n:], l.pending)
		l.pending = l.pending[c:]
		n += c
	}
	l.read += int64(n)
	return n, nil
}

// refill generates the next piece of the sheet once the last is read.
func (l *lazySheet) refill() error {
	for len(l.pending) == 0 {
		switch l.stage {
		case 0:
			l.pending = []byte(`{"tabs":[{"name":"Big","data":{"rows":[`)
			l.stage, l.row = 1, 0
		case 1, 3:
			limit := l.firstRows
			if l.stage == 3 {
				limit = l.restRows
			}
			if l.row == limit {
				l.stage++
				continue
			}
			sep := ","
			if l.row == 0 {
				sep = ""
			}
			l.pending = fmt.Appendf(nil, `%s["row %d","%d","a, b"]`, sep, l.row, l.row)
			l.row++
		case 2:
			l.pending = []byte(`]}},{"name":"Rest","data":{"rows":[`)
			l.stage, l.row = 3, 0
		case 4:
			l.pending = []byte(`]}}]}`)
			l.stage = 5
		default:
			return io.EOF
		}
	}
	return nil
}

// countingWriter counts the writes that reach it and the bytes they carry.
type countingWriter struct {
	writes int
	bytes  int64
}

func (w *countingWriter) Write(p []byte) (int, error) {
	w.writes++
	w.bytes += int64(len(p))
	return len(p), nil
}

func TestExportQsheetCSV_StreamsALargeSheet(t *testing.T) {
	// The first tab is 20,000 rows; the tab after it would be several hundred
	// megabytes, past MaxQsheetBytes, were it read.
	source := &lazySheet{firstRows: 20_000, restRows: 20_000_000}
	out := &countingWriter{}
	result, err := ExportQsheetCSV(ExportCSVParams{Source: source, Tab: 0, Out: out})
	if err != nil {
		t.Fatalf("ExportQsheetCSV: %v", err)
	}
	if result.Rows != 20_000 || result.Columns != 3 {
		t.Errorf("extent = %d×%d, want 20000×3", result.Rows, result.Columns)
	}
	// Reading stops once the chosen tab is written: nothing near the rest of
	// the sheet was read.
	if source.read > 4<<20 {
		t.Errorf("read %d bytes of the source, want the first tab and little more", source.read)
	}
	// The CSV reaches Out in pieces as it is written, not in one write at
	// the end.
	if out.writes < 100 {
		t.Errorf("the CSV arrived in %d writes, want it streamed", out.writes)
	}
}

func TestExportQsheetCSV_SkipsLargeTabsBeforeTheChosenOne(t *testing.T) {
	source := &lazySheet{firstRows: 20_000, restRows: 3}
	var out bytes.Buffer
	result, err := ExportQsheetCSV(ExportCSVParams{Source: source, Tab: 1, Out: &out})
	if err != nil {
		t.Fatalf("ExportQsheetCSV: %v", err)
	}
	if result.Name != "Rest" || result.Rows != 3 {
		t.Errorf("wrote %q with %d rows, want Rest with 3", result.Name, result.Rows)
	}
	if got := strings.Count(out.String(), "\r\n"); got != 3 {
		t.Errorf("CSV has %d lines, want 3", got)
	}
}
