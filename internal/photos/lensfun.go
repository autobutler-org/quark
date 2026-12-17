package photos

import (
	"encoding/xml"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// Supported lensfun distortion and vignetting model identifiers (#4510).
const (
	LensDistortionModelPoly3  = "poly3"
	LensDistortionModelPoly5  = "poly5"
	LensDistortionModelPTLens = "ptlens"
	LensVignettingModelPA     = "pa"

	// defaultLensAspectRatio is lensfun's default sensor aspect ratio (3:2)
	// when a <lens> element does not declare <aspect-ratio>.
	defaultLensAspectRatio = 1.5
	// defaultVignettingDistance is the focus distance (in meters) used when
	// EXIF does not carry subject distance, matching lensfun's own infinity default.
	defaultVignettingDistance = 1000.0
	// maxLensfunXMLBytes bounds a single lensfun XML file read from disk.
	maxLensfunXMLBytes = 16 << 20
	// maxLensScale bounds the coordinate scale factor accepted in Geometry.Validate.
	maxLensScale = 20.0
	// maxLensCoefficient bounds individual polynomial coefficients accepted in Geometry.Validate.
	maxLensCoefficient = 10.0
	// minVignetteDenominator prevents division by zero or sign inversion on
	// extreme corners in the pa vignetting model.
	minVignetteDenominator = 1e-4
	// cropMatchTolerance lets a lens calibrated at 1.613 match a 1.6 body.
	cropMatchTolerance = 1.01
)

// LensDistortion is one lensfun distortion model's parameters for a single
// focal length. Scale converts Quark's half-diagonal radius r_q to the
// calibration frame's half-shorter-side radius: r_h = Scale * r_q.
type LensDistortion struct {
	Model string  `json:"model" enum:"poly3,poly5,ptlens"`
	K1    float64 `json:"k1,omitempty"`
	K2    float64 `json:"k2,omitempty"`
	A     float64 `json:"a,omitempty"`
	B     float64 `json:"b,omitempty"`
	C     float64 `json:"c,omitempty"`
	Scale float64 `json:"scale"`
}

// IsIdentity reports whether d leaves every pixel where it is.
func (d *LensDistortion) IsIdentity() bool {
	if d == nil {
		return true
	}
	switch d.Model {
	case LensDistortionModelPoly3:
		return d.K1 == 0
	case LensDistortionModelPoly5:
		return d.K1 == 0 && d.K2 == 0
	case LensDistortionModelPTLens:
		return d.A == 0 && d.B == 0 && d.C == 0
	default:
		return true
	}
}

// Validate reports whether d can be evaluated safely.
func (d *LensDistortion) Validate() error {
	if d == nil {
		return nil
	}
	switch d.Model {
	case LensDistortionModelPoly3, LensDistortionModelPoly5, LensDistortionModelPTLens:
	default:
		return fmt.Errorf("%w: unknown lens distortion model %q", ErrInvalidGeometry, d.Model)
	}
	if !isFinite(d.Scale) || d.Scale <= 0 || d.Scale > maxLensScale {
		return fmt.Errorf("%w: lens distortion scale must be between 0 and %g", ErrInvalidGeometry, maxLensScale)
	}
	for name, v := range map[string]float64{
		"k1": d.K1, "k2": d.K2, "a": d.A, "b": d.B, "c": d.C,
	} {
		if !isFinite(v) || math.Abs(v) > maxLensCoefficient {
			return fmt.Errorf("%w: lens distortion %s out of range", ErrInvalidGeometry, name)
		}
	}
	return nil
}

// LensVignetting is a lensfun "pa" (Pablo D'Angelo) vignetting model's
// parameters for a single focal length and aperture. Scale converts Quark's
// half-diagonal radius r_q to the calibration frame's half-diagonal radius:
// r_v = Scale * r_q.
type LensVignetting struct {
	Model string  `json:"model" enum:"pa"`
	K1    float64 `json:"k1,omitempty"`
	K2    float64 `json:"k2,omitempty"`
	K3    float64 `json:"k3,omitempty"`
	Scale float64 `json:"scale"`
}

// IsIdentity reports whether v leaves every pixel's brightness unchanged.
func (v *LensVignetting) IsIdentity() bool {
	return v == nil || (v.K1 == 0 && v.K2 == 0 && v.K3 == 0)
}

// Validate reports whether v can be evaluated safely.
func (v *LensVignetting) Validate() error {
	if v == nil {
		return nil
	}
	if v.Model != LensVignettingModelPA {
		return fmt.Errorf("%w: unknown lens vignetting model %q", ErrInvalidGeometry, v.Model)
	}
	if !isFinite(v.Scale) || v.Scale <= 0 || v.Scale > maxLensScale {
		return fmt.Errorf("%w: lens vignetting scale must be between 0 and %g", ErrInvalidGeometry, maxLensScale)
	}
	for name, val := range map[string]float64{"k1": v.K1, "k2": v.K2, "k3": v.K3} {
		if !isFinite(val) || math.Abs(val) > maxLensCoefficient {
			return fmt.Errorf("%w: lens vignetting %s out of range", ErrInvalidGeometry, name)
		}
	}
	return nil
}

// LensProfile is an automatic lens correction resolved offline from the
// external lensfun XML database for a photo's EXIF camera, lens, focal length,
// and aperture (#4510).
type LensProfile struct {
	// Name is the matched lens's human-readable name shown in the editor.
	Name       string          `json:"name,omitempty"`
	Distortion *LensDistortion `json:"distortion,omitempty"`
	Vignetting *LensVignetting `json:"vignetting,omitempty"`
}

// IsIdentity reports whether p carries neither distortion nor vignetting to apply.
func (p *LensProfile) IsIdentity() bool {
	if p == nil {
		return true
	}
	return p.Distortion.IsIdentity() && p.Vignetting.IsIdentity()
}

// Validate reports whether p's distortion and vignetting models are valid.
func (p *LensProfile) Validate() error {
	if p == nil {
		return nil
	}
	if err := p.Distortion.Validate(); err != nil {
		return err
	}
	return p.Vignetting.Validate()
}

func isFinite(v float64) bool {
	return !math.IsNaN(v) && !math.IsInf(v, 0)
}

// LensfunSource loads the external lensfun XML database lazily once and
// matches photos against it. The XML files are CC-BY-SA 3.0 and live beside
// the binary rather than embedded in it.
type LensfunSource struct {
	// Dir overrides the search order when non-empty.
	Dir string

	once sync.Once
	db   *LensfunDB
}

// NewLensfunSource returns a LensfunSource reading from dir (or the default
// search locations beside the binary when dir is empty).
func NewLensfunSource(dir string) *LensfunSource {
	return &LensfunSource{Dir: dir}
}

// NewLensfunSourceWithDB returns a LensfunSource backed by an already-loaded
// LensfunDB, for tests.
func NewLensfunSourceWithDB(db *LensfunDB) *LensfunSource {
	s := &LensfunSource{db: db}
	s.once.Do(func() {})
	return s
}

// DB returns the loaded lensfun database, or nil when no XML files were found.
func (s *LensfunSource) DB() *LensfunDB {
	if s == nil {
		return nil
	}
	s.once.Do(func() {
		dir := s.Dir
		if dir == "" {
			dir = defaultLensfunDir()
		}
		if dir == "" {
			return
		}
		loaded, err := LoadLensfunDir(dir)
		if err != nil {
			return
		}
		s.db = loaded
	})
	return s.db
}

// Match resolves the lensfun correction for exif, returning nil when no
// profile matches or no database is available.
func (s *LensfunSource) Match(exif *ExifData) *LensProfile {
	if s == nil || exif == nil || exif.FocalLength <= 0 || (exif.Make == "" && exif.Model == "") {
		return nil
	}
	db := s.DB()
	if db == nil {
		return nil
	}
	return db.Match(exif)
}

// defaultLensfunDir locates the external lensfun XML directory without touching
// user files: QUARK_LENSFUN_DIR first, then beside the binary, FHS share next
// to the binary, the Quark data directory, and the repository's data/lensfun.
func defaultLensfunDir() string {
	if envDir := strings.TrimSpace(os.Getenv("QUARK_LENSFUN_DIR")); envDir != "" {
		if hasXMLFiles(envDir) {
			return envDir
		}
		return ""
	}
	var candidates []string
	if exe, err := os.Executable(); err == nil {
		if resolved, err := filepath.EvalSymlinks(exe); err == nil {
			exe = resolved
		}
		exeDir := filepath.Dir(exe)
		candidates = append(candidates,
			filepath.Join(exeDir, "lensfun"),
			filepath.Join(exeDir, "..", "share", "quark", "lensfun"),
		)
	}
	candidates = append(candidates,
		filepath.Join(storageutil.GetDataDir(), "lensfun"),
		filepath.Join("data", "lensfun"),
	)
	for _, dir := range candidates {
		if hasXMLFiles(dir) {
			return dir
		}
	}
	return ""
}

func hasXMLFiles(dir string) bool {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	for _, e := range entries {
		if !e.IsDir() && strings.EqualFold(filepath.Ext(e.Name()), ".xml") {
			return true
		}
	}
	return false
}

// LensfunDB holds cameras, mounts, and lens calibrations parsed from lensfun
// XML files. Safe for concurrent reads once loaded.
type LensfunDB struct {
	mounts      map[string][]string
	compatCache map[string]map[string]struct{}
	cameras     []lensfunCamera
	lenses      []lensfunLens
	lensesByMnt map[string][]int
	finalized   bool
}

type lensfunCamera struct {
	makers     []string
	models     []string
	variant    string
	mount      string
	cropFactor float64
}

type lensfunLens struct {
	makers          []string
	models          []string
	displayName     string
	fixedLens       bool
	mounts          []string
	cropFactor      float64
	aspectRatio     float64
	focalMin        float64
	focalMax        float64
	distortions     []lensfunDistortionEntry
	vignetteEntries []lensfunVignettingEntry
}

type lensfunDistortionEntry struct {
	model string
	focal float64
	k1    float64
	k2    float64
	a     float64
	b     float64
	c     float64
}

type lensfunVignettingEntry struct {
	focal    float64
	aperture float64
	distance float64
	k1       float64
	k2       float64
	k3       float64
}

// XML wire structures matching lensfun-database.xsd.
type xmlLensDatabase struct {
	Mounts  []xmlMount  `xml:"mount"`
	Cameras []xmlCamera `xml:"camera"`
	Lenses  []xmlLens   `xml:"lens"`
}

type xmlMultiName struct {
	Lang  string `xml:"lang,attr"`
	Value string `xml:",chardata"`
}

type xmlMount struct {
	Names  []xmlMultiName `xml:"name"`
	Compat []string       `xml:"compat"`
}

type xmlCamera struct {
	Makers     []xmlMultiName `xml:"maker"`
	Models     []xmlMultiName `xml:"model"`
	Variant    string         `xml:"variant"`
	Mount      string         `xml:"mount"`
	CropFactor float64        `xml:"cropfactor"`
}

type xmlRange struct {
	Min   float64 `xml:"min,attr"`
	Max   float64 `xml:"max,attr"`
	Value float64 `xml:"value,attr"`
}

type xmlLens struct {
	Makers      []xmlMultiName `xml:"maker"`
	Models      []xmlMultiName `xml:"model"`
	Mounts      []string       `xml:"mount"`
	Focal       *xmlRange      `xml:"focal"`
	CropFactor  float64        `xml:"cropfactor"`
	AspectRatio string         `xml:"aspect-ratio"`
	Calibration xmlCalibration `xml:"calibration"`
}

type xmlCalibration struct {
	Distortions     []xmlDistortion `xml:"distortion"`
	VignetteEntries []xmlVignetting `xml:"vignetting"`
}

type xmlDistortion struct {
	Model string  `xml:"model,attr"`
	Focal float64 `xml:"focal,attr"`
	K1    float64 `xml:"k1,attr"`
	K2    float64 `xml:"k2,attr"`
	A     float64 `xml:"a,attr"`
	B     float64 `xml:"b,attr"`
	C     float64 `xml:"c,attr"`
}

type xmlVignetting struct {
	Model    string  `xml:"model,attr"`
	Focal    float64 `xml:"focal,attr"`
	Aperture float64 `xml:"aperture,attr"`
	Distance float64 `xml:"distance,attr"`
	K1       float64 `xml:"k1,attr"`
	K2       float64 `xml:"k2,attr"`
	K3       float64 `xml:"k3,attr"`
}

// LoadLensfunDir loads every .xml file in dir into one LensfunDB.
func LoadLensfunDir(dir string) (*LensfunDB, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var names []string
	for _, e := range entries {
		if !e.IsDir() && strings.EqualFold(filepath.Ext(e.Name()), ".xml") {
			names = append(names, e.Name())
		}
	}
	sort.Strings(names)
	db := newLensfunDB()
	for _, name := range names {
		full := filepath.Join(dir, name)
		f, err := os.Open(full)
		if err != nil {
			return nil, fmt.Errorf("open lensfun %s: %w", name, err)
		}
		loadErr := db.loadXML(io.LimitReader(f, maxLensfunXMLBytes))
		_ = f.Close()
		if loadErr != nil {
			return nil, fmt.Errorf("parse lensfun %s: %w", name, loadErr)
		}
	}
	db.finalize()
	return db, nil
}

// LoadLensfunXML parses one lensfun XML document into a ready-to-query LensfunDB.
func LoadLensfunXML(r io.Reader) (*LensfunDB, error) {
	db := newLensfunDB()
	if err := db.loadXML(r); err != nil {
		return nil, err
	}
	db.finalize()
	return db, nil
}

func newLensfunDB() *LensfunDB {
	return &LensfunDB{
		mounts: make(map[string][]string),
	}
}

func (db *LensfunDB) loadXML(r io.Reader) error {
	var doc xmlLensDatabase
	dec := xml.NewDecoder(r)
	dec.Strict = false
	if err := dec.Decode(&doc); err != nil {
		return err
	}

	for _, m := range doc.Mounts {
		primary := primaryMultiName(m.Names)
		if primary == "" {
			continue
		}
		key := normText(primary)
		for _, c := range m.Compat {
			if c = strings.TrimSpace(c); c != "" {
				db.mounts[key] = append(db.mounts[key], normText(c))
			}
		}
	}

	for _, c := range doc.Cameras {
		if c.CropFactor <= 0 || strings.TrimSpace(c.Mount) == "" {
			continue
		}
		makers := collectMultiNames(c.Makers)
		models := collectMultiNames(c.Models)
		if len(makers) == 0 || len(models) == 0 {
			continue
		}
		db.cameras = append(db.cameras, lensfunCamera{
			makers:     makers,
			models:     models,
			variant:    strings.TrimSpace(c.Variant),
			mount:      normText(c.Mount),
			cropFactor: c.CropFactor,
		})
	}

	for _, l := range doc.Lenses {
		var dists []lensfunDistortionEntry
		for _, d := range l.Calibration.Distortions {
			model := strings.ToLower(strings.TrimSpace(d.Model))
			if d.Focal <= 0 {
				continue
			}
			switch model {
			case LensDistortionModelPoly3, LensDistortionModelPoly5, LensDistortionModelPTLens:
				dists = append(dists, lensfunDistortionEntry{
					model: model, focal: d.Focal,
					k1: d.K1, k2: d.K2, a: d.A, b: d.B, c: d.C,
				})
			}
		}
		var vignetteEntries []lensfunVignettingEntry
		for _, v := range l.Calibration.VignetteEntries {
			if strings.ToLower(strings.TrimSpace(v.Model)) != LensVignettingModelPA || v.Focal <= 0 || v.Aperture <= 0 {
				continue
			}
			dist := v.Distance
			if dist <= 0 {
				dist = defaultVignettingDistance
			}
			vignetteEntries = append(vignetteEntries, lensfunVignettingEntry{
				focal: v.Focal, aperture: v.Aperture, distance: dist,
				k1: v.K1, k2: v.K2, k3: v.K3,
			})
		}
		if len(dists) == 0 && len(vignetteEntries) == 0 {
			continue
		}
		sort.Slice(dists, func(i, j int) bool { return dists[i].focal < dists[j].focal })

		mounts := make([]string, 0, len(l.Mounts))
		for _, m := range l.Mounts {
			if nm := normText(m); nm != "" {
				mounts = append(mounts, nm)
			}
		}
		if len(mounts) == 0 {
			continue
		}

		crop := l.CropFactor
		if crop <= 0 {
			crop = 1.0
		}
		aspect := parseAspectRatio(l.AspectRatio)
		var fMin, fMax float64
		if l.Focal != nil {
			if l.Focal.Value > 0 {
				fMin, fMax = l.Focal.Value, l.Focal.Value
			} else {
				fMin, fMax = l.Focal.Min, l.Focal.Max
			}
		}

		models := collectMultiNames(l.Models)
		fixed := false
		for _, mn := range l.Models {
			if strings.EqualFold(strings.TrimSpace(mn.Value), "fixed lens") {
				fixed = true
				break
			}
		}

		db.lenses = append(db.lenses, lensfunLens{
			makers:          collectMultiNames(l.Makers),
			models:          models,
			displayName:     lensDisplayName(l.Makers, l.Models),
			fixedLens:       fixed,
			mounts:          mounts,
			cropFactor:      crop,
			aspectRatio:     aspect,
			focalMin:        fMin,
			focalMax:        fMax,
			distortions:     dists,
			vignetteEntries: vignetteEntries,
		})
	}
	return nil
}

func (db *LensfunDB) finalize() {
	if db.finalized {
		return
	}
	db.lensesByMnt = make(map[string][]int)
	for i, l := range db.lenses {
		for _, m := range l.mounts {
			db.lensesByMnt[m] = append(db.lensesByMnt[m], i)
		}
	}
	db.compatCache = make(map[string]map[string]struct{}, len(db.mounts))
	for m := range db.mounts {
		db.compatCache[m] = db.resolveCompat(m)
	}
	db.finalized = true
}

func (db *LensfunDB) resolveCompat(mount string) map[string]struct{} {
	seen := map[string]struct{}{mount: {}}
	queue := []string{mount}
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		for _, next := range db.mounts[cur] {
			if _, ok := seen[next]; !ok {
				seen[next] = struct{}{}
				queue = append(queue, next)
			}
		}
	}
	return seen
}

func (db *LensfunDB) compatibleMounts(mount string) map[string]struct{} {
	if set, ok := db.compatCache[mount]; ok {
		return set
	}
	return map[string]struct{}{mount: {}}
}

// CameraCount reports how many cameras were loaded.
func (db *LensfunDB) CameraCount() int {
	if db == nil {
		return 0
	}
	return len(db.cameras)
}

// LensCount reports how many lenses with distortion or vignetting calibration
// were loaded.
func (db *LensfunDB) LensCount() int {
	if db == nil {
		return 0
	}
	return len(db.lenses)
}

// Match finds the lensfun profile matching exif and interpolates its distortion
// and vignetting coefficients for the photo's focal length and aperture,
// converting lensfun's normalization (half the shorter side, calibration crop
// factor) to Quark's half-diagonal coordinate system.
func (db *LensfunDB) Match(exif *ExifData) *LensProfile {
	if db == nil || exif == nil || exif.FocalLength <= 0 {
		return nil
	}
	cam, ok := db.matchCamera(exif.Make, exif.Model)
	if !ok {
		return nil
	}
	lens, ok := db.matchLens(cam, exif.LensModel, exif.FocalLength)
	if !ok {
		return nil
	}

	sDist := (lens.cropFactor / cam.cropFactor) * math.Hypot(lens.aspectRatio, 1)
	sVig := lens.cropFactor / cam.cropFactor

	dist := interpolateDistortion(lens.distortions, exif.FocalLength, sDist)
	var vig *LensVignetting
	if exif.Aperture > 0 {
		vig = interpolateVignetting(lens.vignetteEntries, exif.FocalLength, exif.Aperture, defaultVignettingDistance, sVig)
	}
	profile := &LensProfile{
		Name:       lens.displayName,
		Distortion: dist,
		Vignetting: vig,
	}
	if profile.IsIdentity() {
		return nil
	}
	return profile
}

func (db *LensfunDB) matchCamera(makeStr, modelStr string) (lensfunCamera, bool) {
	normModel := normText(modelStr)
	if normModel == "" {
		return lensfunCamera{}, false
	}
	normMake := normText(makeStr)
	canonMake := canonicalMaker(makeStr)

	bestScore := 0
	var best lensfunCamera
	for _, c := range db.cameras {
		if normMake != "" && !makerMatches(normMake, canonMake, c.makers) {
			continue
		}
		score := scoreCameraModel(normModel, normMake, c)
		if score > bestScore {
			bestScore = score
			best = c
		}
	}
	return best, bestScore > 0
}

func makerMatches(normMake, canonMake string, candidates []string) bool {
	for _, m := range candidates {
		nm := normText(m)
		if nm == normMake {
			return true
		}
		cm := canonicalMaker(m)
		if cm != "" && cm == canonMake {
			return true
		}
	}
	return false
}

func scoreCameraModel(normModel, normMake string, c lensfunCamera) int {
	strippedInput := stripMakerPrefix(normModel, normMake, c.makers)
	best := 0
	for _, m := range c.models {
		nm := normText(m)
		if nm == normModel {
			score := 100
			if c.variant == "" {
				score += 5
			}
			best = max(best, score)
		}
		if c.variant != "" {
			withVar := nm + " " + normText(c.variant)
			if withVar == normModel {
				best = max(best, 102)
			}
		}
		strippedCandidate := stripMakerPrefix(nm, normMake, c.makers)
		if strippedCandidate != "" && strippedCandidate == strippedInput {
			score := 90
			if c.variant == "" {
				score += 5
			}
			best = max(best, score)
		}
	}
	return best
}

func (db *LensfunDB) matchLens(cam lensfunCamera, lensModel string, focal float64) (lensfunLens, bool) {
	compat := db.compatibleMounts(cam.mount)
	seen := make(map[int]struct{})
	var candidates []int
	for mount := range compat {
		for _, idx := range db.lensesByMnt[mount] {
			if _, ok := seen[idx]; ok {
				continue
			}
			seen[idx] = struct{}{}
			l := &db.lenses[idx]
			if l.cropFactor > cam.cropFactor*cropMatchTolerance {
				continue
			}
			candidates = append(candidates, idx)
		}
	}
	if len(candidates) == 0 {
		return lensfunLens{}, false
	}

	normLens := normText(lensModel)
	if normLens == "" {
		return db.matchFixedLens(cam, candidates, focal)
	}

	inputSig := lensTokens(normLens)
	bestScore := 0
	bestCropDiff := math.Inf(1)
	bestIdx := -1

	for _, idx := range candidates {
		l := &db.lenses[idx]
		score := scoreLensModel(normLens, inputSig, l)
		if score == 0 {
			continue
		}
		if focalInLensRange(l, focal) {
			score += 10
		}
		if slices.Contains(l.mounts, cam.mount) {
			score += 5
		}
		cropDiff := math.Abs(l.cropFactor - cam.cropFactor)
		if score > bestScore || (score == bestScore && cropDiff < bestCropDiff) {
			bestScore = score
			bestCropDiff = cropDiff
			bestIdx = idx
		}
	}
	if bestIdx < 0 {
		return lensfunLens{}, false
	}
	return db.lenses[bestIdx], true
}

func (db *LensfunDB) matchFixedLens(cam lensfunCamera, candidates []int, focal float64) (lensfunLens, bool) {
	var direct []int
	for _, idx := range candidates {
		l := &db.lenses[idx]
		if !slices.Contains(l.mounts, cam.mount) {
			continue
		}
		if l.fixedLens || len(db.lensesByMnt[cam.mount]) == 1 {
			direct = append(direct, idx)
		}
	}
	if len(direct) == 0 {
		return lensfunLens{}, false
	}
	if len(direct) == 1 {
		return db.lenses[direct[0]], true
	}
	// Multiple fixed lenses on the same mount (for example, a phone with wide
	// and telephoto cameras): pick the one whose calibrated focal range fits best.
	bestIdx := -1
	bestDist := math.Inf(1)
	for _, idx := range direct {
		l := &db.lenses[idx]
		d := focalDistanceToLens(l, focal)
		if d < bestDist {
			bestDist = d
			bestIdx = idx
		}
	}
	if bestIdx < 0 {
		return lensfunLens{}, false
	}
	return db.lenses[bestIdx], true
}

func scoreLensModel(normInput string, inputSig lensSignature, l *lensfunLens) int {
	compactInput := compactLensName(normInput)
	best := 0

	for _, m := range l.models {
		nm := normText(m)
		if nm == normInput {
			return 1000
		}
		if compactLensName(nm) == compactInput {
			best = max(best, 950)
		}
		for _, mk := range l.makers {
			withMaker := normText(mk + " " + m)
			if withMaker == normInput {
				return 990
			}
			if compactLensName(withMaker) == compactInput {
				best = max(best, 940)
			}
		}
		strippedCandidate := stripMakerPrefix(nm, "", l.makers)
		strippedIn := stripMakerPrefix(normInput, "", l.makers)
		if strippedCandidate != "" && strippedCandidate == strippedIn {
			best = max(best, 930)
		}
		if compactLensName(strippedCandidate) == compactLensName(strippedIn) && compactLensName(strippedCandidate) != "" {
			best = max(best, 920)
		}

		candidateSig := lensTokens(nm)
		if s := compareLensSignatures(inputSig, candidateSig); s > best {
			best = s
		}
	}
	return best
}

type lensSignature struct {
	focalLengths []string
	apertures    []string
	tokens       map[string]struct{}
}

var (
	reFocalRange = regexp.MustCompile(`(\d+(?:\.\d+)?)\s*-\s*(\d+(?:\.\d+)?)\s*mm`)
	reFocalPrime = regexp.MustCompile(`(\d+(?:\.\d+)?)\s*mm`)
	reAperture   = regexp.MustCompile(`(?:f/|f|1:)(\d+(?:\.\d+)?)(?:\s*-\s*(?:f/|f)?(\d+(?:\.\d+)?))?`)
	reWordToken  = regexp.MustCompile(`[a-z0-9]+`)
)

func lensTokens(s string) lensSignature {
	sig := lensSignature{tokens: make(map[string]struct{})}
	if m := reFocalRange.FindStringSubmatch(s); m != nil {
		sig.focalLengths = []string{trimFloatStr(m[1]), trimFloatStr(m[2])}
	} else if m := reFocalPrime.FindStringSubmatch(s); m != nil {
		sig.focalLengths = []string{trimFloatStr(m[1])}
	}
	if m := reAperture.FindStringSubmatch(s); m != nil {
		sig.apertures = append(sig.apertures, trimFloatStr(m[1]))
		if m[2] != "" {
			sig.apertures = append(sig.apertures, trimFloatStr(m[2]))
		}
	}
	// Split prefix letters attached to focal numbers (e.g. "ef50mm" -> "ef", "50mm").
	spaced := regexp.MustCompile(`([a-z])(\d)`).ReplaceAllString(s, "$1 $2")
	for _, tok := range reWordToken.FindAllString(spaced, -1) {
		if tok == "mm" || tok == "f" {
			continue
		}
		sig.tokens[tok] = struct{}{}
	}
	return sig
}

func compareLensSignatures(in, candidate lensSignature) int {
	// Focal lengths must agree when both sides state them so a 35mm never
	// matches a 50mm.
	if len(in.focalLengths) > 0 && len(candidate.focalLengths) > 0 && !slices.Equal(in.focalLengths, candidate.focalLengths) {
		return 0
	}
	// Apertures must agree when both sides state them so an f/1.4 never
	// matches an f/1.8.
	if len(in.apertures) > 0 && len(candidate.apertures) > 0 && !slices.Equal(in.apertures, candidate.apertures) {
		return 0
	}
	if len(in.focalLengths) == 0 && len(in.apertures) == 0 {
		return 0
	}
	if len(in.tokens) == 0 || len(candidate.tokens) == 0 {
		return 0
	}
	shared := 0
	for tok := range in.tokens {
		if _, ok := candidate.tokens[tok]; ok {
			shared++
		}
	}
	if shared == 0 {
		return 0
	}
	recall := float64(shared) / float64(len(in.tokens))
	precision := float64(shared) / float64(len(candidate.tokens))
	if recall < 0.7 || precision < 0.5 {
		return 0
	}
	return int(math.Round(400*recall + 300*precision))
}

func focalInLensRange(l *lensfunLens, focal float64) bool {
	lo, hi := lensFocalBounds(l)
	if lo == 0 && hi == 0 {
		return false
	}
	return focal >= lo*0.95 && focal <= hi*1.05
}

func focalDistanceToLens(l *lensfunLens, focal float64) float64 {
	lo, hi := lensFocalBounds(l)
	if lo == 0 && hi == 0 {
		return math.Inf(1)
	}
	if focal < lo {
		return lo - focal
	}
	if focal > hi {
		return focal - hi
	}
	return 0
}

func lensFocalBounds(l *lensfunLens) (float64, float64) {
	if l.focalMin > 0 && l.focalMax > 0 {
		return l.focalMin, l.focalMax
	}
	lo, hi := math.Inf(1), 0.0
	for _, d := range l.distortions {
		lo = min(lo, d.focal)
		hi = max(hi, d.focal)
	}
	for _, v := range l.vignetteEntries {
		lo = min(lo, v.focal)
		hi = max(hi, v.focal)
	}
	if math.IsInf(lo, 1) {
		return 0, 0
	}
	return lo, hi
}

// interpolateDistortion evaluates the lens's distortion calibration at focal,
// linearly interpolating between the bracketing focal lengths and clamping
// outside the calibrated range.
func interpolateDistortion(entries []lensfunDistortionEntry, focal, scale float64) *LensDistortion {
	if len(entries) == 0 {
		return nil
	}
	if len(entries) == 1 || focal <= entries[0].focal {
		return distortionFromEntry(entries[0], scale)
	}
	last := entries[len(entries)-1]
	if focal >= last.focal {
		return distortionFromEntry(last, scale)
	}
	for i := 0; i < len(entries)-1; i++ {
		lo, hi := entries[i], entries[i+1]
		if focal < lo.focal || focal > hi.focal {
			continue
		}
		if hi.focal == lo.focal {
			return distortionFromEntry(lo, scale)
		}
		t := (focal - lo.focal) / (hi.focal - lo.focal)
		if lo.model == hi.model {
			return &LensDistortion{
				Model: lo.model,
				K1:    lerp(lo.k1, hi.k1, t),
				K2:    lerp(lo.k2, hi.k2, t),
				A:     lerp(lo.a, hi.a, t),
				B:     lerp(lo.b, hi.b, t),
				C:     lerp(lo.c, hi.c, t),
				Scale: scale,
			}
		}
		// poly3(k1) is identically ptlens(0, k1, 0), so mixed poly3/ptlens
		// entries interpolate cleanly in ptlens form.
		if (lo.model == LensDistortionModelPoly3 && hi.model == LensDistortionModelPTLens) ||
			(lo.model == LensDistortionModelPTLens && hi.model == LensDistortionModelPoly3) {
			loPT := toPTLens(lo)
			hiPT := toPTLens(hi)
			return &LensDistortion{
				Model: LensDistortionModelPTLens,
				A:     lerp(loPT.a, hiPT.a, t),
				B:     lerp(loPT.b, hiPT.b, t),
				C:     lerp(loPT.c, hiPT.c, t),
				Scale: scale,
			}
		}
		if t < 0.5 {
			return distortionFromEntry(lo, scale)
		}
		return distortionFromEntry(hi, scale)
	}
	return distortionFromEntry(last, scale)
}

func toPTLens(e lensfunDistortionEntry) lensfunDistortionEntry {
	if e.model == LensDistortionModelPoly3 {
		return lensfunDistortionEntry{model: LensDistortionModelPTLens, focal: e.focal, b: e.k1}
	}
	return e
}

func distortionFromEntry(e lensfunDistortionEntry, scale float64) *LensDistortion {
	return &LensDistortion{
		Model: e.model,
		K1:    e.k1,
		K2:    e.k2,
		A:     e.a,
		B:     e.b,
		C:     e.c,
		Scale: scale,
	}
}

// interpolateVignetting evaluates the lens's "pa" vignetting calibration at
// (focal, aperture, distance) by separable linear interpolation across
// 1/distance, aperture, and focal length.
func interpolateVignetting(entries []lensfunVignettingEntry, focal, aperture, distance, scale float64) *LensVignetting {
	if len(entries) == 0 {
		return nil
	}
	// Group by focal length.
	type focalGroup struct {
		focal   float64
		entries []lensfunVignettingEntry
	}
	sorted := make([]lensfunVignettingEntry, len(entries))
	copy(sorted, entries)
	sort.Slice(sorted, func(i, j int) bool {
		if sorted[i].focal != sorted[j].focal {
			return sorted[i].focal < sorted[j].focal
		}
		if sorted[i].aperture != sorted[j].aperture {
			return sorted[i].aperture < sorted[j].aperture
		}
		return sorted[i].distance < sorted[j].distance
	})
	var groups []focalGroup
	for _, e := range sorted {
		if len(groups) == 0 || groups[len(groups)-1].focal != e.focal {
			groups = append(groups, focalGroup{focal: e.focal})
		}
		groups[len(groups)-1].entries = append(groups[len(groups)-1].entries, e)
	}

	evalAtFocal := func(g focalGroup) [3]float64 {
		return interpolateVigAperture(g.entries, aperture, distance)
	}

	var k [3]float64
	switch {
	case len(groups) == 1 || focal <= groups[0].focal:
		k = evalAtFocal(groups[0])
	case focal >= groups[len(groups)-1].focal:
		k = evalAtFocal(groups[len(groups)-1])
	default:
		for i := 0; i < len(groups)-1; i++ {
			lo, hi := groups[i], groups[i+1]
			if focal >= lo.focal && focal <= hi.focal {
				t := (focal - lo.focal) / (hi.focal - lo.focal)
				kLo, kHi := evalAtFocal(lo), evalAtFocal(hi)
				k = lerp3(kLo, kHi, t)
				break
			}
		}
	}
	return &LensVignetting{
		Model: LensVignettingModelPA,
		K1:    k[0],
		K2:    k[1],
		K3:    k[2],
		Scale: scale,
	}
}

func interpolateVigAperture(entries []lensfunVignettingEntry, aperture, distance float64) [3]float64 {
	type apGroup struct {
		aperture float64
		entries  []lensfunVignettingEntry
	}
	var groups []apGroup
	for _, e := range entries {
		if len(groups) == 0 || groups[len(groups)-1].aperture != e.aperture {
			groups = append(groups, apGroup{aperture: e.aperture})
		}
		groups[len(groups)-1].entries = append(groups[len(groups)-1].entries, e)
	}
	if len(groups) == 1 || aperture <= groups[0].aperture {
		return interpolateVigDistance(groups[0].entries, distance)
	}
	last := groups[len(groups)-1]
	if aperture >= last.aperture {
		return interpolateVigDistance(last.entries, distance)
	}
	for i := 0; i < len(groups)-1; i++ {
		lo, hi := groups[i], groups[i+1]
		if aperture >= lo.aperture && aperture <= hi.aperture {
			t := (aperture - lo.aperture) / (hi.aperture - lo.aperture)
			return lerp3(
				interpolateVigDistance(lo.entries, distance),
				interpolateVigDistance(hi.entries, distance),
				t,
			)
		}
	}
	return interpolateVigDistance(last.entries, distance)
}

func interpolateVigDistance(entries []lensfunVignettingEntry, distance float64) [3]float64 {
	if len(entries) == 1 || distance <= entries[0].distance {
		e := entries[0]
		return [3]float64{e.k1, e.k2, e.k3}
	}
	last := entries[len(entries)-1]
	if distance >= last.distance {
		return [3]float64{last.k1, last.k2, last.k3}
	}
	invD := 1.0 / distance
	for i := 0; i < len(entries)-1; i++ {
		lo, hi := entries[i], entries[i+1]
		if distance >= lo.distance && distance <= hi.distance {
			invLo, invHi := 1.0/lo.distance, 1.0/hi.distance
			t := (invD - invLo) / (invHi - invLo)
			return lerp3([3]float64{lo.k1, lo.k2, lo.k3}, [3]float64{hi.k1, hi.k2, hi.k3}, t)
		}
	}
	return [3]float64{last.k1, last.k2, last.k3}
}

func lerp(a, b, t float64) float64 { return a + (b-a)*t }

func lerp3(a, b [3]float64, t float64) [3]float64 {
	return [3]float64{lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)}
}

func primaryMultiName(names []xmlMultiName) string {
	for _, n := range names {
		if n.Lang == "" {
			if s := strings.TrimSpace(n.Value); s != "" {
				return s
			}
		}
	}
	for _, n := range names {
		if s := strings.TrimSpace(n.Value); s != "" {
			return s
		}
	}
	return ""
}

func collectMultiNames(names []xmlMultiName) []string {
	out := make([]string, 0, len(names))
	for _, n := range names {
		if s := strings.TrimSpace(n.Value); s != "" && !slices.Contains(out, s) {
			out = append(out, s)
		}
	}
	return out
}

func lensDisplayName(makers, models []xmlMultiName) string {
	// Prefer the primary (untagged) EXIF lens name; lensfun sets lang="en" to
	// "fixed lens" on compact/phone lenses where the untagged name is far more
	// informative (e.g. "iPhone XS back camera 4.25mm f/1.8").
	model := primaryMultiName(models)
	if model == "" {
		return ""
	}
	maker := ""
	for _, m := range makers {
		if m.Lang == "en" {
			maker = strings.TrimSpace(m.Value)
			break
		}
	}
	if maker == "" {
		maker = primaryMultiName(makers)
	}
	if maker != "" && !strings.HasPrefix(strings.ToLower(model), strings.ToLower(maker)) {
		return maker + " " + model
	}
	return model
}

func parseAspectRatio(raw string) float64 {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return defaultLensAspectRatio
	}
	if a, b, ok := strings.Cut(raw, ":"); ok {
		num, err1 := strconv.ParseFloat(strings.TrimSpace(a), 64)
		den, err2 := strconv.ParseFloat(strings.TrimSpace(b), 64)
		if err1 == nil && err2 == nil && num > 0 && den > 0 {
			if num < den {
				return den / num
			}
			return num / den
		}
		return defaultLensAspectRatio
	}
	if v, err := strconv.ParseFloat(raw, 64); err == nil && v > 0 {
		if v < 1 {
			return 1 / v
		}
		return v
	}
	return defaultLensAspectRatio
}

func normText(s string) string {
	return strings.ToLower(strings.Join(strings.Fields(s), " "))
}

var makerNoise = map[string]struct{}{
	"inc": {}, "inc.": {}, "corp": {}, "corp.": {}, "corporation": {},
	"co": {}, "co.": {}, "co.,": {}, "ltd": {}, "ltd.": {},
	"imaging": {}, "optical": {}, "camera": {}, "electronics": {}, "electronic": {},
	"company": {}, "industries": {}, "technology": {}, "mobile": {},
}

func canonicalMaker(s string) string {
	fields := strings.Fields(strings.ToLower(s))
	var kept []string
	for _, f := range fields {
		f = strings.Trim(f, ",.")
		if _, drop := makerNoise[f]; drop {
			continue
		}
		if f != "" {
			kept = append(kept, f)
		}
	}
	return strings.Join(kept, " ")
}

func stripMakerPrefix(model, extraMaker string, makers []string) string {
	candidates := make([]string, 0, len(makers)*2+2)
	if extraMaker != "" {
		candidates = append(candidates, normText(extraMaker), canonicalMaker(extraMaker))
	}
	for _, m := range makers {
		candidates = append(candidates, normText(m), canonicalMaker(m))
	}
	for _, prefix := range candidates {
		if prefix == "" {
			continue
		}
		if rest, ok := strings.CutPrefix(model, prefix+" "); ok {
			return strings.TrimSpace(rest)
		}
	}
	return model
}

func compactLensName(s string) string {
	s = strings.ReplaceAll(s, "f/", "f")
	s = strings.ReplaceAll(s, "1:", "f")
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '.' {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func trimFloatStr(s string) string {
	f, err := strconv.ParseFloat(s, 64)
	if err != nil {
		return s
	}
	return strconv.FormatFloat(f, 'f', -1, 64)
}
