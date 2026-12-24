package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"
)

const (
	// SmartPlaylistDefaultLimit is the default track cap when a smart playlist
	// omits limit.tracks.
	SmartPlaylistDefaultLimit = 500
	// SmartPlaylistMaxLimit matches music.MaxPlaylistEntries.
	SmartPlaylistMaxLimit = 10000
	// SmartPlaylistMaxRules bounds the total number of leaf rules per smart
	// playlist to prevent pathological SQL trees.
	SmartPlaylistMaxRules = 50
	// SmartPlaylistMaxDepth caps rule-group nesting (root + one nested level).
	SmartPlaylistMaxDepth = 2
	// SmartPlaylistQueryTimeout caps evaluation time so a cold query cannot tie
	// up the database pool.
	SmartPlaylistQueryTimeout = 5 * time.Second
)

// SmartPlaylistValidationError indicates an invalid rule, field, operator,
// sort, or limit in a smart playlist specification.
type SmartPlaylistValidationError struct {
	Message string
}

func (e SmartPlaylistValidationError) Error() string {
	return e.Message
}

// SmartPlaylistNode is either a leaf rule (Field != "") or a nested boolean
// group (Match != "" with Rules).
type SmartPlaylistNode struct {
	// Group fields.
	Match string              `json:"match,omitempty"`
	Rules []SmartPlaylistNode `json:"rules,omitempty"`

	// Leaf rule fields.
	Field string `json:"field,omitempty"`
	Op    string `json:"op,omitempty"`
	// Value holds a scalar (string, int64, bool) or a two-element range or
	// string list depending on Field and Op.
	Value any `json:"value,omitempty"`
}

// SmartPlaylistSort defines how evaluated tracks are ordered.
type SmartPlaylistSort struct {
	Field string `json:"field,omitempty"`
	Order string `json:"order,omitempty"`
}

// SmartPlaylistLimit caps how many tracks (and optionally total minutes) a
// smart playlist returns.
type SmartPlaylistLimit struct {
	Tracks  int `json:"tracks,omitempty"`
	Minutes int `json:"minutes,omitempty"`
}

// SmartPlaylistSpec is the validated, portable smart playlist rule document.
type SmartPlaylistSpec struct {
	Version int                 `json:"version"`
	Match   string              `json:"match"`
	Rules   []SmartPlaylistNode `json:"rules"`
	Sort    SmartPlaylistSort   `json:"sort,omitempty"`
	Limit   SmartPlaylistLimit  `json:"limit,omitempty"`
}

// SmartPlaylistPathRoot mirrors accessutil.PathRoot for SQL prefix pushdown.
type SmartPlaylistPathRoot struct {
	Serial string
	Prefix string
}

// SmartPlaylistRow is one evaluated track decorated with the caller's
// per-user listening state.
type SmartPlaylistRow struct {
	Track        MusicTrack
	PlayCount    int64
	LastPlayedAt sql.NullTime
	Rating       int64
	Loved        bool
}

// EvaluateSmartPlaylistParams controls one server-side smart playlist
// evaluation.
type EvaluateSmartPlaylistParams struct {
	Spec          SmartPlaylistSpec
	UserID        int64
	Unrestricted  bool
	ReadableRoots []SmartPlaylistPathRoot
	// Filter is an optional authoritative per-row readability check (for
	// symlink confinement via accessutil.Access.Check).
	Filter func(SmartPlaylistRow) bool
	Offset int
	Limit  int
	Seed   int64
	// Now overrides the reference time for relative date rules (inLastDays /
	// notInLastDays) in tests; defaults to time.Now().UTC().
	Now time.Time
}

// EvaluateSmartPlaylistResult is one evaluated page plus total matches (capped
// at the smart playlist's configured limit).
type EvaluateSmartPlaylistResult struct {
	Rows       []SmartPlaylistRow
	Total      int
	DurationMs int64
}

// smartPlaylistTrgmExpr matches idx_music_tracks_search_trgm verbatim
// (122_smart_playlists.up.sql) so PostgreSQL uses the GIN trigram index.
const smartPlaylistTrgmExpr = `music_norm_text(t.title || ' ' || t.artist || ' ' || t.album_artist || ' ' || t.album || ' ' || t.genre || ' ' || t.composer || ' ' || t.work_title)`

var allowedAudioFormats = map[string]struct{}{
	"flac": {},
	"mp3":  {},
	"opus": {},
	"ogg":  {},
	"m4a":  {},
	"aac":  {},
	"wav":  {},
	"wma":  {},
}

type textFieldDef struct {
	column       string
	inTrgmIndex  bool
	exactLowered bool
}

var smartPlaylistTextFields = map[string]textFieldDef{
	"title":         {column: "t.title", inTrgmIndex: true},
	"artist":        {column: "t.artist", inTrgmIndex: true},
	"albumArtist":   {column: "t.album_artist", inTrgmIndex: true, exactLowered: true},
	"album":         {column: "t.album", inTrgmIndex: true},
	"genre":         {column: "t.genre", inTrgmIndex: true, exactLowered: true},
	"composer":      {column: "t.composer", inTrgmIndex: true},
	"work":          {column: "t.work_title", inTrgmIndex: true},
	"conductor":     {column: "t.conductor", inTrgmIndex: false},
	"catalogNumber": {column: "t.catalog_no", inTrgmIndex: false},
}

// ValidateSmartPlaylistSpec checks that spec conforms to the strict field,
// operator, sort, nesting, and limit allowlists.
func ValidateSmartPlaylistSpec(spec SmartPlaylistSpec) error {
	_, err := compileSmartPlaylistSpec(spec, 1, true, nil, 1, time.Now().UTC())
	return err
}

type compiledSmartPlaylist struct {
	whereSQL           string
	orderSQL           string
	args               []any
	whereArgCount      int
	userIDParam        int
	whereNeedPlayHist  bool
	whereNeedRatings   bool
	whereNeedFavorites bool
	needPlayHist       bool
	needRatings        bool
	needFavorites      bool
	maxTracks          int
	maxMinutes         int
	hasRules           bool
	isRandomSort       bool
}

type sqlCompiler struct {
	args          []any
	userIDParam   int
	needPlayHist  bool
	needRatings   bool
	needFavorites bool
	leafCount     int
	now           time.Time
}

func (c *sqlCompiler) addArg(v any) int {
	c.args = append(c.args, v)
	return len(c.args)
}

func (c *sqlCompiler) ensureUserID(userID int64) int {
	if c.userIDParam == 0 {
		c.userIDParam = c.addArg(userID)
	}
	return c.userIDParam
}

func compileSmartPlaylistSpec(
	spec SmartPlaylistSpec,
	userID int64,
	unrestricted bool,
	roots []SmartPlaylistPathRoot,
	seed int64,
	now time.Time,
) (compiledSmartPlaylist, error) {
	if spec.Version != 0 && spec.Version != 1 {
		return compiledSmartPlaylist{}, SmartPlaylistValidationError{Message: "unsupported smart playlist version"}
	}
	match := strings.ToLower(strings.TrimSpace(spec.Match))
	if match == "" {
		match = "all"
	}
	if match != "all" && match != "any" {
		return compiledSmartPlaylist{}, SmartPlaylistValidationError{Message: "match must be all or any"}
	}
	maxTracks := spec.Limit.Tracks
	if maxTracks == 0 {
		maxTracks = SmartPlaylistDefaultLimit
	}
	if maxTracks < 1 || maxTracks > SmartPlaylistMaxLimit {
		return compiledSmartPlaylist{}, SmartPlaylistValidationError{
			Message: fmt.Sprintf("limit.tracks must be between 1 and %d", SmartPlaylistMaxLimit),
		}
	}
	if spec.Limit.Minutes < 0 || spec.Limit.Minutes > 100000 {
		return compiledSmartPlaylist{}, SmartPlaylistValidationError{Message: "limit.minutes must be between 0 and 100000"}
	}

	if now.IsZero() {
		now = time.Now().UTC()
	}
	comp := &sqlCompiler{now: now.UTC()}

	var whereClauses []string
	if len(spec.Rules) > 0 {
		expr, err := comp.compileGroup(match, spec.Rules, 1, userID)
		if err != nil {
			return compiledSmartPlaylist{}, err
		}
		if expr != "" {
			whereClauses = append(whereClauses, expr)
		}
	}

	if !unrestricted {
		rootExpr := comp.compileReadableRoots(roots)
		whereClauses = append(whereClauses, rootExpr)
	}
	whereArgCount := len(comp.args)
	whereNeedPlayHist := comp.needPlayHist
	whereNeedRatings := comp.needRatings
	whereNeedFavorites := comp.needFavorites

	orderSQL, isRandom, err := comp.compileSort(spec.Sort, userID, seed)
	if err != nil {
		return compiledSmartPlaylist{}, err
	}

	whereSQL := "TRUE"
	if len(whereClauses) > 0 {
		whereSQL = strings.Join(whereClauses, " AND ")
	}

	return compiledSmartPlaylist{
		whereSQL:           whereSQL,
		orderSQL:           orderSQL,
		args:               comp.args,
		whereArgCount:      whereArgCount,
		userIDParam:        comp.userIDParam,
		whereNeedPlayHist:  whereNeedPlayHist,
		whereNeedRatings:   whereNeedRatings,
		whereNeedFavorites: whereNeedFavorites,
		needPlayHist:       comp.needPlayHist,
		needRatings:        comp.needRatings,
		needFavorites:      comp.needFavorites,
		maxTracks:          maxTracks,
		maxMinutes:         spec.Limit.Minutes,
		hasRules:           len(spec.Rules) > 0,
		isRandomSort:       isRandom,
	}, nil
}

func (c *sqlCompiler) compileReadableRoots(roots []SmartPlaylistPathRoot) string {
	if len(roots) == 0 {
		return "FALSE"
	}
	parts := make([]string, 0, len(roots))
	for _, r := range roots {
		sIdx := c.addArg(r.Serial)
		if r.Prefix == "" {
			parts = append(parts, fmt.Sprintf("t.serial = $%d", sIdx))
			continue
		}
		exactIdx := c.addArg(r.Prefix)
		likeIdx := c.addArg(escapeLikeLiteral(r.Prefix) + "/%")
		parts = append(parts, fmt.Sprintf(
			"(t.serial = $%d AND (t.rel_path = $%d OR t.rel_path LIKE $%d ESCAPE '\\'))",
			sIdx, exactIdx, likeIdx,
		))
	}
	return "(" + strings.Join(parts, " OR ") + ")"
}

func (c *sqlCompiler) compileGroup(match string, rules []SmartPlaylistNode, depth int, userID int64) (string, error) {
	if depth > SmartPlaylistMaxDepth {
		return "", SmartPlaylistValidationError{Message: "rule nesting exceeds maximum depth"}
	}
	if len(rules) == 0 {
		return "", SmartPlaylistValidationError{Message: "rule group cannot be empty"}
	}
	joiner := " AND "
	if match == "any" {
		joiner = " OR "
	}
	parts := make([]string, 0, len(rules))
	for _, node := range rules {
		isGroup := node.Match != "" || len(node.Rules) > 0
		isLeaf := node.Field != "" || node.Op != ""
		if isGroup && isLeaf {
			return "", SmartPlaylistValidationError{Message: "rule cannot set both group and leaf fields"}
		}
		if isGroup {
			subMatch := strings.ToLower(strings.TrimSpace(node.Match))
			if subMatch != "all" && subMatch != "any" {
				return "", SmartPlaylistValidationError{Message: "nested group match must be all or any"}
			}
			sub, err := c.compileGroup(subMatch, node.Rules, depth+1, userID)
			if err != nil {
				return "", err
			}
			parts = append(parts, sub)
			continue
		}
		c.leafCount++
		if c.leafCount > SmartPlaylistMaxRules {
			return "", SmartPlaylistValidationError{
				Message: fmt.Sprintf("smart playlist may have at most %d rules", SmartPlaylistMaxRules),
			}
		}
		leaf, err := c.compileLeaf(node, userID)
		if err != nil {
			return "", err
		}
		parts = append(parts, leaf)
	}
	if len(parts) == 1 {
		return parts[0], nil
	}
	return "(" + strings.Join(parts, joiner) + ")", nil
}

func (c *sqlCompiler) compileLeaf(node SmartPlaylistNode, userID int64) (string, error) {
	field := strings.TrimSpace(node.Field)
	op := strings.TrimSpace(node.Op)
	if field == "" || op == "" {
		return "", SmartPlaylistValidationError{Message: "rule must specify both field and op"}
	}
	if def, ok := smartPlaylistTextFields[field]; ok {
		return c.compileTextRule(def, op, node.Value)
	}
	switch field {
	case "year":
		return c.compileYearRule(op, node.Value)
	case "durationSec":
		return c.compileDurationRule(op, node.Value)
	case "addedAt":
		return c.compileAddedAtRule(op, node.Value)
	case "folder":
		return c.compileFolderRule(op, node.Value)
	case "format":
		return c.compileFormatRule(op, node.Value)
	case "playCount":
		return c.compilePlayCountRule(op, node.Value, userID)
	case "lastPlayed":
		return c.compileLastPlayedRule(op, node.Value, userID)
	case "rating":
		return c.compileRatingRule(op, node.Value, userID)
	case "loved":
		return c.compileLovedRule(op, node.Value, userID)
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported smart playlist field %q", field)}
	}
}

func (c *sqlCompiler) compileTextRule(def textFieldDef, op string, raw any) (string, error) {
	switch op {
	case "is", "isNot":
		val, err := asNonEmptyString(raw)
		if err != nil {
			return "", SmartPlaylistValidationError{Message: "text rule value must be a non-empty string"}
		}
		p := c.addArg(val)
		if def.exactLowered {
			// Uses idx_music_tracks_genre / idx_music_tracks_artist for ASCII
			// exact matches, while falling back cleanly for diacritic folding
			// when needed.
			if op == "is" {
				return fmt.Sprintf("LOWER(%s) = LOWER($%d)", def.column, p), nil
			}
			return fmt.Sprintf("LOWER(%s) <> LOWER($%d)", def.column, p), nil
		}
		if op == "is" {
			return fmt.Sprintf("music_norm_text(%s) = music_norm_text($%d)", def.column, p), nil
		}
		return fmt.Sprintf("music_norm_text(%s) <> music_norm_text($%d)", def.column, p), nil

	case "contains", "notContains":
		val, err := asNonEmptyString(raw)
		if err != nil {
			return "", SmartPlaylistValidationError{Message: "text contains value must be a non-empty string"}
		}
		escaped := escapeLikeLiteral(val)
		p := c.addArg(escaped)
		pat := fmt.Sprintf("'%%' || music_norm_text($%d) || '%%'", p)
		colMatch := fmt.Sprintf("music_norm_text(%s) LIKE %s ESCAPE '\\'", def.column, pat)
		if op == "notContains" {
			return fmt.Sprintf("NOT (%s)", colMatch), nil
		}
		if def.inTrgmIndex && len([]rune(val)) >= 3 {
			// Leading predicate matches idx_music_tracks_search_trgm verbatim
			// so PostgreSQL uses a GIN bitmap index scan before checking the
			// specific column.
			return fmt.Sprintf("(%s LIKE %s ESCAPE '\\' AND %s)", smartPlaylistTrgmExpr, pat, colMatch), nil
		}
		return colMatch, nil

	case "startsWith":
		val, err := asNonEmptyString(raw)
		if err != nil {
			return "", SmartPlaylistValidationError{Message: "startsWith value must be a non-empty string"}
		}
		p := c.addArg(escapeLikeLiteral(val))
		return fmt.Sprintf("music_norm_text(%s) LIKE music_norm_text($%d) || '%%' ESCAPE '\\'", def.column, p), nil

	case "endsWith":
		val, err := asNonEmptyString(raw)
		if err != nil {
			return "", SmartPlaylistValidationError{Message: "endsWith value must be a non-empty string"}
		}
		p := c.addArg(escapeLikeLiteral(val))
		return fmt.Sprintf("music_norm_text(%s) LIKE '%%' || music_norm_text($%d) ESCAPE '\\'", def.column, p), nil

	case "in":
		vals, err := asStringSlice(raw)
		if err != nil || len(vals) == 0 {
			return "", SmartPlaylistValidationError{Message: "in operator requires a non-empty list of strings"}
		}
		placeholders := make([]string, 0, len(vals))
		for _, v := range vals {
			p := c.addArg(v)
			if def.exactLowered {
				placeholders = append(placeholders, fmt.Sprintf("LOWER($%d)", p))
			} else {
				placeholders = append(placeholders, fmt.Sprintf("music_norm_text($%d)", p))
			}
		}
		if def.exactLowered {
			return fmt.Sprintf("LOWER(%s) IN (%s)", def.column, strings.Join(placeholders, ", ")), nil
		}
		return fmt.Sprintf("music_norm_text(%s) IN (%s)", def.column, strings.Join(placeholders, ", ")), nil

	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported text operator %q", op)}
	}
}

func (c *sqlCompiler) compileYearRule(op string, raw any) (string, error) {
	switch op {
	case "isEmpty":
		return "t.year IS NULL", nil
	case "is":
		n, err := asInt64(raw)
		if err != nil || n < 0 || n > 9999 {
			return "", SmartPlaylistValidationError{Message: "year must be a valid integer"}
		}
		p := c.addArg(n)
		return fmt.Sprintf("t.year = $%d", p), nil
	case "isNot":
		n, err := asInt64(raw)
		if err != nil || n < 0 || n > 9999 {
			return "", SmartPlaylistValidationError{Message: "year must be a valid integer"}
		}
		p := c.addArg(n)
		return fmt.Sprintf("(t.year IS NULL OR t.year <> $%d)", p), nil
	case "gte":
		n, err := asInt64(raw)
		if err != nil || n < 0 || n > 9999 {
			return "", SmartPlaylistValidationError{Message: "year must be a valid integer"}
		}
		p := c.addArg(n)
		return fmt.Sprintf("t.year >= $%d", p), nil
	case "lte":
		n, err := asInt64(raw)
		if err != nil || n < 0 || n > 9999 {
			return "", SmartPlaylistValidationError{Message: "year must be a valid integer"}
		}
		p := c.addArg(n)
		return fmt.Sprintf("t.year <= $%d", p), nil
	case "between":
		lo, hi, err := asInt64Range(raw)
		if err != nil || lo < 0 || hi > 9999 || lo > hi {
			return "", SmartPlaylistValidationError{Message: "year between requires [min, max] with min <= max"}
		}
		p1 := c.addArg(lo)
		p2 := c.addArg(hi)
		return fmt.Sprintf("t.year BETWEEN $%d AND $%d", p1, p2), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported year operator %q", op)}
	}
}

func (c *sqlCompiler) compileDurationRule(op string, raw any) (string, error) {
	switch op {
	case "gte":
		n, err := asInt64(raw)
		if err != nil || n < 0 {
			return "", SmartPlaylistValidationError{Message: "durationSec must be a non-negative integer"}
		}
		p := c.addArg(n * 1000)
		return fmt.Sprintf("t.duration_ms >= $%d", p), nil
	case "lte":
		n, err := asInt64(raw)
		if err != nil || n < 0 {
			return "", SmartPlaylistValidationError{Message: "durationSec must be a non-negative integer"}
		}
		p := c.addArg(n * 1000)
		return fmt.Sprintf("t.duration_ms <= $%d", p), nil
	case "between":
		lo, hi, err := asInt64Range(raw)
		if err != nil || lo < 0 || lo > hi {
			return "", SmartPlaylistValidationError{Message: "durationSec between requires [min, max] with 0 <= min <= max"}
		}
		p1 := c.addArg(lo * 1000)
		p2 := c.addArg(hi * 1000)
		return fmt.Sprintf("t.duration_ms BETWEEN $%d AND $%d", p1, p2), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported durationSec operator %q", op)}
	}
}

func (c *sqlCompiler) compileAddedAtRule(op string, raw any) (string, error) {
	switch op {
	case "inLastDays":
		days, err := asPositiveDays(raw)
		if err != nil {
			return "", err
		}
		cutoff := c.now.Add(-time.Duration(days) * 24 * time.Hour)
		p := c.addArg(cutoff)
		return fmt.Sprintf("t.added_at >= $%d", p), nil
	case "notInLastDays":
		days, err := asPositiveDays(raw)
		if err != nil {
			return "", err
		}
		cutoff := c.now.Add(-time.Duration(days) * 24 * time.Hour)
		p := c.addArg(cutoff)
		return fmt.Sprintf("t.added_at < $%d", p), nil
	case "after":
		ts, err := asTimestamp(raw)
		if err != nil {
			return "", err
		}
		p := c.addArg(ts)
		return fmt.Sprintf("t.added_at >= $%d", p), nil
	case "before":
		ts, err := asTimestamp(raw)
		if err != nil {
			return "", err
		}
		p := c.addArg(ts)
		return fmt.Sprintf("t.added_at < $%d", p), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported addedAt operator %q", op)}
	}
}

func (c *sqlCompiler) compileFolderRule(op string, raw any) (string, error) {
	val, err := asNonEmptyString(raw)
	if err != nil {
		return "", SmartPlaylistValidationError{Message: "folder rule value must be a non-empty path"}
	}
	clean := strings.Trim(strings.ReplaceAll(val, "\\", "/"), "/")
	if clean == "" || strings.Contains(clean, "..") {
		return "", SmartPlaylistValidationError{Message: "invalid folder path"}
	}
	pExact := c.addArg(clean)
	pPrefix := c.addArg(clean + "/")
	matchExpr := fmt.Sprintf("(t.rel_path = $%d OR substr(t.rel_path, 1, length($%d)) = $%d)", pExact, pPrefix, pPrefix)
	switch op {
	case "under":
		return matchExpr, nil
	case "notUnder":
		return fmt.Sprintf("NOT %s", matchExpr), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported folder operator %q", op)}
	}
}

func (c *sqlCompiler) compileFormatRule(op string, raw any) (string, error) {
	validateFmt := func(s string) (string, error) {
		norm := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(s)), ".")
		if _, ok := allowedAudioFormats[norm]; !ok {
			return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported audio format %q", s)}
		}
		return "." + norm, nil
	}
	switch op {
	case "is":
		val, err := asNonEmptyString(raw)
		if err != nil {
			return "", SmartPlaylistValidationError{Message: "format value must be a non-empty string"}
		}
		ext, err := validateFmt(val)
		if err != nil {
			return "", err
		}
		p := c.addArg("%" + ext)
		return fmt.Sprintf("LOWER(t.rel_path) LIKE $%d", p), nil
	case "in":
		vals, err := asStringSlice(raw)
		if err != nil || len(vals) == 0 {
			return "", SmartPlaylistValidationError{Message: "format in requires a non-empty list of formats"}
		}
		parts := make([]string, 0, len(vals))
		for _, v := range vals {
			ext, err := validateFmt(v)
			if err != nil {
				return "", err
			}
			p := c.addArg("%" + ext)
			parts = append(parts, fmt.Sprintf("LOWER(t.rel_path) LIKE $%d", p))
		}
		return "(" + strings.Join(parts, " OR ") + ")", nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported format operator %q", op)}
	}
}

func (c *sqlCompiler) compilePlayCountRule(op string, raw any, userID int64) (string, error) {
	u := c.ensureUserID(userID)
	switch op {
	case "is":
		n, err := asInt64(raw)
		if err != nil || n < 0 {
			return "", SmartPlaylistValidationError{Message: "playCount must be a non-negative integer"}
		}
		if n == 0 {
			// Anti-join lets PostgreSQL walk the sort index and stop at LIMIT
			// without scanning all 100k rows.
			return fmt.Sprintf(
				"NOT EXISTS (SELECT 1 FROM music_play_history h_np WHERE h_np.user_id = $%d AND h_np.serial = t.serial AND h_np.rel_path = t.rel_path AND h_np.play_count > 0)",
				u,
			), nil
		}
		c.needPlayHist = true
		p := c.addArg(n)
		return fmt.Sprintf("h.play_count = $%d", p), nil
	case "gte":
		n, err := asInt64(raw)
		if err != nil || n < 0 {
			return "", SmartPlaylistValidationError{Message: "playCount must be a non-negative integer"}
		}
		if n == 0 {
			return "TRUE", nil
		}
		c.needPlayHist = true
		p := c.addArg(n)
		return fmt.Sprintf("h.play_count >= $%d", p), nil
	case "lte":
		n, err := asInt64(raw)
		if err != nil || n < 0 {
			return "", SmartPlaylistValidationError{Message: "playCount must be a non-negative integer"}
		}
		if n == 0 {
			return fmt.Sprintf(
				"NOT EXISTS (SELECT 1 FROM music_play_history h_np WHERE h_np.user_id = $%d AND h_np.serial = t.serial AND h_np.rel_path = t.rel_path AND h_np.play_count > 0)",
				u,
			), nil
		}
		p := c.addArg(n)
		return fmt.Sprintf(
			"NOT EXISTS (SELECT 1 FROM music_play_history h_np WHERE h_np.user_id = $%d AND h_np.serial = t.serial AND h_np.rel_path = t.rel_path AND h_np.play_count > $%d)",
			u, p,
		), nil
	case "between":
		lo, hi, err := asInt64Range(raw)
		if err != nil || lo < 0 || lo > hi {
			return "", SmartPlaylistValidationError{Message: "playCount between requires [min, max] with 0 <= min <= max"}
		}
		if lo == 0 {
			p := c.addArg(hi)
			return fmt.Sprintf(
				"NOT EXISTS (SELECT 1 FROM music_play_history h_np WHERE h_np.user_id = $%d AND h_np.serial = t.serial AND h_np.rel_path = t.rel_path AND h_np.play_count > $%d)",
				u, p,
			), nil
		}
		c.needPlayHist = true
		p1 := c.addArg(lo)
		p2 := c.addArg(hi)
		return fmt.Sprintf("h.play_count BETWEEN $%d AND $%d", p1, p2), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported playCount operator %q", op)}
	}
}

func (c *sqlCompiler) compileLastPlayedRule(op string, raw any, userID int64) (string, error) {
	u := c.ensureUserID(userID)
	switch op {
	case "never":
		return fmt.Sprintf(
			"NOT EXISTS (SELECT 1 FROM music_play_history h_lp WHERE h_lp.user_id = $%d AND h_lp.serial = t.serial AND h_lp.rel_path = t.rel_path)",
			u,
		), nil
	case "inLastDays":
		days, err := asPositiveDays(raw)
		if err != nil {
			return "", err
		}
		c.needPlayHist = true
		cutoff := c.now.Add(-time.Duration(days) * 24 * time.Hour)
		p := c.addArg(cutoff)
		return fmt.Sprintf("h.last_played_at >= $%d", p), nil
	case "notInLastDays":
		days, err := asPositiveDays(raw)
		if err != nil {
			return "", err
		}
		// Includes never-played tracks (matches "Forgotten favorites").
		cutoff := c.now.Add(-time.Duration(days) * 24 * time.Hour)
		p := c.addArg(cutoff)
		return fmt.Sprintf(
			"NOT EXISTS (SELECT 1 FROM music_play_history h_lp WHERE h_lp.user_id = $%d AND h_lp.serial = t.serial AND h_lp.rel_path = t.rel_path AND h_lp.last_played_at >= $%d)",
			u, p,
		), nil
	case "after":
		ts, err := asTimestamp(raw)
		if err != nil {
			return "", err
		}
		c.needPlayHist = true
		p := c.addArg(ts)
		return fmt.Sprintf("h.last_played_at >= $%d", p), nil
	case "before":
		ts, err := asTimestamp(raw)
		if err != nil {
			return "", err
		}
		c.needPlayHist = true
		p := c.addArg(ts)
		return fmt.Sprintf("h.last_played_at < $%d", p), nil
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported lastPlayed operator %q", op)}
	}
}

func (c *sqlCompiler) compileRatingRule(op string, raw any, userID int64) (string, error) {
	u := c.ensureUserID(userID)
	switch op {
	case "unrated":
		return fmt.Sprintf(
			"NOT EXISTS (SELECT 1 FROM music_ratings r_nr WHERE r_nr.user_id = $%d AND r_nr.item_kind = 'track' AND r_nr.serial = t.serial AND r_nr.item_key = t.rel_path)",
			u,
		), nil
	case "is", "gte", "lte":
		n, err := asInt64(raw)
		if err != nil || n < 1 || n > 5 {
			return "", SmartPlaylistValidationError{Message: "rating must be between 1 and 5"}
		}
		c.needRatings = true
		p := c.addArg(n)
		switch op {
		case "is":
			return fmt.Sprintf("r.rating = $%d", p), nil
		case "gte":
			return fmt.Sprintf("r.rating >= $%d", p), nil
		default:
			return fmt.Sprintf("r.rating <= $%d", p), nil
		}
	default:
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported rating operator %q", op)}
	}
}

func (c *sqlCompiler) compileLovedRule(op string, raw any, userID int64) (string, error) {
	if op != "is" {
		return "", SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported loved operator %q", op)}
	}
	b, ok := raw.(bool)
	if !ok {
		return "", SmartPlaylistValidationError{Message: "loved rule value must be true or false"}
	}
	u := c.ensureUserID(userID)
	if b {
		c.needFavorites = true
		return "f.starred_at IS NOT NULL", nil
	}
	return fmt.Sprintf(
		"NOT EXISTS (SELECT 1 FROM music_favorites f_nl WHERE f_nl.user_id = $%d AND f_nl.item_kind = 'track' AND f_nl.serial = t.serial AND f_nl.item_key = t.rel_path)",
		u,
	), nil
}

func (c *sqlCompiler) compileSort(sort SmartPlaylistSort, userID int64, seed int64) (orderSQL string, isRandom bool, err error) {
	field := strings.TrimSpace(sort.Field)
	if field == "" {
		field = "albumOrder"
	}
	dir := strings.ToUpper(strings.TrimSpace(sort.Order))
	if dir == "" {
		switch field {
		case "addedAt", "lastPlayed", "playCount", "rating":
			dir = "DESC"
		default:
			dir = "ASC"
		}
	}
	if dir != "ASC" && dir != "DESC" {
		return "", false, SmartPlaylistValidationError{Message: "sort.order must be asc or desc"}
	}

	switch field {
	case "albumOrder":
		if dir == "DESC" {
			return "LOWER(t.album_artist) DESC, LOWER(t.album) DESC, COALESCE(t.disc_no, 0) DESC, COALESCE(t.track_no, 0) DESC, LOWER(t.title) DESC, t.id DESC", false, nil
		}
		return "LOWER(t.album_artist) ASC, LOWER(t.album) ASC, COALESCE(t.disc_no, 0) ASC, COALESCE(t.track_no, 0) ASC, LOWER(t.title) ASC, t.id ASC", false, nil
	case "title":
		return fmt.Sprintf("LOWER(t.title) %s, t.id ASC", dir), false, nil
	case "artist":
		return fmt.Sprintf("LOWER(t.artist) %s, LOWER(t.title) ASC, t.id ASC", dir), false, nil
	case "album":
		return fmt.Sprintf("LOWER(t.album) %s, COALESCE(t.disc_no, 0) ASC, COALESCE(t.track_no, 0) ASC, t.id ASC", dir), false, nil
	case "year":
		return fmt.Sprintf("t.year %s NULLS LAST, LOWER(t.album) ASC, t.id ASC", dir), false, nil
	case "addedAt":
		return fmt.Sprintf("t.added_at %s, t.id %s", dir, dir), false, nil
	case "durationSec":
		return fmt.Sprintf("t.duration_ms %s NULLS LAST, t.id ASC", dir), false, nil
	case "playCount":
		c.ensureUserID(userID)
		c.needPlayHist = true
		return fmt.Sprintf("COALESCE(h.play_count, 0) %s, h.last_played_at DESC NULLS LAST, t.id ASC", dir), false, nil
	case "lastPlayed":
		c.ensureUserID(userID)
		c.needPlayHist = true
		return fmt.Sprintf("h.last_played_at %s NULLS LAST, t.id ASC", dir), false, nil
	case "rating":
		c.ensureUserID(userID)
		c.needRatings = true
		return fmt.Sprintf("r.rating %s NULLS LAST, t.id ASC", dir), false, nil
	case "random":
		p := c.addArg(fmt.Sprintf("%d", seed))
		return fmt.Sprintf("hashtext(t.id::text || ':' || $%d) ASC, t.id ASC", p), true, nil
	default:
		return "", false, SmartPlaylistValidationError{Message: fmt.Sprintf("unsupported sort field %q", field)}
	}
}

// EvaluateSmartPlaylist compiles spec into parameterized PostgreSQL queries
// (the dynamic-query exception alongside internal/db/music_search.go) and
// returns one page of matching readable tracks plus the bounded total count.
func EvaluateSmartPlaylist(ctx context.Context, sqlDB *sql.DB, params EvaluateSmartPlaylistParams) (EvaluateSmartPlaylistResult, error) {
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, SmartPlaylistQueryTimeout)
		defer cancel()
	}

	compiled, err := compileSmartPlaylistSpec(
		params.Spec,
		params.UserID,
		params.Unrestricted,
		params.ReadableRoots,
		params.Seed,
		params.Now,
	)
	if err != nil {
		return EvaluateSmartPlaylistResult{}, err
	}

	if !params.Unrestricted && len(params.ReadableRoots) == 0 {
		return EvaluateSmartPlaylistResult{Rows: []SmartPlaylistRow{}}, nil
	}

	pageLimit := params.Limit
	if pageLimit <= 0 {
		pageLimit = 100
	}
	offset := max(params.Offset, 0)

	// Duration-capped smart playlists or symlink-filtered non-admins stream
	// sorted rows bounded by maxTracks so cumulative minutes and authoritative
	// Filter checks stay exact.
	if compiled.maxMinutes > 0 || params.Filter != nil {
		return evaluateSmartPlaylistStream(ctx, sqlDB, compiled, params.UserID, offset, pageLimit, params.Filter)
	}

	countJoins := buildJoins(compiled.userIDParam, compiled.whereNeedPlayHist, compiled.whereNeedRatings, compiled.whereNeedFavorites)
	countArgs := append([]any(nil), compiled.args[:compiled.whereArgCount]...)
	countArgs = append(countArgs, compiled.maxTracks)
	countSQL := fmt.Sprintf(
		`SELECT CAST(COUNT(*) AS BIGINT) FROM (SELECT 1 FROM music_tracks t%s WHERE %s LIMIT $%d) sub`,
		countJoins, compiled.whereSQL, len(countArgs),
	)
	var total int64
	if err := sqlDB.QueryRowContext(ctx, countSQL, countArgs...).Scan(&total); err != nil {
		return EvaluateSmartPlaylistResult{}, fmt.Errorf("count smart playlist: %w", err)
	}
	if total == 0 || int64(offset) >= total {
		return EvaluateSmartPlaylistResult{Rows: []SmartPlaylistRow{}, Total: int(total)}, nil
	}

	remaining := int(total) - offset
	fetchLimit := min(pageLimit, remaining)

	joins := buildInnerJoins(compiled)
	pageArgs := append([]any(nil), compiled.args...)
	limitParam := len(pageArgs) + 1
	offsetParam := len(pageArgs) + 2
	userParam := len(pageArgs) + 3
	pageArgs = append(pageArgs, fetchLimit, offset, params.UserID)

	pageSQL := buildPageQuery(joins, compiled.whereSQL, compiled.orderSQL, limitParam, offsetParam, userParam)
	rows, err := querySmartPlaylistRows(ctx, sqlDB, pageSQL, pageArgs)
	if err != nil {
		return EvaluateSmartPlaylistResult{}, err
	}
	var durationMs int64
	for _, r := range rows {
		if r.Track.DurationMs.Valid && r.Track.DurationMs.Int64 > 0 {
			durationMs += r.Track.DurationMs.Int64
		}
	}
	return EvaluateSmartPlaylistResult{
		Rows:       rows,
		Total:      int(total),
		DurationMs: durationMs,
	}, nil
}

func evaluateSmartPlaylistStream(
	ctx context.Context,
	sqlDB *sql.DB,
	compiled compiledSmartPlaylist,
	userID int64,
	offset, pageLimit int,
	filter func(SmartPlaylistRow) bool,
) (EvaluateSmartPlaylistResult, error) {
	joins := buildInnerJoins(compiled)
	maxDurMs := int64(compiled.maxMinutes) * 60 * 1000
	const batchSize = 250

	out := make([]SmartPlaylistRow, 0, min(pageLimit, compiled.maxTracks))
	total := 0
	var totalDurMs int64

	for sqlOffset := 0; total < compiled.maxTracks; sqlOffset += batchSize {
		fetch := batchSize
		if filter == nil && compiled.maxMinutes == 0 {
			fetch = min(batchSize, compiled.maxTracks-total)
		}
		pageArgs := append([]any(nil), compiled.args...)
		limitParam := len(pageArgs) + 1
		offsetParam := len(pageArgs) + 2
		userParam := len(pageArgs) + 3
		pageArgs = append(pageArgs, fetch, sqlOffset, userID)

		pageSQL := buildPageQuery(joins, compiled.whereSQL, compiled.orderSQL, limitParam, offsetParam, userParam)
		batch, err := querySmartPlaylistRows(ctx, sqlDB, pageSQL, pageArgs)
		if err != nil {
			return EvaluateSmartPlaylistResult{}, err
		}
		for _, row := range batch {
			if filter != nil && !filter(row) {
				continue
			}
			rowDur := int64(0)
			if row.Track.DurationMs.Valid && row.Track.DurationMs.Int64 > 0 {
				rowDur = row.Track.DurationMs.Int64
			}
			if maxDurMs > 0 && total > 0 && totalDurMs+rowDur > maxDurMs {
				return EvaluateSmartPlaylistResult{Rows: out, Total: total, DurationMs: totalDurMs}, nil
			}
			if total >= offset && len(out) < pageLimit {
				out = append(out, row)
			}
			total++
			totalDurMs += rowDur
			if total >= compiled.maxTracks || (maxDurMs > 0 && totalDurMs >= maxDurMs) {
				return EvaluateSmartPlaylistResult{Rows: out, Total: total, DurationMs: totalDurMs}, nil
			}
		}
		if len(batch) < fetch {
			break
		}
	}
	return EvaluateSmartPlaylistResult{Rows: out, Total: total, DurationMs: totalDurMs}, nil
}

func buildInnerJoins(compiled compiledSmartPlaylist) string {
	return buildJoins(compiled.userIDParam, compiled.needPlayHist, compiled.needRatings, compiled.needFavorites)
}

func buildJoins(userIDParam int, needPlayHist, needRatings, needFavorites bool) string {
	var b strings.Builder
	if needPlayHist {
		fmt.Fprintf(&b, "\n\tLEFT JOIN music_play_history h ON h.user_id = $%d AND h.serial = t.serial AND h.rel_path = t.rel_path", userIDParam)
	}
	if needRatings {
		fmt.Fprintf(&b, "\n\tLEFT JOIN music_ratings r ON r.user_id = $%d AND r.item_kind = 'track' AND r.serial = t.serial AND r.item_key = t.rel_path", userIDParam)
	}
	if needFavorites {
		fmt.Fprintf(&b, "\n\tLEFT JOIN music_favorites f ON f.user_id = $%d AND f.item_kind = 'track' AND f.serial = t.serial AND f.item_key = t.rel_path", userIDParam)
	}
	return b.String()
}

func buildPageQuery(joins, whereSQL, orderSQL string, limitParam, offsetParam, userParam int) string {
	// The inner subquery filters and sorts using only the joined tables needed
	// by the rules/sort and returns at most `limit` track IDs with their exact
	// ordering; the outer query decorates just those returned rows with the
	// caller's play count, last played date, rating, and favorite flag.
	return fmt.Sprintf(`
	WITH matched AS (
		SELECT t.id, ROW_NUMBER() OVER () AS rn
		FROM (
			SELECT t.id
			FROM music_tracks t%s
			WHERE %s
			ORDER BY %s
			LIMIT $%d OFFSET $%d
		) t
	)
	SELECT
		t.id, t.serial, t.rel_path, t.size, t.mtime, t.scanner_version,
		t.title, t.artist, t.album_artist, t.album, t.album_key, t.genre,
		t.track_no, t.disc_no, t.year, t.duration_ms, t.duration_exact,
		t.cover_source, t.cover_key,
		t.composer, t.composer_sort, t.work_title, t.work_key, t.work_source,
		t.grouping, t.mb_work_id, t.catalog_no, t.movement_name, t.movement_no,
		t.movement_total, t.recording_key, t.conductor, t.ensemble, t.soloist,
		t.added_at,
		CAST(COALESCE(h.play_count, 0) AS BIGINT) AS play_count,
		h.last_played_at,
		CAST(COALESCE(r.rating, 0) AS BIGINT) AS rating,
		CAST(f.starred_at IS NOT NULL AS BOOLEAN) AS loved
	FROM matched m
	JOIN music_tracks t ON t.id = m.id
	LEFT JOIN music_play_history h
		ON h.user_id = $%d AND h.serial = t.serial AND h.rel_path = t.rel_path
	LEFT JOIN music_ratings r
		ON r.user_id = $%d AND r.item_kind = 'track' AND r.serial = t.serial AND r.item_key = t.rel_path
	LEFT JOIN music_favorites f
		ON f.user_id = $%d AND f.item_kind = 'track' AND f.serial = t.serial AND f.item_key = t.rel_path
	ORDER BY m.rn`,
		joins, whereSQL, orderSQL, limitParam, offsetParam, userParam, userParam, userParam,
	)
}

func querySmartPlaylistRows(ctx context.Context, sqlDB *sql.DB, query string, args []any) ([]SmartPlaylistRow, error) {
	rows, err := sqlDB.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, fmt.Errorf("evaluate smart playlist: %w", err)
	}
	defer func() { _ = rows.Close() }()

	out := []SmartPlaylistRow{}
	for rows.Next() {
		var r SmartPlaylistRow
		t := &r.Track
		if err := rows.Scan(
			&t.ID, &t.Serial, &t.RelPath, &t.Size, &t.Mtime, &t.ScannerVersion,
			&t.Title, &t.Artist, &t.AlbumArtist, &t.Album, &t.AlbumKey, &t.Genre,
			&t.TrackNo, &t.DiscNo, &t.Year, &t.DurationMs, &t.DurationExact,
			&t.CoverSource, &t.CoverKey,
			&t.Composer, &t.ComposerSort, &t.WorkTitle, &t.WorkKey, &t.WorkSource,
			&t.Grouping, &t.MbWorkID, &t.CatalogNo, &t.MovementName, &t.MovementNo,
			&t.MovementTotal, &t.RecordingKey, &t.Conductor, &t.Ensemble, &t.Soloist,
			&t.AddedAt,
			&r.PlayCount, &r.LastPlayedAt, &r.Rating, &r.Loved,
		); err != nil {
			return nil, fmt.Errorf("scan smart playlist row: %w", err)
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("evaluate smart playlist: %w", err)
	}
	return out, nil
}

// ExplainSmartPlaylist returns PostgreSQL's EXPLAIN (ANALYZE, FORMAT TEXT)
// output for the compiled smart playlist page query, used by performance tests.
func ExplainSmartPlaylist(ctx context.Context, sqlDB *sql.DB, params EvaluateSmartPlaylistParams) (string, error) {
	compiled, err := compileSmartPlaylistSpec(
		params.Spec,
		params.UserID,
		params.Unrestricted,
		params.ReadableRoots,
		params.Seed,
		params.Now,
	)
	if err != nil {
		return "", err
	}
	limit := params.Limit
	if limit <= 0 {
		limit = 100
	}
	joins := buildInnerJoins(compiled)
	pageArgs := append([]any(nil), compiled.args...)
	limitParam := len(pageArgs) + 1
	offsetParam := len(pageArgs) + 2
	userParam := len(pageArgs) + 3
	pageArgs = append(pageArgs, limit, max(params.Offset, 0), params.UserID)

	q := "EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) " +
		buildPageQuery(joins, compiled.whereSQL, compiled.orderSQL, limitParam, offsetParam, userParam)
	rows, err := sqlDB.QueryContext(ctx, q, pageArgs...)
	if err != nil {
		return "", err
	}
	defer func() { _ = rows.Close() }()
	var lines []string
	for rows.Next() {
		var line string
		if err := rows.Scan(&line); err != nil {
			return "", err
		}
		lines = append(lines, line)
	}
	return strings.Join(lines, "\n"), rows.Err()
}

func escapeLikeLiteral(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `%`, `\%`)
	s = strings.ReplaceAll(s, `_`, `\_`)
	return s
}

func asNonEmptyString(raw any) (string, error) {
	s, ok := raw.(string)
	if !ok {
		return "", errors.New("expected string")
	}
	s = strings.TrimSpace(s)
	if s == "" {
		return "", errors.New("empty string")
	}
	return s, nil
}

func asStringSlice(raw any) ([]string, error) {
	switch v := raw.(type) {
	case []string:
		out := make([]string, 0, len(v))
		for _, item := range v {
			trimmed := strings.TrimSpace(item)
			if trimmed == "" {
				return nil, errors.New("empty list item")
			}
			out = append(out, trimmed)
		}
		return out, nil
	case []any:
		out := make([]string, 0, len(v))
		for _, item := range v {
			s, err := asNonEmptyString(item)
			if err != nil {
				return nil, err
			}
			out = append(out, s)
		}
		return out, nil
	default:
		return nil, errors.New("expected list of strings")
	}
}

func asInt64(raw any) (int64, error) {
	switch v := raw.(type) {
	case int:
		return int64(v), nil
	case int64:
		return v, nil
	case float64:
		if float64(int64(v)) != v {
			return 0, errors.New("expected integer")
		}
		return int64(v), nil
	default:
		return 0, errors.New("expected integer")
	}
}

func asInt64Range(raw any) (int64, int64, error) {
	switch v := raw.(type) {
	case []int:
		if len(v) != 2 {
			return 0, 0, errors.New("expected two integers")
		}
		return int64(v[0]), int64(v[1]), nil
	case []int64:
		if len(v) != 2 {
			return 0, 0, errors.New("expected two integers")
		}
		return v[0], v[1], nil
	case []any:
		if len(v) != 2 {
			return 0, 0, errors.New("expected two integers")
		}
		lo, err := asInt64(v[0])
		if err != nil {
			return 0, 0, err
		}
		hi, err := asInt64(v[1])
		if err != nil {
			return 0, 0, err
		}
		return lo, hi, nil
	default:
		return 0, 0, errors.New("expected [min, max]")
	}
}

func asPositiveDays(raw any) (int64, error) {
	n, err := asInt64(raw)
	if err != nil || n < 1 || n > 36500 {
		return 0, SmartPlaylistValidationError{Message: "days must be an integer between 1 and 36500"}
	}
	return n, nil
}

func asTimestamp(raw any) (time.Time, error) {
	s, err := asNonEmptyString(raw)
	if err != nil {
		return time.Time{}, SmartPlaylistValidationError{Message: "date value must be an RFC3339 or YYYY-MM-DD string"}
	}
	if ts, err := time.Parse(time.RFC3339, s); err == nil {
		return ts.UTC(), nil
	}
	if ts, err := time.Parse("2006-01-02", s); err == nil {
		return ts.UTC(), nil
	}
	return time.Time{}, SmartPlaylistValidationError{Message: "date value must be RFC3339 or YYYY-MM-DD"}
}
