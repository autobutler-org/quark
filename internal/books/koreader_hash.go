package books

// cspell:ignore KOReader partialMD5

import (
	"crypto/md5"
	"encoding/hex"
	"errors"
	"io"
	"path"
)

const (
	partialMD5ChunkSize = 1024
	partialMD5MaxStep   = 10
)

// PartialMD5 computes KOReader's util.partialMD5 document checksum over r:
// up to twelve 1 KiB chunks at offsets 0 and 1024 << (2*i) for i = 0..10
// (0, 1 KiB, 4 KiB, 16 KiB, 64 KiB, 256 KiB, 1 MiB, 4 MiB, 16 MiB, 64 MiB,
// 256 MiB, 1 GiB), reading at most 12 KiB regardless of file size (#4922).
func PartialMD5(r io.ReaderAt) (string, error) {
	if r == nil {
		return "", errors.New("books: nil reader for partial MD5")
	}
	h := md5.New()
	var buf [partialMD5ChunkSize]byte
	for i := -1; i <= partialMD5MaxStep; i++ {
		var offset int64
		if i >= 0 {
			offset = int64(partialMD5ChunkSize) << (2 * uint(i))
		}
		n, err := r.ReadAt(buf[:], offset)
		if n > 0 {
			_, _ = h.Write(buf[:n])
		}
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return "", err
		}
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// FilenameMD5 computes KOReader's filename-matching checksum: lowercase 32-char
// hex MD5 of the file's basename including extension (e.g. md5("Dune.epub")).
func FilenameMD5(relPath string) string {
	base := path.Base(relPath)
	if base == "" || base == "." || base == "/" {
		return ""
	}
	sum := md5.Sum([]byte(base))
	return hex.EncodeToString(sum[:])
}
