package books

// cspell:ignore qdict Kaikki Wiktextract

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"container/heap"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const (
	defaultLookupBuildRunBytes     = 8 << 20
	defaultLookupBuildBlockTarget  = 24 << 10
	defaultLookupBuildMaxLineBytes = 4 << 20
	defaultLookupBuildMaxSenses    = 10
	defaultLookupBuildMaxSynonyms  = 5
	maxLookupExampleBytes          = 240
	maxLookupGlossBytes            = 400
	lookupMergeStreamBufBytes      = 32 << 10
	maxLookupAliasesPerForm        = 8
	lookupSpillEntryKeyMaxBytes    = 256
	lookupSpillRecordMaxBytes      = 128 << 10
)

// BookLookupBuildOptions configures [BuildBookLookupPackFromKaikki].
type BookLookupBuildOptions struct {
	// Meta supplies the pack's language, version, source, and license.
	// Meta.License is checked against [ValidateBookLookupLicense] before any
	// input is read.
	Meta BookLookupPackMeta
	// LangCode filters Kaikki JSONL lines by their "lang_code" field when
	// non-empty (defaults to NormalizeLookupLang(Meta.Lang)).
	LangCode string
	// MaxRunBytes bounds the in-memory sort buffer before spilling a sorted
	// run to temporary disk storage. Defaults to 8 MiB.
	MaxRunBytes int
	// BlockTargetBytes is the uncompressed size target for each gzip entry
	// block. Defaults to 24 KiB.
	BlockTargetBytes int
	// MaxLineBytes bounds a single JSONL line read from the dump. Defaults to
	// 4 MiB; longer lines are rejected so a corrupt dump cannot exhaust RAM.
	MaxLineBytes int
	// MaxSensesPerPOS caps senses retained per part of speech. Defaults to 10.
	MaxSensesPerPOS int
	// MaxSynonymsPerSense caps synonyms retained per sense. Defaults to 5.
	MaxSynonymsPerSense int
	// TempDir overrides where external-sort spill files are created.
	TempDir string
}

// BookLookupBuildStats summarizes a completed .qdict build.
type BookLookupBuildStats struct {
	Entries   uint32
	Forms     uint32
	Blocks    uint32
	Bytes     int64
	SHA256    string
	SpillRuns int
}

type kaikkiWordLine struct {
	Word     string `json:"word"`
	LangCode string `json:"lang_code"`
	POS      string `json:"pos"`
	Sounds   []struct {
		IPA string `json:"ipa"`
	} `json:"sounds"`
	Senses []struct {
		Glosses    []string `json:"glosses"`
		RawGlosses []string `json:"raw_glosses"`
		Tags       []string `json:"tags"`
		Examples   []struct {
			Text string `json:"text"`
		} `json:"examples"`
		Synonyms []struct {
			Word string `json:"word"`
		} `json:"synonyms"`
		FormOf []struct {
			Word string `json:"word"`
		} `json:"form_of"`
		AltOf []struct {
			Word string `json:"word"`
		} `json:"alt_of"`
	} `json:"senses"`
}

type spillEntry struct {
	Key   string             `json:"k"`
	Word  string             `json:"w"`
	IPA   string             `json:"i,omitempty"`
	Entry BookLookupPOSEntry `json:"e"`
}

type spillAlias struct {
	Form   string `json:"f"`
	Kind   uint8  `json:"k"`
	Target string `json:"t"`
}

// BuildBookLookupPackFromKaikki streams a Kaikki / Wiktextract JSONL (plain or
// gzip-compressed) dump into a single-file .qdict pack at outPath using a
// bounded-memory external merge sort. No whole dump is ever buffered in memory.
func BuildBookLookupPackFromKaikki(
	ctx context.Context,
	src io.Reader,
	outPath string,
	opts BookLookupBuildOptions,
) (BookLookupBuildStats, error) {
	meta := opts.Meta
	packLang := NormalizeLookupPackID(meta.Lang)
	if packLang == "" {
		return BookLookupBuildStats{}, fmt.Errorf("%w: invalid pack language %q", ErrInvalidQdict, meta.Lang)
	}
	meta.Lang = packLang
	if meta.Kind == "" {
		meta.Kind = "monolingual"
	}
	if err := ValidateBookLookupLicense(meta.License); err != nil {
		return BookLookupBuildStats{}, err
	}

	langFilter := NormalizeLookupLang(opts.LangCode)
	if langFilter == "" && !strings.Contains(packLang, "-") {
		langFilter = packLang
	}
	maxRunBytes := opts.MaxRunBytes
	if maxRunBytes <= 0 {
		maxRunBytes = defaultLookupBuildRunBytes
	}
	blockTarget := opts.BlockTargetBytes
	if blockTarget <= 0 || blockTarget > maxQdictDecompressedBytes {
		blockTarget = defaultLookupBuildBlockTarget
	}
	maxLineBytes := opts.MaxLineBytes
	if maxLineBytes <= 0 {
		maxLineBytes = defaultLookupBuildMaxLineBytes
	}
	maxSenses := opts.MaxSensesPerPOS
	if maxSenses <= 0 {
		maxSenses = defaultLookupBuildMaxSenses
	}
	maxSynonyms := opts.MaxSynonymsPerSense
	if maxSynonyms <= 0 {
		maxSynonyms = defaultLookupBuildMaxSynonyms
	}

	if err := os.MkdirAll(filepath.Dir(outPath), 0o755); err != nil {
		return BookLookupBuildStats{}, fmt.Errorf("create output directory: %w", err)
	}
	workDir, err := os.MkdirTemp(opts.TempDir, "qdict-build-*")
	if err != nil {
		return BookLookupBuildStats{}, fmt.Errorf("create build temp dir: %w", err)
	}
	defer os.RemoveAll(workDir)

	stream, closer, err := openMaybeGzipReader(src)
	if err != nil {
		return BookLookupBuildStats{}, fmt.Errorf("open dictionary stream: %w", err)
	}
	if closer != nil {
		defer closer.Close()
	}

	entryRuns, aliasRuns, err := spillKaikkiStream(
		ctx, stream, workDir, langFilter, maxRunBytes, maxLineBytes, maxSenses, maxSynonyms,
	)
	if err != nil {
		return BookLookupBuildStats{}, err
	}

	blocksPath := filepath.Join(workDir, "blocks.bin")
	entryIdxPath := filepath.Join(workDir, "entries.idx")
	aliasIdxPath := filepath.Join(workDir, "aliases.idx")

	entryCount, blockTable, err := mergeEntryRunsToBlocks(ctx, entryRuns, blocksPath, entryIdxPath, blockTarget)
	if err != nil {
		return BookLookupBuildStats{}, err
	}
	if entryCount == 0 {
		return BookLookupBuildStats{}, fmt.Errorf("%w: no usable dictionary entries found", ErrInvalidQdict)
	}

	formCount, err := mergeAliasRunsToIndex(ctx, aliasRuns, aliasIdxPath)
	if err != nil {
		return BookLookupBuildStats{}, err
	}

	meta.Entries = entryCount
	meta.Forms = formCount
	if meta.Attribution == "" {
		meta.Attribution = fmt.Sprintf("%s · %s", meta.Source, meta.License)
	}

	writtenBytes, digest, err := assembleQdictFile(outPath, meta, entryIdxPath, aliasIdxPath, blocksPath, blockTable)
	if err != nil {
		return BookLookupBuildStats{}, err
	}
	return BookLookupBuildStats{
		Entries:   entryCount,
		Forms:     formCount,
		Blocks:    uint32(len(blockTable)),
		Bytes:     writtenBytes,
		SHA256:    digest,
		SpillRuns: len(entryRuns) + len(aliasRuns),
	}, nil
}

func openMaybeGzipReader(src io.Reader) (*bufio.Reader, io.Closer, error) {
	br := bufio.NewReaderSize(src, lookupMergeStreamBufBytes)
	peek, err := br.Peek(2)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, nil, err
	}
	if len(peek) == 2 && peek[0] == 0x1f && peek[1] == 0x8b {
		gz, err := gzip.NewReader(br)
		if err != nil {
			return nil, nil, err
		}
		return bufio.NewReaderSize(gz, lookupMergeStreamBufBytes), gz, nil
	}
	return br, nil, nil
}

func spillKaikkiStream(
	ctx context.Context,
	br *bufio.Reader,
	workDir string,
	langFilter string,
	maxRunBytes int,
	maxLineBytes int,
	maxSenses int,
	maxSynonyms int,
) ([]string, []string, error) {
	var entryBuf []spillEntry
	var entryBufBytes int
	var entryRunPaths []string

	var aliasBuf []spillAlias
	var aliasBufBytes int
	var aliasRunPaths []string

	flushEntries := func() error {
		if len(entryBuf) == 0 {
			return nil
		}
		sort.Slice(entryBuf, func(i, j int) bool {
			if entryBuf[i].Key != entryBuf[j].Key {
				return entryBuf[i].Key < entryBuf[j].Key
			}
			return entryBuf[i].Entry.POS < entryBuf[j].Entry.POS
		})
		path, err := writeSpillFile(workDir, "entry-run-", len(entryRunPaths), entryBuf)
		if err != nil {
			return err
		}
		entryRunPaths = append(entryRunPaths, path)
		entryBuf = entryBuf[:0]
		entryBufBytes = 0
		return nil
	}

	flushAliases := func() error {
		if len(aliasBuf) == 0 {
			return nil
		}
		sort.Slice(aliasBuf, func(i, j int) bool {
			if aliasBuf[i].Form != aliasBuf[j].Form {
				return aliasBuf[i].Form < aliasBuf[j].Form
			}
			if aliasBuf[i].Kind != aliasBuf[j].Kind {
				return aliasBuf[i].Kind < aliasBuf[j].Kind
			}
			return aliasBuf[i].Target < aliasBuf[j].Target
		})
		path, err := writeSpillFile(workDir, "alias-run-", len(aliasRunPaths), aliasBuf)
		if err != nil {
			return err
		}
		aliasRunPaths = append(aliasRunPaths, path)
		aliasBuf = aliasBuf[:0]
		aliasBufBytes = 0
		return nil
	}

	for {
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		line, eof, err := readBoundedLine(br, maxLineBytes)
		if err != nil {
			return nil, nil, err
		}
		trimmed := bytes.TrimSpace(line)
		if len(trimmed) > 0 {
			var rec kaikkiWordLine
			if err := json.Unmarshal(trimmed, &rec); err != nil {
				return nil, nil, fmt.Errorf("%w: parse Kaikki JSONL line: %v", ErrInvalidQdict, err)
			}
			if langFilter != "" && rec.LangCode != "" && NormalizeLookupLang(rec.LangCode) != langFilter {
				if eof {
					break
				}
				continue
			}
			entries, aliases := extractKaikkiRecord(rec, maxSenses, maxSynonyms)
			for _, e := range entries {
				entryBuf = append(entryBuf, e)
				entryBufBytes += estimateSpillEntryBytes(e)
				if entryBufBytes >= maxRunBytes {
					if err := flushEntries(); err != nil {
						return nil, nil, err
					}
				}
			}
			for _, a := range aliases {
				aliasBuf = append(aliasBuf, a)
				aliasBufBytes += len(a.Form) + len(a.Target) + 16
				if aliasBufBytes >= maxRunBytes {
					if err := flushAliases(); err != nil {
						return nil, nil, err
					}
				}
			}
		}
		if eof {
			break
		}
	}

	if err := flushEntries(); err != nil {
		return nil, nil, err
	}
	if err := flushAliases(); err != nil {
		return nil, nil, err
	}
	return entryRunPaths, aliasRunPaths, nil
}

func readBoundedLine(br *bufio.Reader, maxBytes int) ([]byte, bool, error) {
	var out []byte
	for {
		frag, err := br.ReadSlice('\n')
		if len(out)+len(frag) > maxBytes {
			return nil, false, fmt.Errorf("%w: input line exceeds %d byte limit", ErrInvalidQdict, maxBytes)
		}
		out = append(out, frag...)
		if err == nil {
			return out, false, nil
		}
		if errors.Is(err, io.EOF) {
			return out, true, nil
		}
		if !errors.Is(err, bufio.ErrBufferFull) {
			return nil, false, err
		}
	}
}

func extractKaikkiRecord(rec kaikkiWordLine, maxSenses, maxSynonyms int) ([]spillEntry, []spillAlias) {
	normKey, err := NormalizeLookupWord(rec.Word)
	if err != nil {
		return nil, nil
	}
	word := strings.TrimSpace(rec.Word)
	pos := strings.ToLower(strings.TrimSpace(rec.POS))
	if pos == "" {
		pos = "word"
	}

	ipa := ""
	for _, s := range rec.Sounds {
		if candidate := strings.TrimSpace(s.IPA); candidate != "" {
			ipa = candidate
			break
		}
	}

	var senses []BookLookupSense
	var aliases []spillAlias
	addAlias := func(form string, kind uint8, target string) {
		if form == "" || target == "" || form == target {
			return
		}
		aliases = append(aliases, spillAlias{Form: form, Kind: kind, Target: target})
	}

	for _, rawSense := range rec.Senses {
		isFormOf := hasKaikkiTag(rawSense.Tags, "form-of") || len(rawSense.FormOf) > 0
		isAltOf := hasKaikkiTag(rawSense.Tags, "alt-of") || len(rawSense.AltOf) > 0
		for _, f := range rawSense.FormOf {
			if target, err := NormalizeLookupWord(f.Word); err == nil {
				addAlias(normKey, BookLookupAliasFormOf, target)
			}
		}
		for _, a := range rawSense.AltOf {
			if target, err := NormalizeLookupWord(a.Word); err == nil {
				addAlias(normKey, BookLookupAliasAltOf, target)
			}
		}
		if isFormOf || isAltOf {
			continue
		}
		if len(senses) >= maxSenses {
			continue
		}
		gloss := firstNonEmptyString(rawSense.Glosses)
		if gloss == "" {
			gloss = firstNonEmptyString(rawSense.RawGlosses)
		}
		gloss = truncateUTF8(strings.TrimSpace(gloss), maxLookupGlossBytes)
		if gloss == "" {
			continue
		}
		example := ""
		for _, ex := range rawSense.Examples {
			if t := strings.TrimSpace(ex.Text); t != "" {
				example = truncateUTF8(t, maxLookupExampleBytes)
				break
			}
		}
		var synonyms []string
		seenSyn := map[string]bool{}
		for _, syn := range rawSense.Synonyms {
			t := strings.TrimSpace(syn.Word)
			if t == "" || seenSyn[strings.ToLower(t)] {
				continue
			}
			seenSyn[strings.ToLower(t)] = true
			synonyms = append(synonyms, t)
			if len(synonyms) >= maxSynonyms {
				break
			}
		}
		senses = append(senses, BookLookupSense{
			Gloss:    gloss,
			Example:  example,
			Synonyms: synonyms,
		})
	}

	// Add a diacritic-folded alias whenever the normalized key carries accents,
	// so OCR/unaccented lookups resolve in O(log N) without linear scanning.
	if folded := FoldLookupDiacritics(normKey); folded != "" && folded != normKey {
		addAlias(folded, BookLookupAliasDiacriticFold, normKey)
	}

	var entries []spillEntry
	if len(senses) > 0 {
		entries = append(entries, spillEntry{
			Key:  normKey,
			Word: word,
			IPA:  ipa,
			Entry: BookLookupPOSEntry{
				POS:    pos,
				Senses: senses,
			},
		})
	}
	return entries, aliases
}

func hasKaikkiTag(tags []string, want string) bool {
	for _, t := range tags {
		if strings.EqualFold(t, want) {
			return true
		}
	}
	return false
}

func firstNonEmptyString(values []string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func truncateUTF8(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	cut := maxBytes
	for cut > 0 && (s[cut]&0xC0) == 0x80 {
		cut--
	}
	return strings.TrimSpace(s[:cut])
}

func estimateSpillEntryBytes(e spillEntry) int {
	n := len(e.Key) + len(e.Word) + len(e.IPA) + len(e.Entry.POS) + 64
	for _, s := range e.Entry.Senses {
		n += len(s.Gloss) + len(s.Example) + 24
		for _, syn := range s.Synonyms {
			n += len(syn) + 8
		}
	}
	return n
}

func writeSpillFile[T any](workDir, prefix string, seq int, items []T) (string, error) {
	path := filepath.Join(workDir, fmt.Sprintf("%s%05d.jsonl", prefix, seq))
	f, err := os.Create(path)
	if err != nil {
		return "", err
	}
	bw := bufio.NewWriterSize(f, lookupMergeStreamBufBytes)
	enc := json.NewEncoder(bw)
	for i := range items {
		if err := enc.Encode(&items[i]); err != nil {
			_ = f.Close()
			return "", err
		}
	}
	if err := bw.Flush(); err != nil {
		_ = f.Close()
		return "", err
	}
	if err := f.Close(); err != nil {
		return "", err
	}
	return path, nil
}

// --- K-way merge helpers ---

type spillStream[T any] struct {
	file *os.File
	br   *bufio.Reader
	cur  T
	ok   bool
}

func openSpillStream[T any](path string) (*spillStream[T], error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	s := &spillStream[T]{
		file: f,
		br:   bufio.NewReaderSize(f, lookupMergeStreamBufBytes),
	}
	if err := s.advance(); err != nil {
		_ = f.Close()
		return nil, err
	}
	return s, nil
}

func (s *spillStream[T]) advance() error {
	line, eof, err := readBoundedLine(s.br, lookupSpillRecordMaxBytes)
	if err != nil {
		return err
	}
	trimmed := bytes.TrimSpace(line)
	if len(trimmed) == 0 {
		if eof {
			s.ok = false
			return nil
		}
		return s.advance()
	}
	var item T
	if err := json.Unmarshal(trimmed, &item); err != nil {
		return err
	}
	s.cur = item
	s.ok = true
	return nil
}

func (s *spillStream[T]) close() {
	if s.file != nil {
		_ = s.file.Close()
	}
}

type entryMergeHeap []*spillStream[spillEntry]

func (h entryMergeHeap) Len() int           { return len(h) }
func (h entryMergeHeap) Less(i, j int) bool { return h[i].cur.Key < h[j].cur.Key }
func (h entryMergeHeap) Swap(i, j int)      { h[i], h[j] = h[j], h[i] }
func (h *entryMergeHeap) Push(x any)        { *h = append(*h, x.(*spillStream[spillEntry])) }
func (h *entryMergeHeap) Pop() any {
	old := *h
	n := len(old)
	item := old[n-1]
	*h = old[:n-1]
	return item
}

type aliasMergeHeap []*spillStream[spillAlias]

func (h aliasMergeHeap) Len() int { return len(h) }
func (h aliasMergeHeap) Less(i, j int) bool {
	a, b := h[i].cur, h[j].cur
	if a.Form != b.Form {
		return a.Form < b.Form
	}
	if a.Kind != b.Kind {
		return a.Kind < b.Kind
	}
	return a.Target < b.Target
}
func (h aliasMergeHeap) Swap(i, j int) { h[i], h[j] = h[j], h[i] }
func (h *aliasMergeHeap) Push(x any)   { *h = append(*h, x.(*spillStream[spillAlias])) }
func (h *aliasMergeHeap) Pop() any {
	old := *h
	n := len(old)
	item := old[n-1]
	*h = old[:n-1]
	return item
}

type qdictBlockTableRec struct {
	RelOffset       uint64
	CompressedLen   uint32
	UncompressedLen uint32
}

type qdictChunkedIndexWriter struct {
	chunkBuf     bytes.Buffer
	chunkItems   int
	chunkFirst   string
	payloadFile  *os.File
	payloadBW    *bufio.Writer
	payloadBytes uint32
	coarse       []qdictCoarseEntry
}

func newChunkedIndexWriter(payloadPath string) (*qdictChunkedIndexWriter, error) {
	f, err := os.Create(payloadPath)
	if err != nil {
		return nil, err
	}
	return &qdictChunkedIndexWriter{
		payloadFile: f,
		payloadBW:   bufio.NewWriterSize(f, lookupMergeStreamBufBytes),
	}, nil
}

func (w *qdictChunkedIndexWriter) addRecord(key string, rawRecord []byte) error {
	if w.chunkItems > 0 && (w.chunkItems >= qdictIndexStride || w.chunkBuf.Len()+len(rawRecord) > maxQdictIndexChunkBytes) {
		if err := w.flushChunk(); err != nil {
			return err
		}
	}
	if w.chunkItems == 0 {
		w.chunkFirst = key
	}
	w.chunkBuf.Write(rawRecord)
	w.chunkItems++
	return nil
}

func (w *qdictChunkedIndexWriter) flushChunk() error {
	if w.chunkItems == 0 {
		return nil
	}
	chunkLen := uint32(w.chunkBuf.Len())
	if _, err := w.payloadBW.Write(w.chunkBuf.Bytes()); err != nil {
		return err
	}
	w.coarse = append(w.coarse, qdictCoarseEntry{
		FirstKey:  w.chunkFirst,
		RelOffset: w.payloadBytes,
		ChunkLen:  chunkLen,
	})
	w.payloadBytes += chunkLen
	w.chunkBuf.Reset()
	w.chunkItems = 0
	w.chunkFirst = ""
	return nil
}

func (w *qdictChunkedIndexWriter) finalize(sectionPath string) error {
	if err := w.flushChunk(); err != nil {
		_ = w.payloadFile.Close()
		return err
	}
	if err := w.payloadBW.Flush(); err != nil {
		_ = w.payloadFile.Close()
		return err
	}
	payloadName := w.payloadFile.Name()
	if err := w.payloadFile.Close(); err != nil {
		return err
	}

	var dirBuf bytes.Buffer
	for _, c := range w.coarse {
		var hdr [10]byte
		binary.LittleEndian.PutUint32(hdr[0:4], c.RelOffset)
		binary.LittleEndian.PutUint32(hdr[4:8], c.ChunkLen)
		binary.LittleEndian.PutUint16(hdr[8:10], uint16(len(c.FirstKey)))
		dirBuf.Write(hdr[:])
		dirBuf.WriteString(c.FirstKey)
	}

	out, err := os.Create(sectionPath)
	if err != nil {
		return err
	}
	bw := bufio.NewWriterSize(out, lookupMergeStreamBufBytes)
	var prefix [8]byte
	binary.LittleEndian.PutUint32(prefix[0:4], uint32(len(w.coarse)))
	binary.LittleEndian.PutUint32(prefix[4:8], uint32(dirBuf.Len()))
	if _, err := bw.Write(prefix[:]); err != nil {
		_ = out.Close()
		return err
	}
	if _, err := bw.Write(dirBuf.Bytes()); err != nil {
		_ = out.Close()
		return err
	}

	pf, err := os.Open(payloadName)
	if err != nil {
		_ = out.Close()
		return err
	}
	if _, err := io.Copy(bw, pf); err != nil {
		_ = pf.Close()
		_ = out.Close()
		return err
	}
	_ = pf.Close()
	if err := bw.Flush(); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

func mergeEntryRunsToBlocks(
	ctx context.Context,
	runPaths []string,
	blocksPath string,
	entryIdxPath string,
	blockTarget int,
) (uint32, []qdictBlockTableRec, error) {
	var streams []*spillStream[spillEntry]
	defer func() {
		for _, s := range streams {
			s.close()
		}
	}()
	h := &entryMergeHeap{}
	for _, p := range runPaths {
		s, err := openSpillStream[spillEntry](p)
		if err != nil {
			return 0, nil, err
		}
		streams = append(streams, s)
		if s.ok {
			heap.Push(h, s)
		}
	}

	blocksFile, err := os.Create(blocksPath)
	if err != nil {
		return 0, nil, err
	}
	defer blocksFile.Close()
	blocksBW := bufio.NewWriterSize(blocksFile, lookupMergeStreamBufBytes)

	idxWriter, err := newChunkedIndexWriter(entryIdxPath + ".payload")
	if err != nil {
		return 0, nil, err
	}

	var blockBuf bytes.Buffer
	var blockTable []qdictBlockTableRec
	var blocksWritten uint64
	var entryCount uint32

	flushBlock := func() error {
		if blockBuf.Len() == 0 {
			return nil
		}
		var comp bytes.Buffer
		gz := gzip.NewWriter(&comp)
		if _, err := gz.Write(blockBuf.Bytes()); err != nil {
			return err
		}
		if err := gz.Close(); err != nil {
			return err
		}
		if _, err := blocksBW.Write(comp.Bytes()); err != nil {
			return err
		}
		blockTable = append(blockTable, qdictBlockTableRec{
			RelOffset:       blocksWritten,
			CompressedLen:   uint32(comp.Len()),
			UncompressedLen: uint32(blockBuf.Len()),
		})
		blocksWritten += uint64(comp.Len())
		blockBuf.Reset()
		return nil
	}

	writeMergedRecord := func(key string, rec BookLookupRecord) error {
		if len(key) > lookupSpillEntryKeyMaxBytes {
			return nil
		}
		raw, err := json.Marshal(rec)
		if err != nil {
			return err
		}
		if len(raw) > maxQdictDecompressedBytes {
			return nil
		}
		if blockBuf.Len() > 0 && blockBuf.Len()+len(raw) > blockTarget {
			if err := flushBlock(); err != nil {
				return err
			}
		}
		blockID := uint32(len(blockTable))
		offsetInBlock := uint32(blockBuf.Len())
		blockBuf.Write(raw)

		var recBuf bytes.Buffer
		var lenBuf [2]byte
		binary.LittleEndian.PutUint16(lenBuf[:], uint16(len(key)))
		recBuf.Write(lenBuf[:])
		recBuf.WriteString(key)
		var locBuf [12]byte
		binary.LittleEndian.PutUint32(locBuf[0:4], blockID)
		binary.LittleEndian.PutUint32(locBuf[4:8], offsetInBlock)
		binary.LittleEndian.PutUint32(locBuf[8:12], uint32(len(raw)))
		recBuf.Write(locBuf[:])

		if err := idxWriter.addRecord(key, recBuf.Bytes()); err != nil {
			return err
		}
		entryCount++
		return nil
	}

	var curKey string
	var curRec BookLookupRecord
	hasCur := false

	for h.Len() > 0 {
		if err := ctx.Err(); err != nil {
			return 0, nil, err
		}
		top := heap.Pop(h).(*spillStream[spillEntry])
		item := top.cur
		if err := top.advance(); err != nil {
			return 0, nil, err
		}
		if top.ok {
			heap.Push(h, top)
		}

		if !hasCur {
			curKey = item.Key
			curRec = BookLookupRecord{
				Word:    item.Word,
				IPA:     item.IPA,
				Entries: []BookLookupPOSEntry{item.Entry},
			}
			hasCur = true
			continue
		}
		if item.Key == curKey {
			if curRec.IPA == "" && item.IPA != "" {
				curRec.IPA = item.IPA
			}
			curRec.Entries = mergePOSEntry(curRec.Entries, item.Entry)
			continue
		}
		if err := writeMergedRecord(curKey, curRec); err != nil {
			return 0, nil, err
		}
		curKey = item.Key
		curRec = BookLookupRecord{
			Word:    item.Word,
			IPA:     item.IPA,
			Entries: []BookLookupPOSEntry{item.Entry},
		}
	}
	if hasCur {
		if err := writeMergedRecord(curKey, curRec); err != nil {
			return 0, nil, err
		}
	}
	if err := flushBlock(); err != nil {
		return 0, nil, err
	}
	if err := blocksBW.Flush(); err != nil {
		return 0, nil, err
	}
	if err := idxWriter.finalize(entryIdxPath); err != nil {
		return 0, nil, err
	}
	return entryCount, blockTable, nil
}

func mergePOSEntry(existing []BookLookupPOSEntry, next BookLookupPOSEntry) []BookLookupPOSEntry {
	for i := range existing {
		if existing[i].POS != next.POS {
			continue
		}
		seen := make(map[string]bool, len(existing[i].Senses))
		for _, s := range existing[i].Senses {
			seen[s.Gloss] = true
		}
		for _, s := range next.Senses {
			if len(existing[i].Senses) >= defaultLookupBuildMaxSenses {
				break
			}
			if seen[s.Gloss] {
				continue
			}
			seen[s.Gloss] = true
			existing[i].Senses = append(existing[i].Senses, s)
		}
		return existing
	}
	return append(existing, next)
}

func mergeAliasRunsToIndex(ctx context.Context, runPaths []string, aliasIdxPath string) (uint32, error) {
	var streams []*spillStream[spillAlias]
	defer func() {
		for _, s := range streams {
			s.close()
		}
	}()
	h := &aliasMergeHeap{}
	for _, p := range runPaths {
		s, err := openSpillStream[spillAlias](p)
		if err != nil {
			return 0, err
		}
		streams = append(streams, s)
		if s.ok {
			heap.Push(h, s)
		}
	}

	idxWriter, err := newChunkedIndexWriter(aliasIdxPath + ".payload")
	if err != nil {
		return 0, err
	}

	var formCount uint32
	writeAliases := func(form string, targets []qdictAliasTarget) error {
		if len(form) > lookupSpillEntryKeyMaxBytes || len(targets) == 0 {
			return nil
		}
		var recBuf bytes.Buffer
		var lenBuf [2]byte
		binary.LittleEndian.PutUint16(lenBuf[:], uint16(len(form)))
		recBuf.Write(lenBuf[:])
		recBuf.WriteString(form)
		binary.LittleEndian.PutUint16(lenBuf[:], uint16(len(targets)))
		recBuf.Write(lenBuf[:])
		for _, t := range targets {
			recBuf.WriteByte(t.Kind)
			binary.LittleEndian.PutUint16(lenBuf[:], uint16(len(t.Target)))
			recBuf.Write(lenBuf[:])
			recBuf.WriteString(t.Target)
		}
		if err := idxWriter.addRecord(form, recBuf.Bytes()); err != nil {
			return err
		}
		formCount++
		return nil
	}

	var curForm string
	var curTargets []qdictAliasTarget
	hasCur := false

	appendTarget := func(t qdictAliasTarget) {
		if len(curTargets) >= maxLookupAliasesPerForm {
			return
		}
		for _, existing := range curTargets {
			if existing == t {
				return
			}
		}
		curTargets = append(curTargets, t)
	}

	for h.Len() > 0 {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		top := heap.Pop(h).(*spillStream[spillAlias])
		item := top.cur
		if err := top.advance(); err != nil {
			return 0, err
		}
		if top.ok {
			heap.Push(h, top)
		}

		target := qdictAliasTarget{Kind: item.Kind, Target: item.Target}
		if !hasCur {
			curForm = item.Form
			curTargets = []qdictAliasTarget{target}
			hasCur = true
			continue
		}
		if item.Form == curForm {
			appendTarget(target)
			continue
		}
		if err := writeAliases(curForm, curTargets); err != nil {
			return 0, err
		}
		curForm = item.Form
		curTargets = []qdictAliasTarget{target}
	}
	if hasCur {
		if err := writeAliases(curForm, curTargets); err != nil {
			return 0, err
		}
	}
	if err := idxWriter.finalize(aliasIdxPath); err != nil {
		return 0, err
	}
	return formCount, nil
}

func assembleQdictFile(
	outPath string,
	meta BookLookupPackMeta,
	entryIdxPath string,
	aliasIdxPath string,
	blocksPath string,
	blockTable []qdictBlockTableRec,
) (int64, string, error) {
	metaJSON, err := json.Marshal(meta)
	if err != nil {
		return 0, "", err
	}
	if len(metaJSON) > maxQdictMetaBytes {
		return 0, "", fmt.Errorf("%w: metadata exceeds %d bytes", ErrInvalidQdict, maxQdictMetaBytes)
	}

	entryIdxInfo, err := os.Stat(entryIdxPath)
	if err != nil {
		return 0, "", err
	}
	aliasIdxInfo, err := os.Stat(aliasIdxPath)
	if err != nil {
		return 0, "", err
	}

	metaOffset := uint32(qdictHeaderSize)
	entryIndexOffset := uint64(metaOffset) + uint64(len(metaJSON))
	aliasIndexOffset := entryIndexOffset + uint64(entryIdxInfo.Size())
	blockTableOffset := aliasIndexOffset + uint64(aliasIdxInfo.Size())
	blockTableLen := uint32(len(blockTable) * qdictBlockTableEntrySize)
	blocksBaseOffset := blockTableOffset + uint64(blockTableLen)

	hdr := encodeQdictHeader(qdictHeader{
		Flags:            0,
		EntryCount:       meta.Entries,
		FormCount:        meta.Forms,
		BlockCount:       uint32(len(blockTable)),
		MetaOffset:       metaOffset,
		MetaLen:          uint32(len(metaJSON)),
		EntryIndexOffset: entryIndexOffset,
		EntryIndexLen:    uint32(entryIdxInfo.Size()),
		AliasIndexOffset: aliasIndexOffset,
		AliasIndexLen:    uint32(aliasIdxInfo.Size()),
		BlockTableOffset: blockTableOffset,
		BlockTableLen:    blockTableLen,
	})

	staging, err := os.CreateTemp(filepath.Dir(outPath), ".qdict-stage-*")
	if err != nil {
		return 0, "", err
	}
	stagingPath := staging.Name()
	committed := false
	defer func() {
		if !committed {
			_ = staging.Close()
			_ = os.Remove(stagingPath)
		}
	}()

	hasher := sha256.New()
	bw := bufio.NewWriterSize(io.MultiWriter(staging, hasher), lookupMergeStreamBufBytes)
	var written int64

	writeBytes := func(p []byte) error {
		n, err := bw.Write(p)
		written += int64(n)
		return err
	}
	copyFile := func(srcPath string) error {
		f, err := os.Open(srcPath)
		if err != nil {
			return err
		}
		defer f.Close()
		n, err := io.Copy(bw, f)
		written += n
		return err
	}

	if err := writeBytes(hdr[:]); err != nil {
		return 0, "", err
	}
	if err := writeBytes(metaJSON); err != nil {
		return 0, "", err
	}
	if err := copyFile(entryIdxPath); err != nil {
		return 0, "", err
	}
	if err := copyFile(aliasIdxPath); err != nil {
		return 0, "", err
	}
	var recBuf [qdictBlockTableEntrySize]byte
	for _, b := range blockTable {
		binary.LittleEndian.PutUint64(recBuf[0:8], blocksBaseOffset+b.RelOffset)
		binary.LittleEndian.PutUint32(recBuf[8:12], b.CompressedLen)
		binary.LittleEndian.PutUint32(recBuf[12:16], b.UncompressedLen)
		if err := writeBytes(recBuf[:]); err != nil {
			return 0, "", err
		}
	}
	if err := copyFile(blocksPath); err != nil {
		return 0, "", err
	}
	if err := bw.Flush(); err != nil {
		return 0, "", err
	}
	if err := staging.Sync(); err != nil {
		return 0, "", err
	}
	if err := staging.Close(); err != nil {
		return 0, "", err
	}
	if err := os.Rename(stagingPath, outPath); err != nil {
		return 0, "", err
	}
	if err := storageutil.SyncDir(filepath.Dir(outPath)); err != nil {
		return 0, "", err
	}
	committed = true
	return written, hex.EncodeToString(hasher.Sum(nil)), nil
}
