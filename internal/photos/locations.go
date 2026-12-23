package photos

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"database/sql"
	_ "embed"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"io"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
)

// exifFacts is what one EXIF read records about a photo: when and where it
// was taken, each NULL when the EXIF does not say, and how it is projected.
type exifFacts struct {
	takenAt   sql.NullTime
	latitude  sql.NullFloat64
	longitude sql.NullFloat64
	// projection is [ProjectionPanorama] or [ProjectionSphere], empty for a
	// flat photo (#4505).
	projection string
	// kinds is what [MediaKinds] makes of the photo's name and headers
	// (#4178).
	kinds MediaKind
	// caption is the description the file carries, empty without one
	// (#4176).
	caption string
	// width and height are the photo's upright size in pixels, its EXIF
	// orientation applied, zero when its headers give none (#4540).
	width, height int
}

// headerState says which of a hashed photo's header facts were already read,
// so [backfillHeaders] reads only what is missing.
type headerState struct {
	dated, projected, captioned bool
}

// setParams records facts on photo's existing row.
func (f exifFacts) setParams(photo DuplicatePhoto) db.SetPhotoTakenAtParams {
	return db.SetPhotoTakenAtParams{
		TakenAt: f.takenAt, Latitude: f.latitude, Longitude: f.longitude,
		DeviceSerial: photo.DeviceSerial, RelPath: photo.RelPath,
	}
}

// ValidPosition is the GPS position in data, rounded to the 6 decimal places
// the metadata panel shows, when there is one a map can place (#3557): a
// finite latitude within ±90 and longitude within ±180, and not 0,0, which is
// what a camera writes when it has no fix. ok is false for anything else, so
// a photo with no or malformed GPS stays off the map rather than landing in
// the Gulf of Guinea.
func ValidPosition(data *ExifData) (lat, lon float64, ok bool) {
	if data == nil || !data.HasGPS {
		return 0, 0, false
	}
	lat, lon = RoundTo(data.Latitude, 6), RoundTo(data.Longitude, 6)
	switch {
	case math.IsNaN(lat) || math.IsNaN(lon) || math.IsInf(lat, 0) || math.IsInf(lon, 0):
		return 0, 0, false
	case lat < -90 || lat > 90 || lon < -180 || lon > 180:
		return 0, 0, false
	case lat == 0 && lon == 0:
		return 0, 0, false
	}
	return lat, lon, true
}

// LocationsParams names the library whose photo positions to report.
type LocationsParams struct {
	// List is the library listing, Access included: only what it lists is
	// reported or counted. Offset, Limit, Sort, Query, IncludeVideos and
	// Stacks are ignored: only photos carry EXIF positions.
	List ListPhotosParams
}

// LocationPoint is one photo placed on the map.
type LocationPoint struct {
	Serial   string  `json:"serial"`
	RelPath  string  `json:"relPath"`
	FileName string  `json:"fileName"`
	Lat      float64 `json:"lat"`
	Lon      float64 `json:"lon"`
	// TakenAt is the EXIF capture date in Unix seconds, 0 when unknown.
	TakenAt int64 `json:"takenAt,omitempty"`
	// MTime is when the file was last written, in Unix seconds, the date a
	// photo with no capture date goes by.
	MTime int64 `json:"mtime"`
}

// LocationsResult is every readable photo with a GPS position, and how the
// rest of the library stands.
type LocationsResult struct {
	// Points are the placed photos, newest first, ties by serial then path.
	Points []LocationPoint `json:"points"`
	// Total is the photos the caller can read.
	Total int `json:"total"`
	// Located is len(Points); Unlocated is Total - Located, the photos read
	// that have no position plus those still waiting to be read.
	Located   int `json:"located"`
	Unlocated int `json:"unlocated"`
	// Pending counts the photos among Unlocated whose EXIF the index has not
	// read yet (#3556), so the view can say why they are missing.
	Pending int `json:"pending"`
}

// Locations reports where the caller's photos were taken, from the GPS
// positions the index stored from their EXIF (#3557), with the locations
// set or removed by hand laid over them (#4175). It is a view of the
// existing library: nothing is read from or written to a photo. A photo the
// caller cannot read is neither placed nor counted, the same rule
// [ListPhotos] applies, since the listing is where the points come from.
func Locations(params LocationsParams) (LocationsResult, error) {
	list := params.List
	list.Offset, list.Limit, list.Sort, list.Query = 0, math.MaxInt, SortAdded, ""
	list.IncludeVideos, list.Stacks = false, false
	library, err := ListPhotos(list)
	if err != nil {
		return LocationsResult{}, fmt.Errorf("list photos: %w", err)
	}
	type entry struct {
		photo PhotoSummary
		key   DuplicatePhoto
	}
	readable := make(map[DuplicatePhoto]PhotoSummary, len(library.Photos))
	var entries []entry
	for _, photo := range library.Photos {
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if storageutil.IsTrashPath(key.RelPath) {
			continue
		}
		readable[key] = photo
		entries = append(entries, entry{photo: photo, key: key})
	}

	if list.Queries == nil {
		return LocationsResult{
			Points:    []LocationPoint{},
			Total:     len(entries),
			Unlocated: len(entries),
			Pending:   len(entries),
		}, nil
	}

	positions, overridden, err := photoPositions(list.Ctx, list.Queries)
	if err != nil {
		return LocationsResult{}, err
	}
	taken, err := TakenDates(TakenDatesParams{Ctx: list.Ctx, Queries: list.Queries})
	if err != nil {
		return LocationsResult{}, err
	}
	states, err := list.Queries.ListPhotoHashStates(list.Ctx)
	if err != nil {
		return LocationsResult{}, fmt.Errorf("list photo hashes: %w", err)
	}
	checked := make(map[DuplicatePhoto]bool, len(states))
	for _, row := range states {
		checked[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = row.TakenChecked
	}

	result := LocationsResult{Points: []LocationPoint{}, Total: len(entries)}
	placed := make(map[DuplicatePhoto]bool, len(positions))
	for key, position := range positions {
		photo, ok := readable[key]
		if !ok {
			continue
		}
		lat, lon, ok := ValidPosition(&ExifData{HasGPS: true, Latitude: position.lat, Longitude: position.lon})
		if !ok {
			continue
		}
		placed[key] = true
		point := LocationPoint{
			Serial: photo.Serial, RelPath: photo.RelPath, FileName: photo.FileName,
			Lat: lat, Lon: lon, MTime: photo.MTime,
		}
		if at, ok := taken[key]; ok {
			point.TakenAt = at.Unix()
		}
		result.Points = append(result.Points, point)
	}
	for _, e := range entries {
		if !placed[e.key] && !checked[e.key] && !overridden[e.key] {
			result.Pending++
		}
	}
	sort.Slice(result.Points, func(i, j int) bool {
		a, b := result.Points[i], result.Points[j]
		if da, dbb := pointDate(a), pointDate(b); da != dbb {
			return da > dbb
		}
		if a.Serial != b.Serial {
			return a.Serial < b.Serial
		}
		return a.RelPath < b.RelPath
	})
	result.Located = len(result.Points)
	result.Unlocated = result.Total - result.Located
	return result, nil
}

// pointDate is the date a point sorts by: its capture date, else its mtime.
func pointDate(p LocationPoint) int64 {
	if p.TakenAt != 0 {
		return p.TakenAt
	}
	return p.MTime
}

// Projection kinds a photo viewer opens differently from a flat photo (#4192).
const (
	// ProjectionPanorama is a photo wider than a screen can show at once,
	// which a viewer opens at full height and pans sideways.
	ProjectionPanorama = "panorama"
	// ProjectionSphere is a 360 photo: an equirectangular image of a whole
	// sphere, which a viewer wraps around the camera to look around in.
	ProjectionSphere = "sphere"
)

// PanoramaMinAspect is the width-to-height ratio above which a photo with no
// Photo Sphere tags is treated as a panorama. A phone's widest ordinary photo
// is 21:9 (2.33); its panorama mode writes 3:1 and wider.
const PanoramaMinAspect = 2.5

// ProjectionInfo says how a photo is projected, for a viewer to open it in a
// panorama or a sphere view instead of as a flat image.
type ProjectionInfo struct {
	// Kind is [ProjectionPanorama] or [ProjectionSphere].
	Kind string `json:"kind" enum:"panorama,sphere"`
	// CoverTop and CoverBottom are, for a sphere, how far down the full
	// sphere's height the image starts and ends, from 0 at the zenith to 1 at
	// the nadir: a phone's photo sphere often leaves out the sky and the
	// ground. 0 and 1 for a sphere the image covers top to bottom, and for a
	// panorama.
	CoverTop    float64 `json:"coverTop"`
	CoverBottom float64 `json:"coverBottom"`
}

// DetectProjection reads how a photo is projected from its decoded metadata
// alone, never its pixels. It returns nil for a flat photo.
//
// An equirectangular GPano:ProjectionType marks a sphere, unless the image
// covers only part of the sphere's width: that is a panorama with Photo
// Sphere tags. Any other GPano projection, cylindrical say, is a panorama
// too. Without the tags, a photo wider than [PanoramaMinAspect] once its
// EXIF orientation is applied is a panorama. A 2:1 photo without the tags is
// left flat: plenty of ordinary photos are cropped to 2:1.
func DetectProjection(data *ExifData) *ProjectionInfo {
	if data == nil {
		return nil
	}
	g := data.GPano
	fullWidth := g.CroppedWidth == 0 || g.CroppedWidth >= g.FullWidth
	if g.ProjectionType == "equirectangular" && fullWidth {
		info := &ProjectionInfo{Kind: ProjectionSphere, CoverTop: 0, CoverBottom: 1}
		if g.FullHeight > 0 && g.CroppedHeight > 0 && g.CroppedTop+g.CroppedHeight <= g.FullHeight {
			info.CoverTop = RoundTo(float64(g.CroppedTop)/float64(g.FullHeight), 4)
			info.CoverBottom = RoundTo(float64(g.CroppedTop+g.CroppedHeight)/float64(g.FullHeight), 4)
		}
		return info
	}
	w, h := data.Width, data.Height
	// Orientations 5 to 8 turn the image a quarter, so a tall file shows wide.
	if data.Orientation >= 5 && data.Orientation <= 8 {
		w, h = h, w
	}
	if g.ProjectionType != "" || (h > 0 && float64(w)/float64(h) > PanoramaMinAspect) {
		return &ProjectionInfo{Kind: ProjectionPanorama, CoverTop: 0, CoverBottom: 1}
	}
	return nil
}

// ErrNoMapTile is a tile the Quark's offline tile pack does not hold, or a
// z/x/y that names no tile at all.
var ErrNoMapTile = errors.New("no such map tile")

// MaxMapTileZoom is the deepest zoom level a tile is looked up at, the
// deepest OpenStreetMap's tiles go.
const MaxMapTileZoom = 19

// MapTilesDir is where the Quark's offline map tile pack lives (#3557): a
// standard z/x/y.png tree under the data directory, beside the user's files
// and never among them. The Locations view's map draws from it by default,
// so no third party learns which area is being looked at.
func MapTilesDir() string {
	return filepath.Join(storageutil.GetDataDir(), "maps", "tiles")
}

// OpenMapTileParams names one tile of the pack, as the URL spells it.
type OpenMapTileParams struct {
	// Dir is the tile pack's root; empty means [MapTilesDir].
	Dir     string
	Z, X, Y string
}

// OpenMapTileResult is an open tile. The caller closes Reader.
type OpenMapTileResult struct {
	Reader io.ReadCloser
	Size   int64
}

// OpenMapTile opens one PNG tile of the offline pack. z, x and y must be
// plain decimal numbers naming a tile that exists at that zoom, so nothing
// but a file inside the pack can be named; anything else, or a tile the
// pack lacks, is [ErrNoMapTile].
func OpenMapTile(params OpenMapTileParams) (OpenMapTileResult, error) {
	z, zErr := strconv.Atoi(params.Z)
	x, xErr := strconv.Atoi(params.X)
	y, yErr := strconv.Atoi(params.Y)
	if zErr != nil || xErr != nil || yErr != nil || z < 0 || z > MaxMapTileZoom {
		return OpenMapTileResult{}, ErrNoMapTile
	}
	if side := 1 << z; x < 0 || y < 0 || x >= side || y >= side {
		return OpenMapTileResult{}, ErrNoMapTile
	}
	dir := params.Dir
	if dir == "" {
		dir = MapTilesDir()
	}
	path := filepath.Join(dir, strconv.Itoa(z), strconv.Itoa(x), strconv.Itoa(y)+".png")
	f, err := os.Open(path)
	if err != nil {
		if storageutil.IsNotExist(err) {
			return OpenMapTileResult{}, ErrNoMapTile
		}
		return OpenMapTileResult{}, fmt.Errorf("open map tile: %w", err)
	}
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		_ = f.Close()
		return OpenMapTileResult{}, ErrNoMapTile
	}
	return OpenMapTileResult{Reader: f, Size: info.Size()}, nil
}

// Place is a city or town from the embedded table.
type Place struct {
	// Name is the place's own name, such as "Paris".
	Name string
	// Region is the state, province or the like it is in, such as "Oregon".
	// Empty when the table has none.
	Region string
	// Country is the name of the country it is in, such as "France".
	Country string
	// Latitude and Longitude are where the place is, to two decimals.
	Latitude  float64
	Longitude float64
}

// regionCountries are the countries whose places are named with their region,
// spelled as in the table. It is a list and not every country because the
// table's regions elsewhere can be boroughs (London is in "Westminster"), cut
// short (as some in Brazil are) or out of date ("Orissa").
var regionCountries = map[string]bool{
	"United States of America": true,
	"Canada":                   true,
	"Australia":                true,
}

// Label is how a person reads the place: "Paris, France", or
// "Portland, Oregon, United States of America" in one of regionCountries.
func (p Place) Label() string {
	if p.Region != "" && regionCountries[p.Country] {
		return p.Name + ", " + p.Region + ", " + p.Country
	}
	return p.Name + ", " + p.Country
}

// Nearest is the place in the table closest to lat, lon, by great-circle
// distance. ok is false when none lies within maxDistanceKm (out at sea, in
// a wilderness far from any town), when the position is not on the globe,
// and when the table cannot be read.
func Nearest(lat, lon float64) (place Place, ok bool) {
	if !onGlobe(lat, lon) {
		return Place{}, false
	}
	places, err := table()
	if err != nil {
		return Place{}, false
	}
	best, bestKm := -1, maxDistanceKm
	for i, p := range places {
		// A degree of latitude is never shorter than kmPerDegree, so a place
		// further north or south than that band cannot be close enough, and
		// the trigonometry is skipped for nearly the whole table.
		if math.Abs(p.Latitude-lat)*kmPerDegree > maxDistanceKm {
			continue
		}
		if km := distanceKm(lat, lon, p.Latitude, p.Longitude); km <= bestKm {
			best, bestKm = i, km
		}
	}
	if best < 0 {
		return Place{}, false
	}
	return places[best], true
}

// maxDistanceKm is how far a photo can be from the nearest place in the table
// and still be named after it. Past it the name would mislead more than help,
// and the viewer shows coordinates instead.
const maxDistanceKm = 100.0

// earthRadiusKm is the mean radius of the Earth.
const earthRadiusKm = 6371.0

// kmPerDegree is the length of one degree of latitude on that sphere.
const kmPerDegree = earthRadiusKm * math.Pi / 180

// placesGz is the place table: one place per line, latitude, longitude, name,
// region and country separated by tabs, gzip-compressed.
//
//go:embed places.tsv.gz
var placesGz []byte

// loaded holds the parsed table, read once on the first lookup and kept:
// about 7,300 small structs.
var loaded struct {
	once   sync.Once
	places []Place
	err    error
}

// table is the embedded place table, parsed on first use.
func table() ([]Place, error) {
	loaded.once.Do(func() {
		loaded.places, loaded.err = parse(placesGz)
	})
	return loaded.places, loaded.err
}

// parse reads a gzip-compressed place table. Its size is fixed at build time,
// not by a user, so it is read whole.
func parse(gz []byte) ([]Place, error) {
	zr, err := gzip.NewReader(bytes.NewReader(gz))
	if err != nil {
		return nil, fmt.Errorf("open place table: %w", err)
	}
	defer func() { _ = zr.Close() }()
	var places []Place
	scanner := bufio.NewScanner(zr)
	for line := 1; scanner.Scan(); line++ {
		fields := strings.Split(scanner.Text(), "\t")
		if len(fields) != 5 {
			return nil, fmt.Errorf("place table line %d: %d fields, want 5", line, len(fields))
		}
		lat, latErr := strconv.ParseFloat(fields[0], 64)
		lon, lonErr := strconv.ParseFloat(fields[1], 64)
		if latErr != nil || lonErr != nil || !onGlobe(lat, lon) {
			return nil, fmt.Errorf("place table line %d: bad position %q, %q", line, fields[0], fields[1])
		}
		places = append(places, Place{Name: fields[2], Region: fields[3], Country: fields[4], Latitude: lat, Longitude: lon})
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read place table: %w", err)
	}
	return places, nil
}

// onGlobe is whether lat, lon is a finite position within ±90 and ±180.
func onGlobe(lat, lon float64) bool {
	return lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180
}

// distanceKm is the great-circle distance between two positions, by the
// haversine formula.
func distanceKm(lat1, lon1, lat2, lon2 float64) float64 {
	rad := math.Pi / 180
	dLat := (lat2 - lat1) * rad
	dLon := (lon2 - lon1) * rad
	a := math.Sin(dLat/2)*math.Sin(dLat/2) +
		math.Cos(lat1*rad)*math.Cos(lat2*rad)*math.Sin(dLon/2)*math.Sin(dLon/2)
	return 2 * earthRadiusKm * math.Asin(math.Min(1, math.Sqrt(a)))
}

// position is where one photo was taken.
type position struct {
	lat, lon float64
}

// photoPositions is every photo's position: the one the index read from its
// EXIF, replaced by its location edit when it has one (#4175). A photo
// whose location was removed has no position. overridden names every photo
// with an edit, so a removed location is not counted as waiting for
// the index.
func photoPositions(ctx context.Context, q db.Querier) (map[DuplicatePhoto]position, map[DuplicatePhoto]bool, error) {
	locations, err := q.ListPhotoLocations(ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("list photo locations: %w", err)
	}
	edits, err := q.ListPhotoLocationEdits(ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("list photo location edits: %w", err)
	}
	positions := make(map[DuplicatePhoto]position, len(locations)+len(edits))
	for _, row := range locations {
		positions[DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}] = position{
			lat: row.Latitude.Float64, lon: row.Longitude.Float64,
		}
	}
	overridden := make(map[DuplicatePhoto]bool, len(edits))
	for _, row := range edits {
		key := DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}
		overridden[key] = true
		if row.LocationState != LocationStateSet || !row.Latitude.Valid || !row.Longitude.Valid {
			delete(positions, key)
			continue
		}
		positions[key] = position{lat: row.Latitude.Float64, lon: row.Longitude.Float64}
	}
	return positions, overridden, nil
}
