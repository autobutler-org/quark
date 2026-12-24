package kosync

// cspell:ignore DocFragment XPointer xpointer

import (
	"encoding/json"
	"math"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/reading"
)

// isValidDocument validates a kosync document id against upstream's
// is_servable_document rule: ^[A-Za-z0-9_]{1,128}$.
func isValidDocument(doc string) bool {
	if len(doc) == 0 || len(doc) > maxDocumentLen {
		return false
	}
	for i := range len(doc) {
		ch := doc[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' {
			continue
		}
		return false
	}
	return true
}

func clamp01(p float64) float64 {
	if math.IsNaN(p) || p < 0 {
		return 0
	}
	if p > 1 {
		return 1
	}
	return p
}

// round4 clamps p to [0, 1] and rounds to 4 decimal places (0.01% steps),
// matching KOReader's percentage precision.
func round4(p float64) float64 {
	return math.Round(clamp01(p)*10000) / 10000
}

// parsePositiveInt parses a trimmed base-10 integer >= 1.
func parsePositiveInt(s string) (int, bool) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, false
	}
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 {
		return 0, false
	}
	return n, true
}

// parseEPUBChapterHint extracts a 0-based chapter hint from a CREngine
// XPointer beginning with /body/DocFragment[N]/ (where N is 1-based).
func parseEPUBChapterHint(xpointer string) (int, bool) {
	const prefix = "/body/DocFragment["
	if !strings.HasPrefix(xpointer, prefix) {
		return 0, false
	}
	rest := xpointer[len(prefix):]
	end := strings.IndexByte(rest, ']')
	if end <= 0 {
		return 0, false
	}
	// Require either end-of-string or a following '/' so malformed brackets do not match.
	after := rest[end+1:]
	if after != "" && after[0] != '/' {
		return 0, false
	}
	n, ok := parsePositiveInt(rest[:end])
	if !ok {
		return 0, false
	}
	return n - 1, true
}

type pdfLocator struct {
	Page int     `json:"page"`
	Y    float64 `json:"y"`
}

type comicLocator struct {
	Page int `json:"page"`
}

type percentageLocator struct {
	Progress    float64 `json:"progress"`
	ChapterHint *int    `json:"chapterHint,omitempty"`
}

// toQuarkPlace converts KOReader's (progress, percentage) fields into Quark's
// reading_state (locator, progress) according to the format rules in
// docs/design/koreader-sync.md (Decision 3).
func toQuarkPlace(format books.Format, pageCount int, progress string, percentage float64) (string, float64) {
	pct := clamp01(percentage)
	switch {
	case format == books.FormatPDF:
		page, ok := parsePositiveInt(progress)
		if !ok {
			if pageCount > 0 {
				page = int(math.Round(pct * float64(pageCount)))
			}
			if page < 1 {
				page = 1
			}
		}
		if pageCount > 0 && page > pageCount {
			page = pageCount
		}
		raw, _ := json.Marshal(pdfLocator{Page: page, Y: 0})
		return string(raw), pct

	case format.IsComic():
		page, ok := parsePositiveInt(progress)
		if !ok {
			if pageCount > 0 {
				page = int(math.Round(pct * float64(pageCount)))
			}
			if page < 1 {
				page = 1
			}
		}
		quarkPage := max(0, page-1)
		if pageCount > 0 && quarkPage >= pageCount {
			quarkPage = pageCount - 1
		}
		raw, _ := json.Marshal(comicLocator{Page: quarkPage})
		return string(raw), pct

	default:
		// Reflowable book (EPUB, FB2, MOBI, AZW3): percentage locator with an
		// optional EPUB chapter hint from CREngine's /body/DocFragment[N]/.
		loc := percentageLocator{Progress: round4(pct)}
		if format == books.FormatEPUB {
			if hint, ok := parseEPUBChapterHint(progress); ok {
				loc.ChapterHint = &hint
			}
		}
		raw, _ := json.Marshal(loc)
		return string(raw), pct
	}
}

// toKOReaderProgress converts Quark's reading_state (and optional companion
// koreader_sync_state) into KOReader's response fields.
func toKOReaderProgress(format books.Format, pageCount int, state db.ReadingState, syncState *db.KoreaderSyncState) (progress string, percentage float64, device string, deviceID string) {
	percentage = round4(state.Progress)

	// Default to Quark-originated metadata; when KOReader was the last writer
	// (syncState present, because Quark's reading.Save clears it), echo
	// KOReader's raw device and device_id so KOReader's same-device check
	// succeeds.
	device = state.DeviceName
	if device == "" {
		device = fallbackQuarkDeviceName
	}
	deviceID = quarkDeviceID
	if syncState != nil && (syncState.RawDevice != "" || syncState.DeviceID != "") {
		if syncState.RawDevice != "" {
			device = syncState.RawDevice
		}
		if syncState.DeviceID != "" {
			deviceID = syncState.DeviceID
		}
	}

	switch {
	case format == books.FormatPDF:
		var loc struct {
			Page *int `json:"page"`
		}
		if err := json.Unmarshal([]byte(state.Locator), &loc); err == nil && loc.Page != nil && *loc.Page >= 1 {
			progress = strconv.Itoa(*loc.Page)
			if percentage == 0 && pageCount > 0 {
				percentage = round4(float64(*loc.Page) / float64(pageCount))
			}
		}

	case format.IsComic():
		var loc struct {
			Page *int `json:"page"`
		}
		if err := json.Unmarshal([]byte(state.Locator), &loc); err == nil && loc.Page != nil && *loc.Page >= 0 {
			koreaderPage := *loc.Page + 1
			progress = strconv.Itoa(koreaderPage)
			if percentage == 0 && pageCount > 0 {
				percentage = round4(float64(koreaderPage) / float64(pageCount))
			}
		}

	default:
		// Reflowable: return KOReader's saved XPointer when KOReader was the
		// last writer (lossless KOReader <-> KOReader), or empty string when
		// Quark wrote last (triggers KOReader's GotoPercent cleanly).
		if syncState != nil && syncState.Xpointer != "" {
			progress = syncState.Xpointer
		}
	}

	return progress, percentage, device, deviceID
}

// isExactQuarkReflowableLocator reports whether locator is a Quark-native
// reflowable BookLocator (contains "chapter") rather than a KOReader
// percentage-only locator ({"progress": ...}).
func isExactQuarkReflowableLocator(locator string) bool {
	if locator == "" {
		return false
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(locator), &fields); err != nil {
		return false
	}
	_, hasChapter := fields["chapter"]
	return hasChapter
}

// shouldGuardCloseEcho prevents KOReader's _onCloseDocument push (which always
// fires when closing a book, even with zero pages turned) from degrading an
// exact Quark reflowable BookLocator into a rounded percentage and bumping
// updated_at (#4922 Decision 3).
func shouldGuardCloseEcho(format books.Format, existing db.ReadingState, syncState *db.KoreaderSyncState, incomingProgress string, incomingPct float64) bool {
	if format == books.FormatPDF || format.IsComic() {
		return false
	}
	if !isExactQuarkReflowableLocator(existing.Locator) {
		return false
	}
	// If the reader reached the end of an unfinished book (100%), allow
	// marking it finished rather than treating it as a close echo.
	if incomingPct == 1 && !existing.Finished {
		return false
	}
	if math.Abs(incomingPct-existing.Progress) > closeEchoTolerance {
		return false
	}
	// Guard the first push after Quark wrote (no saved XPointer yet) or a
	// repeat push carrying the exact same XPointer.
	return syncState == nil || syncState.Xpointer == "" || syncState.Xpointer == incomingProgress
}

// friendlyDeviceName returns the device name stored in reading_state for
// Quark's "Picked up where you left off on..." notice: prefers the friendly
// label from device_passwords, falling back to KOReader's raw device string,
// clipped to reading.MaxDeviceNameBytes.
func friendlyDeviceName(label, rawDevice string) string {
	name := strings.TrimSpace(label)
	if name == "" {
		name = strings.TrimSpace(rawDevice)
	}
	if len(name) <= reading.MaxDeviceNameBytes {
		return name
	}
	// Trim on a UTF-8 rune boundary.
	out := name[:reading.MaxDeviceNameBytes]
	for len(out) > 0 && (out[len(out)-1]&0xc0) == 0x80 {
		out = out[:len(out)-1]
	}
	if len(out) > 0 && (out[len(out)-1]&0x80) != 0 {
		// Drop a potentially incomplete leading multi-byte rune byte.
		out = strings.ToValidUTF8(out, "")
	}
	return out
}
