package calendar

import (
	"bufio"
	"compress/gzip"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/calendar/holidaysdata"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

const (
	// HolidayCategoryPublic marks a statutory public or bank holiday.
	HolidayCategoryPublic = "public"
	// HolidayCategoryObservance marks a non-statutory observance or cultural day.
	HolidayCategoryObservance = "observance"
	// holidayCategoryExclude marks a national holiday omitted in a specific
	// subdivision (for example, Washington's Birthday in US-CA).
	holidayCategoryExclude = "exclude"

	// MaxHolidaySearchResults caps how many holiday matches calendar search
	// returns so holidays never crowd out household events (#4887).
	MaxHolidaySearchResults = 10
)

// Holiday is one read-only public holiday or observance occurrence on a
// calendar date (#4887). Holidays never live in calendar_events.
type Holiday struct {
	Date      string // YYYY-MM-DD
	Title     string
	Source    string // Country, region, or calendar display name
	Category  string // "public" or "observance"
	LunarNote string // Optional moon-sighting note for lunar calendars
}

// HolidaySearchResult is one deduplicated holiday match returned by calendar
// search, with its earliest occurrence on or after today and its latest
// occurrence before today within the search window.
type HolidaySearchResult struct {
	Title              string
	Source             string
	Category           string
	LunarNote          string
	NextOccurrence     *string // YYYY-MM-DD, or nil
	PreviousOccurrence *string // YYYY-MM-DD, or nil
}

// HolidayProvider yields read-only holidays in [from, to). Keeping the
// provider behind this interface lets pure-Go rule calculators replace any
// embedded country file later without changing HTTP routes or clients (#4887).
type HolidayProvider interface {
	Occurrences(from, to time.Time) []Holiday
}

type rawHolidayRow struct {
	date        string
	subdivision string
	category    string
	name        string
}

// HolidayStore lazily loads and caches per-country holiday data embedded in
// internal/calendar/holidaysdata/. Only the countries a household enables are
// ever decompressed into memory.
type HolidayStore struct {
	mu           sync.RWMutex
	countryCache map[string][]rawHolidayRow
}

// NewHolidayStore returns a store backed by the embedded holiday dataset.
func NewHolidayStore() *HolidayStore {
	return &HolidayStore{
		countryCache: make(map[string][]rawHolidayRow),
	}
}

var (
	defaultHolidayStoreOnce sync.Once
	defaultHolidayStore     *HolidayStore
)

// DefaultHolidayStore returns the shared lazy-loading holiday store.
func DefaultHolidayStore() *HolidayStore {
	defaultHolidayStoreOnce.Do(func() {
		defaultHolidayStore = NewHolidayStore()
	})
	return defaultHolidayStore
}

// Catalog returns the embedded catalog of supported countries, subdivisions,
// standalone calendars, and bundled year horizon.
func (s *HolidayStore) Catalog() (holidaysdata.Catalog, error) {
	return holidaysdata.LoadCatalog()
}

// Provider returns a HolidayProvider scoped to selection sel.
func (s *HolidayStore) Provider(sel settingsutil.CalendarHolidays) HolidayProvider {
	return selectionHolidayProvider{store: s, selection: sel}
}

type selectionHolidayProvider struct {
	store     *HolidayStore
	selection settingsutil.CalendarHolidays
}

func (p selectionHolidayProvider) Occurrences(from, to time.Time) []Holiday {
	return p.store.HolidaysInRange(p.selection, from, to)
}

// HolidaysInRange returns all public holidays for sel whose calendar date falls
// in [from, to). Dates outside the bundled horizon return an empty slice with
// no error.
func (s *HolidayStore) HolidaysInRange(sel settingsutil.CalendarHolidays, from, to time.Time) []Holiday {
	if !sel.Enabled() || !to.After(from) {
		return []Holiday{}
	}
	cat, err := holidaysdata.LoadCatalog()
	if err != nil {
		return []Holiday{}
	}
	countryNames, subNames := catalogNameMaps(cat)

	fromDate, toDate := holidayDateBounds(from, to)
	if fromDate >= toDate {
		return []Holiday{}
	}

	type mergeKey struct {
		date     string
		title    string
		category string
	}
	type mergedEntry struct {
		holiday Holiday
		sources []string
	}
	merged := make(map[mergeKey]*mergedEntry)
	order := make([]mergeKey, 0)

	for _, country := range sel.Countries {
		code := strings.ToUpper(strings.TrimSpace(country.Code))
		countryName, ok := countryNames[code]
		if !ok {
			continue
		}
		rows, err := s.loadCountry(code)
		if err != nil {
			continue
		}
		sub := strings.TrimSpace(country.Subdivision)
		subDisplay := ""
		if sub != "" {
			if name, ok := subNames[code+"\x00"+sub]; ok {
				subDisplay = name
			} else {
				subDisplay = sub
			}
		}

		// Collect subdivision exclusions in the requested window first so
		// renamed/omitted national holidays (such as US-CA) never duplicate.
		type dateTitle struct {
			date  string
			title string
		}
		var excluded map[dateTitle]struct{}
		if sub != "" {
			for _, row := range rows {
				if row.date < fromDate || row.date >= toDate {
					continue
				}
				if row.subdivision == sub && row.category == holidayCategoryExclude {
					if excluded == nil {
						excluded = make(map[dateTitle]struct{})
					}
					excluded[dateTitle{date: row.date, title: row.name}] = struct{}{}
				}
			}
		}

		for _, row := range rows {
			if row.date < fromDate || row.date >= toDate {
				continue
			}
			if row.category == holidayCategoryExclude {
				continue
			}
			if row.category == HolidayCategoryObservance && !country.Observances {
				continue
			}
			if row.category != HolidayCategoryPublic && row.category != HolidayCategoryObservance {
				continue
			}

			var source string
			if row.subdivision == "" {
				if excluded != nil {
					if _, skip := excluded[dateTitle{date: row.date, title: row.name}]; skip {
						continue
					}
				}
				source = countryName
			} else if sub != "" && row.subdivision == sub {
				source = subDisplay + ", " + countryName
			} else {
				continue
			}

			key := mergeKey{date: row.date, title: row.name, category: row.category}
			entry, exists := merged[key]
			if !exists {
				entry = &mergedEntry{
					holiday: Holiday{
						Date:     row.date,
						Title:    row.name,
						Category: row.category,
					},
					sources: []string{source},
				}
				merged[key] = entry
				order = append(order, key)
			} else if !slices.Contains(entry.sources, source) {
				entry.sources = append(entry.sources, source)
			}
		}
	}

	out := make([]Holiday, 0, len(order))
	for _, key := range order {
		entry := merged[key]
		h := entry.holiday
		h.Source = strings.Join(entry.sources, " · ")
		out = append(out, h)
	}
	slices.SortFunc(out, func(a, b Holiday) int {
		if cmp := strings.Compare(a.Date, b.Date); cmp != 0 {
			return cmp
		}
		if cmp := strings.Compare(a.Title, b.Title); cmp != 0 {
			return cmp
		}
		return strings.Compare(a.Source, b.Source)
	})
	return out
}

// SearchHolidays searches enabled holidays across [today - 1 year, today + 2
// years] case-insensitively against title and source, deduplicating repeated
// yearly occurrences into one entry with NextOccurrence and PreviousOccurrence,
// capped at limit (defaults to MaxHolidaySearchResults).
func (s *HolidayStore) SearchHolidays(
	sel settingsutil.CalendarHolidays,
	query string,
	now time.Time,
	limit int,
) []HolidaySearchResult {
	trimmed := strings.TrimSpace(query)
	if !sel.Enabled() || trimmed == "" {
		return nil
	}
	if now.IsZero() {
		now = time.Now().UTC()
	}
	if limit <= 0 || limit > MaxHolidaySearchResults {
		limit = MaxHolidaySearchResults
	}
	today := time.Date(now.UTC().Year(), now.UTC().Month(), now.UTC().Day(), 0, 0, 0, 0, time.UTC)
	todayStr := today.Format("2006-01-02")
	from := today.AddDate(-1, 0, 0)
	to := today.AddDate(2, 0, 1)

	needle := strings.ToLower(trimmed)
	all := s.HolidaysInRange(sel, from, to)

	type groupKey struct {
		title    string
		source   string
		category string
	}
	groups := make(map[groupKey]*HolidaySearchResult)
	keys := make([]groupKey, 0)

	for _, h := range all {
		if !strings.Contains(strings.ToLower(h.Title), needle) &&
			!strings.Contains(strings.ToLower(h.Source), needle) {
			continue
		}
		k := groupKey{title: h.Title, source: h.Source, category: h.Category}
		res, ok := groups[k]
		if !ok {
			res = &HolidaySearchResult{
				Title:     h.Title,
				Source:    h.Source,
				Category:  h.Category,
				LunarNote: h.LunarNote,
			}
			groups[k] = res
			keys = append(keys, k)
		}
		d := h.Date
		if d >= todayStr {
			if res.NextOccurrence == nil || d < *res.NextOccurrence {
				res.NextOccurrence = &d
			}
		} else {
			if res.PreviousOccurrence == nil || d > *res.PreviousOccurrence {
				res.PreviousOccurrence = &d
			}
		}
	}

	results := make([]HolidaySearchResult, 0, len(keys))
	for _, k := range keys {
		results = append(results, *groups[k])
	}
	slices.SortFunc(results, func(a, b HolidaySearchResult) int {
		aHasNext := a.NextOccurrence != nil
		bHasNext := b.NextOccurrence != nil
		if aHasNext != bHasNext {
			if aHasNext {
				return -1
			}
			return 1
		}
		if aHasNext && bHasNext {
			if cmp := strings.Compare(*a.NextOccurrence, *b.NextOccurrence); cmp != 0 {
				return cmp
			}
		}
		if a.PreviousOccurrence != nil && b.PreviousOccurrence != nil {
			if cmp := strings.Compare(*b.PreviousOccurrence, *a.PreviousOccurrence); cmp != 0 {
				return cmp
			}
		}
		if cmp := strings.Compare(a.Title, b.Title); cmp != 0 {
			return cmp
		}
		return strings.Compare(a.Source, b.Source)
	})
	if len(results) > limit {
		results = results[:limit]
	}
	return results
}

func (s *HolidayStore) loadCountry(code string) ([]rawHolidayRow, error) {
	s.mu.RLock()
	if cached, ok := s.countryCache[code]; ok {
		s.mu.RUnlock()
		return cached, nil
	}
	s.mu.RUnlock()

	f, err := holidaysdata.OpenCountry(code)
	if err != nil {
		return nil, fmt.Errorf("open holidays for %s: %w", code, err)
	}
	defer func() { _ = f.Close() }()

	gz, err := gzip.NewReader(f)
	if err != nil {
		return nil, fmt.Errorf("decompress holidays for %s: %w", code, err)
	}
	defer func() { _ = gz.Close() }()

	var rows []rawHolidayRow
	scanner := bufio.NewScanner(gz)
	for scanner.Scan() {
		line := scanner.Text()
		parts := strings.SplitN(line, "\t", 4)
		if len(parts) != 4 {
			continue
		}
		rows = append(rows, rawHolidayRow{
			date:        parts[0],
			subdivision: parts[1],
			category:    parts[2],
			name:        parts[3],
		})
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("scan holidays for %s: %w", code, err)
	}

	s.mu.Lock()
	s.countryCache[code] = rows
	s.mu.Unlock()
	return rows, nil
}

// holidayDateBounds converts [from, to) to half-open YYYY-MM-DD strings.
// If to carries a non-zero UTC time-of-day, its calendar date is included so
// local-midnight timestamps shifted from non-UTC zones never drop their edge
// date.
func holidayDateBounds(from, to time.Time) (string, string) {
	f := from.UTC()
	t := to.UTC()
	fromDate := f.Format("2006-01-02")
	toDay := time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, time.UTC)
	if t.After(toDay) {
		toDay = toDay.AddDate(0, 0, 1)
	}
	return fromDate, toDay.Format("2006-01-02")
}

func catalogNameMaps(cat holidaysdata.Catalog) (countries map[string]string, subs map[string]string) {
	countries = make(map[string]string, len(cat.Countries))
	subs = make(map[string]string)
	for _, c := range cat.Countries {
		countries[c.Code] = c.Name
		for _, sub := range c.Subdivisions {
			subs[c.Code+"\x00"+sub.Code] = sub.Name
		}
	}
	return countries, subs
}
