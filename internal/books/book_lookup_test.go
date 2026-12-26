package books

// cspell:ignore qdict Kaikki Wiktextract Queequeg scrimshaw correr corriendo Cetacea Español Moverse rápidamente deprisa avanzando pasos rápidos gerundio whal weɪl ˈweɪlɪŋ ˈweɪlə ˈkæptɪn tʃaɪld kæˈfeɪ ˈskɹɪmʃɔː koˈreɾ

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/gin-gonic/gin"
)

// sampleKaikkiEnglishJSONL is a small real-schema Wiktionary/Kaikki JSONL
// extract used to test streaming import, external merge-sort, and lookup
// resolution without bundling any full dictionary in the repository.
const sampleKaikkiEnglishJSONL = `{"word":"run","lang_code":"en","pos":"verb","sounds":[{"ipa":"/ɹʌn/"}],"senses":[{"glosses":["To move swiftly on foot, faster than a walk."],"examples":[{"text":"He ran across the deck before the squall struck."}],"synonyms":[{"word":"sprint"},{"word":"dash"}]},{"glosses":["To operate or function, as a machine or program."]},{"glosses":["To manage or direct an organization or activity."]},{"glosses":["To extend or continue in a given direction."]}]}
{"word":"run","lang_code":"en","pos":"noun","sounds":[{"ipa":"/ɹʌn/"}],"senses":[{"glosses":["An act or instance of running."]},{"glosses":["A continuous period or sequence of events."]}]}
{"word":"running","lang_code":"en","pos":"verb","senses":[{"glosses":["present participle and gerund of run"],"tags":["form-of"],"form_of":[{"word":"run"}]}]}
{"word":"went","lang_code":"en","pos":"verb","senses":[{"glosses":["simple past of go"],"tags":["form-of"],"form_of":[{"word":"go"}]}]}
{"word":"go","lang_code":"en","pos":"verb","sounds":[{"ipa":"/ɡoʊ/"}],"senses":[{"glosses":["To move from one place to another."]},{"glosses":["To proceed or continue in a specified manner."]}]}
{"word":"whale","lang_code":"en","pos":"noun","sounds":[{"ipa":"/weɪl/"}],"senses":[{"glosses":["Any of various large marine mammals of the order Cetacea."],"examples":[{"text":"A white whale breached off the lee bow."}],"synonyms":[{"word":"cetacean"}]}]}
{"word":"whaling","lang_code":"en","pos":"noun","sounds":[{"ipa":"/ˈweɪlɪŋ/"}],"senses":[{"glosses":["The hunting and harvesting of whales."]}]}
{"word":"whaler","lang_code":"en","pos":"noun","sounds":[{"ipa":"/ˈweɪlə(ɹ)/"}],"senses":[{"glosses":["A person or ship engaged in hunting whales."]}]}
{"word":"whalers","lang_code":"en","pos":"noun","senses":[{"glosses":["plural of whaler"],"tags":["form-of"],"form_of":[{"word":"whaler"}]}]}
{"word":"captain","lang_code":"en","pos":"noun","sounds":[{"ipa":"/ˈkæptɪn/"}],"senses":[{"glosses":["The person in command of a ship or aircraft."],"synonyms":[{"word":"master"},{"word":"skipper"}]}]}
{"word":"child","lang_code":"en","pos":"noun","sounds":[{"ipa":"/tʃaɪld/"}],"senses":[{"glosses":["A young human being below the age of puberty."]}]}
{"word":"children","lang_code":"en","pos":"noun","senses":[{"glosses":["plural of child"],"tags":["form-of"],"form_of":[{"word":"child"}]}]}
{"word":"well known","lang_code":"en","pos":"adj","senses":[{"glosses":["Widely or generally known; familiar to many people."],"synonyms":[{"word":"famous"},{"word":"renowned"}]}]}
{"word":"café","lang_code":"en","pos":"noun","sounds":[{"ipa":"/kæˈfeɪ/"}],"senses":[{"glosses":["A small restaurant or coffeehouse serving light meals and drinks."]}]}
{"word":"scrimshaw","lang_code":"en","pos":"noun","sounds":[{"ipa":"/ˈskɹɪmʃɔː/"}],"senses":[{"glosses":["Handiwork carved or engraved on whalebone or ivory by sailors."]}]}
{"word":"correr","lang_code":"es","pos":"verb","senses":[{"glosses":["Moverse rápidamente con los pies."]}]}
`

const sampleKaikkiSpanishJSONL = `{"word":"correr","lang_code":"es","pos":"verb","sounds":[{"ipa":"/koˈreɾ/"}],"senses":[{"glosses":["Ir deprisa, avanzando a pasos rápidos."]}]}
{"word":"corriendo","lang_code":"es","pos":"verb","senses":[{"glosses":["gerundio de correr"],"tags":["form-of"],"form_of":[{"word":"correr"}]}]}
`

func defaultEnglishTestMeta() BookLookupPackMeta {
	return BookLookupPackMeta{
		Lang:       "en",
		Name:       "English",
		NativeName: "English",
		Kind:       "monolingual",
		Version:    "2026-12-01",
		BuildDate:  "2026-12-01",
		Source:     "Wiktionary (via Kaikki.org)",
		License:    "CC-BY-SA 4.0",
		LicenseURL: "https://creativecommons.org/licenses/by-sa/4.0/",
	}
}

func buildTestQdict(t *testing.T, jsonl string, meta BookLookupPackMeta, outPath string, gzipInput bool) BookLookupBuildStats {
	t.Helper()
	var src bytes.Buffer
	if gzipInput {
		gz := gzip.NewWriter(&src)
		if _, err := gz.Write([]byte(jsonl)); err != nil {
			t.Fatalf("gzip sample: %v", err)
		}
		if err := gz.Close(); err != nil {
			t.Fatalf("close gzip sample: %v", err)
		}
	} else {
		src.WriteString(jsonl)
	}
	stats, err := BuildBookLookupPackFromKaikki(context.Background(), &src, outPath, BookLookupBuildOptions{
		Meta:             meta,
		MaxRunBytes:      256, // tiny spill threshold exercises external k-way merge-sort
		BlockTargetBytes: 400, // small block target exercises multi-block gzip storage
		TempDir:          t.TempDir(),
	})
	if err != nil {
		t.Fatalf("BuildBookLookupPackFromKaikki: %v", err)
	}
	return stats
}

func TestNormalizeLookupWord(t *testing.T) {
	cases := []struct {
		name    string
		in      string
		want    string
		wantErr bool
	}{
		{name: "plain word", in: "Whale", want: "whale"},
		{name: "quotes punctuation and superscript", in: "“whaling,”¹", want: "whaling"},
		{name: "guillemets and spaces", in: " « café » ", want: "café"},
		{name: "soft hyphen stripped", in: "whal\u00ADing", want: "whaling"},
		{name: "decomposed unicode normalized to NFC", in: "cafe\u0301", want: "café"},
		{name: "typographic apostrophe", in: "Captain’s", want: "captain's"},
		{name: "trailing possessive kept", in: "whalers'", want: "whalers'"},
		{name: "outer single quotes stripped", in: "'whalers'", want: "whalers"},
		{name: "multi-word phrase up to 4 words", in: "  make   up   one's   mind  ", want: "make up one's mind"},
		{name: "empty rejected", in: "  “”¹  ", wantErr: true},
		{name: "more than 4 words rejected", in: "one two three four five", wantErr: true},
		{name: "over 128 bytes rejected", in: strings.Repeat("a", 129), wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := NormalizeLookupWord(tc.in)
			if tc.wantErr {
				if !errors.Is(err, ErrInvalidLookupWord) {
					t.Fatalf("NormalizeLookupWord(%q) err = %v, want ErrInvalidLookupWord", tc.in, err)
				}
				return
			}
			if err != nil {
				t.Fatalf("NormalizeLookupWord(%q) unexpected err: %v", tc.in, err)
			}
			if got != tc.want {
				t.Errorf("NormalizeLookupWord(%q) = %q, want %q", tc.in, got, tc.want)
			}
		})
	}
}

func TestFoldDiacriticsPossessiveAndLang(t *testing.T) {
	if got := FoldLookupDiacritics("Café Naïve"); got != "cafe naive" {
		t.Errorf("FoldLookupDiacritics = %q, want %q", got, "cafe naive")
	}

	gotPoss := StripLookupPossessive("captain's")
	if len(gotPoss) != 1 || gotPoss[0] != "captain" {
		t.Errorf("StripLookupPossessive(captain's) = %v, want [captain]", gotPoss)
	}
	gotPlural := StripLookupPossessive("whalers'")
	if len(gotPlural) != 2 || gotPlural[0] != "whalers" || gotPlural[1] != "whaler" {
		t.Errorf("StripLookupPossessive(whalers') = %v, want [whalers whaler]", gotPlural)
	}

	if got := HyphenToSpaceLookup("well-known"); got != "well known" {
		t.Errorf("HyphenToSpaceLookup = %q, want %q", got, "well known")
	}

	langCases := map[string]string{
		"en-US":   "en",
		"en_GB":   "en",
		"eng":     "en",
		"pt-BR":   "pt",
		"zh-Hant": "zh",
		"fra":     "fr",
		"deu":     "de",
		"123":     "",
		"":        "",
	}
	for in, want := range langCases {
		if got := NormalizeLookupLang(in); got != want {
			t.Errorf("NormalizeLookupLang(%q) = %q, want %q", in, got, want)
		}
	}

	if got := NormalizeLookupPackID("es-en"); got != "es-en" {
		t.Errorf("NormalizeLookupPackID(es-en) = %q, want es-en", got)
	}
	if got := NormalizeLookupPackID("../etc"); got != "" {
		t.Errorf("NormalizeLookupPackID(../etc) = %q, want empty", got)
	}
}

func TestValidateBookLookupLicense(t *testing.T) {
	for _, ok := range []string{"CC-BY-SA 4.0", "cc-by-sa 3.0", "CC-BY 4.0", "CC0 1.0"} {
		if err := ValidateBookLookupLicense(ok); err != nil {
			t.Errorf("ValidateBookLookupLicense(%q) unexpected err: %v", ok, err)
		}
	}
	for _, bad := range []string{"", "GPLv3", "GPL-3.0", "All Rights Reserved"} {
		if err := ValidateBookLookupLicense(bad); !errors.Is(err, ErrUnsupportedLookupLicense) {
			t.Errorf("ValidateBookLookupLicense(%q) err = %v, want ErrUnsupportedLookupLicense", bad, err)
		}
	}
}

func TestBuildAndQueryQdictFromRealKaikkiSample(t *testing.T) {
	dir := t.TempDir()
	outPath := filepath.Join(dir, "en.qdict")
	stats := buildTestQdict(t, sampleKaikkiEnglishJSONL, defaultEnglishTestMeta(), outPath, true)

	if stats.Entries < 10 {
		t.Fatalf("expected >= 10 entries, got %d", stats.Entries)
	}
	if stats.Forms < 4 {
		t.Fatalf("expected >= 4 alias forms, got %d", stats.Forms)
	}
	if stats.Blocks < 2 {
		t.Fatalf("expected multiple gzip blocks, got %d", stats.Blocks)
	}
	if stats.SpillRuns < 4 {
		t.Fatalf("expected multiple external-sort spill runs, got %d", stats.SpillRuns)
	}

	f, err := os.Open(outPath)
	if err != nil {
		t.Fatalf("open qdict: %v", err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		t.Fatalf("stat qdict: %v", err)
	}
	pack, err := OpenBookLookupPack(f, info.Size())
	if err != nil {
		t.Fatalf("OpenBookLookupPack: %v", err)
	}

	// Exact match merges multiple POS groups ("verb" and "noun").
	runMatch, err := pack.Lookup("Run")
	if err != nil {
		t.Fatalf("Lookup(Run): %v", err)
	}
	if !runMatch.Found || runMatch.Word != "run" || runMatch.MatchedFrom != "" {
		t.Fatalf("unexpected run match: %+v", runMatch)
	}
	if runMatch.IPA != "/ɹʌn/" {
		t.Errorf("run IPA = %q, want /ɹʌn/", runMatch.IPA)
	}
	if len(runMatch.Entries) != 2 {
		t.Errorf("run POS count = %d, want 2", len(runMatch.Entries))
	}

	// Form-of inflection resolution ("running" -> "run", "went" -> "go", "children" -> "child").
	for _, tc := range []struct {
		query    string
		wantWord string
		wantFrom string
	}{
		{"running", "run", "running"},
		{"WENT", "go", "went"},
		{"children", "child", "children"},
		{"“whaling,”¹", "whaling", ""},
		{"Captain’s", "captain", "captain's"},
		{"whalers'", "whaler", "whalers'"},
		{"well-known", "well known", "well-known"},
		{"cafe", "café", "cafe"},
		{"CAFE", "café", "cafe"},
	} {
		t.Run("lookup_"+tc.query, func(t *testing.T) {
			m, err := pack.Lookup(tc.query)
			if err != nil {
				t.Fatalf("Lookup(%q): %v", tc.query, err)
			}
			if !m.Found {
				t.Fatalf("Lookup(%q) not found", tc.query)
			}
			if m.Word != tc.wantWord || m.MatchedFrom != tc.wantFrom {
				t.Errorf("Lookup(%q) = word=%q matchedFrom=%q, want word=%q matchedFrom=%q",
					tc.query, m.Word, m.MatchedFrom, tc.wantWord, tc.wantFrom)
			}
		})
	}

	// Spanish line was filtered out when building the English pack.
	esMiss, err := pack.Lookup("correr")
	if err != nil {
		t.Fatalf("Lookup(correr): %v", err)
	}
	if esMiss.Found {
		t.Errorf("expected Spanish word to be filtered out of English pack")
	}

	// Unknown proper noun returns Found: false cleanly.
	miss, err := pack.Lookup("Queequeg")
	if err != nil {
		t.Fatalf("Lookup(Queequeg): %v", err)
	}
	if miss.Found || miss.Query != "queequeg" {
		t.Errorf("unexpected miss: %+v", miss)
	}
}

func TestBuildQdictRejectsDisallowedLicenseAndOversizedLine(t *testing.T) {
	badMeta := defaultEnglishTestMeta()
	badMeta.License = "GPLv3"
	_, err := BuildBookLookupPackFromKaikki(
		context.Background(),
		strings.NewReader(sampleKaikkiEnglishJSONL),
		filepath.Join(t.TempDir(), "en.qdict"),
		BookLookupBuildOptions{Meta: badMeta},
	)
	if !errors.Is(err, ErrUnsupportedLookupLicense) {
		t.Fatalf("expected ErrUnsupportedLookupLicense, got %v", err)
	}

	_, err = BuildBookLookupPackFromKaikki(
		context.Background(),
		strings.NewReader(sampleKaikkiEnglishJSONL),
		filepath.Join(t.TempDir(), "en.qdict"),
		BookLookupBuildOptions{
			Meta:         defaultEnglishTestMeta(),
			MaxLineBytes: 32,
		},
	)
	if !errors.Is(err, ErrInvalidQdict) {
		t.Fatalf("expected ErrInvalidQdict on oversized line, got %v", err)
	}
}

func TestOpenQdictRejectsCorruptFiles(t *testing.T) {
	for _, tc := range []struct {
		name string
		data []byte
	}{
		{"too small", []byte("QDICT")},
		{"bad magic", make([]byte, 128)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			_, err := OpenBookLookupPack(bytes.NewReader(tc.data), int64(len(tc.data)))
			if !errors.Is(err, ErrInvalidQdict) {
				t.Errorf("OpenBookLookupPack(%s) err = %v, want ErrInvalidQdict", tc.name, err)
			}
		})
	}
}

func TestBookLookupPackSourceInstallLookupAndRemove(t *testing.T) {
	buildDir := t.TempDir()
	enPackPath := filepath.Join(buildDir, "en.qdict")
	enStats := buildTestQdict(t, sampleKaikkiEnglishJSONL, defaultEnglishTestMeta(), enPackPath, false)
	enBytes, err := os.ReadFile(enPackPath)
	if err != nil {
		t.Fatalf("read en.qdict: %v", err)
	}

	esMeta := BookLookupPackMeta{
		Lang:       "es",
		Name:       "Spanish",
		NativeName: "Español",
		Kind:       "monolingual",
		Version:    "2026-12-01",
		Source:     "Wiktionary (via Kaikki.org)",
		License:    "CC-BY-SA 4.0",
		LicenseURL: "https://creativecommons.org/licenses/by-sa/4.0/",
	}
	esPackPath := filepath.Join(buildDir, "es.qdict")
	esStats := buildTestQdict(t, sampleKaikkiSpanishJSONL, esMeta, esPackPath, false)
	esBytes, err := os.ReadFile(esPackPath)
	if err != nil {
		t.Fatalf("read es.qdict: %v", err)
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/catalog.json":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"packs": []BookLookupCatalogPack{
					{
						ID:         "en",
						Name:       "English",
						NativeName: "English",
						Kind:       "monolingual",
						Version:    "2026-12-01",
						URL:        "en.qdict",
						Bytes:      enStats.Bytes,
						SHA256:     enStats.SHA256,
						Entries:    enStats.Entries,
						Forms:      enStats.Forms,
						Source:     "Wiktionary (via Kaikki.org)",
						License:    "CC-BY-SA 4.0",
						LicenseURL: "https://creativecommons.org/licenses/by-sa/4.0/",
					},
					{
						ID:         "es",
						Name:       "Spanish",
						NativeName: "Español",
						Kind:       "monolingual",
						Version:    "2026-12-01",
						URL:        "es.qdict",
						Bytes:      esStats.Bytes,
						SHA256:     esStats.SHA256,
						Entries:    esStats.Entries,
						Forms:      esStats.Forms,
						Source:     "Wiktionary (via Kaikki.org)",
						License:    "CC-BY-SA 4.0",
						LicenseURL: "https://creativecommons.org/licenses/by-sa/4.0/",
					},
					{
						// Disallowed license must be filtered out by Catalog().
						ID:      "fr",
						Name:    "French",
						Version: "2026-12-01",
						URL:     "fr.qdict",
						Bytes:   123,
						SHA256:  strings.Repeat("a", 64),
						License: "GPLv3",
					},
				},
			})
		case "/en.qdict":
			_, _ = w.Write(enBytes)
		case "/es.qdict":
			_, _ = w.Write(esBytes)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()

	bus := eventbus.New()
	sub, unsubscribe := bus.Subscribe("test")
	defer unsubscribe()

	dictsDir := filepath.Join(t.TempDir(), "dictionaries")
	source := &BookLookupPackSource{
		CatalogURL: srv.URL + "/catalog.json",
		Client:     srv.Client(),
		DirPath:    dictsDir,
	}
	defer source.Close()

	// Before any pack is installed, Lookup returns PackMissing: true.
	missing, err := source.Lookup("whale", "en")
	if err != nil {
		t.Fatalf("Lookup before install: %v", err)
	}
	if !missing.PackMissing || missing.Found || len(missing.InstalledLanguages) != 0 {
		t.Fatalf("unexpected missing response: %+v", missing)
	}

	// Catalog filters out GPLv3 entry and resolves relative URLs.
	catalog, err := source.Catalog(context.Background())
	if err != nil {
		t.Fatalf("Catalog: %v", err)
	}
	if len(catalog) != 2 || catalog[0].ID != "en" || catalog[1].ID != "es" {
		t.Fatalf("unexpected catalog: %+v", catalog)
	}

	// Run streaming install handler for English and Spanish.
	handler := source.InstallHandler(bus)
	for _, p := range catalog {
		rawJob, _ := json.Marshal(bookLookupPackJob{Pack: p})
		if err := handler.Run(context.Background(), rawJob, func(float64) {}); err != nil {
			t.Fatalf("install %s: %v", p.ID, err)
		}
		evt := <-sub
		if evt.Kind != eventbus.EventDictionaryPacksChanged {
			t.Fatalf("expected EventDictionaryPacksChanged, got %q", evt.Kind)
		}
	}

	// Installed lists English first, then Spanish.
	installed, err := source.Installed()
	if err != nil {
		t.Fatalf("Installed: %v", err)
	}
	if len(installed) != 2 || installed[0].ID != "en" || installed[1].ID != "es" {
		t.Fatalf("unexpected installed list: %+v", installed)
	}

	// Lookup works across both languages.
	enRes, err := source.Lookup("running", "en-US")
	if err != nil || !enRes.Found || enRes.Word != "run" || enRes.MatchedFrom != "running" {
		t.Fatalf("English lookup failed: res=%+v err=%v", enRes, err)
	}
	esRes, err := source.Lookup("corriendo", "es")
	if err != nil || !esRes.Found || esRes.Word != "correr" || esRes.MatchedFrom != "corriendo" {
		t.Fatalf("Spanish lookup failed: res=%+v err=%v", esRes, err)
	}

	// Tampered SHA-256 fails and leaves existing pack untouched.
	badPack := catalog[0]
	badDigest := sha256.Sum256([]byte("wrong"))
	badPack.SHA256 = hex.EncodeToString(badDigest[:])
	rawBad, _ := json.Marshal(bookLookupPackJob{Pack: badPack})
	if err := handler.Run(context.Background(), rawBad, nil); !errors.Is(err, ErrBadLookupPack) {
		t.Fatalf("expected ErrBadLookupPack on checksum mismatch, got %v", err)
	}

	// Remove Spanish pack and confirm event + remaining pack.
	removed, err := source.Remove("es", bus)
	if err != nil || !removed {
		t.Fatalf("Remove(es) = %v, %v", removed, err)
	}
	evt := <-sub
	if evt.Kind != eventbus.EventDictionaryPacksChanged {
		t.Fatalf("expected EventDictionaryPacksChanged on remove, got %q", evt.Kind)
	}
	remaining, err := source.Installed()
	if err != nil || len(remaining) != 1 || remaining[0].ID != "en" {
		t.Fatalf("unexpected remaining packs: %+v, %v", remaining, err)
	}
}

func TestLookupHTTPPrivacyNoWordInLogs(t *testing.T) {
	gin.SetMode(gin.TestMode)
	dictsDir := filepath.Join(t.TempDir(), "dictionaries")
	if err := os.MkdirAll(dictsDir, 0o755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	buildTestQdict(t, sampleKaikkiEnglishJSONL, defaultEnglishTestMeta(), filepath.Join(dictsDir, "en.qdict"), false)

	source := &BookLookupPackSource{DirPath: dictsDir}
	defer source.Close()

	var accessLogBuf bytes.Buffer
	var slogBuf bytes.Buffer
	oldLogger := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&slogBuf, &slog.HandlerOptions{Level: slog.LevelDebug})))
	t.Cleanup(func() { slog.SetDefault(oldLogger) })

	engine := gin.New()
	engine.Use(gin.LoggerWithWriter(&accessLogBuf))
	r := NewRouter(Deps{
		Dictionaries:      source,
		LookupRateLimiter: ratelimitutil.NewWithRate(100, 100),
	})
	group := engine.Group("/api/v1")
	for _, route := range r.Routes() {
		if route.Path != "/books/dictionary/lookup" && route.Path != "/books/dictionaries" {
			continue
		}
		group.Handle(route.Method, route.Path, route.Handler)
	}

	// Look up a sensitive word and verify zero trace in access logs or slog.
	const secretWord = "scrimshaw"
	req := httptest.NewRequest(
		http.MethodPost,
		"/api/v1/books/dictionary/lookup",
		strings.NewReader(`{"word":"`+secretWord+`","lang":"en"}`),
	)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	engine.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("POST lookup status = %d, body = %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	var out BookLookupResponse
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("decode response: %v", err)
	}
	if !out.Found || out.Word != secretWord {
		t.Fatalf("unexpected lookup response: %+v", out)
	}
	if strings.Contains(accessLogBuf.String(), secretWord) {
		t.Errorf("queried word leaked into access log: %s", accessLogBuf.String())
	}
	if strings.Contains(slogBuf.String(), secretWord) {
		t.Errorf("queried word leaked into slog: %s", slogBuf.String())
	}

	// Missing language returns 200 with PackMissing=true and installedLanguages=["en"].
	missReq := httptest.NewRequest(
		http.MethodPost,
		"/api/v1/books/dictionary/lookup",
		strings.NewReader(`{"word":"bonjour","lang":"fr"}`),
	)
	missReq.Header.Set("Content-Type", "application/json")
	missRec := httptest.NewRecorder()
	engine.ServeHTTP(missRec, missReq)
	if missRec.Code != http.StatusOK {
		t.Fatalf("missing-pack lookup status = %d", missRec.Code)
	}
	var missOut BookLookupResponse
	if err := json.Unmarshal(missRec.Body.Bytes(), &missOut); err != nil {
		t.Fatalf("decode missing-pack response: %v", err)
	}
	if !missOut.PackMissing || missOut.Found || len(missOut.InstalledLanguages) != 1 || missOut.InstalledLanguages[0] != "en" {
		t.Fatalf("unexpected missing-pack response: %+v", missOut)
	}

	// Invalid query returns 400.
	badReq := httptest.NewRequest(
		http.MethodPost,
		"/api/v1/books/dictionary/lookup",
		strings.NewReader(`{"word":"one two three four five"}`),
	)
	badReq.Header.Set("Content-Type", "application/json")
	badRec := httptest.NewRecorder()
	engine.ServeHTTP(badRec, badReq)
	if badRec.Code != http.StatusBadRequest {
		t.Fatalf("invalid query status = %d, want 400", badRec.Code)
	}

	// GET /books/dictionaries lists installed packs without network.
	listReq := httptest.NewRequest(http.MethodGet, "/api/v1/books/dictionaries", nil)
	listRec := httptest.NewRecorder()
	engine.ServeHTTP(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("GET dictionaries status = %d, body = %s", listRec.Code, listRec.Body.String())
	}
	var listOut listBookDictionariesResponse
	if err := json.Unmarshal(listRec.Body.Bytes(), &listOut); err != nil {
		t.Fatalf("decode list response: %v", err)
	}
	if len(listOut.Packs) != 1 || listOut.Packs[0].ID != "en" {
		t.Fatalf("unexpected installed packs: %+v", listOut.Packs)
	}
}
