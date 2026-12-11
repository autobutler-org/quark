package usersettingsutil

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"unicode"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// ResolvePhotoMapParams names the account whose photo map is wanted.
type ResolvePhotoMapParams struct {
	Ctx      context.Context
	Queries  db.Querier
	UserID   int64
	Settings *settingsutil.Store
}

// ResolvePhotoMapResult is the photo map an account gets: its own choices
// with the Quark's defaults applied.
type ResolvePhotoMapResult struct {
	// Enabled is whether Photos shows the map at all.
	Enabled bool `json:"enabled"`
	// Tiles is where the map draws its tiles from, one of PhotoMapTileSources.
	Tiles string `json:"tiles"`
	// CustomTileURL is the account's own tile server, or empty.
	CustomTileURL string `json:"customTileUrl"`
	// Defaults is what an admin set for the whole Quark.
	Defaults settingsutil.PhotoMapDefaults `json:"defaults"`
}

// ResolvePhotoMap decides the photo map an account gets (#4277). An account's
// own on/off wins over the Quark's default. Its tile source is the Quark's
// own unless it chose another, and OpenStreetMap only while an admin allows
// it. A custom source with no valid URL is the Quark's own too, so nothing
// is ever asked of an empty or malformed template.
func ResolvePhotoMap(params ResolvePhotoMapParams) (ResolvePhotoMapResult, error) {
	loaded, err := Load(params.Ctx, LoadParams{Queries: params.Queries, UserID: params.UserID})
	if err != nil {
		return ResolvePhotoMapResult{}, err
	}
	s := loaded.Settings
	settings := params.Settings
	if settings == nil {
		settings = settingsutil.NewStore(params.Queries)
	}
	result := ResolvePhotoMapResult{
		Defaults: settings.GetPhotoMapDefaults(),
		Tiles:    PhotoMapTilesQuark,
	}
	result.Enabled = result.Defaults.Enabled
	if s.PhotoMapEnabled != nil {
		result.Enabled = *s.PhotoMapEnabled
	}
	if s.PhotoMapCustomTileURL != nil && validateTileURL(s.PhotoMapCustomTileURL) == nil {
		result.CustomTileURL = *s.PhotoMapCustomTileURL
	}
	if s.PhotoMapTiles != nil {
		switch *s.PhotoMapTiles {
		case PhotoMapTilesOpenStreetMap:
			if result.Defaults.OpenStreetMapAllowed {
				result.Tiles = PhotoMapTilesOpenStreetMap
			}
		case PhotoMapTilesCustom:
			if result.CustomTileURL != "" {
				result.Tiles = PhotoMapTilesCustom
			}
		}
	}
	return result, nil
}

// validateTileURL accepts nil, the empty string (no server given yet), or an
// http or https URL template with a host that names {z}, {x} and {y}.
func validateTileURL(template *string) error {
	if template == nil || *template == "" {
		return nil
	}
	t := *template
	if len(t) > MaxPhotoMapCustomTileURLBytes {
		return fmt.Errorf("photo map tile URL is longer than %d bytes", MaxPhotoMapCustomTileURLBytes)
	}
	if strings.IndexFunc(t, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) >= 0 {
		return errors.New("photo map tile URL must not contain whitespace or control characters")
	}
	for _, placeholder := range []string{"{z}", "{x}", "{y}"} {
		if !strings.Contains(t, placeholder) {
			return fmt.Errorf("photo map tile URL must contain %s", placeholder)
		}
	}
	u, err := url.Parse(t)
	if err != nil {
		return fmt.Errorf("photo map tile URL: %w", err)
	}
	if (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return errors.New("photo map tile URL must be an http or https address")
	}
	return nil
}
