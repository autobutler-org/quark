package books

// cspell:ignore qdict Kaikki

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"hash"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// BookLookupPackJobKind is the background job kind that downloads, verifies,
// and installs a per-language .qdict dictionary pack (#4879).
const BookLookupPackJobKind = "dictionary-pack-install"

// DefaultBookLookupCatalogURL is where the Quark fetches its dictionary pack
// catalog: a release asset of the Quark repository so CC-BY-SA dictionary data
// never ships inside the MIT binary or repository.
const DefaultBookLookupCatalogURL = "https://github.com/autobutler-org/quark/releases/download/dictionary-packs/catalog.json"

var (
	// ErrLookupCatalogUnavailable reports a catalog that could not be fetched
	// or decoded.
	ErrLookupCatalogUnavailable = errors.New("the dictionary catalog could not be loaded")
	// ErrUnknownLookupPack reports a pack id not listed by the catalog.
	ErrUnknownLookupPack = errors.New("the catalog has no such dictionary pack")
	// ErrNoSpaceForLookupPack reports insufficient free disk space for a pack.
	ErrNoSpaceForLookupPack = errors.New("not enough free space for this dictionary pack")
	// ErrBadLookupPack reports a downloaded pack that fails size, SHA-256,
	// .qdict format, or license checks.
	ErrBadLookupPack = errors.New("the downloaded dictionary pack is damaged")
)

const (
	maxLookupCatalogBytes    = 1 << 20
	lookupCatalogTimeout     = 30 * time.Second
	lookupPackStagingPrefix  = ".staging-"
	lookupPackFileSuffix     = ".qdict"
	lookupCatalogEnvOverride = "QUARK_DICTIONARY_CATALOG_URL"
)

var lookupSHA256HexPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)

// BookLookupDictionariesDir returns the instance-local directory under the
// Quark data directory where installed .qdict packs live, outside FilesDir and
// outside user backups.
func BookLookupDictionariesDir() string {
	return filepath.Join(storageutil.GetDataDir(), "dictionaries")
}

// BookLookupCatalogPack describes one downloadable per-language .qdict pack
// listed in catalog.json.
type BookLookupCatalogPack struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	NativeName string `json:"nativeName,omitempty"`
	Kind       string `json:"kind"`
	Version    string `json:"version"`
	URL        string `json:"url"`
	Bytes      int64  `json:"bytes"`
	SHA256     string `json:"sha256"`
	Entries    uint32 `json:"entries"`
	Forms      uint32 `json:"forms"`
	Source     string `json:"source"`
	License    string `json:"license"`
	LicenseURL string `json:"licenseUrl"`
}

// BookLookupInstalledPack describes one .qdict pack currently on disk.
type BookLookupInstalledPack struct {
	ID          string    `json:"id"`
	Name        string    `json:"name"`
	NativeName  string    `json:"nativeName,omitempty"`
	Kind        string    `json:"kind"`
	Version     string    `json:"version"`
	Bytes       int64     `json:"bytes"`
	Entries     uint32    `json:"entries"`
	Forms       uint32    `json:"forms"`
	Source      string    `json:"source"`
	License     string    `json:"license"`
	LicenseURL  string    `json:"licenseUrl"`
	InstalledAt time.Time `json:"installedAt"`
}

// BookLookupResponse is the JSON payload returned by
// POST /api/v0/books/dictionary/lookup.
type BookLookupResponse struct {
	Found              bool                   `json:"found"`
	PackMissing        bool                   `json:"packMissing"`
	Query              string                 `json:"query"`
	Lang               string                 `json:"lang"`
	Word               string                 `json:"word,omitempty"`
	MatchedFrom        string                 `json:"matchedFrom,omitempty"`
	IPA                string                 `json:"ipa,omitempty"`
	Entries            []BookLookupPOSEntry   `json:"entries"`
	Attribution        *BookLookupAttribution `json:"attribution,omitempty"`
	InstalledLanguages []string               `json:"installedLanguages"`
}

type cachedQdictPack struct {
	pack    *BookLookupPack
	size    int64
	modTime time.Time
}

// BookLookupPackSource manages installed .qdict dictionary packs under the
// Quark data directory and handles catalog fetches, streaming verified
// installs, removals, and concurrent read-only lookups.
type BookLookupPackSource struct {
	// CatalogURL overrides the catalog location; empty checks
	// QUARK_DICTIONARY_CATALOG_URL then [DefaultBookLookupCatalogURL].
	CatalogURL string
	// Client fetches the catalog and packs; nil uses [http.DefaultClient].
	Client *http.Client
	// DirPath overrides where .qdict files live; empty uses
	// [BookLookupDictionariesDir].
	DirPath string

	mu   sync.Mutex
	open map[string]*cachedQdictPack
}

// NewBookLookupPackSource returns a source pointing at the real dictionaries
// directory and default catalog.
func NewBookLookupPackSource() *BookLookupPackSource {
	return &BookLookupPackSource{}
}

// Dir returns the directory where installed .qdict files are stored.
func (s *BookLookupPackSource) Dir() string {
	if s != nil && s.DirPath != "" {
		return s.DirPath
	}
	return BookLookupDictionariesDir()
}

// Close closes any cached open .qdict file handles.
func (s *BookLookupPackSource) Close() {
	if s == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for k, c := range s.open {
		_ = c.pack.Close()
		delete(s.open, k)
	}
}

// Installed lists all valid .qdict packs currently stored on disk. It reads
// only local files and never touches the network.
func (s *BookLookupPackSource) Installed() ([]BookLookupInstalledPack, error) {
	dir := s.Dir()
	entries, err := os.ReadDir(dir)
	if err != nil {
		if os.IsNotExist(err) {
			return []BookLookupInstalledPack{}, nil
		}
		return nil, fmt.Errorf("read dictionaries directory: %w", err)
	}

	out := make([]BookLookupInstalledPack, 0, len(entries))
	for _, de := range entries {
		name := de.Name()
		if de.IsDir() || strings.HasPrefix(name, ".") || !strings.HasSuffix(name, lookupPackFileSuffix) {
			continue
		}
		lang := strings.TrimSuffix(name, lookupPackFileSuffix)
		if NormalizeLookupPackID(lang) != lang {
			continue
		}
		fullPath := filepath.Join(dir, name)
		info, err := de.Info()
		if err != nil {
			continue
		}
		pack, err := s.openPackFile(lang, fullPath, info)
		if err != nil {
			slog.Warn("dictionary pack: skipping unreadable pack", "lang", lang, "err", err)
			continue
		}
		meta := pack.Meta()
		displayName := strings.TrimSpace(meta.Name)
		if displayName == "" {
			displayName = strings.ToUpper(lang)
		}
		kind := meta.Kind
		if kind == "" {
			kind = "monolingual"
		}
		out = append(out, BookLookupInstalledPack{
			ID:          lang,
			Name:        displayName,
			NativeName:  meta.NativeName,
			Kind:        kind,
			Version:     meta.Version,
			Bytes:       info.Size(),
			Entries:     meta.Entries,
			Forms:       meta.Forms,
			Source:      meta.Source,
			License:     meta.License,
			LicenseURL:  meta.LicenseURL,
			InstalledAt: info.ModTime().UTC(),
		})
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].ID == "en" && out[j].ID != "en" {
			return true
		}
		if out[j].ID == "en" && out[i].ID != "en" {
			return false
		}
		return out[i].ID < out[j].ID
	})
	return out, nil
}

// Lookup resolves rawWord in the requested language (or the default installed
// pack when lang is empty). It never touches the network and never logs rawWord.
func (s *BookLookupPackSource) Lookup(rawWord, rawLang string) (BookLookupResponse, error) {
	normalized, err := NormalizeLookupWord(rawWord)
	if err != nil {
		return BookLookupResponse{}, err
	}

	installed, err := s.Installed()
	if err != nil {
		return BookLookupResponse{}, err
	}
	langs := make([]string, 0, len(installed))
	installedSet := make(map[string]bool, len(installed))
	for _, p := range installed {
		langs = append(langs, p.ID)
		installedSet[p.ID] = true
	}

	targetLang := ""
	if packID := NormalizeLookupPackID(rawLang); packID != "" && installedSet[packID] {
		targetLang = packID
	}
	if targetLang == "" {
		targetLang = NormalizeLookupLang(rawLang)
	}
	if targetLang == "" {
		switch {
		case installedSet["en"]:
			targetLang = "en"
		case len(langs) == 1:
			targetLang = langs[0]
		default:
			targetLang = "en"
		}
	}

	if !installedSet[targetLang] {
		return BookLookupResponse{
			Found:              false,
			PackMissing:        true,
			Query:              normalized,
			Lang:               targetLang,
			Entries:            []BookLookupPOSEntry{},
			InstalledLanguages: langs,
		}, nil
	}

	packPath := filepath.Join(s.Dir(), targetLang+lookupPackFileSuffix)
	info, err := os.Stat(packPath)
	if err != nil {
		if os.IsNotExist(err) {
			return BookLookupResponse{
				Found:              false,
				PackMissing:        true,
				Query:              normalized,
				Lang:               targetLang,
				Entries:            []BookLookupPOSEntry{},
				InstalledLanguages: langs,
			}, nil
		}
		return BookLookupResponse{}, fmt.Errorf("stat dictionary pack: %w", err)
	}

	pack, err := s.openPackFile(targetLang, packPath, info)
	if err != nil {
		return BookLookupResponse{}, fmt.Errorf("open dictionary pack: %w", err)
	}
	match, err := pack.Lookup(normalized)
	if err != nil {
		return BookLookupResponse{}, err
	}

	entries := match.Entries
	if entries == nil {
		entries = []BookLookupPOSEntry{}
	}
	var attr *BookLookupAttribution
	if match.Attribution.Source != "" || match.Attribution.License != "" {
		a := match.Attribution
		attr = &a
	}
	return BookLookupResponse{
		Found:              match.Found,
		PackMissing:        false,
		Query:              match.Query,
		Lang:               targetLang,
		Word:               match.Word,
		MatchedFrom:        match.MatchedFrom,
		IPA:                match.IPA,
		Entries:            entries,
		Attribution:        attr,
		InstalledLanguages: langs,
	}, nil
}

// Catalog fetches and validates the remote dictionary pack catalog. Entries
// with invalid IDs, missing checksums, non-HTTP URLs, or disallowed licenses
// are skipped.
func (s *BookLookupPackSource) Catalog(ctx context.Context) ([]BookLookupCatalogPack, error) {
	base, err := url.Parse(s.catalogURL())
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrLookupCatalogUnavailable, err)
	}
	ctx, cancel := context.WithTimeout(ctx, lookupCatalogTimeout)
	defer cancel()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base.String(), nil)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrLookupCatalogUnavailable, err)
	}
	resp, err := s.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrLookupCatalogUnavailable, err)
	}
	defer closeLookupQuietly(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%w: status %d", ErrLookupCatalogUnavailable, resp.StatusCode)
	}

	var file struct {
		Packs []BookLookupCatalogPack `json:"packs"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxLookupCatalogBytes)).Decode(&file); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrLookupCatalogUnavailable, err)
	}

	packs := make([]BookLookupCatalogPack, 0, len(file.Packs))
	for _, pack := range file.Packs {
		id := NormalizeLookupPackID(pack.ID)
		ref, err := url.Parse(pack.URL)
		if err != nil || pack.URL == "" || id == "" || id != pack.ID ||
			strings.TrimSpace(pack.Name) == "" || pack.Bytes <= 0 ||
			!lookupSHA256HexPattern.MatchString(strings.ToLower(pack.SHA256)) ||
			ValidateBookLookupLicense(pack.License) != nil {
			slog.Warn("dictionary pack: skipping unusable catalog entry", "id", pack.ID)
			continue
		}
		resolved := base.ResolveReference(ref)
		if resolved.Scheme != "https" && resolved.Scheme != "http" {
			slog.Warn("dictionary pack: skipping non-http catalog entry", "id", pack.ID)
			continue
		}
		pack.URL = resolved.String()
		pack.SHA256 = strings.ToLower(pack.SHA256)
		if pack.Kind == "" {
			pack.Kind = "monolingual"
		}
		packs = append(packs, pack)
	}
	return packs, nil
}

// StartInstall looks packID up in the catalog and enqueues a streaming
// [BookLookupPackJobKind] install job on queue.
func (s *BookLookupPackSource) StartInstall(ctx context.Context, queue *jobutil.Queue, packID string, userID int64) (int64, error) {
	packs, err := s.Catalog(ctx)
	if err != nil {
		return 0, err
	}
	for _, pack := range packs {
		if pack.ID != packID {
			continue
		}
		queued, err := queue.Enqueue(ctx, jobutil.EnqueueParams{
			Kind:   BookLookupPackJobKind,
			Name:   "Download the " + pack.Name + " dictionary",
			Params: bookLookupPackJob{Pack: pack},
			UserID: userID,
		})
		if err != nil {
			return 0, err
		}
		return queued.Job.ID, nil
	}
	return 0, ErrUnknownLookupPack
}

// InstallHandler returns the background job handler for [BookLookupPackJobKind].
func (s *BookLookupPackSource) InstallHandler(bus *eventbus.Bus) jobutil.Handler {
	return jobutil.Handler{Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
		return s.install(ctx, bus, raw, report)
	}}
}

// Remove deletes an installed language pack and notifies bus if one existed.
func (s *BookLookupPackSource) Remove(lang string, bus *eventbus.Bus) (bool, error) {
	packID := NormalizeLookupPackID(lang)
	if packID == "" {
		return false, ErrUnknownLookupPack
	}
	s.evictCached(packID)
	target := filepath.Join(s.Dir(), packID+lookupPackFileSuffix)
	if err := os.Remove(target); err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, fmt.Errorf("remove dictionary pack: %w", err)
	}
	publishDictionaryPacksChanged(bus)
	return true, nil
}

type bookLookupPackJob struct {
	Pack BookLookupCatalogPack `json:"pack"`
}

type lookupPackProgress struct {
	r      io.Reader
	hash   hash.Hash
	read   int64
	total  int64
	report func(float64)
}

func (p *lookupPackProgress) Read(b []byte) (int, error) {
	n, err := p.r.Read(b)
	if n > 0 {
		_, _ = p.hash.Write(b[:n])
		p.read += int64(n)
		if p.report != nil && p.total > 0 {
			p.report(float64(p.read) / float64(p.total))
		}
	}
	return n, err
}

func (s *BookLookupPackSource) install(ctx context.Context, bus *eventbus.Bus, raw json.RawMessage, report func(float64)) error {
	var job bookLookupPackJob
	if err := json.Unmarshal(raw, &job); err != nil {
		return fmt.Errorf("decode dictionary pack job: %w", err)
	}
	pack := job.Pack
	if NormalizeLookupPackID(pack.ID) != pack.ID || pack.Bytes <= 0 {
		return fmt.Errorf("%w: invalid pack metadata", ErrBadLookupPack)
	}
	if err := ValidateBookLookupLicense(pack.License); err != nil {
		return fmt.Errorf("%w: %v", ErrBadLookupPack, err)
	}

	dir := s.Dir()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return fmt.Errorf("create dictionaries directory: %w", err)
	}
	clearLookupPackLeftovers(dir)

	free, err := storageutil.FreeBytes(dir)
	if err != nil {
		return fmt.Errorf("read free space: %w", err)
	}
	if free < uint64(pack.Bytes) {
		return fmt.Errorf("%w: %d bytes needed, %d free", ErrNoSpaceForLookupPack, pack.Bytes, free)
	}

	staging, err := os.CreateTemp(dir, lookupPackStagingPrefix+"*"+lookupPackFileSuffix)
	if err != nil {
		return fmt.Errorf("create dictionary staging file: %w", err)
	}
	stagingPath := staging.Name()
	committed := false
	defer func() {
		if !committed {
			_ = staging.Close()
			_ = os.Remove(stagingPath)
		}
	}()

	if err := streamDownloadLookupPack(ctx, s.client(), pack, staging, report); err != nil {
		return err
	}
	if err := staging.Sync(); err != nil {
		return fmt.Errorf("sync dictionary staging file: %w", err)
	}
	if err := staging.Close(); err != nil {
		return fmt.Errorf("close dictionary staging file: %w", err)
	}

	// Verify the downloaded file is a valid, license-compliant .qdict pack for pack.ID.
	if err := verifyStagedQdict(stagingPath, pack.ID); err != nil {
		return err
	}

	finalPath := filepath.Join(dir, pack.ID+lookupPackFileSuffix)
	if err := os.Rename(stagingPath, finalPath); err != nil {
		return fmt.Errorf("swap dictionary pack into place: %w", err)
	}
	if err := storageutil.SyncDir(dir); err != nil {
		slog.Warn("dictionary pack: syncing directory failed", "err", err)
	}
	committed = true
	s.evictCached(pack.ID)
	publishDictionaryPacksChanged(bus)
	if report != nil {
		report(1)
	}
	return nil
}

func streamDownloadLookupPack(
	ctx context.Context,
	client *http.Client,
	pack BookLookupCatalogPack,
	dst io.Writer,
	report func(float64),
) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, pack.URL, nil)
	if err != nil {
		return fmt.Errorf("build dictionary download request: %w", err)
	}
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("download dictionary pack: %w", err)
	}
	defer closeLookupQuietly(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("download dictionary pack: status %d", resp.StatusCode)
	}

	// Bound strictly to declared size + 1 byte so an oversized response fails
	// immediately instead of filling disk or memory.
	body := &lookupPackProgress{
		r:     io.LimitReader(resp.Body, pack.Bytes+1),
		hash:  sha256.New(),
		total: pack.Bytes,
		report: func(f float64) {
			if report != nil {
				report(min(f, 1) * 0.99)
			}
		},
	}
	if _, err := io.Copy(dst, body); err != nil {
		return fmt.Errorf("download dictionary pack: %w", err)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if body.read != pack.Bytes {
		return fmt.Errorf("%w: %d bytes, catalog says %d", ErrBadLookupPack, body.read, pack.Bytes)
	}
	if got := hex.EncodeToString(body.hash.Sum(nil)); got != strings.ToLower(pack.SHA256) {
		return fmt.Errorf("%w: checksum %s, catalog says %s", ErrBadLookupPack, got, pack.SHA256)
	}
	return nil
}

func verifyStagedQdict(path, expectedLang string) error {
	f, err := os.Open(path)
	if err != nil {
		return fmt.Errorf("%w: open staged pack: %v", ErrBadLookupPack, err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return fmt.Errorf("%w: stat staged pack: %v", ErrBadLookupPack, err)
	}
	pack, err := OpenBookLookupPack(f, info.Size())
	if err != nil {
		return fmt.Errorf("%w: %v", ErrBadLookupPack, err)
	}
	if NormalizeLookupPackID(pack.Meta().Lang) != expectedLang {
		return fmt.Errorf("%w: pack language %q does not match %q", ErrBadLookupPack, pack.Meta().Lang, expectedLang)
	}
	return nil
}

func (s *BookLookupPackSource) openPackFile(lang, path string, info os.FileInfo) (*BookLookupPack, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.open == nil {
		s.open = map[string]*cachedQdictPack{}
	}
	if cached, ok := s.open[lang]; ok {
		if cached.size == info.Size() && cached.modTime.Equal(info.ModTime()) {
			return cached.pack, nil
		}
		_ = cached.pack.Close()
		delete(s.open, lang)
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	pack, err := OpenBookLookupPack(f, info.Size())
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	pack.closer = f
	s.open[lang] = &cachedQdictPack{
		pack:    pack,
		size:    info.Size(),
		modTime: info.ModTime(),
	}
	return pack, nil
}

func (s *BookLookupPackSource) evictCached(lang string) {
	if s == nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if cached, ok := s.open[lang]; ok {
		_ = cached.pack.Close()
		delete(s.open, lang)
	}
}

func (s *BookLookupPackSource) client() *http.Client {
	if s != nil && s.Client != nil {
		return s.Client
	}
	return http.DefaultClient
}

func (s *BookLookupPackSource) catalogURL() string {
	if s != nil && s.CatalogURL != "" {
		return s.CatalogURL
	}
	if env := strings.TrimSpace(os.Getenv(lookupCatalogEnvOverride)); env != "" {
		return env
	}
	return DefaultBookLookupCatalogURL
}

func clearLookupPackLeftovers(dir string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), lookupPackStagingPrefix) {
			if err := os.Remove(filepath.Join(dir, entry.Name())); err != nil {
				slog.Warn("dictionary pack: removing leftover staging file failed", "name", entry.Name(), "err", err)
			}
		}
	}
}

func publishDictionaryPacksChanged(bus *eventbus.Bus) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventDictionaryPacksChanged})
	}
}

func closeLookupQuietly(c io.Closer) {
	if err := c.Close(); err != nil {
		slog.Debug("dictionary pack: close failed", "err", err)
	}
}
