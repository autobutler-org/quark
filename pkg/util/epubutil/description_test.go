package epubutil

// cspell:ignore epubutil eacute

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestPlainDescription(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, in, want string
	}{
		{"plain", "A  quiet\tbook.", "A quiet book."},
		{"plain paragraphs", "One.\n\n  Two\nlines.", "One.\n\nTwo lines."},
		{"html paragraphs", "<p>One &amp; <b>only</b>.</p><p>Two<br/>Three</p>", "One & only.\n\nTwo\n\nThree"},
		{"script and style left out", "<style>p{}</style><p>Kept</p><script>alert(1)</script>", "Kept"},
		{"stray angle bracket", "a < b and c > d", "a < b and c > d"},
		{"empty markup", "<div><p> </p></div>", ""},
		{"entities", "Caf&eacute; &lt;3", "Café <3"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := PlainDescription(tc.in, MaxDescriptionBytes); got != tc.want {
				t.Errorf("PlainDescription(%q) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
}

func TestPlainDescriptionCapsOnARune(t *testing.T) {
	t.Parallel()
	got := PlainDescription(strings.Repeat("é", 10), 7)
	if len(got) > 7 || !utf8.ValidString(got) {
		t.Errorf("got %q (%d bytes), want valid UTF-8 of at most 7", got, len(got))
	}
}

func TestReadOPFStripsDescriptionMarkup(t *testing.T) {
	t.Parallel()
	meta, err := ReadOPF(strings.NewReader(`<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>` +
		`<dc:title>T</dc:title><dc:description>&lt;p&gt;First.&lt;/p&gt;&lt;p&gt;Second.&lt;/p&gt;</dc:description>` +
		`</metadata></package>`))
	if err != nil {
		t.Fatal(err)
	}
	if want := "First.\n\nSecond."; meta.Description != want {
		t.Errorf("Description = %q, want %q", meta.Description, want)
	}
}
