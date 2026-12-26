package settings_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func TestSettingsMe_ReaderStyles(t *testing.T) {
	h := newFeaturesHarness(t)

	body := `{"themeColor":"teal","readerStyles":[{"id":"evening","name":"Evening","font":"literata","textSize":22,"weight":500,"lineHeight":1.8,"sideMargin":24,"paragraphStyle":"indent","textAlign":"justify","letterSpacing":0.5,"wordSpacing":1.5,"pageColor":"sepia","dimPictures":true}]}`
	w := h.do("member", http.MethodPut, "/api/v1/settings/me", body)
	if w.Code != http.StatusOK {
		t.Fatalf("PUT /settings/me = %d: %s", w.Code, w.Body.String())
	}

	w = h.do("member", http.MethodGet, "/api/v1/settings/me", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /settings/me = %d: %s", w.Code, w.Body.String())
	}
	var got usersettingsutil.Settings
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.ThemeColor != "teal" {
		t.Fatalf("ThemeColor = %q; want teal", got.ThemeColor)
	}
	if len(got.ReaderStyles) != 1 || got.ReaderStyles[0].ID != "evening" || got.ReaderStyles[0].Name != "Evening" || got.ReaderStyles[0].Font != "literata" {
		t.Fatalf("ReaderStyles = %+v", got.ReaderStyles)
	}

	for _, bad := range []string{
		`{"readerStyles":[{"id":"bad","name":"","font":"newsreader","textSize":20,"weight":400,"lineHeight":1.6,"sideMargin":24,"paragraphStyle":"gap","textAlign":"left","letterSpacing":0,"wordSpacing":0}]}`,
		`{"readerStyles":[{"id":"bad","name":"Off step","font":"newsreader","textSize":19,"weight":400,"lineHeight":1.6,"sideMargin":24,"paragraphStyle":"gap","textAlign":"left","letterSpacing":0,"wordSpacing":0}]}`,
		`{"readerStyles":[{"id":"bad","name":"Bad custom","font":"newsreader","textSize":20,"weight":400,"lineHeight":1.6,"sideMargin":24,"paragraphStyle":"gap","textAlign":"left","letterSpacing":0,"wordSpacing":0,"pageColor":"custom","customPage":"#000000"}]}`,
	} {
		if w := h.do("member", http.MethodPut, "/api/v1/settings/me", bad); w.Code != http.StatusBadRequest {
			t.Errorf("PUT %s = %d, want 400: %s", bad, w.Code, w.Body.String())
		}
	}
}
