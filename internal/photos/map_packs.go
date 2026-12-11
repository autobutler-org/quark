package photos

import (
	"archive/tar"
	"bytes"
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
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// The offline map tile pack (#4278) is the z/x/y.png tree under the data
// directory that GET /photos/map-tiles serves, so the Locations view draws
// its map with no request leaving the household.
//
// The packs come from a catalog, a small JSON file listing one pack per
// region. An admin picks a region; the pack is never chosen from where the
// photos were taken. Installing is a job: the Quark streams the pack, a tar
// of z/x/y.png tiles, straight from the network into a staging directory
// beside the live pack, checks its size and SHA-256 against the catalog, and
// only then swaps it in, so a failed or canceled download leaves the pack
// that was there. Updating is installing the catalog's current version over
// it. Nothing is ever buffered whole: a pack can be gigabytes.

// MapPackKind is the job kind that downloads and installs a map pack.
const MapPackKind = "map-pack-install"

// DefaultMapPackCatalogURL is where the Quark looks for its map packs: a
// release asset of the Quark repository, so the tiles are never part of its
// source. Each pack's url in it may be relative to the catalog.
const DefaultMapPackCatalogURL = "https://github.com/autobutler-org/quark/releases/download/map-packs/catalog.json"

var (
	// ErrMapCatalogUnavailable is a catalog that could not be fetched or read.
	ErrMapCatalogUnavailable = errors.New("the map pack catalog could not be loaded")
	// ErrUnknownMapPack is a pack id the catalog does not list.
	ErrUnknownMapPack = errors.New("the catalog has no such map pack")
	// ErrNoSpaceForMapPack is a pack larger than the free space where it
	// would go.
	ErrNoSpaceForMapPack = errors.New("not enough free space for this map pack")
	// ErrBadMapPack is a download that is not the pack the catalog describes:
	// the wrong size or checksum, a malformed archive, or no tiles at all.
	ErrBadMapPack = errors.New("the downloaded map pack is damaged")
)

const (
	// maxMapCatalogBytes bounds the catalog, which a remote server sends.
	maxMapCatalogBytes = 1 << 20
	// maxMapPackRecordBytes bounds the installed pack's record, which we wrote.
	maxMapPackRecordBytes = 64 << 10
	// mapCatalogTimeout bounds fetching the catalog, which is small.
	mapCatalogTimeout = 30 * time.Second
	// mapPackRecordName is the installed pack's record, inside the tile tree.
	// It can never collide with a tile, whose path is all digits.
	mapPackRecordName = "pack.json"
	// mapPackStagingPrefix and mapPackOldPrefix name the siblings a swap
	// goes through.
	mapPackStagingPrefix = ".staging-"
	mapPackOldPrefix     = ".old-"
)

var (
	mapPackIDPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,63}$`)
	sha256HexPattern = regexp.MustCompile(`^[0-9a-f]{64}$`)
	// mapTileEntryPattern is a tile's path inside the archive, ./ trimmed.
	mapTileEntryPattern = regexp.MustCompile(`^(\d{1,2})/(\d{1,7})/(\d{1,7})\.png$`)
)

// MapPackSource is where map packs come from and where the installed one
// lives. The zero value, and a nil one, is the real thing:
// [DefaultMapPackCatalogURL], [http.DefaultClient] and [MapTilesDir]. A test
// points it at a fake server and a temp directory.
type MapPackSource struct {
	// CatalogURL is the catalog; empty means [DefaultMapPackCatalogURL].
	CatalogURL string
	// Client fetches the catalog and the packs; nil means
	// [http.DefaultClient]. A pack download has no overall timeout, since it
	// can take hours on a slow line; canceling the job stops it.
	Client *http.Client
	// TilesDir is the installed pack, the directory the tile route serves;
	// empty means [MapTilesDir]. Downloads are staged beside it, on the same
	// filesystem, so swapping one in is a rename.
	TilesDir string
}

// NewMapPackSource returns the real MapPackSource.
func NewMapPackSource() *MapPackSource { return &MapPackSource{} }

// MapPack is one region's tile pack as the catalog lists it.
type MapPack struct {
	// ID names the pack: lowercase letters, digits and dashes.
	ID string `json:"id"`
	// Name is the region, such as "Western Europe".
	Name string `json:"name"`
	// Description says what the pack covers and how closely.
	Description string `json:"description"`
	// Version changes whenever the pack is rebuilt, which is how the app
	// knows an update is available.
	Version string `json:"version"`
	// URL is the tar of z/x/y.png tiles, absolute or relative to the catalog.
	URL string `json:"url"`
	// Bytes is the archive's exact size.
	Bytes int64 `json:"bytes"`
	// SHA256 is the archive's checksum, in hex.
	SHA256 string `json:"sha256"`
	// MaxZoom is the deepest zoom level it holds.
	MaxZoom int `json:"maxZoom"`
}

// InstalledMapPack describes the pack on the Quark.
type InstalledMapPack struct {
	// ID, Name and Version are the catalog's; all three are empty for a
	// tile tree someone put there by hand.
	ID      string `json:"id"`
	Name    string `json:"name"`
	Version string `json:"version"`
	// Bytes is the size of the archive it came from.
	Bytes int64 `json:"bytes"`
	// Tiles is how many tiles it holds.
	Tiles int64 `json:"tiles"`
	// MaxZoom is the deepest zoom level it holds.
	MaxZoom int `json:"maxZoom"`
	// InstalledAt is when it was swapped in; zero for a hand-made tree.
	InstalledAt time.Time `json:"installedAt"`
}

// MapPackStatus is the installed pack, or nil when there is none.
type MapPackStatus struct {
	Installed *InstalledMapPack `json:"installed"`
}

// Dir is the installed pack's directory, the one the tile route serves.
func (s *MapPackSource) Dir() string {
	if s != nil && s.TilesDir != "" {
		return s.TilesDir
	}
	return MapTilesDir()
}

// Catalog fetches and checks the catalog, keeping the catalog's order. Any
// failure to fetch or read it is [ErrMapCatalogUnavailable]; an entry that is
// not a usable pack is left out.
func (s *MapPackSource) Catalog(ctx context.Context) ([]MapPack, error) {
	base, err := url.Parse(s.catalogURL())
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMapCatalogUnavailable, err)
	}
	ctx, cancel := context.WithTimeout(ctx, mapCatalogTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, base.String(), nil)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMapCatalogUnavailable, err)
	}
	resp, err := s.client().Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMapCatalogUnavailable, err)
	}
	defer closeMapPackQuietly(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%w: status %d", ErrMapCatalogUnavailable, resp.StatusCode)
	}
	var file struct {
		Packs []MapPack `json:"packs"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, maxMapCatalogBytes)).Decode(&file); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMapCatalogUnavailable, err)
	}
	packs := make([]MapPack, 0, len(file.Packs))
	for _, pack := range file.Packs {
		ref, err := url.Parse(pack.URL)
		if err != nil || pack.URL == "" || !mapPackIDPattern.MatchString(pack.ID) ||
			strings.TrimSpace(pack.Name) == "" || pack.Bytes <= 0 ||
			!sha256HexPattern.MatchString(strings.ToLower(pack.SHA256)) ||
			pack.MaxZoom < 0 || pack.MaxZoom > MaxMapTileZoom {
			slog.Warn("map pack: skipping an unusable catalog entry", "id", pack.ID)
			continue
		}
		resolved := base.ResolveReference(ref)
		if resolved.Scheme != "https" && resolved.Scheme != "http" {
			slog.Warn("map pack: skipping a catalog entry that is not http", "id", pack.ID)
			continue
		}
		pack.URL = resolved.String()
		pack.SHA256 = strings.ToLower(pack.SHA256)
		packs = append(packs, pack)
	}
	return packs, nil
}

// Status reports the installed pack. It reads the disk only, never the
// network, so anyone may ask it. A tile tree with no record was put there by
// hand and is reported with no name; no tree at all, or an empty one, is a
// nil Installed.
func (s *MapPackSource) Status() (MapPackStatus, error) {
	tiles := s.Dir()
	f, err := os.Open(filepath.Join(tiles, mapPackRecordName))
	if err == nil {
		defer closeMapPackQuietly(f)
		var record InstalledMapPack
		if err := json.NewDecoder(io.LimitReader(f, maxMapPackRecordBytes)).Decode(&record); err != nil {
			return MapPackStatus{}, fmt.Errorf("read the map pack record: %w", err)
		}
		return MapPackStatus{Installed: &record}, nil
	}
	if !os.IsNotExist(err) {
		return MapPackStatus{}, fmt.Errorf("read the map pack record: %w", err)
	}
	dir, err := os.Open(tiles)
	if err != nil {
		if os.IsNotExist(err) {
			return MapPackStatus{}, nil
		}
		return MapPackStatus{}, fmt.Errorf("read the map pack: %w", err)
	}
	defer closeMapPackQuietly(dir)
	if names, _ := dir.Readdirnames(1); len(names) == 0 {
		return MapPackStatus{}, nil
	}
	return MapPackStatus{Installed: &InstalledMapPack{}}, nil
}

// StartInstall looks packID up in the catalog and queues, for userID, a job
// that installs it, replacing whatever pack is there once the new one is
// whole. The rest of the pack is read from the catalog, never from the
// caller. An id the catalog does not list is [ErrUnknownMapPack]. It returns
// the job's id.
func (s *MapPackSource) StartInstall(ctx context.Context, queue *jobutil.Queue, packID string, userID int64) (int64, error) {
	packs, err := s.Catalog(ctx)
	if err != nil {
		return 0, err
	}
	for _, pack := range packs {
		if pack.ID != packID {
			continue
		}
		queued, err := queue.Enqueue(ctx, jobutil.EnqueueParams{
			Kind:   MapPackKind,
			Name:   "Download the " + pack.Name + " map",
			Params: mapPackJob{Pack: pack},
			UserID: userID,
		})
		if err != nil {
			return 0, err
		}
		return queued.Job.ID, nil
	}
	return 0, ErrUnknownMapPack
}

// InstallHandler returns the [MapPackKind] job handler, which tells bus when
// the installed pack changes (nil tells nobody). One install runs at a time.
func (s *MapPackSource) InstallHandler(bus *eventbus.Bus) jobutil.Handler {
	return jobutil.Handler{Run: func(ctx context.Context, raw json.RawMessage, report func(float64)) error {
		return s.install(ctx, bus, raw, report)
	}}
}

// Remove deletes the installed pack, after which the map draws markers over
// a blank background again, and tells bus. Removing when there is none
// changes nothing.
func (s *MapPackSource) Remove(bus *eventbus.Bus) error {
	removed, err := removeMapPackTree(s.Dir())
	if removed {
		publishMapPackChanged(bus)
	}
	return err
}

// mapPackJob is the install job's params: the pack as the catalog listed it
// when the job was queued, so a retry downloads the same version.
type mapPackJob struct {
	Pack MapPack `json:"pack"`
}

// mapPackProgress counts what passes through it into hash and reports the
// fraction of total read so far.
type mapPackProgress struct {
	r      io.Reader
	hash   hash.Hash
	read   int64
	total  int64
	report func(float64)
}

func (p *mapPackProgress) Read(b []byte) (int, error) {
	n, err := p.r.Read(b)
	if n > 0 {
		_, _ = p.hash.Write(b[:n]) // a hash.Hash never returns an error
		p.read += int64(n)
		p.report(float64(p.read) / float64(p.total))
	}
	return n, err
}

func (s *MapPackSource) client() *http.Client {
	if s != nil && s.Client != nil {
		return s.Client
	}
	return http.DefaultClient
}

func (s *MapPackSource) catalogURL() string {
	if s != nil && s.CatalogURL != "" {
		return s.CatalogURL
	}
	return DefaultMapPackCatalogURL
}

// install is the install job: download into staging, check, swap in.
func (s *MapPackSource) install(ctx context.Context, bus *eventbus.Bus, raw json.RawMessage, report func(float64)) error {
	var job mapPackJob
	if err := json.Unmarshal(raw, &job); err != nil {
		return fmt.Errorf("decode map pack job: %w", err)
	}
	pack := job.Pack
	tiles := s.Dir()
	root := filepath.Dir(tiles)
	if err := os.MkdirAll(root, 0o755); err != nil {
		return fmt.Errorf("create the map directory: %w", err)
	}
	clearMapPackLeftovers(root)
	free, err := storageutil.FreeBytes(root)
	if err != nil {
		return fmt.Errorf("read free space: %w", err)
	}
	if free < uint64(pack.Bytes) {
		return fmt.Errorf("%w: %d bytes needed, %d free", ErrNoSpaceForMapPack, pack.Bytes, free)
	}
	staging, err := os.MkdirTemp(root, mapPackStagingPrefix)
	if err != nil {
		return fmt.Errorf("create the map staging directory: %w", err)
	}
	installed := false
	defer func() {
		if !installed {
			if err := os.RemoveAll(staging); err != nil {
				slog.Warn("map pack: removing the staging directory failed", "err", err)
			}
		}
	}()
	count, err := downloadMapPack(ctx, s.client(), pack, staging, report)
	if err != nil {
		return err
	}
	record, err := json.Marshal(InstalledMapPack{
		ID: pack.ID, Name: pack.Name, Version: pack.Version, Bytes: pack.Bytes,
		Tiles: count, MaxZoom: pack.MaxZoom, InstalledAt: time.Now().UTC(),
	})
	if err != nil {
		return fmt.Errorf("encode the map pack record: %w", err)
	}
	if err := storageutil.WriteFileAtomic(filepath.Join(staging, mapPackRecordName), bytes.NewReader(record)); err != nil {
		return fmt.Errorf("write the map pack record: %w", err)
	}
	if err := swapInMapPack(staging, tiles); err != nil {
		return err
	}
	installed = true
	publishMapPackChanged(bus)
	report(1)
	return nil
}

// downloadMapPack streams the pack into dir, tile by tile, and checks it
// against the catalog. It returns how many tiles it wrote.
func downloadMapPack(ctx context.Context, client *http.Client, pack MapPack, dir string, report func(float64)) (int64, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, pack.URL, nil)
	if err != nil {
		return 0, fmt.Errorf("build the map pack request: %w", err)
	}
	resp, err := client.Do(req)
	if err != nil {
		return 0, fmt.Errorf("download the map pack: %w", err)
	}
	defer closeMapPackQuietly(resp.Body)
	if resp.StatusCode != http.StatusOK {
		return 0, fmt.Errorf("download the map pack: status %d", resp.StatusCode)
	}
	// One byte past the declared size is enough to know it is too long.
	body := &mapPackProgress{
		r: io.LimitReader(resp.Body, pack.Bytes+1), hash: sha256.New(),
		total: pack.Bytes, report: func(f float64) { report(min(f, 1) * 0.99) },
	}
	count, err := extractMapTiles(body, dir)
	if err != nil {
		return 0, err
	}
	// The tar's end-of-archive padding still counts toward size and checksum.
	if _, err := io.Copy(io.Discard, body); err != nil {
		return 0, fmt.Errorf("download the map pack: %w", err)
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	if body.read != pack.Bytes {
		return 0, fmt.Errorf("%w: %d bytes, the catalog says %d", ErrBadMapPack, body.read, pack.Bytes)
	}
	if got := hex.EncodeToString(body.hash.Sum(nil)); got != pack.SHA256 {
		return 0, fmt.Errorf("%w: checksum %s, the catalog says %s", ErrBadMapPack, got, pack.SHA256)
	}
	return count, nil
}

// extractMapTiles writes every tile in the tar r under dir and skips anything
// else, so nothing but a z/x/y.png file inside dir can be written. A pack with
// no tiles is [ErrBadMapPack].
func extractMapTiles(r io.Reader, dir string) (int64, error) {
	archive := tar.NewReader(r)
	made := map[string]bool{}
	var count int64
	for {
		header, err := archive.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return 0, fmt.Errorf("%w: %v", ErrBadMapPack, err)
		}
		rel, ok := mapTileEntry(header)
		if !ok {
			continue
		}
		target := filepath.Join(dir, filepath.FromSlash(rel))
		parent := filepath.Dir(target)
		if !made[parent] {
			if err := os.MkdirAll(parent, 0o755); err != nil {
				return 0, fmt.Errorf("create a tile directory: %w", err)
			}
			made[parent] = true
		}
		if err := writeMapTile(target, archive); err != nil {
			return 0, err
		}
		count++
	}
	if count == 0 {
		return 0, fmt.Errorf("%w: no tiles", ErrBadMapPack)
	}
	return count, nil
}

// mapTileEntry is a regular file's path in the archive when it names a tile
// that can exist, z/x/y.png with x and y inside zoom z's grid.
func mapTileEntry(header *tar.Header) (string, bool) {
	if header.Typeflag != tar.TypeReg {
		return "", false
	}
	name := strings.TrimPrefix(path.Clean(header.Name), "./")
	match := mapTileEntryPattern.FindStringSubmatch(name)
	if match == nil {
		return "", false
	}
	z, _ := strconv.Atoi(match[1])
	x, _ := strconv.Atoi(match[2])
	y, _ := strconv.Atoi(match[3])
	if z > MaxMapTileZoom || x >= 1<<z || y >= 1<<z {
		return "", false
	}
	return strconv.Itoa(z) + "/" + strconv.Itoa(x) + "/" + strconv.Itoa(y) + ".png", true
}

// writeMapTile copies one archive entry to target. The entry is bounded by
// its header, and the whole archive by the catalog's size.
func writeMapTile(target string, r io.Reader) error {
	f, err := os.Create(target)
	if err != nil {
		return fmt.Errorf("create a tile: %w", err)
	}
	if _, err := io.Copy(f, r); err != nil {
		_ = f.Close()
		return fmt.Errorf("%w: %v", ErrBadMapPack, err)
	}
	if err := f.Close(); err != nil {
		return fmt.Errorf("write a tile: %w", err)
	}
	return nil
}

// swapInMapPack makes staging the live pack at tiles. The old pack is moved
// aside first and put back if the new one cannot take its place, then
// removed.
func swapInMapPack(staging, tiles string) error {
	old := ""
	if _, err := os.Lstat(tiles); err == nil {
		old = filepath.Join(filepath.Dir(tiles), mapPackOldPrefix+filepath.Base(staging))
		if err := os.Rename(tiles, old); err != nil {
			return fmt.Errorf("move the old map pack aside: %w", err)
		}
	}
	if err := os.Rename(staging, tiles); err != nil {
		if old != "" {
			if back := os.Rename(old, tiles); back != nil {
				slog.Warn("map pack: restoring the old map pack failed", "err", back)
			}
		}
		return fmt.Errorf("swap in the map pack: %w", err)
	}
	if err := storageutil.SyncDir(filepath.Dir(tiles)); err != nil {
		slog.Warn("map pack: syncing the map directory failed", "err", err)
	}
	if old != "" {
		if err := os.RemoveAll(old); err != nil {
			slog.Warn("map pack: removing the old map pack failed", "err", err)
		}
	}
	return nil
}

// removeMapPackTree deletes the pack at tiles, moving it aside first so the
// map stops drawing from it at once. It reports whether there was one.
func removeMapPackTree(tiles string) (bool, error) {
	if _, err := os.Lstat(tiles); err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, fmt.Errorf("read the map pack: %w", err)
	}
	aside, err := os.MkdirTemp(filepath.Dir(tiles), mapPackOldPrefix)
	if err != nil {
		return false, fmt.Errorf("remove the map pack: %w", err)
	}
	if err := os.Rename(tiles, filepath.Join(aside, "tiles")); err != nil {
		_ = os.Remove(aside)
		return false, fmt.Errorf("remove the map pack: %w", err)
	}
	if err := os.RemoveAll(aside); err != nil {
		return true, fmt.Errorf("remove the map pack: %w", err)
	}
	return true, nil
}

// clearMapPackLeftovers removes what a download or swap that the process did
// not live through left beside the pack. Installs run one at a time, so none
// of it belongs to a job still running.
func clearMapPackLeftovers(root string) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		if strings.HasPrefix(name, mapPackStagingPrefix) || strings.HasPrefix(name, mapPackOldPrefix) {
			if err := os.RemoveAll(filepath.Join(root, name)); err != nil {
				slog.Warn("map pack: removing a leftover failed", "name", name, "err", err)
			}
		}
	}
}

func publishMapPackChanged(bus *eventbus.Bus) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventMapPackChanged})
	}
}

func closeMapPackQuietly(c io.Closer) {
	if err := c.Close(); err != nil {
		slog.Debug("map pack: close failed", "err", err)
	}
}
