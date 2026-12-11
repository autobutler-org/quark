package v0_previews

import (
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/previews/document", r.previewDocument),
		serverutil.ApiRoute("GET", "/previews/part", r.getPart),
		serverutil.ApiRoute("GET", "/previews/properties", r.getProperties),
		serverutil.ApiRoute("GET", "/previews/slides", r.previewSlides),
	}, routeOps)
}

// previewDeadline bounds one conversion, so a hostile document costs one
// failed request rather than a parser that runs until the client gives up.
const previewDeadline = 30 * time.Second

// importWarningsHeader counts what a slides preview left out or
// approximated.
const importWarningsHeader = "X-Quark-Import-Warnings"

// streamWriter writes a streamed response, setting its Content-Type only
// when the first byte goes out. A conversion that fails before then answers
// with an ordinary JSON error instead.
type streamWriter struct {
	c           *gin.Context
	contentType string
}

func (w streamWriter) Write(p []byte) (int, error) {
	if !w.c.Writer.Written() {
		w.c.Header("Content-Type", w.contentType)
		w.c.Header("X-Content-Type-Options", "nosniff")
	}
	return w.c.Writer.Write(p)
}
