package usersettingsutil

import (
	"context"
	"fmt"

	"github.com/autobutler-org/quark/internal/db"
)

// StripOptions says which metadata a copy of a photo leaving the Quark loses
// (#4177). The stored file is never changed: stripping only overlays what a
// reader of the copy sees.
type StripOptions struct {
	// Location removes the GPS tags: EXIF's GPS IFD and the GPS fields of XMP.
	Location bool
	// Camera removes the camera details: make, model, lens, serial numbers,
	// the owner's name and the maker note.
	Camera bool
}

// Any reports whether the options remove anything.
func (o StripOptions) Any() bool {
	return o.Location || o.Camera
}

// ResolveDownloadStripParams is what decides what a download strips.
type ResolveDownloadStripParams struct {
	Ctx context.Context
	// Queries reads the caller's account settings. It is only used when a
	// choice is left to the account; nil reads as an account that chose
	// nothing.
	Queries db.Querier
	// UserID is the caller.
	UserID int64
	// StripLocation and StripCamera are the request's own choice: "true",
	// "false", or empty to leave it to the default.
	StripLocation, StripCamera string
	// Leaving is true when the response is certainly a copy leaving the
	// Quark: a browser saving a download through a download token, or a zip.
	// Only then does the account's setting stand in for a choice the request
	// left out. Anything else is the app reading a file to show or edit it,
	// which gets the stored bytes.
	Leaving bool
}

// ResolveDownloadStripResult is what the download strips.
type ResolveDownloadStripResult struct {
	Options StripOptions
}

// ResolveDownloadStrip decides what a download strips. A choice the request
// makes wins. One it leaves out is the account's setting when the copy is
// leaving (location on, camera details off, unless the account chose
// otherwise), and nothing when it is not. A value other than "true", "false"
// or empty is ErrInvalid.
func ResolveDownloadStrip(params ResolveDownloadStripParams) (ResolveDownloadStripResult, error) {
	location, err := parseStripChoice("stripLocation", params.StripLocation)
	if err != nil {
		return ResolveDownloadStripResult{}, err
	}
	camera, err := parseStripChoice("stripCamera", params.StripCamera)
	if err != nil {
		return ResolveDownloadStripResult{}, err
	}
	opts := StripOptions{}
	if (location == nil || camera == nil) && params.Leaving {
		// No database is no stored choice: the defaults.
		var settings Settings
		if params.Queries != nil {
			loaded, err := Load(params.Ctx, LoadParams{Queries: params.Queries, UserID: params.UserID})
			if err != nil {
				return ResolveDownloadStripResult{}, err
			}
			settings = loaded.Settings
		}
		opts.Location = settings.RemovesDownloadLocation()
		opts.Camera = settings.RemovesDownloadCamera()
	}
	if location != nil {
		opts.Location = *location
	}
	if camera != nil {
		opts.Camera = *camera
	}
	return ResolveDownloadStripResult{Options: opts}, nil
}

func parseStripChoice(name, v string) (*bool, error) {
	switch v {
	case "":
		return nil, nil
	case "true", "false":
		b := v == "true"
		return &b, nil
	}
	return nil, fmt.Errorf("%w: %s must be true or false", ErrInvalid, name)
}
