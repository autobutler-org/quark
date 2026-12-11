package v0_health

import (
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/danielgtaylor/huma/v2"
)

type router struct {
	deps Deps
}

type healthOutput struct {
	Body HealthJSON
}

func (r *router) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/health",
				Summary:     "Get system health status",
				Description: "Returns current hardware health: CPU, memory, disk usage and temperature. Sets healthy=false with alert messages when any metric exceeds its critical threshold, or when the database (SQLite or PostgreSQL) does not answer a ping within 2 seconds.",
				Tags:        []string{"health"},
			},
			r.getHealth,
		),
	}
}
