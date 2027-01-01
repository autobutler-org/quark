package serverutil

import (
	"context"
	"net/http"
	"path"
	"reflect"
	"regexp"
	"strconv"
	"strings"

	"github.com/danielgtaylor/huma/v2"
	"github.com/danielgtaylor/huma/v2/adapters/humagin"
	"github.com/gin-gonic/gin"
)

func init() {
	// Keep Huma's error wire format identical to Quark's {"error": "..."} JSON
	// shape instead of RFC 9457 Problem Details.
	huma.NewError = newHumaError
}

func newHumaError(status int, msg string, errs ...error) huma.StatusError {
	text := msg
	if len(errs) > 0 {
		parts := make([]string, 0, len(errs))
		for _, err := range errs {
			if err != nil {
				parts = append(parts, err.Error())
			}
		}
		if len(parts) > 0 {
			text = strings.Join(parts, "; ")
		}
	}
	return NewHttpError(status, text)
}

type ginContextKey struct{}

// GinContext extracts the underlying *gin.Context from a Huma handler's
// context.Context when the route was mounted via HumaRoute.
func GinContext(ctx context.Context) (*gin.Context, bool) {
	c, ok := ctx.Value(ginContextKey{}).(*gin.Context)
	return c, ok && c != nil
}

// HumaConfig configures the runtime OpenAPI 3.1 Huma API mounted onto Gin.
type HumaConfig struct {
	Title       string
	Version     string
	Description string
	// DisableDocs omits /openapi.*, /docs, and /schemas routes (useful for
	// isolated unit tests).
	DisableDocs bool
}

// NewHumaAPI mounts Huma v2 onto engine with Quark's OpenAPI 3.1 metadata,
// BearerAuth security scheme, collision-free schema naming, and JSON error
// model.
func NewHumaAPI(engine *gin.Engine, cfg HumaConfig) huma.API {
	if cfg.Title == "" {
		cfg.Title = "Quark API"
	}
	if cfg.Version == "" {
		cfg.Version = "v1"
	}
	humaCfg := huma.DefaultConfig(cfg.Title, cfg.Version)
	humaCfg.Info.Description = cfg.Description
	humaCfg.Components = &huma.Components{
		Schemas: huma.NewMapRegistry("#/components/schemas/", schemaNamer),
		SecuritySchemes: map[string]*huma.SecurityScheme{
			"BearerAuth": {
				Type:        "http",
				Scheme:      "bearer",
				Description: "A session token from POST /api/v1/auth/login.",
			},
		},
	}
	if cfg.DisableDocs {
		humaCfg.OpenAPIPath = ""
		humaCfg.DocsPath = ""
		humaCfg.SchemasPath = ""
	} else {
		humaCfg.OpenAPIPath = "/openapi"
		// Not huma's own /docs: that is the app's Docs page (#5739).
		humaCfg.DocsPath = "/swagger"
		humaCfg.SchemasPath = "/schemas"
		humaCfg.DocsRenderer = huma.DocsRendererScalar
	}
	return humagin.New(engine, humaCfg)
}

func newGroupTestHumaAPI(group *gin.RouterGroup) huma.API {
	humaCfg := huma.DefaultConfig("Quark API", "v1")
	humaCfg.OpenAPIPath = ""
	humaCfg.DocsPath = ""
	humaCfg.SchemasPath = ""
	humaCfg.Components = &huma.Components{
		Schemas: huma.NewMapRegistry("#/components/schemas/", schemaNamer),
	}
	return huma.NewAPI(humaCfg, &ginGroupAdapter{group: group})
}

// schemaNamer qualifies Go type names with their package basename so identically
// named request/response structs in different /api/v1 packages never collide.
func schemaNamer(t reflect.Type, hint string) string {
	base := huma.DefaultSchemaNamer(t, hint)
	dt := t
	for dt.Kind() == reflect.Pointer {
		dt = dt.Elem()
	}
	pkg := dt.PkgPath()
	if pkg == "" {
		return base
	}
	seg := pkg
	if idx := strings.LastIndex(seg, "/"); idx >= 0 {
		seg = seg[idx+1:]
	}
	return seg + "_" + base
}

// ParamSpec describes a path, query, header, or formData parameter for a route's
// OpenAPI 3.1 operation.
type ParamSpec struct {
	Name        string
	In          string // "path", "query", "header", or "formData"
	Type        string // "string", "integer", "number", "boolean", "array", or "file"
	ItemsType   string // element type when Type == "array" (default "string")
	Required    bool
	Description string
	Enum        []string
}

// ResponseSpec describes an additional status response for a route's OpenAPI
// 3.1 operation.
type ResponseSpec struct {
	Status      int
	Description string
	ContentType string // default "application/json"
	Body        any    // Go value whose type is reflected into a JSON Schema
}

// OperationSpec declares OpenAPI 3.1 metadata and Go request/response types for
// a route mounted via ApiRoute or NewRoute. Huma reflects Request and Response
// into OpenAPI 3.1 JSON Schemas at startup.
type OperationSpec struct {
	Summary         string
	Description     string
	Tags            []string
	Params          []ParamSpec
	Request         any // Go struct/value for JSON request body schema
	RequestRequired bool
	RequestDesc     string
	RequestType     string         // default "application/json"
	Response        any            // Go struct/slice/value for primary success response schema
	ResponseStatus  int            // primary success status code (default 200)
	ResponseDesc    string         // primary success description (default status text)
	ResponseType    string         // primary response content type (default "application/json")
	Responses       []ResponseSpec // extra responses (e.g. 201, 204, non-JSON)
	Errors          []int          // documented error status codes using HttpError schema
}

// AttachOperations attaches OpenAPI OperationSpecs keyed by "METHOD /path"
// (using OpenAPI brace syntax for path parameters, e.g. "GET /albums/{id}") to
// each matching route that does not already carry one.
func AttachOperations(routes []*Route, ops map[string]OperationSpec) []*Route {
	for _, r := range routes {
		if r == nil || r.Op != nil || r.humaMount != nil {
			continue
		}
		key := strings.ToUpper(r.Method) + " " + OpenAPIPathFromGin(r.Path)
		if spec, ok := ops[key]; ok {
			copied := spec
			r.Op = &copied
		}
	}
	return routes
}

// HumaRoute creates a typed Huma Route that registers directly with
// huma.Register when mounted, generating its OpenAPI 3.1 operation and schemas
// from I and O at runtime.
func HumaRoute[I, O any](op huma.Operation, handler func(context.Context, *I) (*O, error), opts ...RouteOption) *Route {
	ginRelPath := ginPathFromOpenAPI(op.Path)
	route := &Route{
		Method: op.Method,
		Path:   ginRelPath,
	}
	applyRouteOptions(route, opts)
	route.humaMount = func(api huma.API, group *gin.RouterGroup, policies *RoutePolicies) {
		fullGinPath := joinRoutePath(group.BasePath(), ginRelPath)
		if policies != nil {
			policies.Record(op.Method, fullGinPath, route.Policy)
		}
		openAPIPath := joinOpenAPIPath(group.BasePath(), op.Path)
		mountedOp := op
		mountedOp.Path = openAPIPath
		if mountedOp.OperationID == "" {
			mountedOp.OperationID = operationID(mountedOp.Method, openAPIPath)
		}
		if route.Policy.AuthExempt {
			mountedOp.Security = nil
		} else {
			mountedOp.Security = []map[string][]string{{"BearerAuth": {}}}
		}
		// Attach a group-scoped Huma API so Gin group middleware (such as
		// RequireAdmin) runs before the Huma handler while the operation still
		// lands in api's OpenAPI document.
		groupAPI := &groupHumaAPI{
			API:     api,
			adapter: &ginGroupAdapter{group: group, ginRelPath: ginRelPath},
		}
		huma.Register(groupAPI, mountedOp, func(ctx context.Context, input *I) (*O, error) {
			out, err := handler(ctx, input)
			if err != nil {
				gc, _ := GinContext(ctx)
				if ok, sanitized := SanitizeError(gc, err); ok {
					return nil, NewHttpError(http.StatusInternalServerError, sanitized.Error())
				}
			}
			return out, err
		})
	}
	return route
}

type groupHumaAPI struct {
	huma.API
	adapter huma.Adapter
}

func (g *groupHumaAPI) Adapter() huma.Adapter {
	return g.adapter
}

type ginGroupAdapter struct {
	group      *gin.RouterGroup
	ginRelPath string
}

func (a *ginGroupAdapter) Handle(op *huma.Operation, handler func(huma.Context)) {
	relPath := a.ginRelPath
	if relPath == "" {
		relPath = strings.TrimPrefix(op.Path, a.group.BasePath())
		relPath = ginPathFromOpenAPI(relPath)
	}
	a.group.Handle(op.Method, relPath, func(c *gin.Context) {
		c.Request = c.Request.WithContext(context.WithValue(c.Request.Context(), ginContextKey{}, c))
		handler(humagin.NewContext(op, c))
	})
}

func (a *ginGroupAdapter) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	http.NotFound(w, r)
}

var (
	ginParamRe     = regexp.MustCompile(`[:*]([A-Za-z_][A-Za-z0-9_]*)`)
	openAPIParamRe = regexp.MustCompile(`\{([A-Za-z_][A-Za-z0-9_]*)\}`)
)

func ginPathFromOpenAPI(p string) string {
	return openAPIParamRe.ReplaceAllString(p, ":$1")
}

// OpenAPIPathFromGin converts a Gin route path (with :param or *wildcard) to
// OpenAPI 3.1 brace syntax ({param}) with collapsed slashes.
func OpenAPIPathFromGin(ginPath string) string {
	cleaned := path.Clean("/" + ginPath)
	return ginParamRe.ReplaceAllString(cleaned, "{$1}")
}

func joinOpenAPIPath(basePath, relPath string) string {
	joined := joinRoutePath(basePath, relPath)
	return OpenAPIPathFromGin(joined)
}

func operationID(method, openAPIPath string) string {
	segments := strings.Split(strings.Trim(openAPIPath, "/"), "/")
	parts := make([]string, 0, len(segments)+1)
	parts = append(parts, strings.ToLower(method))
	for _, seg := range segments {
		if seg == "" {
			continue
		}
		if strings.HasPrefix(seg, "{") && strings.HasSuffix(seg, "}") {
			parts = append(parts, "by-"+seg[1:len(seg)-1])
		} else {
			parts = append(parts, seg)
		}
	}
	return strings.Join(parts, "-")
}

func documentRouteOperation(api huma.API, ginFullPath string, route *Route) {
	openAPIPath := OpenAPIPathFromGin(ginFullPath)
	spec := route.Op
	if spec == nil {
		spec = &OperationSpec{}
	}
	oapi := api.OpenAPI()
	registry := oapi.Components.Schemas

	op := &huma.Operation{
		Method:      strings.ToUpper(route.Method),
		Path:        openAPIPath,
		OperationID: operationID(route.Method, openAPIPath),
		Summary:     spec.Summary,
		Description: spec.Description,
		Tags:        spec.Tags,
		Responses:   map[string]*huma.Response{},
	}
	if !route.Policy.AuthExempt {
		op.Security = []map[string][]string{{"BearerAuth": {}}}
	}

	// Parameters (path, query, header) and multipart formData fields.
	seenPathParams := map[string]bool{}
	var formParams []ParamSpec
	for _, p := range spec.Params {
		if p.In == "formData" {
			formParams = append(formParams, p)
			continue
		}
		if p.In == "path" {
			seenPathParams[p.Name] = true
		}
		op.Parameters = append(op.Parameters, &huma.Param{
			Name:        p.Name,
			In:          p.In,
			Required:    p.Required || p.In == "path",
			Description: p.Description,
			Schema:      paramSchema(p),
		})
	}
	// Ensure every {param} in the path is declared as a required path param.
	for _, match := range openAPIParamRe.FindAllStringSubmatch(openAPIPath, -1) {
		name := match[1]
		if seenPathParams[name] {
			continue
		}
		op.Parameters = append(op.Parameters, &huma.Param{
			Name:     name,
			In:       "path",
			Required: true,
			Schema:   &huma.Schema{Type: huma.TypeString},
		})
	}

	// Request body.
	if spec.Request != nil {
		ct := spec.RequestType
		if ct == "" {
			ct = "application/json"
		}
		op.RequestBody = &huma.RequestBody{
			Description: spec.RequestDesc,
			Required:    spec.RequestRequired,
			Content: map[string]*huma.MediaType{
				ct: {Schema: schemaForValue(registry, spec.Request)},
			},
		}
	} else if len(formParams) > 0 {
		props := make(map[string]*huma.Schema, len(formParams))
		var required []string
		for _, fp := range formParams {
			s := paramSchema(fp)
			s.Description = fp.Description
			props[fp.Name] = s
			if fp.Required {
				required = append(required, fp.Name)
			}
		}
		op.RequestBody = &huma.RequestBody{
			Required: len(required) > 0,
			Content: map[string]*huma.MediaType{
				"multipart/form-data": {
					Schema: &huma.Schema{
						Type:       huma.TypeObject,
						Properties: props,
						Required:   required,
					},
				},
			},
		}
	}

	// Primary success response.
	primaryStatus := spec.ResponseStatus
	if primaryStatus == 0 {
		primaryStatus = http.StatusOK
	}
	primaryDesc := spec.ResponseDesc
	if primaryDesc == "" {
		primaryDesc = http.StatusText(primaryStatus)
	}
	primaryResp := &huma.Response{Description: primaryDesc}
	if spec.Response != nil {
		ct := spec.ResponseType
		if ct == "" {
			ct = "application/json"
		}
		primaryResp.Content = map[string]*huma.MediaType{
			ct: {Schema: schemaForValue(registry, spec.Response)},
		}
	} else if spec.ResponseType != "" {
		primaryResp.Content = map[string]*huma.MediaType{
			spec.ResponseType: {Schema: &huma.Schema{Type: huma.TypeString, Format: "binary"}},
		}
	}
	op.Responses[strconv.Itoa(primaryStatus)] = primaryResp

	// Additional responses.
	for _, r := range spec.Responses {
		desc := r.Description
		if desc == "" {
			desc = http.StatusText(r.Status)
		}
		resp := &huma.Response{Description: desc}
		if r.Body != nil {
			ct := r.ContentType
			if ct == "" {
				ct = "application/json"
			}
			resp.Content = map[string]*huma.MediaType{
				ct: {Schema: schemaForValue(registry, r.Body)},
			}
		} else if r.ContentType != "" {
			resp.Content = map[string]*huma.MediaType{
				r.ContentType: {Schema: &huma.Schema{Type: huma.TypeString, Format: "binary"}},
			}
		}
		op.Responses[strconv.Itoa(r.Status)] = resp
	}

	// Documented error status codes.
	if len(spec.Errors) > 0 {
		errSchema := registry.Schema(reflect.TypeFor[HttpError](), true, "")
		for _, code := range spec.Errors {
			key := strconv.Itoa(code)
			if _, exists := op.Responses[key]; exists {
				continue
			}
			op.Responses[key] = &huma.Response{
				Description: http.StatusText(code),
				Content: map[string]*huma.MediaType{
					"application/json": {Schema: errSchema},
				},
			}
		}
	}

	oapi.AddOperation(op)
}

func paramSchema(p ParamSpec) *huma.Schema {
	t := p.Type
	if t == "" {
		t = huma.TypeString
	}
	s := &huma.Schema{}
	switch t {
	case "file":
		s.Type = huma.TypeString
		s.Format = "binary"
	case "array":
		itemType := p.ItemsType
		if itemType == "" {
			itemType = huma.TypeString
		}
		s.Type = huma.TypeArray
		s.Items = &huma.Schema{Type: itemType}
	default:
		s.Type = t
	}
	if len(p.Enum) > 0 {
		s.Enum = make([]any, len(p.Enum))
		for i, v := range p.Enum {
			s.Enum[i] = v
		}
	}
	return s
}

func schemaForValue(registry huma.Registry, v any) *huma.Schema {
	if s, ok := v.(*huma.Schema); ok {
		return s
	}
	t := reflect.TypeOf(v)
	return registry.Schema(t, true, "")
}
