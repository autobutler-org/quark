package music

// cspell:ignore dateadded addedat lastplayed playcount durationsec

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// SmartPlaylistExtension is the portable JSON rule file extension stored
	// beside .m3u8 files in users/<username>/Playlists/.
	SmartPlaylistExtension = ".nsp"

	// SmartPlaylistContentType is the MIME type written on .nsp files.
	SmartPlaylistContentType = "application/json; charset=utf-8"

	// MaxSmartPlaylistBytes bounds a .nsp rule file on disk or in requests.
	MaxSmartPlaylistBytes = 64 << 10

	// PlaylistKindStatic identifies a static .m3u8 playlist in unified listings.
	PlaylistKindStatic = "static"
	// PlaylistKindSmart identifies a rule-backed .nsp smart playlist.
	PlaylistKindSmart = "smart"

	smartPlaylistDefaultPageLimit = 100
	smartPlaylistMaxPageLimit     = 200
	smartPlaylistPreviewMaxLimit  = 50
)

// Smart playlist domain error sentinels.
var (
	// ErrInvalidSmartPlaylist reports a malformed or disallowed rule specification.
	ErrInvalidSmartPlaylist = errors.New("invalid smart playlist rules")
	// ErrSmartPlaylistNotFound reports that the caller has no smart playlist with that name.
	ErrSmartPlaylistNotFound = errors.New("smart playlist not found")
	// ErrSmartPlaylistTooLarge reports a .nsp file exceeding MaxSmartPlaylistBytes.
	ErrSmartPlaylistTooLarge = errors.New("smart playlist file is too large")
)

// SmartPlaylistTrack is one evaluated track returned by a smart playlist,
// combining music library metadata with the caller's listening state.
type SmartPlaylistTrack struct {
	Track
	PlayCount    int64      `json:"playCount"`
	LastPlayedAt *time.Time `json:"lastPlayedAt,omitempty"`
	Rating       int        `json:"rating"`
	Loved        bool       `json:"loved"`
	AddedAt      time.Time  `json:"addedAt"`
}

// SmartPlaylistDetail is one smart playlist's rules, plain-language summary,
// and one paginated slice of evaluated readable tracks.
type SmartPlaylistDetail struct {
	Name        string               `json:"name"`
	UpdatedAt   time.Time            `json:"updatedAt"`
	Spec        db.SmartPlaylistSpec `json:"spec"`
	RuleSummary string               `json:"ruleSummary"`
	Total       int                  `json:"total"`
	Offset      int                  `json:"offset"`
	Limit       int                  `json:"limit"`
	Seed        int64                `json:"seed"`
	DurationMs  int64                `json:"durationMs"`
	Tracks      []SmartPlaylistTrack `json:"tracks"`
}

// SmartPlaylistPreviewResult is the live match count and sample tracks for an
// unsaved smart playlist rule draft.
type SmartPlaylistPreviewResult struct {
	Total       int                  `json:"total"`
	RuleSummary string               `json:"ruleSummary"`
	DurationMs  int64                `json:"durationMs"`
	Tracks      []SmartPlaylistTrack `json:"tracks"`
}

// TrackRatingResult reports the caller's updated rating and favorite state for
// a single readable audio track.
type TrackRatingResult struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
	Rating  int    `json:"rating"`
	Loved   bool   `json:"loved"`
}

// SmartPlaylistPath returns the canonical files-namespace path of username's
// smart playlist file: users/<username>/Playlists/<name>.nsp.
func SmartPlaylistPath(username, name string) (string, error) {
	if !validUsernameSegment(username) {
		return "", ErrInvalidPlaylistName
	}
	cleanName, err := ValidatePlaylistName(name)
	if err != nil {
		return "", err
	}
	return path.Join(PlaylistsDir(username), cleanName+SmartPlaylistExtension), nil
}

func smartPlaylistNameFromFilename(filename string) (string, bool) {
	if !strings.HasSuffix(strings.ToLower(filename), SmartPlaylistExtension) {
		return "", false
	}
	name := filename[:len(filename)-len(SmartPlaylistExtension)]
	if _, err := ValidatePlaylistName(name); err != nil {
		return "", false
	}
	return name, true
}

// NormalizeSmartPlaylistSpec applies canonical defaults (version 1, match
// "all", default track limit) and validates against the SQL compiler allowlist.
func NormalizeSmartPlaylistSpec(spec db.SmartPlaylistSpec) (db.SmartPlaylistSpec, error) {
	if spec.Version == 0 {
		spec.Version = 1
	}
	spec.Match = strings.ToLower(strings.TrimSpace(spec.Match))
	if spec.Match == "" {
		spec.Match = "all"
	}
	if spec.Rules == nil {
		spec.Rules = []db.SmartPlaylistNode{}
	}
	if spec.Limit.Tracks == 0 {
		spec.Limit.Tracks = db.SmartPlaylistDefaultLimit
	}
	if spec.Sort.Field == "" {
		spec.Sort.Field = "albumOrder"
	}
	if spec.Sort.Order == "" {
		switch spec.Sort.Field {
		case "addedAt", "lastPlayed", "playCount", "rating":
			spec.Sort.Order = "desc"
		default:
			spec.Sort.Order = "asc"
		}
	}
	if err := db.ValidateSmartPlaylistSpec(spec); err != nil {
		return db.SmartPlaylistSpec{}, fmt.Errorf("%w: %v", ErrInvalidSmartPlaylist, err)
	}
	return spec, nil
}

// ParseSmartPlaylist reads a .nsp smart playlist file from r, accepting both
// Quark's v1 schema and Navidrome's .nsp subset, bounded to
// MaxSmartPlaylistBytes.
func ParseSmartPlaylist(r io.Reader) (db.SmartPlaylistSpec, error) {
	limited := &io.LimitedReader{R: r, N: MaxSmartPlaylistBytes + 1}
	data, err := io.ReadAll(limited)
	if err != nil {
		return db.SmartPlaylistSpec{}, fmt.Errorf("read smart playlist: %w", err)
	}
	if len(data) > MaxSmartPlaylistBytes {
		return db.SmartPlaylistSpec{}, ErrSmartPlaylistTooLarge
	}
	data = bytes.TrimPrefix(data, []byte{0xef, 0xbb, 0xbf})
	data = bytes.TrimSpace(data)
	if len(data) == 0 {
		return db.SmartPlaylistSpec{}, fmt.Errorf("%w: empty file", ErrInvalidSmartPlaylist)
	}

	var probe map[string]json.RawMessage
	if err := json.Unmarshal(data, &probe); err != nil {
		return db.SmartPlaylistSpec{}, fmt.Errorf("%w: malformed JSON", ErrInvalidSmartPlaylist)
	}

	// Detect Navidrome .nsp syntax ("all"/"any" at top level without "rules").
	_, hasAll := probe["all"]
	_, hasAny := probe["any"]
	_, hasRules := probe["rules"]
	if (hasAll || hasAny) && !hasRules {
		spec, err := parseNavidromeNSP(probe)
		if err != nil {
			return db.SmartPlaylistSpec{}, err
		}
		return NormalizeSmartPlaylistSpec(spec)
	}

	var spec db.SmartPlaylistSpec
	if err := json.Unmarshal(data, &spec); err != nil {
		return db.SmartPlaylistSpec{}, fmt.Errorf("%w: invalid rule document", ErrInvalidSmartPlaylist)
	}
	return NormalizeSmartPlaylistSpec(spec)
}

func parseNavidromeNSP(raw map[string]json.RawMessage) (db.SmartPlaylistSpec, error) {
	spec := db.SmartPlaylistSpec{Version: 1, Match: "all"}
	var rawRules []map[string]json.RawMessage
	if body, ok := raw["all"]; ok {
		spec.Match = "all"
		if err := json.Unmarshal(body, &rawRules); err != nil {
			return db.SmartPlaylistSpec{}, fmt.Errorf("%w: invalid all array", ErrInvalidSmartPlaylist)
		}
	} else if body, ok := raw["any"]; ok {
		spec.Match = "any"
		if err := json.Unmarshal(body, &rawRules); err != nil {
			return db.SmartPlaylistSpec{}, fmt.Errorf("%w: invalid any array", ErrInvalidSmartPlaylist)
		}
	}
	nodes, err := translateNavidromeRules(rawRules)
	if err != nil {
		return db.SmartPlaylistSpec{}, err
	}
	spec.Rules = nodes

	if body, ok := raw["sort"]; ok {
		var sortField string
		if err := json.Unmarshal(body, &sortField); err == nil {
			spec.Sort.Field = mapNavidromeField(sortField)
		}
	}
	if body, ok := raw["order"]; ok {
		var sortOrder string
		if err := json.Unmarshal(body, &sortOrder); err == nil {
			spec.Sort.Order = strings.ToLower(strings.TrimSpace(sortOrder))
		}
	}
	if body, ok := raw["limit"]; ok {
		var n int
		if err := json.Unmarshal(body, &n); err == nil && n > 0 {
			spec.Limit.Tracks = n
		}
	}
	return spec, nil
}

func translateNavidromeRules(items []map[string]json.RawMessage) ([]db.SmartPlaylistNode, error) {
	nodes := make([]db.SmartPlaylistNode, 0, len(items))
	for _, item := range items {
		if len(item) != 1 {
			return nil, fmt.Errorf("%w: each Navidrome rule must have one operator key", ErrInvalidSmartPlaylist)
		}
		for opKey, opVal := range item {
			if opKey == "all" || opKey == "any" {
				var subItems []map[string]json.RawMessage
				if err := json.Unmarshal(opVal, &subItems); err != nil {
					return nil, fmt.Errorf("%w: invalid nested group", ErrInvalidSmartPlaylist)
				}
				subNodes, err := translateNavidromeRules(subItems)
				if err != nil {
					return nil, err
				}
				nodes = append(nodes, db.SmartPlaylistNode{Match: opKey, Rules: subNodes})
				continue
			}
			var fieldMap map[string]any
			if err := json.Unmarshal(opVal, &fieldMap); err != nil || len(fieldMap) != 1 {
				return nil, fmt.Errorf("%w: invalid Navidrome rule payload", ErrInvalidSmartPlaylist)
			}
			for fieldKey, val := range fieldMap {
				mappedField := mapNavidromeField(fieldKey)
				mappedOp, mappedVal, err := mapNavidromeOp(mappedField, opKey, val)
				if err != nil {
					return nil, err
				}
				nodes = append(nodes, db.SmartPlaylistNode{
					Field: mappedField,
					Op:    mappedOp,
					Value: mappedVal,
				})
			}
		}
	}
	return nodes, nil
}

func mapNavidromeField(field string) string {
	switch strings.ToLower(strings.TrimSpace(field)) {
	case "dateadded", "addedat":
		return "addedAt"
	case "lastplayed":
		return "lastPlayed"
	case "playcount":
		return "playCount"
	case "albumartist":
		return "albumArtist"
	case "duration", "durationsec":
		return "durationSec"
	case "filepath", "folder":
		return "folder"
	case "random":
		return "random"
	case "loved":
		return "loved"
	case "rating":
		return "rating"
	case "genre":
		return "genre"
	case "year":
		return "year"
	case "title":
		return "title"
	case "artist":
		return "artist"
	case "album":
		return "album"
	case "composer":
		return "composer"
	case "work":
		return "work"
	case "conductor":
		return "conductor"
	case "format":
		return "format"
	default:
		return strings.TrimSpace(field)
	}
}

func mapNavidromeOp(field, op string, val any) (string, any, error) {
	switch op {
	case "is":
		return "is", val, nil
	case "isNot":
		return "isNot", val, nil
	case "contains":
		return "contains", val, nil
	case "notContains":
		return "notContains", val, nil
	case "startsWith":
		if field == "folder" {
			return "under", val, nil
		}
		return "startsWith", val, nil
	case "endsWith":
		return "endsWith", val, nil
	case "gt":
		if n, ok := val.(float64); ok {
			return "gte", n + 1, nil
		}
		return "gte", val, nil
	case "lt":
		if n, ok := val.(float64); ok {
			return "lte", n - 1, nil
		}
		return "lte", val, nil
	case "gte":
		return "gte", val, nil
	case "lte":
		return "lte", val, nil
	case "inTheRange":
		return "between", val, nil
	case "inTheLast":
		return "inLastDays", val, nil
	case "notInTheLast":
		return "notInLastDays", val, nil
	case "before":
		return "before", val, nil
	case "after":
		return "after", val, nil
	default:
		return "", nil, fmt.Errorf("%w: unsupported operator %q", ErrInvalidSmartPlaylist, op)
	}
}

// FormatSmartPlaylistSummary produces a concise plain-English summary of spec
// suitable for list rows and headers ("Played in the last 30 days",
// "Matches all rules: Genre is Jazz · Rated 4+ stars").
func FormatSmartPlaylistSummary(spec db.SmartPlaylistSpec) string {
	if len(spec.Rules) == 0 {
		return "All songs in your library"
	}
	parts := make([]string, 0, len(spec.Rules))
	for _, node := range spec.Rules {
		if text := describeSmartNode(node); text != "" {
			parts = append(parts, text)
		}
	}
	if len(parts) == 0 {
		return "All songs in your library"
	}
	if len(parts) == 1 {
		return parts[0]
	}
	prefix := "Matches all rules: "
	if strings.EqualFold(spec.Match, "any") {
		prefix = "Matches any rule: "
	}
	return prefix + strings.Join(parts, " · ")
}

func describeSmartNode(node db.SmartPlaylistNode) string {
	if node.Match != "" || len(node.Rules) > 0 {
		sub := make([]string, 0, len(node.Rules))
		for _, child := range node.Rules {
			if t := describeSmartNode(child); t != "" {
				sub = append(sub, t)
			}
		}
		if len(sub) == 0 {
			return ""
		}
		joiner := " and "
		if strings.EqualFold(node.Match, "any") {
			joiner = " or "
		}
		return "(" + strings.Join(sub, joiner) + ")"
	}

	switch node.Field {
	case "loved":
		if b, ok := node.Value.(bool); ok && !b {
			return "Not in favorites"
		}
		return "Favorites"
	case "lastPlayed":
		switch node.Op {
		case "never":
			return "Never played"
		case "inLastDays":
			return fmt.Sprintf("Played in the last %s", formatDays(node.Value))
		case "notInLastDays":
			return fmt.Sprintf("Not played in the last %s", formatDays(node.Value))
		case "after":
			return fmt.Sprintf("Played after %v", node.Value)
		case "before":
			return fmt.Sprintf("Played before %v", node.Value)
		}
	case "addedAt":
		switch node.Op {
		case "inLastDays":
			return fmt.Sprintf("Added in the last %s", formatDays(node.Value))
		case "notInLastDays":
			return fmt.Sprintf("Added more than %s ago", formatDays(node.Value))
		case "after":
			return fmt.Sprintf("Added after %v", node.Value)
		case "before":
			return fmt.Sprintf("Added before %v", node.Value)
		}
	case "rating":
		switch node.Op {
		case "unrated":
			return "Unrated"
		case "gte":
			return fmt.Sprintf("Rated %s+ stars", formatIntVal(node.Value))
		case "lte":
			return fmt.Sprintf("Rated %s stars or less", formatIntVal(node.Value))
		case "is":
			return fmt.Sprintf("Rated %s stars", formatIntVal(node.Value))
		}
	case "playCount":
		switch node.Op {
		case "is":
			if formatIntVal(node.Value) == "0" {
				return "Never played"
			}
			return fmt.Sprintf("Played %s times", formatIntVal(node.Value))
		case "gte":
			return fmt.Sprintf("Played at least %s times", formatIntVal(node.Value))
		case "lte":
			return fmt.Sprintf("Played at most %s times", formatIntVal(node.Value))
		case "between":
			lo, hi := formatRange(node.Value)
			return fmt.Sprintf("Played %s–%s times", lo, hi)
		}
	case "year":
		switch node.Op {
		case "isEmpty":
			return "Year is blank"
		case "between":
			lo, hi := formatRange(node.Value)
			return fmt.Sprintf("Year is %s–%s", lo, hi)
		case "gte":
			return fmt.Sprintf("Year is %s or later", formatIntVal(node.Value))
		case "lte":
			return fmt.Sprintf("Year is %s or earlier", formatIntVal(node.Value))
		case "isNot":
			return fmt.Sprintf("Year is not %s", formatIntVal(node.Value))
		default:
			return fmt.Sprintf("Year is %s", formatIntVal(node.Value))
		}
	case "durationSec":
		switch node.Op {
		case "gte":
			return fmt.Sprintf("Length is at least %s", formatDurationSec(node.Value))
		case "lte":
			return fmt.Sprintf("Length is at most %s", formatDurationSec(node.Value))
		case "between":
			lo, hi := formatRange(node.Value)
			return fmt.Sprintf("Length is %s–%s sec", lo, hi)
		}
	case "folder":
		if node.Op == "notUnder" {
			return fmt.Sprintf("Not in folder %v", node.Value)
		}
		return fmt.Sprintf("In folder %v", node.Value)
	case "format":
		return fmt.Sprintf("Format is %s", formatValueList(node.Value))
	}

	label := plainFieldLabel(node.Field)
	switch node.Op {
	case "is":
		return fmt.Sprintf("%s is %v", label, node.Value)
	case "isNot":
		return fmt.Sprintf("%s is not %v", label, node.Value)
	case "contains":
		return fmt.Sprintf("%s contains %q", label, fmt.Sprint(node.Value))
	case "notContains":
		return fmt.Sprintf("%s does not contain %q", label, fmt.Sprint(node.Value))
	case "startsWith":
		return fmt.Sprintf("%s starts with %q", label, fmt.Sprint(node.Value))
	case "endsWith":
		return fmt.Sprintf("%s ends with %q", label, fmt.Sprint(node.Value))
	case "in":
		return fmt.Sprintf("%s is %s", label, formatValueList(node.Value))
	default:
		return fmt.Sprintf("%s %s %v", label, node.Op, node.Value)
	}
}

func plainFieldLabel(field string) string {
	switch field {
	case "title":
		return "Title"
	case "artist":
		return "Artist"
	case "albumArtist":
		return "Album artist"
	case "album":
		return "Album"
	case "genre":
		return "Genre"
	case "composer":
		return "Composer"
	case "work":
		return "Work"
	case "conductor":
		return "Conductor"
	case "catalogNumber":
		return "Catalog number"
	default:
		return field
	}
}

func formatIntVal(raw any) string {
	switch v := raw.(type) {
	case int:
		return strconv.Itoa(v)
	case int64:
		return strconv.FormatInt(v, 10)
	case float64:
		return strconv.FormatInt(int64(v), 10)
	default:
		return fmt.Sprint(raw)
	}
}

func formatDays(raw any) string {
	s := formatIntVal(raw)
	if s == "1" {
		return "1 day"
	}
	return s + " days"
}

func formatDurationSec(raw any) string {
	s := formatIntVal(raw)
	n, err := strconv.Atoi(s)
	if err != nil {
		return s + " sec"
	}
	if n >= 60 && n%60 == 0 {
		m := n / 60
		if m == 1 {
			return "1 minute"
		}
		return fmt.Sprintf("%d minutes", m)
	}
	return fmt.Sprintf("%d:%02d", n/60, n%60)
}

func formatRange(raw any) (string, string) {
	switch v := raw.(type) {
	case []int:
		if len(v) == 2 {
			return strconv.Itoa(v[0]), strconv.Itoa(v[1])
		}
	case []int64:
		if len(v) == 2 {
			return strconv.FormatInt(v[0], 10), strconv.FormatInt(v[1], 10)
		}
	case []any:
		if len(v) == 2 {
			return formatIntVal(v[0]), formatIntVal(v[1])
		}
	}
	return "?", "?"
}

func formatValueList(raw any) string {
	switch v := raw.(type) {
	case []string:
		return strings.Join(v, ", ")
	case []any:
		parts := make([]string, 0, len(v))
		for _, item := range v {
			parts = append(parts, fmt.Sprint(item))
		}
		return strings.Join(parts, ", ")
	default:
		return fmt.Sprint(raw)
	}
}

func readSmartPlaylistFile(ctx context.Context, files vfs.VFS, filePath string) (db.SmartPlaylistSpec, error) {
	f, err := files.Open(ctx, filePath)
	if err != nil {
		return db.SmartPlaylistSpec{}, err
	}
	defer func() { _ = f.Close() }()
	return ParseSmartPlaylist(f)
}

func writeSmartPlaylistFile(ctx context.Context, files vfs.VFS, filePath string, spec db.SmartPlaylistSpec, ifNoneMatch string) error {
	normalized, err := NormalizeSmartPlaylistSpec(spec)
	if err != nil {
		return err
	}
	raw, err := json.MarshalIndent(normalized, "", "  ")
	if err != nil {
		return fmt.Errorf("encode smart playlist: %w", err)
	}
	raw = append(raw, '\n')
	if len(raw) > MaxSmartPlaylistBytes {
		return ErrSmartPlaylistTooLarge
	}
	return files.Write(ctx, filePath, bytes.NewReader(raw), vfs.WriteOptions{
		ContentType:  SmartPlaylistContentType,
		IfNoneMatch:  ifNoneMatch,
		ExpectedSize: int64(len(raw)),
	})
}

func randomSmartPlaylistSeed() int64 {
	var b [8]byte
	if _, err := rand.Read(b[:]); err != nil {
		return time.Now().UnixNano()
	}
	return int64(binary.LittleEndian.Uint64(b[:]) & 0x7fffffffffffffff)
}

func dbPathRoots(access accessutil.Access) (roots []db.SmartPlaylistPathRoot, unrestricted bool) {
	raw, ok := access.ReadableRoots()
	if ok {
		return nil, true
	}
	out := make([]db.SmartPlaylistPathRoot, len(raw))
	for i, r := range raw {
		out[i] = db.SmartPlaylistPathRoot{Serial: r.Serial, Prefix: r.Prefix}
	}
	return out, false
}

func smartPlaylistTracksFromRows(rows []db.SmartPlaylistRow) []SmartPlaylistTrack {
	out := make([]SmartPlaylistTrack, len(rows))
	for i, r := range rows {
		var lp *time.Time
		if r.LastPlayedAt.Valid {
			ts := r.LastPlayedAt.Time.UTC()
			lp = &ts
		}
		out[i] = SmartPlaylistTrack{
			Track:        trackFromRow(r.Track),
			PlayCount:    r.PlayCount,
			LastPlayedAt: lp,
			Rating:       int(r.Rating),
			Loved:        r.Loved,
			AddedAt:      r.Track.AddedAt.UTC(),
		}
	}
	return out
}

func evaluateSmartSpec(
	ctx context.Context,
	sqlDB *sql.DB,
	access accessutil.Access,
	userID int64,
	spec db.SmartPlaylistSpec,
	offset, limit int,
	seed int64,
) (db.EvaluateSmartPlaylistResult, error) {
	roots, unrestricted := dbPathRoots(access)
	var filter func(db.SmartPlaylistRow) bool
	if !unrestricted {
		filter = func(row db.SmartPlaylistRow) bool {
			return access.Check(row.Track.Serial, row.Track.RelPath, accessutil.Read).Readable
		}
	}
	return db.EvaluateSmartPlaylist(ctx, sqlDB, db.EvaluateSmartPlaylistParams{
		Spec:          spec,
		UserID:        userID,
		Unrestricted:  unrestricted,
		ReadableRoots: roots,
		Filter:        filter,
		Offset:        offset,
		Limit:         limit,
		Seed:          seed,
	})
}

// CreateSmartPlaylistParams creates a new .nsp smart playlist for Username.
type CreateSmartPlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Access   accessutil.Access
	UserID   int64
	Username string
	Name     string
	Spec     db.SmartPlaylistSpec
}

// CreateSmartPlaylist writes a new .nsp smart playlist into
// users/<username>/Playlists and returns its evaluated first page.
func CreateSmartPlaylist(params CreateSmartPlaylistParams) (SmartPlaylistDetail, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	spec, err := NormalizeSmartPlaylistSpec(params.Spec)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	filePath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	dir := PlaylistsDir(params.Username)
	conflict, err := hasPlaylistConflict(params.Ctx, files, dir, cleanName, "")
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	if conflict {
		return SmartPlaylistDetail{}, ErrPlaylistExists
	}
	if err := files.MkdirAll(params.Ctx, dir); err != nil {
		return SmartPlaylistDetail{}, fmt.Errorf("create playlists folder: %w", err)
	}
	if err := writeSmartPlaylistFile(params.Ctx, files, filePath, spec, "*"); err != nil {
		if errors.Is(err, vfs.ErrConflict) {
			return SmartPlaylistDetail{}, ErrPlaylistExists
		}
		return SmartPlaylistDetail{}, err
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: filePath})
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventMusicLibraryChanged})
	return GetSmartPlaylist(GetSmartPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		UserID:   params.UserID,
		Username: params.Username,
		Name:     cleanName,
	})
}

// GetSmartPlaylistParams evaluates one of the caller's .nsp smart playlists.
type GetSmartPlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Access   accessutil.Access
	UserID   int64
	Username string
	Name     string
	Offset   int
	Limit    int
	Seed     int64
}

// GetSmartPlaylist loads username's .nsp smart playlist and evaluates one page
// of readable matching tracks.
func GetSmartPlaylist(params GetSmartPlaylistParams) (SmartPlaylistDetail, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	filePath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	info, err := files.Stat(params.Ctx, filePath)
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		return SmartPlaylistDetail{}, ErrSmartPlaylistNotFound
	}
	if err != nil {
		return SmartPlaylistDetail{}, fmt.Errorf("stat smart playlist: %w", err)
	}
	spec, err := readSmartPlaylistFile(params.Ctx, files, filePath)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}

	limit := params.Limit
	if limit <= 0 {
		limit = smartPlaylistDefaultPageLimit
	}
	if limit > smartPlaylistMaxPageLimit {
		limit = smartPlaylistMaxPageLimit
	}
	offset := max(params.Offset, 0)
	seed := params.Seed
	if seed == 0 {
		seed = randomSmartPlaylistSeed()
	}

	res, err := evaluateSmartSpec(params.Ctx, params.DB, params.Access, params.UserID, spec, offset, limit, seed)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	return SmartPlaylistDetail{
		Name:        cleanName,
		UpdatedAt:   info.ModTime.UTC(),
		Spec:        spec,
		RuleSummary: FormatSmartPlaylistSummary(spec),
		Total:       res.Total,
		Offset:      offset,
		Limit:       limit,
		Seed:        seed,
		DurationMs:  res.DurationMs,
		Tracks:      smartPlaylistTracksFromRows(res.Rows),
	}, nil
}

// UpdateSmartPlaylistParams renames and/or updates a smart playlist's rules.
type UpdateSmartPlaylistParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Access   accessutil.Access
	UserID   int64
	Username string
	Name     string
	NewName  string
	Spec     *db.SmartPlaylistSpec
}

// UpdateSmartPlaylist renames and/or updates the rules of an existing .nsp
// smart playlist.
func UpdateSmartPlaylist(params UpdateSmartPlaylistParams) (SmartPlaylistDetail, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	oldPath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	dir := PlaylistsDir(params.Username)
	existing, err := readSmartPlaylistFile(params.Ctx, files, oldPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return SmartPlaylistDetail{}, ErrSmartPlaylistNotFound
	}
	if err != nil {
		return SmartPlaylistDetail{}, err
	}

	targetName := cleanName
	if strings.TrimSpace(params.NewName) != "" {
		validated, err := ValidatePlaylistName(params.NewName)
		if err != nil {
			return SmartPlaylistDetail{}, err
		}
		targetName = validated
	}
	targetPath, err := SmartPlaylistPath(params.Username, targetName)
	if err != nil {
		return SmartPlaylistDetail{}, err
	}
	if targetName != cleanName {
		conflict, err := hasPlaylistConflict(params.Ctx, files, dir, targetName, cleanName)
		if err != nil {
			return SmartPlaylistDetail{}, err
		}
		if conflict {
			return SmartPlaylistDetail{}, ErrPlaylistExists
		}
	}

	nextSpec := existing
	if params.Spec != nil {
		nextSpec, err = NormalizeSmartPlaylistSpec(*params.Spec)
		if err != nil {
			return SmartPlaylistDetail{}, err
		}
	}

	if targetName != cleanName {
		if err := files.Move(params.Ctx, oldPath, targetPath); err != nil {
			if errors.Is(err, vfs.ErrNotFound) {
				return SmartPlaylistDetail{}, ErrSmartPlaylistNotFound
			}
			return SmartPlaylistDetail{}, fmt.Errorf("rename smart playlist: %w", err)
		}
		publishPlaylistEvent(params.Bus, eventbus.Event{
			Kind:    eventbus.EventMove,
			Path:    oldPath,
			NewPath: targetPath,
		})
	}
	if params.Spec != nil {
		if err := writeSmartPlaylistFile(params.Ctx, files, targetPath, nextSpec, ""); err != nil {
			return SmartPlaylistDetail{}, err
		}
		publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventUpload, Path: targetPath})
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventMusicLibraryChanged})

	return GetSmartPlaylist(GetSmartPlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Access:   params.Access,
		UserID:   params.UserID,
		Username: params.Username,
		Name:     targetName,
	})
}

// DeleteSmartPlaylistParams deletes one of the caller's .nsp smart playlists.
type DeleteSmartPlaylistParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	Bus      *eventbus.Bus
	Username string
	Name     string
}

// DeleteSmartPlaylist deletes users/<username>/Playlists/<Name>.nsp without
// touching any audio files.
func DeleteSmartPlaylist(params DeleteSmartPlaylistParams) error {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return err
	}
	filePath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return err
	}
	if err := files.Delete(params.Ctx, filePath, vfs.DeleteOptions{}); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return ErrSmartPlaylistNotFound
		}
		return fmt.Errorf("delete smart playlist: %w", err)
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventDelete, Path: filePath})
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventMusicLibraryChanged})
	return nil
}

// PreviewSmartPlaylistParams evaluates an unsaved smart playlist draft.
type PreviewSmartPlaylistParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	UserID int64
	Spec   db.SmartPlaylistSpec
	Limit  int
}

// PreviewSmartPlaylist evaluates unsaved smart playlist rules and returns the
// bounded total match count plus a small sample of matching tracks.
func PreviewSmartPlaylist(params PreviewSmartPlaylistParams) (SmartPlaylistPreviewResult, error) {
	spec, err := NormalizeSmartPlaylistSpec(params.Spec)
	if err != nil {
		return SmartPlaylistPreviewResult{}, err
	}
	sampleLimit := params.Limit
	if sampleLimit <= 0 {
		sampleLimit = 10
	}
	if sampleLimit > smartPlaylistPreviewMaxLimit {
		sampleLimit = smartPlaylistPreviewMaxLimit
	}
	res, err := evaluateSmartSpec(params.Ctx, params.DB, params.Access, params.UserID, spec, 0, sampleLimit, 1)
	if err != nil {
		return SmartPlaylistPreviewResult{}, err
	}
	return SmartPlaylistPreviewResult{
		Total:       res.Total,
		RuleSummary: FormatSmartPlaylistSummary(spec),
		DurationMs:  res.DurationMs,
		Tracks:      smartPlaylistTracksFromRows(res.Rows),
	}, nil
}

// SnapshotSmartPlaylistParams freezes a smart playlist into a static .m3u8.
type SnapshotSmartPlaylistParams struct {
	Ctx        context.Context
	DB         *sql.DB
	Registry   vfs.Registry
	Bus        *eventbus.Bus
	Access     accessutil.Access
	UserID     int64
	Username   string
	Name       string
	TargetName string
	Seed       int64
}

// SnapshotSmartPlaylist evaluates the named smart playlist up to its configured
// limit and writes the resulting tracks into a new static .m3u8 playlist.
func SnapshotSmartPlaylist(params SnapshotSmartPlaylistParams) (Playlist, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return Playlist{}, err
	}
	filePath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return Playlist{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return Playlist{}, err
	}
	spec, err := readSmartPlaylistFile(params.Ctx, files, filePath)
	if errors.Is(err, vfs.ErrNotFound) {
		return Playlist{}, ErrSmartPlaylistNotFound
	}
	if err != nil {
		return Playlist{}, err
	}
	seed := params.Seed
	if seed == 0 {
		seed = randomSmartPlaylistSeed()
	}
	res, err := evaluateSmartSpec(params.Ctx, params.DB, params.Access, params.UserID, spec, 0, spec.Limit.Tracks, seed)
	if err != nil {
		return Playlist{}, err
	}
	refs := make([]PlaylistTrackRef, len(res.Rows))
	for i, r := range res.Rows {
		refs[i] = PlaylistTrackRef{Serial: r.Track.Serial, RelPath: r.Track.RelPath}
	}
	return CreatePlaylist(CreatePlaylistParams{
		Ctx:      params.Ctx,
		DB:       params.DB,
		Registry: params.Registry,
		Bus:      params.Bus,
		Access:   params.Access,
		Username: params.Username,
		Name:     params.TargetName,
		Tracks:   refs,
	})
}

// SetTrackRatingParams updates the caller's rating (0 clears, 1..5 sets) and/or
// favorite flag for one readable audio track, sharing storage with OpenSubsonic
// (music_ratings and music_favorites).
type SetTrackRatingParams struct {
	Ctx     context.Context
	DB      *sql.DB
	Bus     *eventbus.Bus
	Access  accessutil.Access
	UserID  int64
	Serial  string
	RelPath string
	Rating  *int
	Loved   *bool
}

// SetTrackRating updates the caller's per-account rating and/or favorite state
// for a single readable audio track and returns the persisted state.
func SetTrackRating(params SetTrackRatingParams) (TrackRatingResult, error) {
	relPath := accessutil.Canonical(params.RelPath)
	if relPath == "" {
		return TrackRatingResult{}, ErrInvalidItemKey
	}
	if !params.Access.Check(params.Serial, relPath, accessutil.Read).Allowed {
		return TrackRatingResult{}, errTrackNotFound
	}
	if params.Rating != nil {
		if err := SetMusicItemRating(SetMusicRatingParams{
			Ctx:     params.Ctx,
			DB:      params.DB,
			UserID:  params.UserID,
			Kind:    MusicItemTrack,
			Serial:  params.Serial,
			ItemKey: relPath,
			Rating:  *params.Rating,
		}); err != nil {
			return TrackRatingResult{}, err
		}
	}
	if params.Loved != nil {
		target := MusicItemTargetParams{
			Ctx:     params.Ctx,
			DB:      params.DB,
			UserID:  params.UserID,
			Kind:    MusicItemTrack,
			Serial:  params.Serial,
			ItemKey: relPath,
		}
		if *params.Loved {
			if err := StarMusicItem(target); err != nil {
				return TrackRatingResult{}, err
			}
		} else {
			if err := UnstarMusicItem(target); err != nil {
				return TrackRatingResult{}, err
			}
		}
	}
	publishPlaylistEvent(params.Bus, eventbus.Event{Kind: eventbus.EventMusicLibraryChanged})

	state, err := db.NewQueries(params.DB).GetMusicTrackUserState(params.Ctx, db.GetMusicTrackUserStateParams{
		UserID:  params.UserID,
		Serial:  params.Serial,
		RelPath: relPath,
	})
	if err != nil {
		return TrackRatingResult{}, err
	}
	return TrackRatingResult{
		Serial:  params.Serial,
		RelPath: relPath,
		Rating:  int(state.Rating),
		Loved:   state.Loved,
	}, nil
}

// prepareSmartPlaylistExport builds a PreparedPlaylistExport for a smart
// playlist, either streaming the .nsp rule file directly (format=nsp) or
// evaluating its current tracks up to its configured limit for M3U8/M3U/PLS/XSPF.
func prepareSmartPlaylistExport(params ExportPlaylistParams, format PlaylistExportFormat) (PreparedPlaylistExport, error) {
	cleanName, err := ValidatePlaylistName(params.Name)
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	filePath, err := SmartPlaylistPath(params.Username, cleanName)
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	files, err := authutil.InternalFiles(params.Registry)
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	info, err := files.Stat(params.Ctx, filePath)
	if errors.Is(err, vfs.ErrNotFound) || (err == nil && info.IsDir) {
		return PreparedPlaylistExport{}, ErrPlaylistNotFound
	}
	if err != nil {
		return PreparedPlaylistExport{}, fmt.Errorf("stat smart playlist: %w", err)
	}
	spec, err := readSmartPlaylistFile(params.Ctx, files, filePath)
	if err != nil {
		return PreparedPlaylistExport{}, err
	}

	contentType, ext := PlaylistFormatMeta(format)
	if format == PlaylistFormatNSP {
		encoded, err := json.MarshalIndent(spec, "", "  ")
		if err != nil {
			return PreparedPlaylistExport{}, err
		}
		encoded = append(encoded, '\n')
		return PreparedPlaylistExport{
			Name:        cleanName,
			Format:      format,
			ContentType: contentType,
			Extension:   ext,
			PlaylistDir: PlaylistsDir(params.Username),
			RawNSP:      encoded,
		}, nil
	}

	res, err := evaluateSmartSpec(
		params.Ctx,
		params.DB,
		params.Access,
		params.Access.Principal().UserID,
		spec,
		0,
		spec.Limit.Tracks,
		randomSmartPlaylistSeed(),
	)
	if err != nil {
		return PreparedPlaylistExport{}, err
	}
	tracks := make([]PlaylistTrack, len(res.Rows))
	for i, row := range res.Rows {
		tr := trackFromRow(row.Track)
		tracks[i] = PlaylistTrack{
			Serial:      tr.Serial,
			RelPath:     tr.RelPath,
			Title:       tr.Title,
			Artist:      tr.Artist,
			AlbumArtist: tr.AlbumArtist,
			Album:       tr.Album,
			AlbumKey:    tr.AlbumKey,
			Genre:       tr.Genre,
			DurationMs:  tr.DurationMs,
			HasCover:    tr.HasCover,
		}
	}
	return PreparedPlaylistExport{
		Name:        cleanName,
		Format:      format,
		ContentType: contentType,
		Extension:   ext,
		PlaylistDir: PlaylistsDir(params.Username),
		Playlist: Playlist{
			Name:       cleanName,
			TrackCount: len(tracks),
			DurationMs: res.DurationMs,
			UpdatedAt:  info.ModTime.UTC(),
			Tracks:     tracks,
		},
	}, nil
}
