package music

// cspell:ignore TCOM TSOC TIT1 GRP1 MVNM MVIN TPE3 TMCL TIPL IPLS TXXX UFID
// cspell:ignore COMPOSERSORT MOVEMENTNAME MOVEMENTNUMBER MOVEMENTTOTAL MOVEMENTCOUNT
// cspell:ignore CONTENTGROUP MUSICBRAINZ WORKID RECORDINGID shwm soco BuxWV
// cspell:ignore ilst udta moov vorbis Argerich dirigent remixer Unsync IVXLCDM ivxlcdm

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"io"
	"path"
	"regexp"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf16"

	"golang.org/x/text/unicode/norm"
)

// ClassicalCredit is one person or ensemble credited on a track, with an
// optional instrument label (for example "Martha Argerich", "piano").
type ClassicalCredit struct {
	Name       string
	Instrument string
}

// maxCreditsPerTrack caps the credit rows stored for one track so a hostile
// file cannot balloon music_track_credits.
const maxCreditsPerTrack = 32

// maxClassicalRawEntries caps how many classical values a bounded tag walk
// collects from one file before dropping the rest.
const maxClassicalRawEntries = 64

// maxClassicalFrameBytes caps one text/credit frame payload read directly by
// the classical tag extractors.
const maxClassicalFrameBytes = 16 * maxTextBytes

// classicalRaw accumulates bounded raw classical tag values during a format's
// own tag walk before normalizing them onto Tags.
type classicalRaw struct {
	composers        []string
	composerSort     string
	work             string
	grouping         string
	movementName     string
	movementNo       int
	movementTotal    int
	showWorkMovement bool
	conductors       []string
	ensembles        []string
	soloists         []ClassicalCredit
	performers       []ClassicalCredit
	mbWorkID         string
	mbRecordingID    string
	explicitCatalog  string
	seen             int
}

func (c *classicalRaw) allowMore() bool {
	if c.seen >= maxClassicalRawEntries {
		return false
	}
	c.seen++
	return true
}

func (c *classicalRaw) addComposers(values ...string) {
	for _, raw := range values {
		for _, part := range splitMultiValue(raw) {
			if part == "" || !c.allowMore() {
				continue
			}
			c.composers = appendUniqueFold(c.composers, part)
		}
	}
}

func (c *classicalRaw) setComposerSort(v string) {
	if c.composerSort != "" {
		return
	}
	if cleaned := cleanClassicalValue(v); cleaned != "" {
		c.composerSort = cleaned
	}
}

func (c *classicalRaw) setWork(v string) {
	if c.work != "" {
		return
	}
	if cleaned := cleanClassicalValue(v); cleaned != "" {
		c.work = cleaned
	}
}

func (c *classicalRaw) setGrouping(v string) {
	if c.grouping != "" {
		return
	}
	if cleaned := cleanClassicalValue(v); cleaned != "" {
		c.grouping = cleaned
	}
}

func (c *classicalRaw) setMovementName(v string) {
	if c.movementName != "" {
		return
	}
	if cleaned := cleanClassicalValue(v); cleaned != "" {
		c.movementName = cleaned
	}
}

func (c *classicalRaw) setMovementNumber(v string) {
	no, total := parseMovementNumberPair(v)
	if no > 0 && c.movementNo == 0 {
		c.movementNo = no
	}
	if total > 0 && c.movementTotal == 0 {
		c.movementTotal = total
	}
}

func (c *classicalRaw) setMovementTotal(v string) {
	if c.movementTotal != 0 {
		return
	}
	if n := clampMovementCount(leadingInt(v)); n > 0 {
		c.movementTotal = n
	}
}

// setMovementAmbiguous handles the Picard vs Mp3tag/foobar2000 MOVEMENT tag:
// a pure integer or "N/M" pair sets MovementNo/MovementTotal; anything else
// sets MovementName.
func (c *classicalRaw) setMovementAmbiguous(v string) {
	cleaned := cleanClassicalValue(v)
	if cleaned == "" {
		return
	}
	if no, total, ok := parsePureMovementPair(cleaned); ok {
		if no > 0 && c.movementNo == 0 {
			c.movementNo = no
		}
		if total > 0 && c.movementTotal == 0 {
			c.movementTotal = total
		}
		return
	}
	c.setMovementName(cleaned)
}

func (c *classicalRaw) addConductors(values ...string) {
	for _, raw := range values {
		for _, part := range splitMultiValue(raw) {
			if part == "" || !c.allowMore() {
				continue
			}
			c.conductors = appendUniqueFold(c.conductors, part)
		}
	}
}

func (c *classicalRaw) addEnsembles(values ...string) {
	for _, raw := range values {
		for _, part := range splitMultiValue(raw) {
			if part == "" || !c.allowMore() {
				continue
			}
			c.ensembles = appendUniqueFold(c.ensembles, part)
		}
	}
}

func (c *classicalRaw) addSoloists(values ...string) {
	for _, raw := range values {
		for _, part := range splitMultiValue(raw) {
			if part == "" || !c.allowMore() {
				continue
			}
			name, inst := splitTrailingInstrument(part)
			if name == "" {
				continue
			}
			c.soloists = appendUniqueCredit(c.soloists, ClassicalCredit{Name: name, Instrument: inst})
		}
	}
}

func (c *classicalRaw) addPerformerEntry(raw string) {
	for _, part := range splitMultiValue(raw) {
		if part == "" || !c.allowMore() {
			continue
		}
		name, role := splitTrailingInstrument(part)
		if name == "" {
			continue
		}
		c.routeRoleCredit(role, name)
	}
}

func (c *classicalRaw) addRolePair(role, person string) {
	role = cleanClassicalValue(role)
	for _, name := range splitMultiValue(person) {
		if name == "" || !c.allowMore() {
			continue
		}
		c.routeRoleCredit(role, name)
	}
}

func (c *classicalRaw) routeRoleCredit(role, name string) {
	lowerRole := strings.ToLower(strings.TrimSpace(role))
	switch {
	case isProductionRole(lowerRole):
		// Recording/mixing engineers and producers are not performance credits.
		return
	case isConductorRole(lowerRole):
		c.conductors = appendUniqueFold(c.conductors, name)
	case isEnsembleRole(lowerRole):
		c.ensembles = appendUniqueFold(c.ensembles, name)
	case lowerRole != "":
		c.soloists = appendUniqueCredit(c.soloists, ClassicalCredit{Name: name, Instrument: role})
	default:
		c.performers = appendUniqueCredit(c.performers, ClassicalCredit{Name: name})
	}
}

func (c *classicalRaw) setMBWorkID(v string) {
	if c.mbWorkID != "" {
		return
	}
	if id := parseCanonicalUUID(v); id != "" {
		c.mbWorkID = id
	}
}

func (c *classicalRaw) setMBRecordingID(v string) {
	if c.mbRecordingID != "" {
		return
	}
	if id := parseCanonicalUUID(v); id != "" {
		c.mbRecordingID = id
	}
}

func (c *classicalRaw) setExplicitCatalog(v string) {
	if c.explicitCatalog != "" {
		return
	}
	if cleaned := cleanClassicalValue(v); cleaned != "" {
		c.explicitCatalog = cleaned
	}
}

// addFreeform dispatches one case-insensitive key/value pair shared across
// Vorbis comments, ID3v2 TXXX frames, and MP4 freeform (----) atoms.
func (c *classicalRaw) addFreeform(key string, values ...string) {
	k := strings.ToLower(strings.TrimSpace(key))
	for _, v := range values {
		switch k {
		case "composer":
			c.addComposers(v)
		case "composersort", "composer_sort":
			c.setComposerSort(v)
		case "work":
			c.setWork(v)
		case "grouping", "contentgroup":
			c.setGrouping(v)
		case "movementname", "movement_name":
			c.setMovementName(v)
		case "movement":
			c.setMovementAmbiguous(v)
		case "movementnumber", "movement_number":
			c.setMovementNumber(v)
		case "movementtotal", "movement_total", "movementcount", "movement_count":
			c.setMovementTotal(v)
		case "conductor":
			c.addConductors(v)
		case "ensemble", "orchestra":
			c.addEnsembles(v)
		case "soloist":
			c.addSoloists(v)
		case "performer":
			c.addPerformerEntry(v)
		case "musicbrainz_workid", "musicbrainz work id":
			c.setMBWorkID(v)
		case "musicbrainz_recordingid", "musicbrainz recording id":
			c.setMBRecordingID(v)
		case "opus", "catalog":
			c.setExplicitCatalog(v)
		}
	}
}

// applyTo resolves WORK vs GROUPING precedence, extracts work catalog numbers,
// and copies the normalized classical fields onto t.
func (c *classicalRaw) applyTo(t *Tags) {
	t.Composers = append([]string(nil), c.composers...)
	t.ComposerSort = c.composerSort
	t.Grouping = c.grouping
	t.MovementName = c.movementName
	t.MovementNo = c.movementNo
	t.MovementTotal = c.movementTotal
	t.Conductors = append([]string(nil), c.conductors...)
	t.Ensembles = append([]string(nil), c.ensembles...)
	t.Soloists = append([]ClassicalCredit(nil), c.soloists...)
	t.Performers = append([]ClassicalCredit(nil), c.performers...)
	t.MBWorkID = c.mbWorkID
	t.MBRecordingID = c.mbRecordingID

	switch {
	case c.work != "":
		t.Work = c.work
		t.WorkSource = "work"
	case c.grouping != "" && (c.movementName != "" || c.movementNo > 0 || c.showWorkMovement):
		// Explicit movement metadata or Apple's shwm flag confirms the grouping
		// tag names a work even on a single-track album.
		t.Work = c.grouping
		t.WorkSource = "grouping"
	}

	primaryComposer := ""
	if len(t.Composers) > 0 {
		primaryComposer = t.Composers[0]
	}
	t.CatalogNo = extractCatalogNo(t.Work, t.Title, primaryComposer, c.explicitCatalog)
}

func cleanClassicalValue(s string) string {
	return norm.NFC.String(cleanText(s))
}

// splitMultiValue splits a single-string tag on unambiguous multi-value
// delimiters (";" or " / "), never on "," because "Beethoven, Ludwig van" uses
// a comma.
func splitMultiValue(s string) []string {
	cleaned := cleanClassicalValue(s)
	if cleaned == "" {
		return nil
	}
	var out []string
	for _, semi := range strings.Split(cleaned, ";") {
		for _, slash := range strings.Split(semi, " / ") {
			part := strings.TrimSpace(slash)
			if part != "" {
				out = append(out, part)
			}
		}
	}
	return out
}

// splitTrailingInstrument parses "Anne-Sophie Mutter (violin)" into
// ("Anne-Sophie Mutter", "violin"). Unbalanced or empty parentheses stay part
// of the name.
func splitTrailingInstrument(s string) (name, instrument string) {
	s = strings.TrimSpace(s)
	if !strings.HasSuffix(s, ")") {
		return s, ""
	}
	open := strings.LastIndexByte(s, '(')
	if open <= 0 {
		return s, ""
	}
	left := strings.TrimSpace(s[:open])
	right := strings.TrimSpace(s[open+1 : len(s)-1])
	if left == "" || right == "" || strings.ContainsAny(right, "()") {
		return s, ""
	}
	return left, right
}

func isConductorRole(role string) bool {
	return role == "conductor" || role == "dirigent" || role == "music director"
}

func isEnsembleRole(role string) bool {
	switch role {
	case "orchestra", "ensemble", "choir", "chorus", "quartet", "quintet", "trio", "band", "chamber orchestra", "symphony orchestra", "philharmonic":
		return true
	}
	return strings.Contains(role, "orchestra") || strings.Contains(role, "ensemble") || strings.Contains(role, "choir") || strings.Contains(role, "chorus")
}

func isProductionRole(role string) bool {
	switch role {
	case "producer", "engineer", "mix", "mixer", "mixing", "mastering", "recording", "recording engineer", "balance engineer", "editor", "arranger", "lyricist", "librettist", "remixer", "dj-mix":
		return true
	}
	return false
}

func appendUniqueFold(dst []string, v string) []string {
	for _, existing := range dst {
		if strings.EqualFold(existing, v) {
			return dst
		}
	}
	return append(dst, v)
}

func appendUniqueCredit(dst []ClassicalCredit, c ClassicalCredit) []ClassicalCredit {
	for i, existing := range dst {
		if strings.EqualFold(existing.Name, c.Name) {
			if existing.Instrument == "" && c.Instrument != "" {
				dst[i].Instrument = c.Instrument
			}
			return dst
		}
	}
	return append(dst, c)
}

func clampMovementCount(n int) int {
	if n < 1 || n > 999 {
		return 0
	}
	return n
}

func parseMovementNumberPair(s string) (no, total int) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, 0
	}
	if left, right, ok := strings.Cut(s, "/"); ok {
		return clampMovementCount(leadingInt(left)), clampMovementCount(leadingInt(right))
	}
	return clampMovementCount(leadingInt(s)), 0
}

func parsePureMovementPair(s string) (no, total int, ok bool) {
	s = strings.TrimSpace(s)
	if s == "" {
		return 0, 0, false
	}
	if left, right, hasSlash := strings.Cut(s, "/"); hasSlash {
		a, err1 := strconv.Atoi(strings.TrimSpace(left))
		b, err2 := strconv.Atoi(strings.TrimSpace(right))
		if err1 != nil || err2 != nil {
			return 0, 0, false
		}
		return clampMovementCount(a), clampMovementCount(b), true
	}
	a, err := strconv.Atoi(s)
	if err != nil {
		return 0, 0, false
	}
	return clampMovementCount(a), 0, true
}

// parseCanonicalUUID validates a canonical 36-char UUID string and returns its
// lowercase form, or "" when malformed.
func parseCanonicalUUID(s string) string {
	s = strings.ToLower(strings.TrimSpace(strings.Trim(s, "\x00")))
	if len(s) != 36 {
		return ""
	}
	for i := 0; i < 36; i++ {
		ch := s[i]
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if ch != '-' {
				return ""
			}
			continue
		}
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return ""
		}
	}
	return s
}

// ---- Bounded Vorbis comment validation + classical tag extraction ----

// checkAndReadVorbisComment walks a Vorbis comment block of n bytes, refuses
// any declared length that runs past it (including base64 picture blocks), and
// collects multi-value classical tags in the same single bounded pass.
func checkAndReadVorbisComment(r io.Reader, n int64) (classicalRaw, error) {
	var raw classicalRaw
	f := &fieldReader{r: r, left: n}
	vendor, err := f.u32(binary.LittleEndian)
	if err != nil {
		return raw, err
	}
	if err := f.skip(int64(vendor)); err != nil {
		return raw, err
	}
	count, err := f.u32(binary.LittleEndian)
	if err != nil {
		return raw, err
	}
	const maxReadComment = 4*maxTextBytes + 64
	keyBuf := make([]byte, len(metadataBlockPicture))
	var smallBuf []byte
	for i := uint32(0); i < count; i++ {
		l, err := f.u32(binary.LittleEndian)
		if err != nil {
			return raw, err
		}
		length := int64(l)
		if length >= int64(len(keyBuf)) {
			if err := f.prefix(keyBuf); err != nil {
				return raw, err
			}
			rest := length - int64(len(keyBuf))
			if strings.EqualFold(string(keyBuf), metadataBlockPicture) {
				if err := f.take(rest); err != nil {
					return raw, err
				}
				decoded := base64.NewDecoder(base64.StdEncoding, io.LimitReader(f.r, rest))
				if err := checkPictureBlock(decoded, rest/4*3); err != nil {
					return raw, err
				}
				if _, err := io.Copy(io.Discard, decoded); err != nil {
					return raw, ErrMalformed
				}
				continue
			}
			if length > maxReadComment {
				if err := f.skip(rest); err != nil {
					return raw, err
				}
				continue
			}
			if cap(smallBuf) < int(length) {
				smallBuf = make([]byte, length)
			} else {
				smallBuf = smallBuf[:length]
			}
			copy(smallBuf, keyBuf)
			if err := f.prefix(smallBuf[len(keyBuf):]); err != nil {
				return raw, err
			}
		} else {
			if length == 0 {
				continue
			}
			if cap(smallBuf) < int(length) {
				smallBuf = make([]byte, length)
			} else {
				smallBuf = smallBuf[:length]
			}
			if err := f.prefix(smallBuf); err != nil {
				return raw, err
			}
		}
		eq := bytes.IndexByte(smallBuf, '=')
		if eq <= 0 {
			continue
		}
		k := string(smallBuf[:eq])
		v := string(smallBuf[eq+1:])
		raw.addFreeform(k, v)
	}
	return raw, nil
}

// ---- Bounded Apple MP4 classical atom extraction ----

// checkAndReadMP4Tags walks udta down to ilst, verifying every box boundary
// and extracting Apple classical atoms (©wrt, soco, ©wrk, ©grp, ©mvn, ©mvi,
// ©mvc, shwm, ©con) and freeform (----) classical atoms.
func checkAndReadMP4Tags(src io.ReaderAt, udta mp4Box) (classicalRaw, error) {
	var raw classicalRaw
	err := walkMP4(src, udta.off+udta.hdr, udta.off+udta.n, func(meta mp4Box) error {
		if meta.name != "meta" {
			return nil
		}
		if meta.n-meta.hdr < 4 {
			return nil
		}
		return walkMP4(src, meta.off+meta.hdr+4, meta.off+meta.n, func(ilst mp4Box) error {
			if ilst.name != "ilst" {
				return nil
			}
			if ilst.n > MaxTagBytes {
				return ErrTagTooLarge
			}
			return walkMP4(src, ilst.off+ilst.hdr, ilst.off+ilst.n, func(atom mp4Box) error {
				return readMP4ClassicalAtom(src, atom, &raw)
			})
		})
	})
	return raw, err
}

func readMP4ClassicalAtom(src io.ReaderAt, atom mp4Box, raw *classicalRaw) error {
	switch atom.name {
	case "\xa9wrt":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		raw.addComposers(vals...)
	case "soco":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		if len(vals) > 0 {
			raw.setComposerSort(vals[0])
		}
	case "\xa9wrk":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		if len(vals) > 0 {
			raw.setWork(vals[0])
		}
	case "\xa9grp":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		if len(vals) > 0 {
			raw.setGrouping(vals[0])
		}
	case "\xa9mvn":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		if len(vals) > 0 {
			raw.setMovementName(vals[0])
		}
	case "\xa9mvi":
		n, ok, err := readMP4DataInt(src, atom)
		if err != nil {
			return err
		}
		if ok && raw.movementNo == 0 {
			raw.movementNo = clampMovementCount(n)
		}
	case "\xa9mvc":
		n, ok, err := readMP4DataInt(src, atom)
		if err != nil {
			return err
		}
		if ok && raw.movementTotal == 0 {
			raw.movementTotal = clampMovementCount(n)
		}
	case "shwm":
		n, ok, err := readMP4DataInt(src, atom)
		if err != nil {
			return err
		}
		if ok && n != 0 {
			raw.showWorkMovement = true
		}
	case "\xa9con":
		vals, err := readMP4DataStrings(src, atom)
		if err != nil {
			return err
		}
		raw.addConductors(vals...)
	case "----":
		return readMP4FreeformAtom(src, atom, raw)
	}
	return nil
}

func readMP4DataStrings(src io.ReaderAt, atom mp4Box) ([]string, error) {
	var vals []string
	err := walkMP4(src, atom.off+atom.hdr, atom.off+atom.n, func(child mp4Box) error {
		if child.name != "data" {
			return nil
		}
		payloadOff := child.off + child.hdr + 8
		payloadLen := child.n - child.hdr - 8
		if payloadLen <= 0 || len(vals) >= maxClassicalRawEntries {
			return nil
		}
		readLen := min(payloadLen, int64(4*maxTextBytes))
		buf := make([]byte, readLen)
		if err := readFull(src, payloadOff, buf); err != nil {
			return ErrMalformed
		}
		if s := cleanClassicalValue(string(buf)); s != "" {
			vals = append(vals, s)
		}
		return nil
	})
	return vals, err
}

func readMP4DataInt(src io.ReaderAt, atom mp4Box) (int, bool, error) {
	var result int
	var found bool
	err := walkMP4(src, atom.off+atom.hdr, atom.off+atom.n, func(child mp4Box) error {
		if child.name != "data" || found {
			return nil
		}
		payloadOff := child.off + child.hdr + 8
		payloadLen := child.n - child.hdr - 8
		if payloadLen <= 0 || payloadLen > 8 {
			return nil
		}
		var buf [8]byte
		if err := readFull(src, payloadOff, buf[:payloadLen]); err != nil {
			return ErrMalformed
		}
		var v uint64
		for i := int64(0); i < payloadLen; i++ {
			v = (v << 8) | uint64(buf[i])
		}
		result, found = int(v), true
		return nil
	})
	return result, found, err
}

func readMP4FreeformAtom(src io.ReaderAt, atom mp4Box, raw *classicalRaw) error {
	var name string
	var vals []string
	err := walkMP4(src, atom.off+atom.hdr, atom.off+atom.n, func(child mp4Box) error {
		switch child.name {
		case "name":
			payloadOff := child.off + child.hdr + 4
			payloadLen := child.n - child.hdr - 4
			if payloadLen <= 0 || payloadLen > 256 {
				return nil
			}
			buf := make([]byte, payloadLen)
			if err := readFull(src, payloadOff, buf); err != nil {
				return ErrMalformed
			}
			name = cleanText(string(buf))
		case "data":
			payloadOff := child.off + child.hdr + 8
			payloadLen := child.n - child.hdr - 8
			if payloadLen <= 0 || len(vals) >= maxClassicalRawEntries {
				return nil
			}
			readLen := min(payloadLen, int64(4*maxTextBytes))
			buf := make([]byte, readLen)
			if err := readFull(src, payloadOff, buf); err != nil {
				return ErrMalformed
			}
			if s := cleanClassicalValue(string(buf)); s != "" {
				vals = append(vals, s)
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	if name != "" && len(vals) > 0 {
		raw.addFreeform(name, vals...)
	}
	return nil
}

// ---- Bounded ID3v2 classical frame extraction ----

// readID3v2Classical walks an already-size-checked ID3v2 tag (v2.2/v2.3/v2.4)
// and extracts classical frames with full multi-value NUL splitting and role
// pairs without allocating for cover art or unknown frames.
func readID3v2Classical(src io.ReaderAt, off, n int64) classicalRaw {
	var raw classicalRaw
	if n < 10 || n > MaxTagBytes {
		return raw
	}
	var hdr [10]byte
	if readFull(src, off, hdr[:]) != nil || string(hdr[:3]) != "ID3" {
		return raw
	}
	major := hdr[3]
	if major < 2 || major > 4 {
		return raw
	}
	flags := hdr[5]
	tagBodyLen := int64(hdr[6]&0x7F)<<21 | int64(hdr[7]&0x7F)<<14 | int64(hdr[8]&0x7F)<<7 | int64(hdr[9]&0x7F)
	if 10+tagBodyLen > n {
		tagBodyLen = n - 10
	}
	if tagBodyLen <= 0 {
		return raw
	}

	var reader io.ReaderAt = io.NewSectionReader(src, off+10, tagBodyLen)
	bodyLen := tagBodyLen
	if flags&0x80 != 0 && major <= 3 {
		// Tag-level unsynchronization (rare, ID3v2.2/2.3): decode bounded slice.
		buf := make([]byte, tagBodyLen)
		if readFull(src, off+10, buf) != nil {
			return raw
		}
		buf = undoID3Unsync(buf)
		reader = bytes.NewReader(buf)
		bodyLen = int64(len(buf))
	}

	pos := int64(0)
	// Skip extended header when present (bit 0x40 in v2.3 and v2.4).
	if flags&0x40 != 0 && major >= 3 && pos+4 <= bodyLen {
		var ext [4]byte
		if readFull(reader, pos, ext[:]) != nil {
			return raw
		}
		if major == 4 {
			extSize := int64(ext[0]&0x7F)<<21 | int64(ext[1]&0x7F)<<14 | int64(ext[2]&0x7F)<<7 | int64(ext[3]&0x7F)
			if extSize < 6 || pos+extSize > bodyLen {
				return raw
			}
			pos += extSize
		} else {
			extSize := int64(binary.BigEndian.Uint32(ext[:]))
			if extSize < 0 || pos+4+extSize > bodyLen {
				return raw
			}
			pos += 4 + extSize
		}
	}

	var frameHdr [10]byte
	for frames := 0; frames < maxBoxes; frames++ {
		var id string
		var frameSize int64
		var frameFlags uint16
		var hdrLen int64
		if major == 2 {
			hdrLen = 6
			if pos+hdrLen > bodyLen {
				break
			}
			if readFull(reader, pos, frameHdr[:6]) != nil {
				break
			}
			if frameHdr[0] == 0 {
				break
			}
			id = string(frameHdr[:3])
			frameSize = int64(frameHdr[3])<<16 | int64(frameHdr[4])<<8 | int64(frameHdr[5])
		} else {
			hdrLen = 10
			if pos+hdrLen > bodyLen {
				break
			}
			if readFull(reader, pos, frameHdr[:10]) != nil {
				break
			}
			if frameHdr[0] == 0 {
				break
			}
			id = string(frameHdr[:4])
			if major == 4 {
				frameSize = int64(frameHdr[4]&0x7F)<<21 | int64(frameHdr[5]&0x7F)<<14 | int64(frameHdr[6]&0x7F)<<7 | int64(frameHdr[7]&0x7F)
			} else {
				frameSize = int64(binary.BigEndian.Uint32(frameHdr[4:8]))
			}
			frameFlags = binary.BigEndian.Uint16(frameHdr[8:10])
		}
		payloadOff := pos + hdrLen
		if frameSize <= 0 || payloadOff+frameSize > bodyLen {
			break
		}
		pos = payloadOff + frameSize

		if !isID3ClassicalFrame(id) || frameSize > maxClassicalFrameBytes {
			continue
		}
		// Skip compressed or encrypted frames (v2.3 bits 0x80/0x40, v2.4 bits 0x08/0x04).
		if major == 3 && frameFlags&0x00C0 != 0 {
			continue
		}
		if major == 4 && frameFlags&0x000C != 0 {
			continue
		}
		payload := make([]byte, frameSize)
		if readFull(reader, payloadOff, payload) != nil {
			continue
		}
		if major == 4 {
			if frameFlags&0x0002 != 0 || flags&0x80 != 0 {
				payload = undoID3Unsync(payload)
			}
			if frameFlags&0x0001 != 0 {
				if len(payload) < 4 {
					continue
				}
				payload = payload[4:]
			}
		}
		applyID3ClassicalFrame(id, payload, &raw)
	}
	return raw
}

func isID3ClassicalFrame(id string) bool {
	switch id {
	case "TCOM", "TCM", "TSOC", "TIT1", "TT1", "GRP1", "MVNM", "MVIN",
		"TPE3", "TP3", "TMCL", "TIPL", "IPLS", "IPL", "TXXX", "TXX", "UFID":
		return true
	}
	return false
}

func applyID3ClassicalFrame(id string, payload []byte, raw *classicalRaw) {
	if id == "UFID" {
		nul := bytes.IndexByte(payload, 0)
		if nul <= 0 || nul+1 >= len(payload) {
			return
		}
		if string(payload[:nul]) == "http://musicbrainz.org" {
			raw.setMBRecordingID(string(payload[nul+1:]))
		}
		return
	}

	parts := decodeID3TextStrings(payload)
	if len(parts) == 0 {
		return
	}
	switch id {
	case "TCOM", "TCM":
		raw.addComposers(parts...)
	case "TSOC":
		raw.setComposerSort(parts[0])
	case "TIT1", "TT1", "GRP1":
		raw.setGrouping(parts[0])
	case "MVNM":
		raw.setMovementName(parts[0])
	case "MVIN":
		raw.setMovementNumber(parts[0])
	case "TPE3", "TP3":
		raw.addConductors(parts...)
	case "TMCL", "TIPL", "IPLS", "IPL":
		for i := 0; i+1 < len(parts); i += 2 {
			raw.addRolePair(parts[i], parts[i+1])
		}
	case "TXXX", "TXX":
		if len(parts) >= 2 {
			raw.addFreeform(parts[0], parts[1:]...)
		}
	}
}

func undoID3Unsync(b []byte) []byte {
	out := make([]byte, 0, len(b))
	for i := 0; i < len(b); i++ {
		out = append(out, b[i])
		if b[i] == 0xFF && i+1 < len(b) && b[i+1] == 0x00 {
			i++
		}
	}
	return out
}

// decodeID3TextStrings decodes an ID3v2 text-encoded payload (1 encoding byte
// followed by one or more NUL-separated strings) into clean UTF-8 strings.
func decodeID3TextStrings(payload []byte) []string {
	if len(payload) < 2 {
		return nil
	}
	enc := payload[0]
	data := payload[1:]
	var rawParts []string
	switch enc {
	case 0: // ISO-8859-1
		for _, chunk := range bytes.Split(data, []byte{0}) {
			if len(chunk) == 0 {
				continue
			}
			runes := make([]rune, len(chunk))
			for i, b := range chunk {
				runes[i] = rune(b)
			}
			rawParts = append(rawParts, cleanClassicalValue(string(runes)))
		}
	case 3: // UTF-8
		for _, chunk := range bytes.Split(data, []byte{0}) {
			if len(chunk) == 0 {
				continue
			}
			rawParts = append(rawParts, cleanClassicalValue(string(chunk)))
		}
	case 1, 2: // UTF-16 with BOM (1) or UTF-16BE without BOM (2)
		bigEndian := enc == 2
		start := 0
		for i := 0; i+1 < len(data); i += 2 {
			if data[i] == 0 && data[i+1] == 0 {
				if i > start {
					s, be := decodeUTF16Chunk(data[start:i], bigEndian)
					bigEndian = be
					rawParts = append(rawParts, s)
				}
				start = i + 2
			}
		}
		if start < len(data) {
			s, _ := decodeUTF16Chunk(data[start:], bigEndian)
			rawParts = append(rawParts, s)
		}
	default:
		return nil
	}
	out := make([]string, 0, len(rawParts))
	for _, p := range rawParts {
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func decodeUTF16Chunk(b []byte, defaultBE bool) (string, bool) {
	be := defaultBE
	if len(b) >= 2 {
		if b[0] == 0xFE && b[1] == 0xFF {
			be = true
			b = b[2:]
		} else if b[0] == 0xFF && b[1] == 0xFE {
			be = false
			b = b[2:]
		}
	}
	n := len(b) / 2
	if n == 0 {
		return "", be
	}
	u := make([]uint16, n)
	for i := range u {
		if be {
			u[i] = binary.BigEndian.Uint16(b[2*i:])
		} else {
			u[i] = binary.LittleEndian.Uint16(b[2*i:])
		}
	}
	return cleanClassicalValue(string(utf16.Decode(u))), be
}

// ---- Work catalog number extraction, canonical work_key and recording_key ----

// workCatalogPattern matches standard classical composition catalog identifiers
// (not record-label catalog numbers) with zero backtracking.
var workCatalogPattern = regexp.MustCompile(
	`(?i)\b(BuxWV|BWV|HWV|TWV|SWV|WWV|WoO|Hob\.|Op\.|KV|K\.|D\.|RV|Sz\.|Wq\.|S\.|L\.)\s*([IVXLCDM]+:\d+[a-z]?|\d+[a-z]?(?:\s*(?:No\.?|Nr\.?)\s*\d+)?)`,
)

// extractCatalogNo finds a normalized work catalog number (e.g. "Op. 67",
// "BWV 1007", "K. 550", "Hob. XVI:52") from explicit OPUS/CATALOG, workTitle,
// or title (when composer is set and workTitle is empty).
func extractCatalogNo(workTitle, title, composer, explicit string) string {
	candidates := []string{explicit, workTitle}
	if workTitle == "" && composer != "" {
		candidates = append(candidates, title)
	}
	for _, src := range candidates {
		if src == "" {
			continue
		}
		m := workCatalogPattern.FindStringSubmatch(src)
		if len(m) == 3 {
			prefix := canonicalCatalogPrefix(m[1])
			num := collapseSpaces(strings.TrimSpace(m[2]))
			return prefix + " " + num
		}
	}
	return ""
}

func canonicalCatalogPrefix(p string) string {
	switch strings.ToLower(p) {
	case "buxwv":
		return "BuxWV"
	case "bwv":
		return "BWV"
	case "hwv":
		return "HWV"
	case "twv":
		return "TWV"
	case "swv":
		return "SWV"
	case "wwv":
		return "WWV"
	case "woo":
		return "WoO"
	case "hob.":
		return "Hob."
	case "op.":
		return "Op."
	case "kv":
		return "KV"
	case "k.":
		return "K."
	case "d.":
		return "D."
	case "rv":
		return "RV"
	case "sz.":
		return "Sz."
	case "wq.":
		return "Wq."
	case "s.":
		return "S."
	case "l.":
		return "L."
	default:
		return p
	}
}

var (
	opPunctuationPattern = regexp.MustCompile(`\b(op|no|nr|k|d|s|l|hob|sz|wq)\.(\d|[ivxlcdm])`)
	discFolderPattern    = regexp.MustCompile(`(?i)^(?:cd|disc|disk)\s*0*\d+$`)
)

// normalizeClassicalKey folds accents, lowercases, normalizes catalog
// punctuation spacing ("Op.67" -> "op 67"), and collapses whitespace.
func normalizeClassicalKey(s string) string {
	s = norm.NFD.String(strings.ToLower(strings.TrimSpace(s)))
	var b strings.Builder
	b.Grow(len(s))
	lastSpace := true
	for _, r := range s {
		if unicode.Is(unicode.Mn, r) {
			continue
		}
		switch {
		case unicode.IsLetter(r) || unicode.IsDigit(r):
			b.WriteRune(r)
			lastSpace = false
		case r == '.' || r == ':':
			b.WriteRune(r)
			lastSpace = false
		default:
			if !lastSpace {
				b.WriteByte(' ')
				lastSpace = true
			}
		}
	}
	out := strings.TrimSpace(b.String())
	out = opPunctuationPattern.ReplaceAllString(out, "$1 $2")
	out = strings.ReplaceAll(out, ".", " ")
	return collapseSpaces(out)
}

func collapseSpaces(s string) string {
	return strings.Join(strings.Fields(s), " ")
}

// stripLeadingComposerPrefix removes a repeated "<composer>:" prefix inside
// WORK when present (for example "Beethoven: Symphony No. 5" when composer is
// "Ludwig van Beethoven").
func stripLeadingComposerPrefix(composer, workTitle string) string {
	composer = strings.TrimSpace(composer)
	workTitle = strings.TrimSpace(workTitle)
	if composer == "" || workTitle == "" {
		return workTitle
	}
	prefix, rest, ok := strings.Cut(workTitle, ":")
	if !ok {
		return workTitle
	}
	normPrefix := normalizeClassicalKey(prefix)
	normComp := normalizeClassicalKey(composer)
	if normPrefix == "" || normComp == "" {
		return workTitle
	}
	if normPrefix == normComp {
		return strings.TrimSpace(rest)
	}
	// Also strip a surname-only prefix ("Beethoven:" for "Ludwig van Beethoven"
	// or "Beethoven, Ludwig van").
	compWords := strings.Fields(normComp)
	if len(compWords) >= 2 && (normPrefix == compWords[len(compWords)-1] || normPrefix == compWords[0]) {
		return strings.TrimSpace(rest)
	}
	return workTitle
}

// computeWorkKey returns the deterministic cross-album identity for one
// composition: "mb:<uuid>" when MUSICBRAINZ_WORKID is present, otherwise
// "nm:<sha256[:16]>" over normalized (primary composer, work title). Returns ""
// when workTitle is empty.
func computeWorkKey(composer, workTitle, mbWorkID string) string {
	if strings.TrimSpace(workTitle) == "" {
		return ""
	}
	if id := parseCanonicalUUID(mbWorkID); id != "" {
		return "mb:" + id
	}
	stripped := stripLeadingComposerPrefix(composer, workTitle)
	compNorm := normalizeClassicalKey(composer)
	workNorm := normalizeClassicalKey(stripped)
	if workNorm == "" {
		workNorm = normalizeClassicalKey(workTitle)
	}
	if workNorm == "" {
		return ""
	}
	h := sha256.New()
	_, _ = io.WriteString(h, compNorm)
	_, _ = h.Write([]byte{0})
	_, _ = io.WriteString(h, workNorm)
	return "nm:" + hex.EncodeToString(h.Sum(nil)[:16])
}

// isDiscFolderName reports whether name is a standard multi-disc folder such
// as "CD1", "CD 2", "Disc 1", or "Disk 2".
func isDiscFolderName(name string) bool {
	return discFolderPattern.MatchString(strings.TrimSpace(name))
}

// albumScopeForRecording computes the album scope used inside recording_key.
// Multi-disc rips stored under CD1/ and CD2/ with discNo > 0 share their parent
// folder so all discs of an opera or symphony stay in one Recording.
func albumScopeForRecording(serial, relPath, albumArtist, album string, discNo int) string {
	folder := folderOf(relPath)
	if discNo > 0 && folder != "" && isDiscFolderName(path.Base(folder)) {
		folder = folderOf(folder)
	}
	h := sha256.New()
	for _, part := range []string{strings.ToLower(albumArtist), strings.ToLower(album), serial, folder} {
		_, _ = io.WriteString(h, part)
		_, _ = h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil)[:16])
}

// computeRecordingKey groups the movement files of one performance together.
// Returns "" when workKey is empty.
func computeRecordingKey(serial, relPath, albumArtist, album string, discNo int, workKey, conductor, ensemble, soloist string) string {
	if workKey == "" {
		return ""
	}
	scope := albumScopeForRecording(serial, relPath, albumArtist, album, discNo)
	h := sha256.New()
	for _, part := range []string{
		scope,
		workKey,
		strings.ToLower(strings.TrimSpace(conductor)),
		strings.ToLower(strings.TrimSpace(ensemble)),
		strings.ToLower(strings.TrimSpace(soloist)),
	} {
		_, _ = io.WriteString(h, part)
		_, _ = h.Write([]byte{0})
	}
	return hex.EncodeToString(h.Sum(nil)[:16])
}

// joinCredits renders a bounded display string for scalar columns on
// music_tracks ("Anne-Sophie Mutter; Yo-Yo Ma").
func joinStrings(vals []string) string {
	return strings.Join(vals, "; ")
}

func joinCreditNames(credits []ClassicalCredit) string {
	if len(credits) == 0 {
		return ""
	}
	names := make([]string, len(credits))
	for i, c := range credits {
		names[i] = c.Name
	}
	return strings.Join(names, "; ")
}

// trackCreditRow is one normalized row to insert into music_track_credits.
type trackCreditRow struct {
	role       string
	name       string
	sortName   string
	instrument string
	position   int64
}

// buildTrackCredits flattens Tags' classical credits into bounded, per-role
// ordered rows (at most maxCreditsPerTrack total).
func buildTrackCredits(t Tags) []trackCreditRow {
	var rows []trackCreditRow
	add := func(role, name, sortName, instrument string, pos int64) {
		if len(rows) >= maxCreditsPerTrack || strings.TrimSpace(name) == "" {
			return
		}
		rows = append(rows, trackCreditRow{
			role:       role,
			name:       name,
			sortName:   sortName,
			instrument: instrument,
			position:   pos,
		})
	}
	for i, name := range t.Composers {
		sortName := ""
		if i == 0 {
			sortName = t.ComposerSort
		}
		add("composer", name, sortName, "", int64(i))
	}
	for i, name := range t.Conductors {
		add("conductor", name, "", "", int64(i))
	}
	for i, name := range t.Ensembles {
		add("ensemble", name, "", "", int64(i))
	}
	for i, c := range t.Soloists {
		add("soloist", c.Name, "", c.Instrument, int64(i))
	}
	for i, c := range t.Performers {
		add("performer", c.Name, "", c.Instrument, int64(i))
	}
	return rows
}
