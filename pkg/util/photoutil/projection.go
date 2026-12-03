package photoutil

// Projection kinds a photo viewer opens differently from a flat photo (#4192).
const (
	// ProjectionPanorama is a photo wider than a screen can show at once,
	// which a viewer opens at full height and pans sideways.
	ProjectionPanorama = "panorama"
	// ProjectionSphere is a 360 photo: an equirectangular image of a whole
	// sphere, which a viewer wraps around the camera to look around in.
	ProjectionSphere = "sphere"
)

// PanoramaMinAspect is the width-to-height ratio above which a photo with no
// Photo Sphere tags is treated as a panorama. A phone's widest ordinary photo
// is 21:9 (2.33); its panorama mode writes 3:1 and wider.
const PanoramaMinAspect = 2.5

// ProjectionInfo says how a photo is projected, for a viewer to open it in a
// panorama or a sphere view instead of as a flat image.
type ProjectionInfo struct {
	// Kind is [ProjectionPanorama] or [ProjectionSphere].
	Kind string `json:"kind" enums:"panorama,sphere"`
	// CoverTop and CoverBottom are, for a sphere, how far down the full
	// sphere's height the image starts and ends, from 0 at the zenith to 1 at
	// the nadir: a phone's photo sphere often leaves out the sky and the
	// ground. 0 and 1 for a sphere the image covers top to bottom, and for a
	// panorama.
	CoverTop    float64 `json:"coverTop"`
	CoverBottom float64 `json:"coverBottom"`
}

// DetectProjection reads how a photo is projected from its decoded metadata
// alone, never its pixels. It returns nil for a flat photo.
//
// An equirectangular GPano:ProjectionType marks a sphere, unless the image
// covers only part of the sphere's width: that is a panorama with Photo
// Sphere tags. Any other GPano projection, cylindrical say, is a panorama
// too. Without the tags, a photo wider than [PanoramaMinAspect] once its
// EXIF orientation is applied is a panorama. A 2:1 photo without the tags is
// left flat: plenty of ordinary photos are cropped to 2:1.
func DetectProjection(data *ExifData) *ProjectionInfo {
	if data == nil {
		return nil
	}
	g := data.GPano
	fullWidth := g.CroppedWidth == 0 || g.CroppedWidth >= g.FullWidth
	if g.ProjectionType == "equirectangular" && fullWidth {
		info := &ProjectionInfo{Kind: ProjectionSphere, CoverTop: 0, CoverBottom: 1}
		if g.FullHeight > 0 && g.CroppedHeight > 0 && g.CroppedTop+g.CroppedHeight <= g.FullHeight {
			info.CoverTop = RoundTo(float64(g.CroppedTop)/float64(g.FullHeight), 4)
			info.CoverBottom = RoundTo(float64(g.CroppedTop+g.CroppedHeight)/float64(g.FullHeight), 4)
		}
		return info
	}
	w, h := data.Width, data.Height
	// Orientations 5 to 8 turn the image a quarter, so a tall file shows wide.
	if data.Orientation >= 5 && data.Orientation <= 8 {
		w, h = h, w
	}
	if g.ProjectionType != "" || (h > 0 && float64(w)/float64(h) > PanoramaMinAspect) {
		return &ProjectionInfo{Kind: ProjectionPanorama, CoverTop: 0, CoverBottom: 1}
	}
	return nil
}
