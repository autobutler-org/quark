package books

// cspell:ignore FEFF

import (
	"errors"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

const (
	// MaxLookupWordBytes bounds the normalized UTF-8 length of a dictionary
	// lookup query so accidental paragraph selections are refused cleanly.
	MaxLookupWordBytes = 128
	// MaxLookupWords bounds the word count of a single lookup query.
	MaxLookupWords = 4
)

// ErrInvalidLookupWord reports a query that is empty, too long, or spans too
// many words to be a dictionary headword or short phrase.
var ErrInvalidLookupWord = errors.New("word must be 1 to 4 words and at most 128 bytes")

// iso639ThreeToTwo maps common ISO-639-2/B/T three-letter language tags (as
// found in EPUB/OPF and PDF metadata) to their primary ISO-639-1 two-letter
// pack codes.
var iso639ThreeToTwo = map[string]string{
	"ara": "ar",
	"ces": "cs",
	"chi": "zh",
	"cze": "cs",
	"dan": "da",
	"deu": "de",
	"dut": "nl",
	"ell": "el",
	"eng": "en",
	"fin": "fi",
	"fra": "fr",
	"fre": "fr",
	"ger": "de",
	"gre": "el",
	"heb": "he",
	"hin": "hi",
	"hun": "hu",
	"ind": "id",
	"ita": "it",
	"jpn": "ja",
	"kor": "ko",
	"lat": "la",
	"nld": "nl",
	"nor": "no",
	"pol": "pl",
	"por": "pt",
	"ron": "ro",
	"rum": "ro",
	"rus": "ru",
	"spa": "es",
	"swe": "sv",
	"tur": "tr",
	"ukr": "uk",
	"vie": "vi",
	"zho": "zh",
}

// NormalizeLookupWord cleans a reader's selected text into a canonical
// lowercase NFC lookup term. It removes embedded soft hyphens, normalizes
// typographic apostrophes, strips outer quotes, guillemets, brackets,
// punctuation, and trailing footnote superscripts, collapses internal
// whitespace, and rejects queries longer than [MaxLookupWordBytes] or
// [MaxLookupWords].
func NormalizeLookupWord(raw string) (string, error) {
	cleaned := stripInvisibleLookupChars(raw)
	cleaned = normalizeLookupApostrophes(cleaned)
	cleaned = strings.TrimSpace(cleaned)
	if cleaned == "" {
		return "", ErrInvalidLookupWord
	}

	// Preserve a trailing possessive apostrophe (e.g. "whalers'") when the
	// selection was not wrapped in matching outer single quotes ('whalers').
	hadOuterSingleQuotes := len(cleaned) >= 2 && cleaned[0] == '\'' && cleaned[len(cleaned)-1] == '\''
	cleaned = trimLookupEdges(cleaned, hadOuterSingleQuotes)
	cleaned = norm.NFC.String(cleaned)
	cleaned = strings.ToLower(cleaned)

	fields := strings.Fields(cleaned)
	if len(fields) == 0 || len(fields) > MaxLookupWords {
		return "", ErrInvalidLookupWord
	}
	joined := strings.Join(fields, " ")
	if len(joined) > MaxLookupWordBytes {
		return "", ErrInvalidLookupWord
	}
	return joined, nil
}

// FoldLookupDiacritics removes combining diacritical marks from s via Unicode
// NFD decomposition and returns the lowercase NFC result (for example,
// "café" -> "cafe", "naïve" -> "naive").
func FoldLookupDiacritics(s string) string {
	decomposed := norm.NFD.String(s)
	var b strings.Builder
	b.Grow(len(decomposed))
	for _, r := range decomposed {
		if unicode.Is(unicode.Mn, r) {
			continue
		}
		b.WriteRune(r)
	}
	return strings.ToLower(norm.NFC.String(b.String()))
}

// StripLookupPossessive returns ordered English possessive fallback candidates
// for an already-normalized lookup word (for example, "captain's" -> ["captain"],
// "whalers'" -> ["whalers", "whaler"]). It returns nil when word has no
// possessive ending.
func StripLookupPossessive(word string) []string {
	var out []string
	add := func(candidate string) {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" || candidate == word {
			return
		}
		for _, existing := range out {
			if existing == candidate {
				return
			}
		}
		out = append(out, candidate)
	}

	if base, ok := strings.CutSuffix(word, "'s"); ok {
		add(base)
	}
	if base, ok := strings.CutSuffix(word, "'"); ok {
		add(base)
		if singular, ok := strings.CutSuffix(base, "s"); ok && len(singular) >= 2 {
			add(singular)
		}
	}
	return out
}

// HyphenToSpaceLookup replaces hyphens in word with spaces (for example,
// "well-known" -> "well known") and returns an empty string when word has no
// hyphen or nothing changes.
func HyphenToSpaceLookup(word string) string {
	if !strings.ContainsRune(word, '-') {
		return ""
	}
	replaced := strings.Join(strings.Fields(strings.ReplaceAll(word, "-", " ")), " ")
	if replaced == "" || replaced == word {
		return ""
	}
	return replaced
}

// NormalizeLookupLang reduces a BCP-47 or ISO-639 tag (such as "en-US",
// "en_GB", "eng", or "zh-Hant") to a lowercase primary language code ("en",
// "zh"). It returns an empty string when tag is blank or invalid.
func NormalizeLookupLang(tag string) string {
	cleaned := strings.ToLower(strings.TrimSpace(strings.ReplaceAll(tag, "_", "-")))
	if cleaned == "" {
		return ""
	}
	primary, _, _ := strings.Cut(cleaned, "-")
	if mapped, ok := iso639ThreeToTwo[primary]; ok {
		primary = mapped
	}
	if len(primary) < 2 || len(primary) > 3 {
		return ""
	}
	for _, r := range primary {
		if r < 'a' || r > 'z' {
			return ""
		}
	}
	return primary
}

// NormalizeLookupPackID validates a dictionary pack identifier: either a
// monolingual code ("en", "es") or a bilingual pair ("es-en"). It returns an
// empty string for invalid ids.
func NormalizeLookupPackID(id string) string {
	cleaned := strings.ToLower(strings.TrimSpace(strings.ReplaceAll(id, "_", "-")))
	if cleaned == "" {
		return ""
	}
	parts := strings.Split(cleaned, "-")
	if len(parts) == 1 {
		return NormalizeLookupLang(parts[0])
	}
	if len(parts) == 2 {
		left := NormalizeLookupLang(parts[0])
		right := NormalizeLookupLang(parts[1])
		if left != "" && right != "" && left != right {
			return left + "-" + right
		}
	}
	return ""
}

func stripInvisibleLookupChars(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		switch r {
		case '\u00AD', '\u200B', '\u200C', '\u200D', '\uFEFF':
			continue
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

func normalizeLookupApostrophes(s string) string {
	return strings.NewReplacer(
		"\u2019", "'", // right single quotation mark ’
		"\u2018", "'", // left single quotation mark ‘
		"\u02BC", "'", // modifier letter apostrophe ʼ
		"\u201B", "'", // single high-reversed-9 quotation mark ‛
	).Replace(s)
}

func trimLookupEdges(s string, trimTrailingApostrophe bool) string {
	runes := []rune(s)
	start := 0
	for start < len(runes) && isLeadingLookupTrimRune(runes[start]) {
		start++
	}
	end := len(runes)
	for end > start {
		r := runes[end-1]
		if r == '\'' && !trimTrailingApostrophe {
			// Keep a trailing possessive apostrophe right after a letter
			// (e.g. "whalers'"), unless there are multiple trailing quotes.
			if end >= 2 && unicode.IsLetter(runes[end-2]) {
				break
			}
		}
		if !isTrailingLookupTrimRune(r) {
			break
		}
		end--
	}
	return string(runes[start:end])
}

func isLeadingLookupTrimRune(r rune) bool {
	if unicode.IsSpace(r) {
		return true
	}
	if unicode.IsPunct(r) || unicode.IsSymbol(r) {
		return true
	}
	return isLookupSuperscript(r)
}

func isTrailingLookupTrimRune(r rune) bool {
	if unicode.IsSpace(r) {
		return true
	}
	if unicode.IsPunct(r) || unicode.IsSymbol(r) {
		return true
	}
	return isLookupSuperscript(r)
}

func isLookupSuperscript(r rune) bool {
	switch r {
	case '\u00B9', '\u00B2', '\u00B3', // ¹ ² ³
		'\u2070', '\u2071', '\u2074', '\u2075', '\u2076', '\u2077', '\u2078', '\u2079', // ⁰ ⁱ ⁴..⁹
		'\u207A', '\u207B', '\u207C', '\u207D', '\u207E', '\u207F': // ⁺ ⁻ ⁼ ⁽ ⁾ ⁿ
		return true
	default:
		return false
	}
}
