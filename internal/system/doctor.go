package system

import (
	"net/http"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/doctorutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

// DoctorDeps holds the dependencies used by the doctor router.
type DoctorDeps struct {
	Doctor *doctorutil.Cache
}

// NewDoctorRouter constructs the router serving GET /api/v1/doctor.
func NewDoctorRouter(deps DoctorDeps) serverutil.Router {
	cache := deps.Doctor
	if cache == nil {
		cache = doctorutil.NewCache(doctorutil.NewCacheParams{})
	}
	return &doctorRouter{doctor: cache}
}

type doctorRouter struct {
	doctor *doctorutil.Cache
}

var doctorRouteOps = map[string]serverutil.OperationSpec{
	"GET /doctor": {
		Summary:     "Get optional dependency and feature diagnostics",
		Description: "Reports which optional host software and platform capabilities Quark found, derived per-feature availability, and recommended fixes. Cached in memory; pass refresh=true to force re-probing.",
		Tags:        []string{"health"},
		Params: []serverutil.ParamSpec{
			{
				Name:        "refresh",
				In:          "query",
				Type:        "boolean",
				Required:    false,
				Description: "Force re-probing all checks instead of returning the cached report",
			},
		},
		Response: doctorutil.Report{},
		Errors:   []int{401, 500},
	},
}

func (r *doctorRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute(http.MethodGet, "/doctor", r.getDoctor),
	}, doctorRouteOps)
}

func (r *doctorRouter) getDoctor(c *gin.Context) *serverutil.Response {
	refresh := strings.EqualFold(c.Query("refresh"), "true") || c.Query("refresh") == "1"
	report := r.doctor.Get(c.Request.Context(), refresh)
	return serverutil.Ok().WithData(report)
}
