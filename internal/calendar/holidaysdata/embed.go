// Package holidaysdata embeds the offline public holiday catalog and
// per-country gzipped TSV datasets generated from vacanza/holidays (MIT).
//
// Each country file under data/<CC>.tsv.gz holds sorted tab-separated lines
// (`YYYY-MM-DD\t<subdivision>\t<category>\t<name>`) and is decompressed lazily
// on first use so the Quark only holds enabled countries in memory.
package holidaysdata

import (
	"embed"
	"encoding/json"
	"fmt"
	"io"
	"sync"
)

//go:embed catalog.json data/*.tsv.gz
var files embed.FS

// Catalog describes the embedded public holiday dataset: bundled year horizon,
// supported countries and their regional subdivisions, and standalone calendars.
type Catalog struct {
	Version   int              `json:"version"`
	Source    string           `json:"source"`
	FirstYear int              `json:"firstYear"`
	LastYear  int              `json:"lastYear"`
	Countries []Country        `json:"countries"`
	Calendars []CalendarOption `json:"calendars"`
}

// Country is one ISO 3166-1 country in the embedded holiday catalog.
type Country struct {
	Code           string        `json:"code"`
	Name           string        `json:"name"`
	Subdivisions   []Subdivision `json:"subdivisions,omitempty"`
	HasObservances bool          `json:"hasObservances,omitempty"`
}

// Subdivision is one ISO 3166-2 state, province, or region with regional
// holidays in the embedded catalog.
type Subdivision struct {
	Code string `json:"code"`
	Name string `json:"name"`
}

// CalendarOption is a standalone opt-in religious or cultural calendar in the
// embedded catalog.
type CalendarOption struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	LunarNote string `json:"lunarNote,omitempty"`
}

var (
	catalogOnce sync.Once
	catalogData Catalog
	catalogErr  error
)

// LoadCatalog parses and returns the embedded holiday catalog.
func LoadCatalog() (Catalog, error) {
	catalogOnce.Do(func() {
		raw, err := files.ReadFile("catalog.json")
		if err != nil {
			catalogErr = fmt.Errorf("read embedded holiday catalog: %w", err)
			return
		}
		if err := json.Unmarshal(raw, &catalogData); err != nil {
			catalogErr = fmt.Errorf("parse embedded holiday catalog: %w", err)
			return
		}
		if catalogData.Calendars == nil {
			catalogData.Calendars = []CalendarOption{}
		}
	})
	return catalogData, catalogErr
}

// OpenCountry opens the embedded gzipped TSV stream for ISO country code.
func OpenCountry(code string) (io.ReadCloser, error) {
	return files.Open("data/" + code + ".tsv.gz")
}

// OpenCalendar opens the embedded gzipped TSV stream for a standalone
// religious or cultural calendar ID.
func OpenCalendar(id string) (io.ReadCloser, error) {
	return files.Open("data/rel_" + id + ".tsv.gz")
}
