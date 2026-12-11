package v0_books

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

var routeOps = map[string]serverutil.OperationSpec{
	"GET /books": {
		Summary:     "List books",
		Description: "Finds every PDF and EPUB on every managed drive. deviceSerial is empty for the internal drive.",
		Tags:        []string{"books"},
		Response:    []BookJSON{},
		Errors:      []int{500},
	},
}
