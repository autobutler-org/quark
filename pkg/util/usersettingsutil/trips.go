package usersettingsutil

import (
	"fmt"
	"math"
	"time"
	"unicode"
	"unicode/utf8"
)

// TripHome is where an account lives, for finding its trips (#4187): a photo
// taken further than RadiusKm from Lat, Lon was taken away from home.
type TripHome struct {
	// Lat and Lon are the home point, in degrees.
	Lat float64 `json:"lat"`
	Lon float64 `json:"lon"`
	// RadiusKm is how far from the point still counts as home.
	RadiusKm float64 `json:"radiusKm"`
}

// TripOverride is what an account changed about one trip.
type TripOverride struct {
	// Name is the trip's name, empty for none.
	Name string `json:"name,omitempty"`
	// Hidden keeps the trip out of the account's list.
	Hidden bool `json:"hidden,omitempty"`
}

// DefaultTripRadiusKm is the radius a home suggestion comes with.
const DefaultTripRadiusKm = 50

// MaxTripRadiusKm is the largest TripHome.RadiusKm accepts: a radius wider
// than this would leave nearly nowhere to travel to.
const MaxTripRadiusKm = 2000

// MaxTripOverrides is how many trips an account can rename or hide. It keeps
// the settings within MaxRequestBytes.
const MaxTripOverrides = 500

// MaxTripNameBytes is the longest TripOverride.Name accepts.
const MaxTripNameBytes = 100

// TripIDLayout is how a trip id spells the day the trip started.
const TripIDLayout = "2006-01-02"

// validate reports a home off the globe or with a radius outside
// (0, MaxTripRadiusKm].
func (h *TripHome) validate() error {
	if h == nil {
		return nil
	}
	finite := !math.IsNaN(h.Lat) && !math.IsNaN(h.Lon) && !math.IsNaN(h.RadiusKm)
	if !finite || h.Lat < -90 || h.Lat > 90 || h.Lon < -180 || h.Lon > 180 {
		return fmt.Errorf("trip home %v, %v is not on the globe", h.Lat, h.Lon)
	}
	if !(h.RadiusKm > 0 && h.RadiusKm <= MaxTripRadiusKm) {
		return fmt.Errorf("trip home radius %v km is outside 0 through %d", h.RadiusKm, MaxTripRadiusKm)
	}
	return nil
}

// validateTripOverrides reports more than MaxTripOverrides entries, a key
// that is not a TripIDLayout day, or a name that is too long, not UTF-8, or
// holds a control character.
func validateTripOverrides(overrides map[string]TripOverride) error {
	if len(overrides) > MaxTripOverrides {
		return fmt.Errorf("%d trip overrides, at most %d", len(overrides), MaxTripOverrides)
	}
	for id, o := range overrides {
		if _, err := time.Parse(TripIDLayout, id); err != nil {
			return fmt.Errorf("trip id %q is not a day", id)
		}
		if len(o.Name) > MaxTripNameBytes || !utf8.ValidString(o.Name) {
			return fmt.Errorf("trip %s name is longer than %d bytes or not UTF-8", id, MaxTripNameBytes)
		}
		for _, r := range o.Name {
			if unicode.IsControl(r) {
				return fmt.Errorf("trip %s name holds a control character", id)
			}
		}
	}
	return nil
}
