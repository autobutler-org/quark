package chat

import (
	"bytes"
	"cmp"
	"errors"
	"fmt"
	"image/png"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

const (
	// MaxEmoji is the most household emoji a Quark holds (#5366). Every app
	// downloads the whole set.
	MaxEmoji = 200
	// EmojiSize is the longest side, in pixels, of a stored emoji.
	EmojiSize = 128

	emojiExt = ".png"
)

var emojiName = regexp.MustCompile(`^[a-z0-9_-]{2,32}$`)

var (
	// ErrEmojiName reports a malformed name.
	ErrEmojiName error = serverutil.NewHttpError(http.StatusBadRequest, "an emoji's name is 2 to 32 lowercase letters, digits, hyphens or underscores")
	// ErrEmojiNotImage reports an upload that does not decode as an image.
	ErrEmojiNotImage error = serverutil.NewHttpError(http.StatusBadRequest, avatarutil.ErrNotImage.Error())
	// ErrEmojiTooLarge reports an upload over avatarutil.MaxUploadBytes.
	ErrEmojiTooLarge error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, avatarutil.ErrTooLarge.Error())
	// ErrEmojiTooManyPixels reports an image too large to decode.
	ErrEmojiTooManyPixels error = serverutil.NewHttpError(http.StatusRequestEntityTooLarge, "the picture has too many pixels to shrink; use a smaller one")
	// ErrEmojiTaken reports a name that already has an emoji.
	ErrEmojiTaken error = serverutil.NewHttpError(http.StatusConflict, "an emoji with that name already exists")
	// ErrEmojiFull reports an add to a library of MaxEmoji.
	ErrEmojiFull error = serverutil.NewHttpError(http.StatusConflict, fmt.Sprintf("this Quark already has %d emoji; an admin has to remove one first", MaxEmoji))
	// ErrEmojiNotFound reports a name with no emoji.
	ErrEmojiNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no emoji has that name")
	// ErrEmojiAdminOnly reports a removal by someone who is not an admin.
	ErrEmojiAdminOnly error = serverutil.NewHttpError(http.StatusForbidden, "only an admin can remove an emoji")
)

// addEmojiMu runs one add at a time, so the count cannot pass MaxEmoji and
// two full-size decodes never sit in memory together.
// ponytail: per process. Two instances sharing one files mount could pass
// the cap by one each; neither can overwrite the other's emoji.
var addEmojiMu sync.Mutex

// Emoji is one household emoji. It says nothing about who added it, which
// could hint at who is behind an alias in an anonymous channel.
type Emoji struct {
	Name string `json:"name"`
	// UpdatedAt is the picture's version in Unix milliseconds, the value
	// clients append to its URL as ?v=.
	UpdatedAt int64 `json:"updatedAt"`
}

// ListEmojiResult is the whole library, sorted by name.
type ListEmojiResult struct {
	Emoji []Emoji `json:"emoji"`
}

// EmojiDir is the hidden directory the library is stored in, one PNG named
// after each emoji, inside the files directory every instance shares.
func EmojiDir(dataDir string) string {
	return filepath.Join(storageutil.ConstructFilesDir(dataDir), storageutil.EmojiDirName)
}

// ListEmoji lists the library.
func ListEmoji(dataDir string) (ListEmojiResult, error) {
	result := ListEmojiResult{Emoji: []Emoji{}}
	entries, err := os.ReadDir(EmojiDir(dataDir))
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return result, fmt.Errorf("list emoji: %w", err)
	}
	for _, entry := range entries {
		name, isPNG := strings.CutSuffix(entry.Name(), emojiExt)
		if !isPNG || !emojiName.MatchString(name) {
			continue
		}
		info, err := entry.Info()
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			return result, fmt.Errorf("stat emoji: %w", err)
		}
		result.Emoji = append(result.Emoji, Emoji{Name: name, UpdatedAt: info.ModTime().UnixMilli()})
	}
	slices.SortFunc(result.Emoji, func(a, b Emoji) int { return cmp.Compare(a.Name, b.Name) })
	return result, nil
}

// OpenEmoji opens an emoji's PNG, which the caller closes, and reports its
// modification time. A name with no emoji is ErrEmojiNotFound.
func OpenEmoji(dataDir, name string) (*os.File, time.Time, error) {
	if !emojiName.MatchString(name) {
		return nil, time.Time{}, ErrEmojiNotFound
	}
	f, err := os.Open(filepath.Join(EmojiDir(dataDir), name+emojiExt))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, time.Time{}, ErrEmojiNotFound
	}
	if err != nil {
		return nil, time.Time{}, fmt.Errorf("open emoji: %w", err)
	}
	info, err := f.Stat()
	if err != nil {
		f.Close()
		return nil, time.Time{}, fmt.Errorf("stat emoji: %w", err)
	}
	return f, info.ModTime(), nil
}

// AddEmoji stores the image read from source as name. It is turned upright,
// scaled down to fit EmojiSize x EmojiSize without cropping or enlarging,
// and re-encoded as a PNG, so transparency is kept and nothing the uploader
// embedded (EXIF, GPS) is. An animated image is stored as a still. It never
// overwrites: a taken name is ErrEmojiTaken, also when two adds race.
func AddEmoji(dataDir, name string, source io.Reader) (Emoji, error) {
	if !emojiName.MatchString(name) {
		return Emoji{}, ErrEmojiName
	}
	dir := EmojiDir(dataDir)
	path := filepath.Join(dir, name+emojiExt)

	err := avatarutil.WithSpooledImage(dir, source, func(spool *os.File, ext string) error {
		addEmojiMu.Lock()
		defer addEmojiMu.Unlock()

		library, err := ListEmoji(dataDir)
		if err != nil {
			return err
		}
		if slices.ContainsFunc(library.Emoji, func(e Emoji) bool { return e.Name == name }) {
			return ErrEmojiTaken
		}
		if len(library.Emoji) >= MaxEmoji {
			return ErrEmojiFull
		}
		// A height of 0 asks for the whole picture, uncropped, its long side
		// at most the width.
		small, err := photos.GenerateThumbnailFromReader(spool, ext, EmojiSize, 0)
		if errors.Is(err, photos.ErrImageTooLarge) {
			return ErrEmojiTooManyPixels
		}
		if err != nil {
			return ErrEmojiNotImage
		}
		var encoded bytes.Buffer
		if err := png.Encode(&encoded, small.Thumbnail); err != nil {
			return fmt.Errorf("encode emoji: %w", err)
		}
		if err := storageutil.WriteFileAtomicExclusive(path, &encoded); err != nil {
			if errors.Is(err, fs.ErrExist) {
				return ErrEmojiTaken
			}
			return fmt.Errorf("store emoji: %w", err)
		}
		return nil
	})
	switch {
	case errors.Is(err, avatarutil.ErrTooLarge):
		return Emoji{}, ErrEmojiTooLarge
	case errors.Is(err, avatarutil.ErrTooManyPixels):
		return Emoji{}, ErrEmojiTooManyPixels
	case errors.Is(err, avatarutil.ErrNotImage):
		return Emoji{}, ErrEmojiNotImage
	case err != nil:
		return Emoji{}, err
	}
	info, err := os.Stat(path)
	if err != nil {
		return Emoji{}, fmt.Errorf("stat emoji: %w", err)
	}
	return Emoji{Name: name, UpdatedAt: info.ModTime().UnixMilli()}, nil
}

// RemoveEmoji deletes an emoji, or returns ErrEmojiNotFound.
func RemoveEmoji(dataDir, name string) error {
	if !emojiName.MatchString(name) {
		return ErrEmojiNotFound
	}
	err := os.Remove(filepath.Join(EmojiDir(dataDir), name+emojiExt))
	if errors.Is(err, fs.ErrNotExist) {
		return ErrEmojiNotFound
	}
	if err != nil {
		return fmt.Errorf("remove emoji: %w", err)
	}
	return nil
}

// RemoveAllEmoji deletes the library, for a Quark whose database is reset.
func RemoveAllEmoji(dataDir string) error {
	if err := os.RemoveAll(EmojiDir(dataDir)); err != nil {
		return fmt.Errorf("remove emoji: %w", err)
	}
	return nil
}
