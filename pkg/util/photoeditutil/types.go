package photoeditutil

// lockStripes is how many mutexes the Store spreads photos over. A photo
// always maps to the same one, so work on one photo is serialized while work
// on most others runs alongside it, with no lock map to grow or clean up.
const lockStripes = 64

// sniffLen is how much of the edited content is read to tell its format:
// what http.DetectContentType looks at.
const sniffLen = 512

// maxCopyNames bounds how many "(edited) (n)" names SaveCopy tries before it
// gives up on finding a free one.
const maxCopyNames = 100

// pendingDir is a folder on one device that a file was trashed from.
type pendingDir struct {
	serial string
	dir    string
}

// format is an image format an edit can be saved in.
type format struct {
	// mime is what http.DetectContentType reports for it.
	mime string
	// ext is the extension a new file in this format gets.
	ext string
	// exts are the lowercase extensions a file in this format may carry.
	exts []string
}

// formats are the image formats the first bytes identify. HEIC, AVIF and TIFF
// are not among them: nothing renders an edit into those.
var formats = []format{
	{mime: "image/jpeg", ext: ".jpg", exts: []string{".jpg", ".jpeg", ".jpe", ".jfif"}},
	{mime: "image/png", ext: ".png", exts: []string{".png"}},
	{mime: "image/webp", ext: ".webp", exts: []string{".webp"}},
	{mime: "image/gif", ext: ".gif", exts: []string{".gif"}},
	{mime: "image/bmp", ext: ".bmp", exts: []string{".bmp"}},
}
