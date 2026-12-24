package avatarutil

import (
	"fmt"
	"image"
	"io"
	"io/fs"
	"os"
	"path/filepath"
)

// sniffImage checks that the spooled upload is an image of at most MaxPixels
// and returns the extension its format goes by, rewound for decoding. Only
// the header is read.
func sniffImage(f *os.File) (string, error) {
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return "", fmt.Errorf("rewind upload: %w", err)
	}
	cfg, format, err := image.DecodeConfig(f)
	if err != nil {
		return "", fmt.Errorf("%w: %w", ErrNotImage, err)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 {
		return "", fmt.Errorf("%w: it is %dx%d", ErrNotImage, cfg.Width, cfg.Height)
	}
	if int64(cfg.Width)*int64(cfg.Height) > MaxPixels {
		return "", fmt.Errorf("%w: it is %dx%d", ErrTooManyPixels, cfg.Width, cfg.Height)
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return "", fmt.Errorf("rewind upload: %w", err)
	}
	return "." + format, nil
}

// find returns the path and info of a user's stored picture, checking the
// shared avatars directory first and falling back to the legacy <dataDir>/avatars
// location so existing installs keep their avatars across upgrades (#2968).
func find(dataDir string, userID int64) (string, fs.FileInfo, error) {
	for _, dir := range []string{Dir(dataDir), legacyDir(dataDir)} {
		for _, ext := range []string{".jpg", ".png"} {
			p := filepath.Join(dir, fmt.Sprintf("%d%s", userID, ext))
			info, err := os.Stat(p)
			if err == nil {
				return p, info, nil
			}
			if !os.IsNotExist(err) {
				return "", nil, fmt.Errorf("stat picture: %w", err)
			}
		}
	}
	return "", nil, ErrNotFound
}
