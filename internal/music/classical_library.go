package music

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

var (
	// ErrWorkNotFound is returned by GetWork when no readable tracks carry the
	// requested workKey.
	ErrWorkNotFound = errors.New("music: work not found")
	// ErrPersonNotFound is returned by GetPerson when the caller cannot read
	// any credits or albums for the requested person.
	ErrPersonNotFound = errors.New("music: person not found")
)

// Composer is one credited composer and what the caller can read of their
// catalog.
type Composer struct {
	Name           string `json:"name"`
	SortName       string `json:"sortName"`
	WorkCount      int    `json:"workCount"`
	RecordingCount int    `json:"recordingCount"`
	TrackCount     int    `json:"trackCount"`
	CoverSerial    string `json:"coverSerial"`
	CoverPath      string `json:"coverPath"`
}

// Work is one grouped musical composition across all readable recordings.
type Work struct {
	WorkKey        string `json:"workKey"`
	Title          string `json:"title"`
	Composer       string `json:"composer"`
	CatalogNo      string `json:"catalogNo"`
	RecordingCount int    `json:"recordingCount"`
	TrackCount     int    `json:"trackCount"`
	CoverSerial    string `json:"coverSerial"`
	CoverPath      string `json:"coverPath"`
}

// Recording is one performance of a Work, grouping its movement tracks in
// playback order.
type Recording struct {
	RecordingKey string  `json:"recordingKey"`
	AlbumKey     string  `json:"albumKey"`
	AlbumTitle   string  `json:"albumTitle"`
	Year         int     `json:"year"`
	Conductor    string  `json:"conductor"`
	Ensemble     string  `json:"ensemble"`
	Soloist      string  `json:"soloist"`
	AlbumArtist  string  `json:"albumArtist"`
	DurationMs   int64   `json:"durationMs"`
	CoverSerial  string  `json:"coverSerial"`
	CoverPath    string  `json:"coverPath"`
	Movements    []Track `json:"movements"`
}

// WorkDetail is one Work together with every Recording the caller can read.
type WorkDetail struct {
	WorkKey    string      `json:"workKey"`
	Title      string      `json:"title"`
	Composer   string      `json:"composer"`
	CatalogNo  string      `json:"catalogNo"`
	MBWorkID   string      `json:"mbWorkId,omitempty"`
	Recordings []Recording `json:"recordings"`
}

// PersonRecording summarizes one recording in which a person is credited as
// conductor, ensemble, soloist, or performer.
type PersonRecording struct {
	Role         string `json:"role"`
	Instrument   string `json:"instrument,omitempty"`
	WorkKey      string `json:"workKey"`
	WorkTitle    string `json:"workTitle"`
	Composer     string `json:"composer"`
	RecordingKey string `json:"recordingKey"`
	AlbumKey     string `json:"albumKey"`
	AlbumTitle   string `json:"albumTitle"`
	Year         int    `json:"year"`
	TrackCount   int    `json:"trackCount"`
	DurationMs   int64  `json:"durationMs"`
	CoverSerial  string `json:"coverSerial"`
	CoverPath    string `json:"coverPath"`
}

// PersonDetail is a multi-role view for one musician across composer,
// conductor, ensemble, soloist, performer, and album-artist credits.
type PersonDetail struct {
	Name                string            `json:"name"`
	Roles               []string          `json:"roles"`
	WorksComposed       []Work            `json:"worksComposed"`
	RecordingsPerformed []PersonRecording `json:"recordingsPerformed"`
	Albums              []Album           `json:"albums"`
}

// ListComposersParams is a page of composers for one caller.
type ListComposersParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	Offset int
	Limit  int
}

// ListComposersResult is a page of composers and how many the caller can see.
type ListComposersResult struct {
	Composers []Composer
	Total     int
}

// ListComposers returns composers sorted by ComposerSort when tagged and
// alphabetically by Name otherwise.
func ListComposers(params ListComposersParams) (ListComposersResult, error) {
	return listComposers(params)
}

// ListWorksParams is a page of grouped works for one caller.
type ListWorksParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Access   accessutil.Access
	Composer *string
	Offset   int
	Limit    int
}

// ListWorksResult is a page of works and how many the caller can see.
type ListWorksResult struct {
	Works []Work
	Total int
}

// ListWorks returns grouped works ordered by composer then title.
func ListWorks(params ListWorksParams) (ListWorksResult, error) {
	return listWorks(params)
}

// GetWorkParams asks for one work and its readable recordings.
type GetWorkParams struct {
	Ctx     context.Context
	DB      *sql.DB
	Access  accessutil.Access
	WorkKey string
}

// GetWork returns one Work and every readable Recording of it, each with its
// movements ordered for playback.
func GetWork(params GetWorkParams) (WorkDetail, error) {
	return getWork(params)
}

// GetPersonParams asks for a multi-role view of one person.
type GetPersonParams struct {
	Ctx    context.Context
	DB     *sql.DB
	Access accessutil.Access
	Name   string
}

// GetPerson returns every role a musician plays across readable tracks:
// works composed, recordings conducted/performed, and albums credited to them.
func GetPerson(params GetPersonParams) (PersonDetail, error) {
	return getPerson(params)
}

// syncTrackCredits replaces the music_track_credits rows for trackID inside
// an open transaction.
func syncTrackCredits(ctx context.Context, q db.Querier, trackID int64, tags Tags) error {
	if err := q.DeleteMusicTrackCredits(ctx, trackID); err != nil {
		return err
	}
	for _, credit := range buildTrackCredits(tags) {
		if err := q.InsertMusicTrackCredit(ctx, db.InsertMusicTrackCreditParams{
			TrackID:    trackID,
			Role:       credit.role,
			Name:       credit.name,
			SortName:   credit.sortName,
			Instrument: credit.instrument,
			Position:   credit.position,
		}); err != nil {
			return err
		}
	}
	return nil
}

// primaryComposerOf returns the first composer name from a semicolon-joined
// display string.
func primaryComposerOf(joined string) string {
	first, _, _ := strings.Cut(joined, ";")
	return strings.TrimSpace(first)
}

// reconcileAlbumGrouping enforces the GROUPING fallback rule across tracks of
// one album: when WORK is absent, GROUPING becomes the work title if either
// movement metadata is present on that track OR >= 2 tracks with COMPOSER set
// on the same album share that exact grouping value.
func reconcileAlbumGrouping(ctx context.Context, q db.Querier, albumKey string) error {
	rows, err := q.ListAlbumGroupingTracks(ctx, albumKey)
	if err != nil {
		return err
	}
	if len(rows) == 0 {
		return nil
	}
	counts := make(map[string]int, len(rows))
	for _, row := range rows {
		if strings.TrimSpace(row.Composer) != "" {
			counts[strings.ToLower(strings.TrimSpace(row.Grouping))]++
		}
	}
	for _, row := range rows {
		groupKey := strings.ToLower(strings.TrimSpace(row.Grouping))
		hasMovement := row.MovementName != "" || row.MovementNo.Valid
		qualifies := hasMovement || (strings.TrimSpace(row.Composer) != "" && counts[groupKey] >= 2)
		primaryComp := primaryComposerOf(row.Composer)

		var wantTitle, wantKey, wantSource, wantRecording, wantCatalog string
		if qualifies {
			wantTitle = row.Grouping
			wantSource = "grouping"
			wantKey = computeWorkKey(primaryComp, wantTitle, row.MbWorkID)
			wantRecording = computeRecordingKey(
				row.Serial, row.RelPath, row.AlbumArtist, row.Album,
				int(row.DiscNo.Int64), wantKey, row.Conductor, row.Ensemble, row.Soloist,
			)
			wantCatalog = cmp.Or(extractCatalogNo(wantTitle, row.Title, primaryComp, ""), row.CatalogNo)
		} else {
			wantCatalog = extractCatalogNo("", row.Title, primaryComp, "")
		}
		if row.WorkSource == wantSource &&
			(wantSource != "" || row.CatalogNo == wantCatalog) {
			// Check whether the computed work/recording keys already match
			// when promoting or demoting; always write when work_source flips.
			if wantSource == "" {
				continue
			}
		}
		if err := q.UpdateMusicTrackWorkGrouping(ctx, db.UpdateMusicTrackWorkGroupingParams{
			ID:           row.ID,
			WorkTitle:    wantTitle,
			WorkKey:      wantKey,
			WorkSource:   wantSource,
			RecordingKey: wantRecording,
			CatalogNo:    wantCatalog,
		}); err != nil {
			return err
		}
	}
	return nil
}

// hasClassicalForAccess reports whether the caller can read at least one track
// carrying a composer credit or a grouped work.
func hasClassicalForAccess(ctx context.Context, sqlDB *sql.DB, access accessutil.Access) (bool, error) {
	if access.Principal().IsAdmin {
		return db.NewQueries(sqlDB).HasClassicalMusic(ctx)
	}
	found := false
	err := streamReadableWithCredits(ctx, sqlDB, access, func(row db.MusicTrack, credits []db.MusicTrackCredit) bool {
		if row.WorkKey != "" {
			found = true
			return false
		}
		for _, c := range credits {
			if c.Role == "composer" && c.Name != "" {
				found = true
				return false
			}
		}
		return true
	})
	return found, err
}

// streamReadableWithCredits streams readable tracks in id order and batch-loads
// their music_track_credits via JSON array expansion (no lib/pq). Returning
// false from visit stops early.
func streamReadableWithCredits(
	ctx context.Context,
	sqlDB *sql.DB,
	access accessutil.Access,
	visit func(row db.MusicTrack, credits []db.MusicTrackCredit) bool,
) error {
	q := db.NewQueries(sqlDB)
	var after int64
	for {
		rows, err := q.ListMusicTracksAfter(ctx, db.ListMusicTracksAfterParams{AfterID: after, Limit: streamBatch})
		if err != nil {
			return err
		}
		readableRows := make([]db.MusicTrack, 0, len(rows))
		ids := make([]string, 0, len(rows))
		for _, row := range rows {
			if readable(access, row) {
				readableRows = append(readableRows, row)
				ids = append(ids, strconv.FormatInt(row.ID, 10))
			}
		}
		if len(readableRows) > 0 {
			encoded := db.MarshalStringList(ids)
			allCredits, err := q.ListMusicTrackCreditsByTrackIDs(ctx, encoded)
			if err != nil {
				return err
			}
			byTrack := make(map[int64][]db.MusicTrackCredit, len(readableRows))
			for _, c := range allCredits {
				byTrack[c.TrackID] = append(byTrack[c.TrackID], c)
			}
			for _, row := range readableRows {
				if !visit(row, byTrack[row.ID]) {
					return nil
				}
			}
		}
		if len(rows) < streamBatch {
			return nil
		}
		after = rows[len(rows)-1].ID
	}
}

type composerGroup struct {
	composer   Composer
	works      map[string]struct{}
	recordings map[string]struct{}
	tracks     map[int64]struct{}
	cover      coverPick
}

func composerSortKey(c Composer) string {
	if strings.TrimSpace(c.SortName) != "" {
		return strings.ToLower(c.SortName)
	}
	return strings.ToLower(c.Name)
}

func listComposers(params ListComposersParams) (ListComposersResult, error) {
	var composers []Composer
	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListMusicComposers(params.Ctx)
		if err != nil {
			return ListComposersResult{}, err
		}
		composers = make([]Composer, 0, len(rows))
		for _, row := range rows {
			composers = append(composers, Composer{
				Name:           row.Name,
				SortName:       row.SortName,
				WorkCount:      int(row.WorkCount),
				RecordingCount: int(row.RecordingCount),
				TrackCount:     int(row.TrackCount),
				CoverSerial:    row.CoverSerial,
				CoverPath:      row.CoverPath,
			})
		}
	} else {
		groups := map[string]*composerGroup{}
		err := streamReadableWithCredits(params.Ctx, params.DB, params.Access, func(row db.MusicTrack, credits []db.MusicTrackCredit) bool {
			for _, c := range credits {
				if c.Role != "composer" || c.Name == "" {
					continue
				}
				key := strings.ToLower(c.Name)
				g, seen := groups[key]
				if !seen {
					g = &composerGroup{
						composer:   Composer{Name: c.Name, SortName: c.SortName},
						works:      map[string]struct{}{},
						recordings: map[string]struct{}{},
						tracks:     map[int64]struct{}{},
					}
					groups[key] = g
				} else if g.composer.SortName == "" && c.SortName != "" {
					g.composer.SortName = c.SortName
				}
				if row.WorkKey != "" {
					g.works[row.WorkKey] = struct{}{}
				}
				if row.RecordingKey != "" {
					g.recordings[row.RecordingKey] = struct{}{}
				}
				g.tracks[row.ID] = struct{}{}
				g.cover.consider(row)
			}
			return true
		})
		if err != nil {
			return ListComposersResult{}, err
		}
		composers = make([]Composer, 0, len(groups))
		for _, g := range groups {
			g.composer.WorkCount = len(g.works)
			g.composer.RecordingCount = len(g.recordings)
			g.composer.TrackCount = len(g.tracks)
			g.composer.CoverSerial = g.cover.serial
			g.composer.CoverPath = g.cover.relPath
			composers = append(composers, g.composer)
		}
		slices.SortFunc(composers, func(a, b Composer) int {
			return cmp.Or(
				cmp.Compare(composerSortKey(a), composerSortKey(b)),
				cmp.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)),
			)
		})
	}
	return ListComposersResult{
		Composers: pageOf(composers, params.Offset, params.Limit),
		Total:     len(composers),
	}, nil
}

type workGroup struct {
	work       Work
	recordings map[string]struct{}
	cover      coverPick
}

func listWorks(params ListWorksParams) (ListWorksResult, error) {
	var works []Work
	if params.Access.Principal().IsAdmin {
		qParams := db.ListMusicWorksParams{}
		if params.Composer != nil {
			qParams.FilterComposer = 1
			qParams.Composer = *params.Composer
		}
		rows, err := db.NewQueries(params.DB).ListMusicWorks(params.Ctx, qParams)
		if err != nil {
			return ListWorksResult{}, err
		}
		works = make([]Work, 0, len(rows))
		for _, row := range rows {
			works = append(works, Work{
				WorkKey:        row.WorkKey,
				Title:          row.Title,
				Composer:       row.Composer,
				CatalogNo:      row.CatalogNo,
				RecordingCount: int(row.RecordingCount),
				TrackCount:     int(row.TrackCount),
				CoverSerial:    row.CoverSerial,
				CoverPath:      row.CoverPath,
			})
		}
	} else {
		filterComp := ""
		hasFilter := params.Composer != nil
		if hasFilter {
			filterComp = strings.ToLower(*params.Composer)
		}
		groups := map[string]*workGroup{}
		err := streamReadableWithCredits(params.Ctx, params.DB, params.Access, func(row db.MusicTrack, credits []db.MusicTrackCredit) bool {
			if row.WorkKey == "" {
				return true
			}
			if hasFilter {
				matched := false
				for _, c := range credits {
					if c.Role == "composer" && strings.ToLower(c.Name) == filterComp {
						matched = true
						break
					}
				}
				if !matched {
					return true
				}
			}
			g, seen := groups[row.WorkKey]
			if !seen {
				g = &workGroup{
					work: Work{
						WorkKey:   row.WorkKey,
						Title:     row.WorkTitle,
						Composer:  row.Composer,
						CatalogNo: row.CatalogNo,
					},
					recordings: map[string]struct{}{},
				}
				groups[row.WorkKey] = g
			} else if g.work.CatalogNo == "" && row.CatalogNo != "" {
				g.work.CatalogNo = row.CatalogNo
			}
			if row.RecordingKey != "" {
				g.recordings[row.RecordingKey] = struct{}{}
			}
			g.work.TrackCount++
			g.cover.consider(row)
			return true
		})
		if err != nil {
			return ListWorksResult{}, err
		}
		works = make([]Work, 0, len(groups))
		for _, g := range groups {
			g.work.RecordingCount = len(g.recordings)
			g.work.CoverSerial = g.cover.serial
			g.work.CoverPath = g.cover.relPath
			works = append(works, g.work)
		}
		slices.SortFunc(works, func(a, b Work) int {
			return cmp.Or(
				cmp.Compare(strings.ToLower(a.Composer), strings.ToLower(b.Composer)),
				cmp.Compare(strings.ToLower(a.Title), strings.ToLower(b.Title)),
				cmp.Compare(a.WorkKey, b.WorkKey),
			)
		})
	}
	return ListWorksResult{
		Works: pageOf(works, params.Offset, params.Limit),
		Total: len(works),
	}, nil
}

type recordingBuilder struct {
	rec   Recording
	cover coverPick
}

func getWork(params GetWorkParams) (WorkDetail, error) {
	workKey := strings.TrimSpace(params.WorkKey)
	if workKey == "" {
		return WorkDetail{}, ErrWorkNotFound
	}
	rows, err := db.NewQueries(params.DB).ListMusicTracksByWorkKey(params.Ctx, workKey)
	if err != nil {
		return WorkDetail{}, err
	}
	isAdmin := params.Access.Principal().IsAdmin
	var readableRows []db.MusicTrack
	for _, row := range rows {
		if isAdmin || readable(params.Access, row) {
			readableRows = append(readableRows, row)
		}
	}
	if len(readableRows) == 0 {
		return WorkDetail{}, ErrWorkNotFound
	}

	detail := WorkDetail{WorkKey: workKey}
	// Pick display title/composer from lowest track id for stability.
	firstID := readableRows[0].ID
	firstRow := readableRows[0]
	for _, row := range readableRows {
		if row.ID < firstID {
			firstID = row.ID
			firstRow = row
		}
		if detail.CatalogNo == "" && row.CatalogNo != "" {
			detail.CatalogNo = row.CatalogNo
		}
		if detail.MBWorkID == "" && row.MbWorkID != "" {
			detail.MBWorkID = row.MbWorkID
		}
	}
	detail.Title = firstRow.WorkTitle
	detail.Composer = firstRow.Composer

	byRec := map[string]*recordingBuilder{}
	recKeys := []string{}
	for _, row := range readableRows {
		rk := row.RecordingKey
		if rk == "" {
			rk = row.AlbumKey
		}
		b, seen := byRec[rk]
		if !seen {
			b = &recordingBuilder{
				rec: Recording{
					RecordingKey: rk,
					AlbumKey:     row.AlbumKey,
					AlbumTitle:   row.Album,
					Conductor:    row.Conductor,
					Ensemble:     row.Ensemble,
					Soloist:      row.Soloist,
					AlbumArtist:  row.AlbumArtist,
				},
			}
			byRec[rk] = b
			recKeys = append(recKeys, rk)
		}
		r := &b.rec
		if row.Year.Valid && (r.Year == 0 || int(row.Year.Int64) < r.Year) {
			r.Year = int(row.Year.Int64)
		}
		if r.Conductor == "" && row.Conductor != "" {
			r.Conductor = row.Conductor
		}
		if r.Ensemble == "" && row.Ensemble != "" {
			r.Ensemble = row.Ensemble
		}
		if r.Soloist == "" && row.Soloist != "" {
			r.Soloist = row.Soloist
		}
		r.DurationMs += row.DurationMs.Int64
		r.Movements = append(r.Movements, trackFromRow(row))
		b.cover.consider(row)
	}

	detail.Recordings = make([]Recording, 0, len(recKeys))
	for _, rk := range recKeys {
		b := byRec[rk]
		b.rec.CoverSerial = b.cover.serial
		b.rec.CoverPath = b.cover.relPath
		detail.Recordings = append(detail.Recordings, b.rec)
	}
	slices.SortFunc(detail.Recordings, func(a, b Recording) int {
		// Sort recordings by earliest year (tagged years before untagged),
		// then ensemble/conductor/album title, then recording key.
		aYear, bYear := a.Year, b.Year
		if aYear == 0 {
			aYear = 99999
		}
		if bYear == 0 {
			bYear = 99999
		}
		return cmp.Or(
			cmp.Compare(aYear, bYear),
			cmp.Compare(strings.ToLower(a.Ensemble), strings.ToLower(b.Ensemble)),
			cmp.Compare(strings.ToLower(a.Conductor), strings.ToLower(b.Conductor)),
			cmp.Compare(strings.ToLower(a.AlbumTitle), strings.ToLower(b.AlbumTitle)),
			cmp.Compare(a.RecordingKey, b.RecordingKey),
		)
	})
	return detail, nil
}

type personRecKey struct {
	role         string
	recordingKey string
}

type personRecGroup struct {
	rec    PersonRecording
	tracks map[int64]struct{}
	cover  coverPick
}

func getPerson(params GetPersonParams) (PersonDetail, error) {
	name := strings.TrimSpace(params.Name)
	if name == "" {
		return PersonDetail{}, ErrPersonNotFound
	}
	targetLower := strings.ToLower(name)

	roleSet := map[string]struct{}{}
	composedWorks := map[string]*workGroup{}
	performedRecs := map[personRecKey]*personRecGroup{}
	displayName := ""

	visitCredit := func(row db.MusicTrack, role, creditName, instrument string) {
		if displayName == "" && creditName != "" {
			displayName = creditName
		}
		roleSet[role] = struct{}{}
		if role == "composer" {
			if row.WorkKey != "" {
				g, seen := composedWorks[row.WorkKey]
				if !seen {
					g = &workGroup{
						work: Work{
							WorkKey:   row.WorkKey,
							Title:     row.WorkTitle,
							Composer:  row.Composer,
							CatalogNo: row.CatalogNo,
						},
						recordings: map[string]struct{}{},
					}
					composedWorks[row.WorkKey] = g
				} else if g.work.CatalogNo == "" && row.CatalogNo != "" {
					g.work.CatalogNo = row.CatalogNo
				}
				if row.RecordingKey != "" {
					g.recordings[row.RecordingKey] = struct{}{}
				}
				g.work.TrackCount++
				g.cover.consider(row)
			}
			return
		}
		recKey := cmp.Or(row.RecordingKey, row.AlbumKey)
		pk := personRecKey{role: role, recordingKey: recKey}
		g, seen := performedRecs[pk]
		if !seen {
			g = &personRecGroup{
				rec: PersonRecording{
					Role:         role,
					Instrument:   instrument,
					WorkKey:      row.WorkKey,
					WorkTitle:    cmp.Or(row.WorkTitle, row.Album),
					Composer:     row.Composer,
					RecordingKey: recKey,
					AlbumKey:     row.AlbumKey,
					AlbumTitle:   row.Album,
				},
				tracks: map[int64]struct{}{},
			}
			performedRecs[pk] = g
		} else if g.rec.Instrument == "" && instrument != "" {
			g.rec.Instrument = instrument
		}
		if _, dup := g.tracks[row.ID]; !dup {
			g.tracks[row.ID] = struct{}{}
			g.rec.TrackCount++
			g.rec.DurationMs += row.DurationMs.Int64
		}
		if row.Year.Valid && (g.rec.Year == 0 || int(row.Year.Int64) < g.rec.Year) {
			g.rec.Year = int(row.Year.Int64)
		}
		g.cover.consider(row)
	}

	if params.Access.Principal().IsAdmin {
		rows, err := db.NewQueries(params.DB).ListMusicPersonTrackCredits(params.Ctx, name)
		if err != nil {
			return PersonDetail{}, err
		}
		for _, row := range rows {
			visitCredit(row.MusicTrack, row.Role, row.CreditName, row.Instrument)
		}
	} else {
		err := streamReadableWithCredits(params.Ctx, params.DB, params.Access, func(row db.MusicTrack, credits []db.MusicTrackCredit) bool {
			for _, c := range credits {
				if strings.ToLower(c.Name) == targetLower {
					visitCredit(row, c.Role, c.Name, c.Instrument)
				}
			}
			return true
		})
		if err != nil {
			return PersonDetail{}, err
		}
	}

	// Also fetch albums where this person is the album artist.
	albumsRes, err := listAlbums(ListAlbumsParams{
		Ctx:    params.Ctx,
		DB:     params.DB,
		Access: params.Access,
		Artist: &name,
		Limit:  MaxLimit,
	})
	if err != nil {
		return PersonDetail{}, err
	}
	if len(albumsRes.Albums) > 0 {
		roleSet["albumArtist"] = struct{}{}
		if displayName == "" {
			displayName = albumsRes.Albums[0].AlbumArtist
		}
	}

	if len(roleSet) == 0 {
		return PersonDetail{}, ErrPersonNotFound
	}
	if displayName == "" {
		displayName = name
	}

	// Deterministic role order.
	roleOrder := []string{"composer", "conductor", "ensemble", "soloist", "performer", "albumArtist"}
	roles := make([]string, 0, len(roleSet))
	for _, r := range roleOrder {
		if _, ok := roleSet[r]; ok {
			roles = append(roles, r)
		}
	}

	works := make([]Work, 0, len(composedWorks))
	for _, g := range composedWorks {
		g.work.RecordingCount = len(g.recordings)
		g.work.CoverSerial = g.cover.serial
		g.work.CoverPath = g.cover.relPath
		works = append(works, g.work)
	}
	slices.SortFunc(works, func(a, b Work) int {
		return cmp.Or(
			cmp.Compare(strings.ToLower(a.Title), strings.ToLower(b.Title)),
			cmp.Compare(a.WorkKey, b.WorkKey),
		)
	})

	recordings := make([]PersonRecording, 0, len(performedRecs))
	for _, g := range performedRecs {
		g.rec.CoverSerial = g.cover.serial
		g.rec.CoverPath = g.cover.relPath
		recordings = append(recordings, g.rec)
	}
	slices.SortFunc(recordings, func(a, b PersonRecording) int {
		return cmp.Or(
			cmp.Compare(a.Role, b.Role),
			cmp.Compare(strings.ToLower(a.Composer), strings.ToLower(b.Composer)),
			cmp.Compare(strings.ToLower(a.WorkTitle), strings.ToLower(b.WorkTitle)),
			cmp.Compare(a.RecordingKey, b.RecordingKey),
		)
	})

	albums := albumsRes.Albums
	if albums == nil {
		albums = []Album{}
	}

	return PersonDetail{
		Name:                displayName,
		Roles:               roles,
		WorksComposed:       works,
		RecordingsPerformed: recordings,
		Albums:              albums,
	}, nil
}
