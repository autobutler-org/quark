package books

// cspell:ignore qdict Kaikki Wiktextract

import (
	"bytes"
	"compress/gzip"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"sort"
	"strings"
)

const (
	// qdictMagic identifies a version 1 .qdict dictionary pack file.
	qdictMagic = "QDICT\x01"
	// qdictHeaderSize is the fixed 64-byte header at the start of every .qdict.
	qdictHeaderSize = 64
	// qdictIndexStride is how many sorted keys share one coarse in-memory
	// directory entry. At 256, a 500k-entry pack keeps < 2,000 coarse keys in RAM.
	qdictIndexStride = 256
	// qdictBlockTableEntrySize is (offset uint64, compLen uint32, uncompressedLen uint32).
	qdictBlockTableEntrySize = 16

	// Safety bounds enforced on open and on every lookup read.
	maxQdictMetaBytes         = 64 << 10
	maxQdictIndexChunkBytes   = 256 << 10
	maxQdictDecompressedBytes = 256 << 10
	maxQdictCoarseDirBytes    = 8 << 20
	maxQdictBlockTableBytes   = 16 << 20
)

// Alias kinds stored in the .qdict alias index.
const (
	// BookLookupAliasFormOf links an inflected form ("running", "went") to its
	// base lemma ("run", "go").
	BookLookupAliasFormOf uint8 = 0
	// BookLookupAliasAltOf links an alternative spelling to its canonical lemma.
	BookLookupAliasAltOf uint8 = 1
	// BookLookupAliasDiacriticFold links a diacritic-folded key ("cafe") to
	// its accented headword ("café") for OCR/fallback matching.
	BookLookupAliasDiacriticFold uint8 = 2
)

var (
	// ErrInvalidQdict reports a malformed, truncated, or unsafe .qdict file.
	ErrInvalidQdict = errors.New("invalid dictionary pack format")
	// ErrUnsupportedLookupLicense reports a pack whose license is missing or
	// incompatible with Quark's external data license policy.
	ErrUnsupportedLookupLicense = errors.New("dictionary pack license is not permitted")
)

// allowedLookupLicenses lists open data licenses allowed for external
// downloadable dictionary packs (matching Quark's CC-BY-SA external boundary).
var allowedLookupLicenses = map[string]bool{
	"cc-by-sa 4.0": true,
	"cc-by-sa-4.0": true,
	"cc-by-sa 3.0": true,
	"cc-by-sa-3.0": true,
	"cc-by 4.0":    true,
	"cc-by-4.0":    true,
	"cc0 1.0":      true,
	"cc0-1.0":      true,
}

// ValidateBookLookupLicense verifies that license names an allowed open data
// license (CC-BY-SA 4.0/3.0, CC-BY 4.0, or CC0 1.0). GPL and proprietary
// licenses are rejected.
func ValidateBookLookupLicense(license string) error {
	normalized := strings.ToLower(strings.TrimSpace(license))
	if !allowedLookupLicenses[normalized] {
		return fmt.Errorf("%w: %q", ErrUnsupportedLookupLicense, license)
	}
	return nil
}

// BookLookupPackMeta is the metadata JSON embedded near the start of a .qdict
// file describing its language, provenance, and license attribution.
type BookLookupPackMeta struct {
	Lang        string `json:"lang"`
	Name        string `json:"name"`
	NativeName  string `json:"nativeName,omitempty"`
	Kind        string `json:"kind"`
	Version     string `json:"version"`
	BuildDate   string `json:"buildDate,omitempty"`
	Source      string `json:"source"`
	License     string `json:"license"`
	LicenseURL  string `json:"licenseUrl"`
	Attribution string `json:"attribution"`
	Entries     uint32 `json:"entries"`
	Forms       uint32 `json:"forms"`
}

// BookLookupAttribution names the dictionary source and license shown in the
// expanded lookup card.
type BookLookupAttribution struct {
	Source     string `json:"source"`
	License    string `json:"license"`
	LicenseURL string `json:"licenseUrl"`
}

// BookLookupSense is one concise definition sense inside a part-of-speech group.
type BookLookupSense struct {
	Gloss    string   `json:"gloss"`
	Example  string   `json:"example,omitempty"`
	Synonyms []string `json:"synonyms,omitempty"`
}

// BookLookupPOSEntry groups senses under a single part of speech (for example
// "verb" or "noun").
type BookLookupPOSEntry struct {
	POS    string            `json:"pos"`
	Senses []BookLookupSense `json:"senses"`
}

// BookLookupRecord is the structured dictionary record stored inside a .qdict
// compressed block for a single normalized headword.
type BookLookupRecord struct {
	Word    string               `json:"word"`
	IPA     string               `json:"ipa,omitempty"`
	Entries []BookLookupPOSEntry `json:"entries"`
}

// BookLookupMatch is the outcome of querying a [BookLookupPack].
type BookLookupMatch struct {
	Found       bool
	Query       string
	Word        string
	MatchedFrom string
	IPA         string
	Entries     []BookLookupPOSEntry
	Attribution BookLookupAttribution
}

type qdictHeader struct {
	Flags            uint16
	EntryCount       uint32
	FormCount        uint32
	BlockCount       uint32
	MetaOffset       uint32
	MetaLen          uint32
	EntryIndexOffset uint64
	EntryIndexLen    uint32
	AliasIndexOffset uint64
	AliasIndexLen    uint32
	BlockTableOffset uint64
	BlockTableLen    uint32
}

type qdictCoarseEntry struct {
	FirstKey  string
	RelOffset uint32
	ChunkLen  uint32
}

type qdictCoarseDir struct {
	PayloadOffset uint64
	PayloadLen    uint64
	Chunks        []qdictCoarseEntry
}

type qdictEntryLoc struct {
	BlockID       uint32
	OffsetInBlock uint32
	EntryLen      uint32
}

type qdictAliasTarget struct {
	Kind   uint8
	Target string
}

// BookLookupPack is an open, read-only .qdict file backed by an [io.ReaderAt].
// It keeps only the coarse stride directories (a few tens of KiB) in memory
// and serves lookups with two bounded random reads and one gzip block decode.
type BookLookupPack struct {
	r          io.ReaderAt
	size       int64
	header     qdictHeader
	meta       BookLookupPackMeta
	entryDir   qdictCoarseDir
	aliasDir   qdictCoarseDir
	closer     io.Closer
	sourceSize int64
}

// OpenBookLookupPack validates the header, section bounds, metadata, license,
// and coarse index directories of a .qdict pack without loading entry blocks
// into memory.
func OpenBookLookupPack(r io.ReaderAt, size int64) (*BookLookupPack, error) {
	if size < qdictHeaderSize {
		return nil, fmt.Errorf("%w: file too small (%d bytes)", ErrInvalidQdict, size)
	}
	var hdrBuf [qdictHeaderSize]byte
	if _, err := r.ReadAt(hdrBuf[:], 0); err != nil {
		return nil, fmt.Errorf("%w: read header: %v", ErrInvalidQdict, err)
	}
	hdr, err := parseQdictHeader(hdrBuf[:], size)
	if err != nil {
		return nil, err
	}

	metaBuf := make([]byte, hdr.MetaLen)
	if _, err := r.ReadAt(metaBuf, int64(hdr.MetaOffset)); err != nil {
		return nil, fmt.Errorf("%w: read metadata: %v", ErrInvalidQdict, err)
	}
	var meta BookLookupPackMeta
	if err := json.Unmarshal(metaBuf, &meta); err != nil {
		return nil, fmt.Errorf("%w: decode metadata: %v", ErrInvalidQdict, err)
	}
	if NormalizeLookupPackID(meta.Lang) == "" {
		return nil, fmt.Errorf("%w: invalid pack language %q", ErrInvalidQdict, meta.Lang)
	}
	if err := ValidateBookLookupLicense(meta.License); err != nil {
		return nil, err
	}

	entryDir, err := readQdictCoarseDir(r, hdr.EntryIndexOffset, hdr.EntryIndexLen)
	if err != nil {
		return nil, fmt.Errorf("%w: entry index: %v", ErrInvalidQdict, err)
	}
	aliasDir, err := readQdictCoarseDir(r, hdr.AliasIndexOffset, hdr.AliasIndexLen)
	if err != nil {
		return nil, fmt.Errorf("%w: alias index: %v", ErrInvalidQdict, err)
	}

	return &BookLookupPack{
		r:          r,
		size:       size,
		header:     hdr,
		meta:       meta,
		entryDir:   entryDir,
		aliasDir:   aliasDir,
		sourceSize: size,
	}, nil
}

// Meta returns the pack's embedded metadata.
func (p *BookLookupPack) Meta() BookLookupPackMeta { return p.meta }

// Close closes the underlying file when opened from disk.
func (p *BookLookupPack) Close() error {
	if p.closer != nil {
		return p.closer.Close()
	}
	return nil
}

// Lookup resolves rawWord against the pack using three steps:
//  1. Exact normalized headword match.
//  2. Form-of / alt-of inflection alias match (preferring the base lemma when
//     a form-of pointer exists so "running" resolves to "run" with
//     MatchedFrom = "running").
//  3. Lightweight fallback on miss: English possessive stripping,
//     hyphen-to-space, and diacritic-folded matching.
func (p *BookLookupPack) Lookup(rawWord string) (BookLookupMatch, error) {
	normalized, err := NormalizeLookupWord(rawWord)
	if err != nil {
		return BookLookupMatch{}, err
	}

	attr := BookLookupAttribution{
		Source:     p.meta.Source,
		License:    p.meta.License,
		LicenseURL: p.meta.LicenseURL,
	}

	// Step 1 & Step 2: check form_of/alt_of aliases and exact headword.
	if match, ok, err := p.resolveExactOrForm(normalized, normalized, attr); err != nil {
		return BookLookupMatch{}, err
	} else if ok {
		return match, nil
	}

	// Step 3a: English possessives ("captain's" -> "captain", "whalers'" -> "whalers" -> "whaler").
	for _, candidate := range StripLookupPossessive(normalized) {
		if match, ok, err := p.resolveExactOrForm(candidate, normalized, attr); err != nil {
			return BookLookupMatch{}, err
		} else if ok {
			if match.MatchedFrom == "" {
				match.MatchedFrom = normalized
			}
			return match, nil
		}
	}

	// Step 3b: hyphen-to-space ("well-known" -> "well known").
	if spaced := HyphenToSpaceLookup(normalized); spaced != "" {
		if match, ok, err := p.resolveExactOrForm(spaced, normalized, attr); err != nil {
			return BookLookupMatch{}, err
		} else if ok {
			if match.MatchedFrom == "" && spaced != normalized {
				match.MatchedFrom = normalized
			}
			return match, nil
		}
	}

	// Step 3c: diacritic-folded match ("cafe" -> "café").
	folded := FoldLookupDiacritics(normalized)
	if folded != "" {
		if match, ok, err := p.resolveDiacriticFold(folded, normalized, attr); err != nil {
			return BookLookupMatch{}, err
		} else if ok {
			return match, nil
		}
	}

	return BookLookupMatch{
		Found:       false,
		Query:       normalized,
		Attribution: attr,
	}, nil
}

func (p *BookLookupPack) resolveExactOrForm(key, originalQuery string, attr BookLookupAttribution) (BookLookupMatch, bool, error) {
	aliases, err := p.lookupAliases(key)
	if err != nil {
		return BookLookupMatch{}, false, err
	}
	// Prefer a form_of / alt_of lemma target when present (e.g., "running" -> "run",
	// "went" -> "go"), matching docs/design/book-lookup.md Decision 5.
	for _, alias := range aliases {
		if alias.Kind != BookLookupAliasFormOf && alias.Kind != BookLookupAliasAltOf {
			continue
		}
		if alias.Target == key {
			continue
		}
		rec, found, err := p.lookupExact(alias.Target)
		if err != nil {
			return BookLookupMatch{}, false, err
		}
		if found {
			return BookLookupMatch{
				Found:       true,
				Query:       originalQuery,
				Word:        rec.Word,
				MatchedFrom: originalQuery,
				IPA:         rec.IPA,
				Entries:     rec.Entries,
				Attribution: attr,
			}, true, nil
		}
	}

	rec, found, err := p.lookupExact(key)
	if err != nil {
		return BookLookupMatch{}, false, err
	}
	if !found {
		return BookLookupMatch{}, false, nil
	}
	matchedFrom := ""
	if key != originalQuery {
		matchedFrom = originalQuery
	}
	return BookLookupMatch{
		Found:       true,
		Query:       originalQuery,
		Word:        rec.Word,
		MatchedFrom: matchedFrom,
		IPA:         rec.IPA,
		Entries:     rec.Entries,
		Attribution: attr,
	}, true, nil
}

func (p *BookLookupPack) resolveDiacriticFold(folded, originalQuery string, attr BookLookupAttribution) (BookLookupMatch, bool, error) {
	// If the folded string itself is an exact headword or form_of (when
	// originalQuery had accents that weren't in the pack), check it first.
	if folded != originalQuery {
		if match, ok, err := p.resolveExactOrForm(folded, originalQuery, attr); err != nil {
			return BookLookupMatch{}, false, err
		} else if ok {
			return match, true, nil
		}
	}
	aliases, err := p.lookupAliases(folded)
	if err != nil {
		return BookLookupMatch{}, false, err
	}
	for _, alias := range aliases {
		if alias.Kind != BookLookupAliasDiacriticFold {
			continue
		}
		if match, ok, err := p.resolveExactOrForm(alias.Target, originalQuery, attr); err != nil {
			return BookLookupMatch{}, false, err
		} else if ok {
			if strings.EqualFold(match.Word, originalQuery) {
				match.MatchedFrom = ""
			} else if match.MatchedFrom == "" {
				match.MatchedFrom = originalQuery
			}
			return match, true, nil
		}
	}
	return BookLookupMatch{}, false, nil
}

func (p *BookLookupPack) lookupExact(key string) (BookLookupRecord, bool, error) {
	chunk, ok, err := p.readChunkForKey(p.entryDir, key)
	if err != nil || !ok {
		return BookLookupRecord{}, false, err
	}
	loc, found, err := findEntryInChunk(chunk, key)
	if err != nil || !found {
		return BookLookupRecord{}, false, err
	}
	rec, err := p.readRecord(loc)
	if err != nil {
		return BookLookupRecord{}, false, err
	}
	return rec, true, nil
}

func (p *BookLookupPack) lookupAliases(form string) ([]qdictAliasTarget, error) {
	chunk, ok, err := p.readChunkForKey(p.aliasDir, form)
	if err != nil || !ok {
		return nil, err
	}
	return findAliasesInChunk(chunk, form)
}

func (p *BookLookupPack) readChunkForKey(dir qdictCoarseDir, key string) ([]byte, bool, error) {
	if len(dir.Chunks) == 0 {
		return nil, false, nil
	}
	// Find the last chunk whose FirstKey <= key.
	idx := sort.Search(len(dir.Chunks), func(i int) bool {
		return dir.Chunks[i].FirstKey > key
	}) - 1
	if idx < 0 {
		return nil, false, nil
	}
	c := dir.Chunks[idx]
	if c.ChunkLen == 0 || c.ChunkLen > maxQdictIndexChunkBytes {
		return nil, false, fmt.Errorf("%w: chunk size %d out of bounds", ErrInvalidQdict, c.ChunkLen)
	}
	buf := make([]byte, c.ChunkLen)
	offset := dir.PayloadOffset + uint64(c.RelOffset)
	if _, err := p.r.ReadAt(buf, int64(offset)); err != nil {
		return nil, false, fmt.Errorf("%w: read index chunk: %v", ErrInvalidQdict, err)
	}
	return buf, true, nil
}

func (p *BookLookupPack) readRecord(loc qdictEntryLoc) (BookLookupRecord, error) {
	if loc.BlockID >= p.header.BlockCount {
		return BookLookupRecord{}, fmt.Errorf("%w: block id %d out of range", ErrInvalidQdict, loc.BlockID)
	}
	var tbl [qdictBlockTableEntrySize]byte
	tblOff := p.header.BlockTableOffset + uint64(loc.BlockID)*qdictBlockTableEntrySize
	if _, err := p.r.ReadAt(tbl[:], int64(tblOff)); err != nil {
		return BookLookupRecord{}, fmt.Errorf("%w: read block table: %v", ErrInvalidQdict, err)
	}
	blockOffset := binary.LittleEndian.Uint64(tbl[0:8])
	compLen := binary.LittleEndian.Uint32(tbl[8:12])
	uncompressedLen := binary.LittleEndian.Uint32(tbl[12:16])

	if compLen == 0 || compLen > maxQdictDecompressedBytes || uncompressedLen > maxQdictDecompressedBytes {
		return BookLookupRecord{}, fmt.Errorf("%w: block size bounds exceeded", ErrInvalidQdict)
	}
	if blockOffset > uint64(p.size) || uint64(compLen) > uint64(p.size)-blockOffset {
		return BookLookupRecord{}, fmt.Errorf("%w: block offset out of bounds", ErrInvalidQdict)
	}

	compBuf := make([]byte, compLen)
	if _, err := p.r.ReadAt(compBuf, int64(blockOffset)); err != nil {
		return BookLookupRecord{}, fmt.Errorf("%w: read compressed block: %v", ErrInvalidQdict, err)
	}
	gz, err := gzip.NewReader(bytes.NewReader(compBuf))
	if err != nil {
		return BookLookupRecord{}, fmt.Errorf("%w: open gzip block: %v", ErrInvalidQdict, err)
	}
	defer gz.Close()

	// Cap decompression strictly so a zip-bomb block cannot exhaust RAM.
	uncompressedBuf, err := io.ReadAll(io.LimitReader(gz, maxQdictDecompressedBytes+1))
	if err != nil {
		return BookLookupRecord{}, fmt.Errorf("%w: decompress block: %v", ErrInvalidQdict, err)
	}
	if len(uncompressedBuf) > maxQdictDecompressedBytes {
		return BookLookupRecord{}, fmt.Errorf("%w: decompressed block exceeds limit", ErrInvalidQdict)
	}
	end := uint64(loc.OffsetInBlock) + uint64(loc.EntryLen)
	if end > uint64(len(uncompressedBuf)) {
		return BookLookupRecord{}, fmt.Errorf("%w: entry slice out of block bounds", ErrInvalidQdict)
	}
	var rec BookLookupRecord
	if err := json.Unmarshal(uncompressedBuf[loc.OffsetInBlock:end], &rec); err != nil {
		return BookLookupRecord{}, fmt.Errorf("%w: decode entry JSON: %v", ErrInvalidQdict, err)
	}
	return rec, nil
}

func parseQdictHeader(buf []byte, fileSize int64) (qdictHeader, error) {
	if len(buf) != qdictHeaderSize || string(buf[0:6]) != qdictMagic {
		return qdictHeader{}, fmt.Errorf("%w: bad magic", ErrInvalidQdict)
	}
	hdr := qdictHeader{
		Flags:            binary.LittleEndian.Uint16(buf[6:8]),
		EntryCount:       binary.LittleEndian.Uint32(buf[8:12]),
		FormCount:        binary.LittleEndian.Uint32(buf[12:16]),
		BlockCount:       binary.LittleEndian.Uint32(buf[16:20]),
		MetaOffset:       binary.LittleEndian.Uint32(buf[20:24]),
		MetaLen:          binary.LittleEndian.Uint32(buf[24:28]),
		EntryIndexOffset: binary.LittleEndian.Uint64(buf[28:36]),
		EntryIndexLen:    binary.LittleEndian.Uint32(buf[36:40]),
		AliasIndexOffset: binary.LittleEndian.Uint64(buf[40:48]),
		AliasIndexLen:    binary.LittleEndian.Uint32(buf[48:52]),
		BlockTableOffset: binary.LittleEndian.Uint64(buf[52:60]),
		BlockTableLen:    binary.LittleEndian.Uint32(buf[60:64]),
	}
	if hdr.Flags != 0 {
		return qdictHeader{}, fmt.Errorf("%w: unsupported flags %d", ErrInvalidQdict, hdr.Flags)
	}
	uSize := uint64(fileSize)
	if hdr.MetaLen == 0 || hdr.MetaLen > maxQdictMetaBytes || uint64(hdr.MetaOffset) < qdictHeaderSize || uint64(hdr.MetaOffset)+uint64(hdr.MetaLen) > uSize {
		return qdictHeader{}, fmt.Errorf("%w: invalid metadata bounds", ErrInvalidQdict)
	}
	if !sectionInBounds(hdr.EntryIndexOffset, hdr.EntryIndexLen, uSize) {
		return qdictHeader{}, fmt.Errorf("%w: invalid entry index bounds", ErrInvalidQdict)
	}
	if !sectionInBounds(hdr.AliasIndexOffset, hdr.AliasIndexLen, uSize) {
		return qdictHeader{}, fmt.Errorf("%w: invalid alias index bounds", ErrInvalidQdict)
	}
	expectedBlockTable := uint64(hdr.BlockCount) * qdictBlockTableEntrySize
	if expectedBlockTable > maxQdictBlockTableBytes || uint64(hdr.BlockTableLen) != expectedBlockTable || !sectionInBounds(hdr.BlockTableOffset, hdr.BlockTableLen, uSize) {
		return qdictHeader{}, fmt.Errorf("%w: invalid block table bounds", ErrInvalidQdict)
	}
	return hdr, nil
}

func sectionInBounds(offset uint64, length uint32, fileSize uint64) bool {
	if offset < qdictHeaderSize || offset > fileSize {
		return false
	}
	return uint64(length) <= fileSize-offset
}

func readQdictCoarseDir(r io.ReaderAt, sectionOffset uint64, sectionLen uint32) (qdictCoarseDir, error) {
	if sectionLen < 8 {
		return qdictCoarseDir{}, errors.New("section too short")
	}
	var prefix [8]byte
	if _, err := r.ReadAt(prefix[:], int64(sectionOffset)); err != nil {
		return qdictCoarseDir{}, err
	}
	chunkCount := binary.LittleEndian.Uint32(prefix[0:4])
	dirByteLen := binary.LittleEndian.Uint32(prefix[4:8])
	if dirByteLen > maxQdictCoarseDirBytes || uint64(8)+uint64(dirByteLen) > uint64(sectionLen) {
		return qdictCoarseDir{}, errors.New("coarse directory out of bounds")
	}

	payloadOffset := sectionOffset + 8 + uint64(dirByteLen)
	payloadLen := uint64(sectionLen) - 8 - uint64(dirByteLen)
	if chunkCount == 0 {
		return qdictCoarseDir{PayloadOffset: payloadOffset, PayloadLen: payloadLen}, nil
	}

	dirBuf := make([]byte, dirByteLen)
	if _, err := r.ReadAt(dirBuf, int64(sectionOffset+8)); err != nil {
		return qdictCoarseDir{}, err
	}

	chunks := make([]qdictCoarseEntry, 0, chunkCount)
	pos := 0
	for range chunkCount {
		if pos+10 > len(dirBuf) {
			return qdictCoarseDir{}, errors.New("truncated coarse directory")
		}
		relOffset := binary.LittleEndian.Uint32(dirBuf[pos : pos+4])
		chunkLen := binary.LittleEndian.Uint32(dirBuf[pos+4 : pos+8])
		keyLen := int(binary.LittleEndian.Uint16(dirBuf[pos+8 : pos+10]))
		pos += 10
		if pos+keyLen > len(dirBuf) {
			return qdictCoarseDir{}, errors.New("truncated coarse key")
		}
		if chunkLen == 0 || chunkLen > maxQdictIndexChunkBytes || uint64(relOffset)+uint64(chunkLen) > payloadLen {
			return qdictCoarseDir{}, errors.New("chunk range out of payload bounds")
		}
		key := string(dirBuf[pos : pos+keyLen])
		pos += keyLen
		if len(chunks) > 0 && key < chunks[len(chunks)-1].FirstKey {
			return qdictCoarseDir{}, errors.New("coarse directory not sorted")
		}
		chunks = append(chunks, qdictCoarseEntry{
			FirstKey:  key,
			RelOffset: relOffset,
			ChunkLen:  chunkLen,
		})
	}
	return qdictCoarseDir{
		PayloadOffset: payloadOffset,
		PayloadLen:    payloadLen,
		Chunks:        chunks,
	}, nil
}

func findEntryInChunk(chunk []byte, target string) (qdictEntryLoc, bool, error) {
	pos := 0
	for pos < len(chunk) {
		if pos+2 > len(chunk) {
			return qdictEntryLoc{}, false, fmt.Errorf("%w: truncated entry key length", ErrInvalidQdict)
		}
		keyLen := int(binary.LittleEndian.Uint16(chunk[pos : pos+2]))
		pos += 2
		if pos+keyLen+12 > len(chunk) {
			return qdictEntryLoc{}, false, fmt.Errorf("%w: truncated entry record", ErrInvalidQdict)
		}
		key := string(chunk[pos : pos+keyLen])
		pos += keyLen
		blockID := binary.LittleEndian.Uint32(chunk[pos : pos+4])
		offsetInBlock := binary.LittleEndian.Uint32(chunk[pos+4 : pos+8])
		entryLen := binary.LittleEndian.Uint32(chunk[pos+8 : pos+12])
		pos += 12

		if key == target {
			return qdictEntryLoc{
				BlockID:       blockID,
				OffsetInBlock: offsetInBlock,
				EntryLen:      entryLen,
			}, true, nil
		}
		if key > target {
			return qdictEntryLoc{}, false, nil
		}
	}
	return qdictEntryLoc{}, false, nil
}

func findAliasesInChunk(chunk []byte, target string) ([]qdictAliasTarget, error) {
	pos := 0
	for pos < len(chunk) {
		if pos+2 > len(chunk) {
			return nil, fmt.Errorf("%w: truncated alias key length", ErrInvalidQdict)
		}
		keyLen := int(binary.LittleEndian.Uint16(chunk[pos : pos+2]))
		pos += 2
		if pos+keyLen+2 > len(chunk) {
			return nil, fmt.Errorf("%w: truncated alias record", ErrInvalidQdict)
		}
		key := string(chunk[pos : pos+keyLen])
		pos += keyLen
		targetCount := int(binary.LittleEndian.Uint16(chunk[pos : pos+2]))
		pos += 2

		var matched []qdictAliasTarget
		if key == target {
			matched = make([]qdictAliasTarget, 0, targetCount)
		}
		for range targetCount {
			if pos+3 > len(chunk) {
				return nil, fmt.Errorf("%w: truncated alias target header", ErrInvalidQdict)
			}
			kind := chunk[pos]
			tLen := int(binary.LittleEndian.Uint16(chunk[pos+1 : pos+3]))
			pos += 3
			if pos+tLen > len(chunk) {
				return nil, fmt.Errorf("%w: truncated alias target", ErrInvalidQdict)
			}
			if key == target {
				matched = append(matched, qdictAliasTarget{
					Kind:   kind,
					Target: string(chunk[pos : pos+tLen]),
				})
			}
			pos += tLen
		}
		if key == target {
			return matched, nil
		}
		if key > target {
			return nil, nil
		}
	}
	return nil, nil
}

func encodeQdictHeader(hdr qdictHeader) [qdictHeaderSize]byte {
	var buf [qdictHeaderSize]byte
	copy(buf[0:6], qdictMagic)
	binary.LittleEndian.PutUint16(buf[6:8], hdr.Flags)
	binary.LittleEndian.PutUint32(buf[8:12], hdr.EntryCount)
	binary.LittleEndian.PutUint32(buf[12:16], hdr.FormCount)
	binary.LittleEndian.PutUint32(buf[16:20], hdr.BlockCount)
	binary.LittleEndian.PutUint32(buf[20:24], hdr.MetaOffset)
	binary.LittleEndian.PutUint32(buf[24:28], hdr.MetaLen)
	binary.LittleEndian.PutUint64(buf[28:36], hdr.EntryIndexOffset)
	binary.LittleEndian.PutUint32(buf[36:40], hdr.EntryIndexLen)
	binary.LittleEndian.PutUint64(buf[40:48], hdr.AliasIndexOffset)
	binary.LittleEndian.PutUint32(buf[48:52], hdr.AliasIndexLen)
	binary.LittleEndian.PutUint64(buf[52:60], hdr.BlockTableOffset)
	binary.LittleEndian.PutUint32(buf[60:64], hdr.BlockTableLen)
	return buf
}
