// Package serverutil holds the HTTP building blocks the server layer is
// assembled from: the Response envelope handlers return, the Route/Router
// registration types that wire handlers onto gin, the HttpError type that lets
// a service function name its own status code, and the ports the server binds.
package serverutil

import (
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
)

type ContentType string

const (
	ContentTypeHTML ContentType = "text/html"
	ContentTypeJSON ContentType = "application/json"
)

// HttpError is an error type that carries an HTTP status code.
// When returned from a service function and detected by WrapApiRoute or Huma,
// its StatusCode is used instead of the default 500, and its JSON wire shape
// matches {"error": "..."}.
type HttpError struct {
	StatusCode int    `json:"-"`
	Message    string `json:"error"`
}

func (e *HttpError) Error() string {
	return e.Message
}

// GetStatus satisfies huma.StatusError so *HttpError works directly as a Huma
// handler error without wrapping.
func (e *HttpError) GetStatus() int {
	return e.StatusCode
}

// HTTPStatus returns the HTTP status code associated with this error.
func (e *HttpError) HTTPStatus() int {
	return e.StatusCode
}

// NewHttpError creates an HttpError with the given status code and message.
func NewHttpError(statusCode int, message string) *HttpError {
	return &HttpError{
		StatusCode: statusCode,
		Message:    message,
	}
}

// HTTPStatusOf returns the HTTP status code carried by err via *HttpError,
// huma.StatusError, or a domain error implementing HTTPStatus() int, or 0 when
// err carries no HTTP status.
func HTTPStatusOf(err error) int {
	if err == nil {
		return 0
	}
	if httpErr, ok := errors.AsType[*HttpError](err); ok {
		return httpErr.StatusCode
	}
	if se, ok := errors.AsType[huma.StatusError](err); ok {
		return se.GetStatus()
	}
	if se, ok := errors.AsType[statusError](err); ok {
		return se.HTTPStatus()
	}
	return 0
}

// ErrorResponse builds an error Response using err's HTTP status code when err
// carries one (via *HttpError, huma.StatusError, or HTTPStatus() int), falling
// back to 500 Internal Server Error.
func ErrorResponse(err error) *Response {
	if err == nil {
		return Ok()
	}
	if status := HTTPStatusOf(err); status != 0 {
		return NewResponse().WithStatusCode(status).WithError(err)
	}
	return InternalServerError(err)
}

type Response struct {
	StatusCode  int
	Data        any
	Error       error
	ContentType ContentType
}

func NewResponse() *Response {
	return (&Response{}).WithContentType(ContentTypeJSON).WithStatusCode(http.StatusOK).WithData(nil).WithError(nil)
}

func Accepted() *Response {
	return NewResponse().WithStatusCode(http.StatusAccepted)
}

func Ok() *Response {
	return NewResponse().WithStatusCode(http.StatusOK)
}

func BadRequest(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusBadRequest).WithError(err)
}

func Unauthorized(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusUnauthorized).WithError(err)
}

func InternalServerError(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusInternalServerError).WithError(err)
}

// Conflict reports a request that cannot proceed against the current state —
// a chunk offered at the wrong offset of an upload session, for instance
// (#1629). Callers that want the client to resync set the headers carrying the
// true state before returning this.
func Conflict(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusConflict).WithError(err)
}

func NotFound(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusNotFound).WithError(err)
}

// Forbidden reports a request from a caller who may see what they asked about
// but not do what they asked — a change to a path shared with them read-only,
// for instance (#1903). A caller who may not even see the path gets NotFound,
// so the answer does not reveal that it exists.
func Forbidden(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusForbidden).WithError(err)
}

// UpgradeRequired reports a request only an outdated client sends, one this
// server no longer accepts (#2430). err's text should tell the person to
// update.
func UpgradeRequired(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusUpgradeRequired).WithError(err)
}

func ServiceUnavailable(err error) *Response {
	return NewResponse().WithStatusCode(http.StatusServiceUnavailable).WithError(err)
}

func (r *Response) WithContentType(contentType ContentType) *Response {
	r.ContentType = contentType
	return r
}

func (r *Response) WithStatusCode(statusCode int) *Response {
	r.StatusCode = statusCode
	return r
}

func (r *Response) WithData(data any) *Response {
	r.Data = data
	return r
}

func (r *Response) WithError(err error) *Response {
	r.Error = err
	return r
}

// RoutePolicy declares authentication and rate-limit rules directly on a Route,
// so middleware reads policies from the registered route table instead of
// maintaining out-of-band path lists.
type RoutePolicy struct {
	AuthExempt    bool
	AuthRateLimit bool
	QueryToken    bool
	DownloadToken bool
	// DisplayAccess lets a view-only display session in (#3435). Every other
	// route refuses one with 403.
	DisplayAccess bool
	// CalendarKey lets a calendar link key in (#4872). Every other route
	// ignores one.
	CalendarKey bool
}

// RouteOption configures a Route's policy or OpenAPI operation metadata.
type RouteOption func(*Route)

// WithAuthExempt marks a route as reachable without a session.
func WithAuthExempt() RouteOption {
	return func(r *Route) { r.Policy.AuthExempt = true }
}

// WithAuthRateLimit applies the per-IP auth rate limiter to this route.
func WithAuthRateLimit() RouteOption {
	return func(r *Route) { r.Policy.AuthRateLimit = true }
}

// WithQueryToken allows authentication via the ?token= query parameter.
func WithQueryToken() RouteOption {
	return func(r *Route) { r.Policy.QueryToken = true }
}

// WithDownloadToken allows authentication via the ?downloadToken= query parameter.
func WithDownloadToken() RouteOption {
	return func(r *Route) { r.Policy.DownloadToken = true }
}

// WithDisplayAccess lets a view-only display session, the one a phone hands to
// a photo frame (#3435), call this route. Only what the frame needs to show
// photos, its person's calendar (#4719) and their music library (#5463) carries it; a handler that serves a file checks the file with
// apiutil.RefuseForDisplay as well.
func WithDisplayAccess() RouteOption {
	return func(r *Route) { r.Policy.DisplayAccess = true }
}

// WithCalendarKey lets a calendar link key (#4872), sent as ?calendarKey=,
// stand in for a session on this route. Only the calendar feed another
// calendar app subscribes to carries it.
func WithCalendarKey() RouteOption {
	return func(r *Route) { r.Policy.CalendarKey = true }
}

// WithOperation attaches runtime OpenAPI 3.1 operation metadata and Go
// request/response types to a Route.
func WithOperation(spec OperationSpec) RouteOption {
	return func(r *Route) {
		copied := spec
		r.Op = &copied
	}
}

type Route struct {
	Path      string
	Method    string
	Handler   gin.HandlerFunc
	Policy    RoutePolicy
	Op        *OperationSpec
	humaMount func(api huma.API, group *gin.RouterGroup, policies *RoutePolicies)
}

type Router interface {
	Routes() []*Route
}

func NewRoute(method, path string, handler gin.HandlerFunc, opts ...RouteOption) *Route {
	route := &Route{
		Method:  method,
		Path:    path,
		Handler: handler,
	}
	applyRouteOptions(route, opts)
	return route
}

func ApiRoute(method, path string, handler func(c *gin.Context) *Response, opts ...RouteOption) *Route {
	route := &Route{
		Method:  method,
		Path:    path,
		Handler: WrapApiRoute(handler),
	}
	applyRouteOptions(route, opts)
	return route
}

func RegisterRouterWithGroup(group *gin.RouterGroup, router Router) {
	var api huma.API
	for _, route := range router.Routes() {
		if route.humaMount != nil {
			if api == nil {
				api = newGroupTestHumaAPI(group)
			}
			route.humaMount(api, group, nil)
			continue
		}
		group.Handle(route.Method, route.Path, route.Handler)
	}
}

// RoutePolicies stores the RoutePolicy for each registered (method, fullPath)
// route so middleware can enforce route-attached auth and rate-limit rules.
type RoutePolicies struct {
	mu      sync.RWMutex
	entries map[routeKey]RoutePolicy
}

// NewRoutePolicies creates an empty RoutePolicies registry.
func NewRoutePolicies() *RoutePolicies {
	return &RoutePolicies{entries: make(map[routeKey]RoutePolicy)}
}

// RegisterRoute mounts route onto group and records its RoutePolicy under the
// resulting Gin full path.
func (p *RoutePolicies) RegisterRoute(group *gin.RouterGroup, route *Route) {
	if route.humaMount != nil {
		route.humaMount(newGroupTestHumaAPI(group), group, p)
		return
	}
	group.Handle(route.Method, route.Path, route.Handler)
	if p != nil {
		p.Record(route.Method, joinRoutePath(group.BasePath(), route.Path), route.Policy)
	}
}

// RegisterRouter mounts every route of router onto group and records its
// RoutePolicy.
func (p *RoutePolicies) RegisterRouter(group *gin.RouterGroup, router Router) {
	var api huma.API
	for _, route := range router.Routes() {
		if route.humaMount != nil {
			if api == nil {
				api = newGroupTestHumaAPI(group)
			}
			route.humaMount(api, group, p)
			continue
		}
		p.RegisterRoute(group, route)
	}
}

// RegisterRouterHuma mounts every route of router onto group, records its
// RoutePolicy, and registers its OpenAPI 3.1 operation onto api.
func (p *RoutePolicies) RegisterRouterHuma(api huma.API, group *gin.RouterGroup, router Router) {
	for _, route := range router.Routes() {
		p.RegisterRouteHuma(api, group, route)
	}
}

// RegisterRouteHuma mounts route onto group, records its RoutePolicy, and
// registers its OpenAPI 3.1 operation onto api.
func (p *RoutePolicies) RegisterRouteHuma(api huma.API, group *gin.RouterGroup, route *Route) {
	if route.humaMount != nil {
		route.humaMount(api, group, p)
		return
	}
	group.Handle(route.Method, route.Path, route.Handler)
	fullPath := joinRoutePath(group.BasePath(), route.Path)
	if p != nil {
		p.Record(route.Method, fullPath, route.Policy)
	}
	if api != nil {
		documentRouteOperation(api, fullPath, route)
	}
}

// Record stores policy for a (method, fullPath) pair directly.
func (p *RoutePolicies) Record(method, fullPath string, policy RoutePolicy) {
	if p == nil {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.entries == nil {
		p.entries = make(map[routeKey]RoutePolicy)
	}
	p.entries[routeKey{method: strings.ToUpper(method), path: fullPath}] = policy
}

// Lookup returns the RoutePolicy registered for (method, fullPath), or the
// zero policy when none was recorded.
func (p *RoutePolicies) Lookup(method, fullPath string) RoutePolicy {
	if p == nil || fullPath == "" {
		return RoutePolicy{}
	}
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.entries[routeKey{method: strings.ToUpper(method), path: fullPath}]
}

// AccessLogger is the request logger every route runs behind: gin's access
// log, with credentials taken out of the logged URL. gin.Default's logger
// writes the raw query string, and the media, download and event-stream
// routes accept the session token as ?token=, so every such request used to
// put a live session in the log (#2152).
func AccessLogger() gin.HandlerFunc {
	return gin.LoggerWithConfig(gin.LoggerConfig{Formatter: redactedLogFormatter})
}

// Recovery is gin.Recovery writing to out, with credentials taken out of the
// request dump gin logs alongside a recovered panic. That dump starts with the
// request line, query string and all, so ?token= and ?downloadToken= would
// otherwise land in the log.
func Recovery(out io.Writer) gin.HandlerFunc {
	return gin.RecoveryWithWriter(redactingWriter{out: out})
}

// SanitizeError logs err on the server and returns true with
// [storageutil.ErrDeviceIO] when err is a storage device I/O failure (#5953),
// so host paths and OS error strings never reach the client. Any other error
// comes back unchanged with false.
func SanitizeError(c *gin.Context, err error) (bool, error) {
	if !storageutil.IsDeviceIO(err) {
		return false, err
	}
	attrs := []any{"err", err}
	if c != nil && c.Request != nil {
		reqPath := redactQuery(c.Request.RequestURI)
		if reqPath == "" && c.Request.URL != nil {
			reqPath = redactQuery(c.Request.URL.String())
		}
		attrs = []any{"method", c.Request.Method, "path", reqPath, "err", err}
	}
	slog.Error("storage: device I/O error", attrs...)
	return true, storageutil.ErrDeviceIO
}

func WrapApiRoute(handler func(c *gin.Context) *Response) gin.HandlerFunc {
	return func(c *gin.Context) {
		resp := handler(c)
		// If handler wrote the response itself and returned nil, just return.
		if resp == nil {
			return
		}
		if resp.Data == nil && resp.Error == nil {
			c.Status(resp.StatusCode)
			return
		}
		// When the handler left the status generic (0 or 500, e.g. via
		// InternalServerError or ErrorResponse), let a status-bearing error
		// (*HttpError, huma.StatusError, or HTTPStatus() int) pick the HTTP
		// status. Server/protocol-level refusals (5xx and 426 Upgrade Required)
		// always take precedence over any handler-picked status; other explicit
		// handler 4xx statuses (e.g. Conflict or NotFound) are preserved even
		// when wrapping a sentinel with a different default.
		if resp.Error != nil {
			if ok, sanitized := SanitizeError(c, resp.Error); ok {
				resp.StatusCode = http.StatusInternalServerError
				resp.Error = sanitized
			}
			if he, ok := errors.AsType[huma.HeadersError](resp.Error); ok {
				for k, values := range he.GetHeaders() {
					for _, v := range values {
						c.Writer.Header().Add(k, v)
					}
				}
			}
			if status := HTTPStatusOf(resp.Error); status != 0 {
				if resp.StatusCode == 0 || resp.StatusCode == http.StatusInternalServerError ||
					status >= http.StatusInternalServerError || status == http.StatusUpgradeRequired {
					resp.StatusCode = status
				}
			}
		}
		switch resp.ContentType {
		case ContentTypeHTML:
			if resp.Error != nil {
				c.String(resp.StatusCode, resp.Error.Error())
			} else {
				c.String(resp.StatusCode, "%v", resp.Data)
			}
		case ContentTypeJSON:
			if resp.Error != nil {
				c.JSON(resp.StatusCode, gin.H{"error": resp.Error.Error()})
			} else {
				c.JSON(resp.StatusCode, resp.Data)
			}
		default:
			c.String(http.StatusInternalServerError, "Unsupported content type")
		}
	}
}

// servingPort and servingTLS record the address the server actually bound, set
// once at startup by the server package. Callers that need to reach the server
// from inside the process (the tsnet remote-access proxy) must use these rather
// than guessing between ServerPort and ServerHttpsPort — guessing wrong means
// proxying plain HTTP at a TLS listener, or dialing a port nothing is on.
var (
	servingPort atomic.Int64
	servingTLS  atomic.Bool
)

// SetServingAddr records the port the server bound and whether it serves TLS.
func SetServingAddr(port int, tls bool) {
	servingPort.Store(int64(port))
	servingTLS.Store(tls)
}

// ServingPort returns the port the server actually bound. Falls back to the
// configured HTTPS/HTTP port when the server hasn't started yet.
func ServingPort() int {
	if p := servingPort.Load(); p != 0 {
		return int(p)
	}
	if servingTLS.Load() {
		return ServerHttpsPort()
	}
	return ServerPort()
}

// ServingTLS reports whether the server is serving HTTPS.
func ServingTLS() bool { return servingTLS.Load() }

// ServerPort returns the HTTP port the server listens on, read from the PORT
// environment variable. Defaults to 8080.
func ServerPort() int {
	p := os.Getenv("PORT")
	if p == "" {
		return 8080
	}
	n, err := strconv.Atoi(p)
	if err != nil {
		return 8080
	}
	return n
}

// ServerHttpsPort returns the HTTPS port the server listens on, read from the
// HTTPS_PORT environment variable. Defaults to 443.
//
// This is intentionally separate from ServerPort so that in-place binary
// upgrades on existing installations do not require a service-file edit: the
// old PORT=80 entry is left untouched and the new HTTPS_PORT=443 entry added
// only on fresh installs.
func ServerHttpsPort() int {
	p := os.Getenv("HTTPS_PORT")
	if p == "" {
		return 443
	}
	n, err := strconv.Atoi(p)
	if err != nil {
		return 443
	}
	return n
}

// ListenAddressEnv names the environment variable that holds the one address
// the web server binds.
const ListenAddressEnv = "QUARK_LISTEN_ADDRESS"

// ListenAddress returns the IP address the web server binds, read from
// QUARK_LISTEN_ADDRESS, or "" for every interface when it is unset or blank.
// 0.0.0.0 and :: also mean every interface, over IPv4 and IPv6: net.Listen
// treats an unspecified address of either family as the wildcard.
// A value that is not an IP address is an error naming it, so a typo stops
// startup rather than leaving the server on every interface.
func ListenAddress() (string, error) {
	value := strings.TrimSpace(os.Getenv(ListenAddressEnv))
	if value == "" {
		return "", nil
	}
	addr, err := netip.ParseAddr(value)
	if err != nil {
		return "", fmt.Errorf("%s=%q is not an IP address", ListenAddressEnv, value)
	}
	return addr.String(), nil
}

// DefaultCastPort is the cast port when QUARK_CAST_PORT does not set one. The
// appliance's firewall lets it in (nix/modules/appliance.nix).
const DefaultCastPort = 41910

// CastPort returns the UDP port a search for TVs is sent from and the TCP port
// a TV fetches cast photos on, read from the QUARK_CAST_PORT environment
// variable. It is one fixed number so a firewall can let both in. Defaults to
// DefaultCastPort, as does a value that is not a port.
func CastPort() int {
	return portFromEnv("QUARK_CAST_PORT", DefaultCastPort)
}

// DefaultVoicePort is the voice port when QUARK_VOICE_PORT does not set one.
const DefaultVoicePort = 41911

// VoicePort returns the UDP port voice rooms send and receive sound on
// (#5935), read from the QUARK_VOICE_PORT environment variable. Defaults to
// DefaultVoicePort, as does a value that is not a port.
func VoicePort() int {
	return portFromEnv("QUARK_VOICE_PORT", DefaultVoicePort)
}

// VoiceAddress returns the public IP address or hostname that callers outside
// send a voice room's sound to (#5969), read from the QUARK_VOICE_ADDRESS
// environment variable. A Quark behind a router or NAT needs it, because its
// own interfaces don't hold that address. Empty when unset.
func VoiceAddress() string {
	return strings.TrimSpace(os.Getenv("QUARK_VOICE_ADDRESS"))
}

// VoiceSingleServing reports whether QUARK_VOICE_SINGLE_SERVING turns voice
// rooms on in multi-instance mode (#5970). The operator sets it when only one
// instance serves at a time, as when a second one runs just while an update
// takes over: who is in a room lives in one process. False unless it is a true
// boolean.
func VoiceSingleServing() bool {
	on, _ := strconv.ParseBool(strings.TrimSpace(os.Getenv("QUARK_VOICE_SINGLE_SERVING")))
	return on
}

func portFromEnv(name string, fallback int) int {
	n, err := strconv.Atoi(strings.TrimSpace(os.Getenv(name)))
	if err != nil || n < 1 || n > 65535 {
		return fallback
	}
	return n
}

// TrustedProxies returns the peers whose X-Forwarded-For and X-Forwarded-Proto
// headers the server believes, read from the comma-separated IPs and CIDRs in
// QUARK_TRUSTED_PROXIES. Unset or blank, it is loopback only: the tsnet
// remote-access proxy is the one proxy a quark always has. Set, it replaces
// that default, so a deployment behind an ingress lists the ingress range.
// Any entry that is neither an IP nor a CIDR is an error naming it.
func TrustedProxies() ([]*net.IPNet, error) {
	value := os.Getenv("QUARK_TRUSTED_PROXIES")
	if strings.TrimSpace(value) == "" {
		value = "127.0.0.1,::1"
	}
	var nets []*net.IPNet
	for _, entry := range strings.Split(value, ",") {
		entry = strings.TrimSpace(entry)
		if entry == "" {
			continue
		}
		if _, n, err := net.ParseCIDR(entry); err == nil {
			nets = append(nets, n)
			continue
		}
		ip := net.ParseIP(entry)
		if ip == nil {
			return nil, fmt.Errorf("QUARK_TRUSTED_PROXIES: %q is neither an IP address nor a CIDR", entry)
		}
		if v4 := ip.To4(); v4 != nil {
			ip = v4
		}
		bits := len(ip) * 8
		nets = append(nets, &net.IPNet{IP: ip, Mask: net.CIDRMask(bits, bits)})
	}
	return nets, nil
}

// IsTrustedProxy reports whether ip is covered by TrustedProxies. An
// unparseable address, or an invalid QUARK_TRUSTED_PROXIES, is never trusted.
func IsTrustedProxy(ip string) bool {
	addr := net.ParseIP(ip)
	if addr == nil {
		return false
	}
	nets, err := TrustedProxies()
	if err != nil {
		return false
	}
	for _, n := range nets {
		if n.Contains(addr) {
			return true
		}
	}
	return false
}
