package db

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"testing"
	"testing/iotest"
)

func TestPostgresConnectionInfoRefusesNil(t *testing.T) {
	t.Parallel()
	if _, err := PostgresConnectionInfo(context.Background(), nil); err == nil {
		t.Fatal("PostgresConnectionInfo(nil) = nil, want an error")
	}
}

func TestValidatePostgresURL(t *testing.T) {
	t.Parallel()
	if err := ValidatePostgresURL("postgres://quark:secret@db.example:5432/quark?sslmode=require"); err != nil {
		t.Errorf("ValidatePostgresURL(valid) = %v, want nil", err)
	}
	for _, bad := range []string{
		"",
		"sqlite:///tmp/quark.db",
		"not://a valid url\x7f",
		"postgres://quark:secret@db.example:5432/",
	} {
		if err := ValidatePostgresURL(bad); err == nil {
			t.Errorf("ValidatePostgresURL(%q) = nil, want error", bad)
		}
	}
}

func TestMarshalStringList(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name   string
		values []string
		want   string
	}{
		{name: "nil", values: nil, want: "[]"},
		{name: "empty", values: []string{}, want: "[]"},
		{name: "single", values: []string{"scan"}, want: `["scan"]`},
		{name: "multiple", values: []string{"scan", "backup"}, want: `["scan","backup"]`},
		{name: "special characters", values: []string{`a"b`, `c\d`, "e,f"}, want: `["a\"b","c\\d","e,f"]`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := MarshalStringList(tc.values); got != tc.want {
				t.Errorf("MarshalStringList(%q) = %s, want %s", tc.values, got, tc.want)
			}
		})
	}
}

func rewriteForTest(src io.Reader) (string, error) {
	var out bytes.Buffer
	bw := bufio.NewWriter(&out)
	err := rewriteDataOnlySQL(bw, src, "old", "new")
	bw.Flush()
	return out.String(), err
}

func TestRewriteDataOnlySQL(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
	const open = "COPY old.files (path) FROM stdin;\na\n"
	if _, err := rewriteForTest(strings.NewReader(open)); !errors.Is(err, io.ErrUnexpectedEOF) {
		t.Errorf("unterminated COPY = %v, want io.ErrUnexpectedEOF", err)
	}
	broken := errors.New("broken")
	if _, err := rewriteForTest(io.MultiReader(strings.NewReader(open), iotest.ErrReader(broken))); !errors.Is(err, broken) {
		t.Errorf("read error = %v, want it returned", err)
	}
}

// Startup refuses a PostgreSQL server that is too old or can lose an
// acknowledged commit, and accepts every synchronous_commit that flushes the
// local WAL.
func TestCheckPostgresDurability(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name              string
		versionNum        int
		fsync, syncCommit string
		// wantErr is what the refusal has to say; empty means accepted.
		wantErr string
	}{
		{name: "18, durable", versionNum: 180001, fsync: "on", syncCommit: "on"},
		{name: "14 is the oldest", versionNum: 140000, fsync: "on", syncCommit: "on"},
		{name: "local", versionNum: 170000, fsync: "on", syncCommit: "local"},
		{name: "remote_write", versionNum: 170000, fsync: "on", syncCommit: "remote_write"},
		{name: "remote_apply", versionNum: 170000, fsync: "on", syncCommit: "remote_apply"},
		{name: "13 is too old", versionNum: 130016, fsync: "on", syncCommit: "on", wantErr: "PostgreSQL 13.16, and Quark needs PostgreSQL 14"},
		{name: "fsync off", versionNum: 180001, fsync: "off", syncCommit: "on", wantErr: "fsync = off"},
		{name: "synchronous_commit off", versionNum: 180001, fsync: "on", syncCommit: "off", wantErr: "ALTER ROLE <user> SET synchronous_commit = on"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := checkPostgresDurability(tc.versionNum, tc.fsync, tc.syncCommit)
			if tc.wantErr == "" {
				if err != nil {
					t.Fatalf("refused: %v", err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("got %v, want a refusal saying %q", err, tc.wantErr)
			}
		})
	}
}

func TestEscapeLike(t *testing.T) {
	t.Parallel()
	tests := []struct {
		in   string
		want string
	}{
		{in: "plain", want: "plain"},
		{in: "_1%", want: `\_1\%`},
		{in: `a\b%c_d`, want: `a\\b\%c\_d`},
		{in: "日本語_%", want: `日本語\_\%`},
	}
	for _, tc := range tests {
		if got := likeEscaper.Replace(tc.in); got != tc.want {
			t.Errorf("likeEscaper.Replace(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
