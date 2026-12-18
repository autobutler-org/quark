package cbzutil

// cspell:ignore cbzutil anansi

import (
	"bytes"
	"fmt"
	"io"
	"math"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/autobutler-org/quark/pkg/util/officezip"
)

// xComicInfo maps the subset of ComicRack / Anansi Project ComicInfo.xml
// fields that Quark indexes and uses for reading direction.
type xComicInfo struct {
	Title       string `xml:"Title"`
	Series      string `xml:"Series"`
	Number      string `xml:"Number"`
	Summary     string `xml:"Summary"`
	Writer      string `xml:"Writer"`
	Publisher   string `xml:"Publisher"`
	LanguageISO string `xml:"LanguageISO"`
	Year        string `xml:"Year"`
	Month       string `xml:"Month"`
	Day         string `xml:"Day"`
	Manga       string `xml:"Manga"`
}

// ParseComicInfo reads and parses ComicInfo.xml from r under limits (bounding
// byte length, XML element count, and element nesting depth).
func ParseComicInfo(r io.Reader, limits Limits) (Metadata, bool, error) {
	limits = limits.withDefaults()
	var buf bytes.Buffer
	n, err := buf.ReadFrom(io.LimitReader(r, limits.MaxComicInfoBytes+1))
	if n > limits.MaxComicInfoBytes {
		return Metadata{}, false, fmt.Errorf("%w: ComicInfo.xml exceeds %d bytes", ErrTooLarge, limits.MaxComicInfoBytes)
	}
	if err != nil {
		return Metadata{}, false, err
	}
	dec := officezip.NewXMLDecoder(bytes.NewReader(buf.Bytes()), "ComicInfo.xml", limits.MaxElements, limits.MaxDepth)
	defer func() { _ = dec.Close() }()
	return parseComicInfo(dec)
}

func parseComicInfo(dec *officezip.Decoder) (Metadata, bool, error) {
	var raw xComicInfo
	if err := dec.Decode(&raw); err != nil {
		return Metadata{}, false, err
	}
	meta := Metadata{
		Title:       clip(raw.Title, MaxFieldBytes),
		Series:      clip(raw.Series, MaxFieldBytes),
		Authors:     parseWriters(raw.Writer),
		Publisher:   clip(raw.Publisher, MaxFieldBytes),
		Published:   formatDate(raw.Year, raw.Month, raw.Day),
		Language:    clip(raw.LanguageISO, MaxLanguageBytes),
		Description: clip(raw.Summary, MaxDescriptionBytes),
	}
	if num := strings.TrimSpace(raw.Number); num != "" {
		if v, err := strconv.ParseFloat(num, 64); err == nil && !math.IsNaN(v) && !math.IsInf(v, 0) && v > 0 {
			meta.SeriesIndex = v
		}
	}
	manga := strings.TrimSpace(raw.Manga)
	rtl := strings.EqualFold(manga, "Yes") || strings.EqualFold(manga, "YesAndRightToLeft")
	return meta, rtl, nil
}

func parseWriters(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.FieldsFunc(raw, func(r rune) bool { return r == ',' || r == ';' })
	seen := make(map[string]bool, len(parts))
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		name := clip(p, MaxFieldBytes)
		if name == "" {
			continue
		}
		key := strings.ToLower(name)
		if seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, name)
		if len(out) >= MaxAuthors {
			break
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func formatDate(yearStr, monthStr, dayStr string) string {
	year, err := strconv.Atoi(strings.TrimSpace(yearStr))
	if err != nil || year < 1 || year > 9999 {
		return ""
	}
	month, err := strconv.Atoi(strings.TrimSpace(monthStr))
	if err != nil || month < 1 || month > 12 {
		return fmt.Sprintf("%04d", year)
	}
	day, err := strconv.Atoi(strings.TrimSpace(dayStr))
	if err != nil || day < 1 || day > 31 {
		return fmt.Sprintf("%04d-%02d", year, month)
	}
	return fmt.Sprintf("%04d-%02d-%02d", year, month, day)
}

func clip(s string, n int) string {
	s = strings.Join(strings.Fields(strings.Map(func(r rune) rune {
		if r == utf8.RuneError || (unicode.IsControl(r) && !unicode.IsSpace(r)) {
			return -1
		}
		return r
	}, s)), " ")
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}
