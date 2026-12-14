package usersettingsutil_test

import (
	"errors"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestDecode_Subtitles(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       *usersettingsutil.Subtitles
		valid      bool
	}{
		{"never chosen", `{}`, nil, true},
		{"off with a look", `{"subtitles":{"size":"large","color":"yellow","edge":"box"}}`,
			&usersettingsutil.Subtitles{Size: "large", Color: "yellow", Edge: "box"}, true},
		{"a language", `{"subtitles":{"language":"pt-br"}}`, &usersettingsutil.Subtitles{Language: "pt-br"}, true},
		{"untagged", `{"subtitles":{"language":"und"}}`, &usersettingsutil.Subtitles{Language: "und"}, true},
		{"uppercase language", `{"subtitles":{"language":"EN"}}`, nil, false},
		{"language with a dot", `{"subtitles":{"language":"en.forced"}}`, nil, false},
		{"long language", `{"subtitles":{"language":"` + strings.Repeat("a", 36) + `"}}`, nil, false},
		{"unknown size", `{"subtitles":{"size":"huge"}}`, nil, false},
		{"unknown color", `{"subtitles":{"color":"red"}}`, nil, false},
		{"unknown edge", `{"subtitles":{"edge":"shadow"}}`, nil, false},
		{"unknown field", `{"subtitles":{"font":"serif"}}`, nil, false},
	} {
		got, err := usersettingsutil.Decode(strings.NewReader(tc.body))
		if !tc.valid {
			if !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("%s: Decode = %+v, %v; want ErrInvalid", tc.name, got, err)
			}
			continue
		}
		if err != nil {
			t.Errorf("%s: Decode: %v", tc.name, err)
			continue
		}
		if (got.Subtitles == nil) != (tc.want == nil) || (got.Subtitles != nil && *got.Subtitles != *tc.want) {
			t.Errorf("%s: Subtitles = %+v, want %+v", tc.name, got.Subtitles, tc.want)
		}
	}
}
