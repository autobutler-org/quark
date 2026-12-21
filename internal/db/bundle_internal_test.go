package db

import (
	"bufio"
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"
	"testing/iotest"
)

func rewriteForTest(src io.Reader) (string, error) {
	var out bytes.Buffer
	bw := bufio.NewWriter(&out)
	err := rewriteDataOnlySQL(bw, src, "old", "new")
	bw.Flush()
	return out.String(), err
}

func TestRewriteDataOnlySQL(t *testing.T) {
	// The second piece of the first row is exactly `\.` and a newline, which
	// ends a COPY block only at the start of a line.
	const readerSize = 64 * 1024
	rows := strings.Repeat("x", readerSize-1) + `\` + "\\.\n" +
		"old.keep\t" + strings.Repeat("y", 3*readerSize) + "\n"
	got, err := rewriteForTest(strings.NewReader("COPY old.quark_migrations (version) FROM stdin;\n1\n\\.\n" +
		"COPY old.files (path) FROM stdin;\n" + rows + "\\.\n" +
		`SELECT setval('"old".a', 1), 'old.b';` + "\n"))
	if err != nil {
		t.Fatal(err)
	}
	want := "COPY new.files (path) FROM stdin;\n" + rows + "\\.\n" + `SELECT setval('"new".a', 1), 'new.b';` + "\n"
	if got != want {
		t.Errorf("rewrite gave %d bytes, want %d", len(got), len(want))
	}
}

func TestRewriteDataOnlySQL_ReportsAStreamThatEndsEarly(t *testing.T) {
	const open = "COPY old.files (path) FROM stdin;\na\n"
	if _, err := rewriteForTest(strings.NewReader(open)); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Errorf("unterminated COPY = %v, want io.ErrUnexpectedEOF", err)
	}
	broken := errors.New("broken")
	if _, err := rewriteForTest(io.MultiReader(strings.NewReader(open), iotest.ErrReader(broken))); !errors.Is(err, broken) {
		t.Errorf("read error = %v, want it returned", err)
	}
}
