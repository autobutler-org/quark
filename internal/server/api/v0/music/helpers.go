package v0_music

import (
	"fmt"
	"strconv"

	"github.com/gin-gonic/gin"
)

// queryInt reads a non-negative integer query parameter, 0 when absent.
func queryInt(c *gin.Context, name string) (int, error) {
	raw := c.Query(name)
	if raw == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("%s must be a non-negative integer", name)
	}
	return n, nil
}

// paging reads the offset and limit query parameters.
func paging(c *gin.Context) (offset, limit int, err error) {
	if offset, err = queryInt(c, "offset"); err != nil {
		return 0, 0, err
	}
	limit, err = queryInt(c, "limit")
	return offset, limit, err
}

// optionalQuery is a query parameter that filters when present, even when
// empty: artist= names the untagged artist.
func optionalQuery(c *gin.Context, name string) *string {
	if v, ok := c.GetQuery(name); ok {
		return &v
	}
	return nil
}
