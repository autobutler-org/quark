package photopresetutil

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/photoadjustutil"
)

// errNothingToSave is a preset, or an apply, whose adjustments change
// nothing.
var errNothingToSave = fmt.Errorf("%w: nothing to apply", photoadjustutil.ErrInvalidAdjustments)

// maxFileBytes bounds a presets file read back: MaxPresets presets of seven
// numbers and a short name come to well under this.
const maxFileBytes = 1 << 20

// fileVersion is the presets file's format.
const fileVersion = 1

// presetsFile is the JSON of an account's presets file.
type presetsFile struct {
	Version int      `json:"version"`
	Presets []Preset `json:"presets"`
}
