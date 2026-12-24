package settings

import (
	"crypto/rand"
	"errors"
	"io"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

const (
	// measureDefaultBytes is what a speed check downloads when it names no
	// size: the 10 MB the measurement plan times (#4469).
	measureDefaultBytes int64 = 10 << 20
	// measureMaxBytes bounds one check, so a caller cannot ask the Quark to
	// send without end.
	measureMaxBytes int64 = 32 << 20
	// measureBlockBytes is the size of the random block a check repeats.
	measureBlockBytes = 64 << 10
)

// errMeasureBytes is the answer to a size outside 1 through measureMaxBytes.
var errMeasureBytes = errors.New("bytes must be a whole number from 1 to 33554432")

// measureBytes reads the bytes query parameter of a speed check: empty is
// measureDefaultBytes, and anything that is not a whole number from 1 to
// measureMaxBytes is refused.
func measureBytes(raw string) (int64, error) {
	if raw == "" {
		return measureDefaultBytes, nil
	}
	n, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || n < 1 || n > measureMaxBytes {
		return 0, errMeasureBytes
	}
	return n, nil
}

// repeatReader reads block over and over, without end.
type repeatReader struct {
	block []byte
	off   int
}

func (r *repeatReader) Read(p []byte) (int, error) {
	n := copy(p, r.block[r.off:])
	r.off = (r.off + n) % len(r.block)
	return n, nil
}

// measurePayload is n bytes for a speed check to time. They are random, so
// nothing between the Quark and the app can compress them and flatter the
// result, and they come from one small block repeated, so a check costs
// measureBlockBytes of memory whatever its size.
func measurePayload(n int64) (io.Reader, error) {
	block := make([]byte, measureBlockBytes)
	if _, err := rand.Read(block); err != nil {
		return nil, err
	}
	return io.LimitReader(&repeatReader{block: block}, n), nil
}

// getRemoteAccessMeasure streams the payload the app times to work out how
// fast its connection to the Quark is (#4469). It holds nothing of the
// user's, and writes the response itself.
func (r *router) getRemoteAccessMeasure(c *gin.Context) *serverutil.Response {
	n, err := measureBytes(c.Query("bytes"))
	if err != nil {
		return serverutil.BadRequest(err)
	}
	payload, err := measurePayload(n)
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	c.DataFromReader(http.StatusOK, n, "application/octet-stream", payload, map[string]string{
		"Cache-Control": "no-store",
	})
	return nil
}
