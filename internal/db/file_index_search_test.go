package db

import "testing"

func TestEscapeLike(t *testing.T) {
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
