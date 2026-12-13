package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// The ways [SetLocation] changes where photos were taken (#4175).
const (
	// LocationActionSet places the photos at a position.
	LocationActionSet = "set"
	// LocationActionRemove takes their location away, though the files
	// still hold GPS.
	LocationActionRemove = "remove"
	// LocationActionRevert drops the edit, so each file's own EXIF
	// location applies again.
	LocationActionRevert = "revert"
)

// The location_state values a photo's location edit is stored with.
const (
	// LocationStateSet is a photo placed at a position by hand.
	LocationStateSet = "set"
	// LocationStateRemoved is a photo whose location was taken away.
	LocationStateRemoved = "removed"
)

// MaxLocationPhotos is the most photos one [SetLocation] call changes.
const MaxLocationPhotos = 1000

var (
	// ErrUnknownLocationAction reports an action other than set, remove or
	// revert. Callers map it to a 400.
	ErrUnknownLocationAction = errors.New("action must be set, remove or revert")
	// ErrInvalidLocation reports a position a map cannot place: outside
	// ±90 and ±180, not a number, or 0,0. Callers map it to a 400.
	ErrInvalidLocation = errors.New("latitude must be within ±90 and longitude within ±180, and not both 0")
	// ErrLocationPhotoCount reports no photos, or more than
	// [MaxLocationPhotos]. Callers map it to a 400.
	ErrLocationPhotoCount = fmt.Errorf("between 1 and %d photos are required", MaxLocationPhotos)
)

// SetLocationParams says which photos to change and how.
type SetLocationParams struct {
	// Ctx bounds the database writes.
	Ctx context.Context
	// Queries writes the edits.
	Queries db.Querier
	// UserID is the account making the change, recorded as the edit's
	// updated_by. Zero records none.
	UserID int64
	// Photos are the photos to change, each a device serial and a path. The
	// caller has checked it may write to every one.
	Photos []DuplicatePhoto
	// Action is one of LocationActionSet, LocationActionRemove or
	// LocationActionRevert.
	Action string
	// Latitude and Longitude are the position for LocationActionSet,
	// ignored otherwise.
	Latitude  float64
	Longitude float64
}

// SetLocationResult is what [SetLocation] changed.
type SetLocationResult struct {
	// Photos are the photos changed, their paths spelled as the photo
	// tables key them.
	Photos []DuplicatePhoto
}

// SetLocation corrects where photos were taken without touching their files
// (#4175): it places them at a position, records that they have none, or
// drops the edit so their EXIF applies again. The edit describes
// the photo, not an account, so everyone who can see the photo sees it, like
// a rotation. The position is rounded to the 6 places the metadata panel
// shows and checked as [ValidPosition] checks one read from EXIF.
func SetLocation(params SetLocationParams) (SetLocationResult, error) {
	if len(params.Photos) == 0 || len(params.Photos) > MaxLocationPhotos {
		return SetLocationResult{}, ErrLocationPhotoCount
	}
	var latitude, longitude sql.NullFloat64
	state := LocationStateRemoved
	switch params.Action {
	case LocationActionSet:
		state = LocationStateSet
		lat, lon, ok := ValidPosition(&ExifData{HasGPS: true, Latitude: params.Latitude, Longitude: params.Longitude})
		if !ok {
			return SetLocationResult{}, ErrInvalidLocation
		}
		latitude = sql.NullFloat64{Float64: lat, Valid: true}
		longitude = sql.NullFloat64{Float64: lon, Valid: true}
	case LocationActionRemove, LocationActionRevert:
	default:
		return SetLocationResult{}, ErrUnknownLocationAction
	}

	result := SetLocationResult{Photos: make([]DuplicatePhoto, 0, len(params.Photos))}
	for _, photo := range params.Photos {
		key := DuplicatePhoto{DeviceSerial: photo.DeviceSerial, RelPath: accessutil.Canonical(photo.RelPath)}
		var err error
		if params.Action == LocationActionRevert {
			err = params.Queries.RevertPhotoLocationEdit(params.Ctx, db.RevertPhotoLocationEditParams{
				DeviceSerial: key.DeviceSerial, RelPath: key.RelPath,
				UpdatedBy: sql.NullInt64{Int64: params.UserID, Valid: params.UserID != 0},
			})
			if err == nil {
				// A date edit (#4174) on the same row stays.
				err = params.Queries.DeleteEmptyPhotoEdit(params.Ctx, db.DeleteEmptyPhotoEditParams{
					DeviceSerial: key.DeviceSerial, RelPath: key.RelPath,
				})
			}
		} else {
			err = params.Queries.SetPhotoLocationEdit(params.Ctx, db.SetPhotoLocationEditParams{
				DeviceSerial: key.DeviceSerial, RelPath: key.RelPath,
				LocationState: sql.NullString{String: state, Valid: true},
				Latitude:      latitude, Longitude: longitude,
				UpdatedBy: sql.NullInt64{Int64: params.UserID, Valid: params.UserID != 0},
			})
		}
		if err != nil {
			return result, fmt.Errorf("%s the location of %q: %w", params.Action, key.RelPath, err)
		}
		result.Photos = append(result.Photos, key)
	}
	return result, nil
}

// applyLocationEdit lays a photo's stored location edit, if it has one, over
// the summary read from its EXIF, and reports whether it had one.
// A removed location leaves the summary with no position and no place.
func applyLocationEdit(ctx context.Context, q db.Querier, serial, relPath string, exif *ExifSummary) (*ExifSummary, bool, error) {
	row, err := q.GetPhotoLocationEdit(ctx, db.GetPhotoLocationEditParams{
		DeviceSerial: serial, RelPath: accessutil.Canonical(relPath),
	})
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return exif, false, nil
	case err != nil:
		return exif, false, err
	}
	if exif == nil {
		exif = &ExifSummary{}
	}
	exif.Latitude, exif.Longitude, exif.Place = nil, nil, nil
	if row.LocationState == LocationStateSet && row.Latitude.Valid && row.Longitude.Valid {
		lat, lon := row.Latitude.Float64, row.Longitude.Float64
		exif.Latitude, exif.Longitude = &lat, &lon
		if place, ok := Nearest(lat, lon); ok {
			label := place.Label()
			exif.Place = &label
		}
	}
	return exif, true, nil
}
