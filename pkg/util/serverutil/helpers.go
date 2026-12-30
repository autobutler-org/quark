package serverutil

import (
	"fmt"
	"net/url"
	"path"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
)

func applyRouteOptions(route *Route, opts []RouteOption) {
	for _, opt := range opts {
		if opt != nil {
			opt(route)
		}
	}
}

// joinRoutePath matches Gin's RouterGroup.calculateAbsolutePath so recorded
// policies match c.FullPath() exactly.
func joinRoutePath(absolutePath, relativePath string) string {
	if relativePath == "" {
		return absolutePath
	}
	finalPath := path.Join(absolutePath, relativePath)
	if relativePath[len(relativePath)-1] == '/' && finalPath[len(finalPath)-1] != '/' {
		return finalPath + "/"
	}
	return finalPath
}

// credentialQueryParams are the query parameters that carry a credential:
// the session token the media, download and event-stream routes accept in
// the URL (#1332), because a <video> tag or an EventSource cannot send a
// header, the download token a browser download link carries (#2226), the
// code a screen's QR code opens the app's sign-in approval with (#3435),
// the calendar link key another calendar app subscribes with (#4872), the
// voice room token a browser's LiveKit client connects with (#5935), and
// OpenSubsonic API keys, legacy passwords, and salted auth tokens (#3003).
var credentialQueryParams = map[string]bool{
	"token":         true,
	"access_token":  true,
	"downloadToken": true,
	"displayCode":   true,
	"calendarKey":   true,
	"apiKey":        true,
	"p":             true,
	"t":             true,
}

// redactedValue replaces a credential in a logged URL.
const redactedValue = "REDACTED"

// redactQuery returns path with the value of every credential query
// parameter replaced by [redactedValue]. Everything else — the other
// parameters, their order and their encoding — is left as the client sent it,
// so the log line still says what was asked for.
func redactQuery(path string) string {
	base, raw, ok := strings.Cut(path, "?")
	if !ok {
		return path
	}
	parts := strings.Split(raw, "&")
	for i, part := range parts {
		key, _, _ := strings.Cut(part, "=")
		// A key that does not unescape cannot be one the server reads either,
		// but compare the raw key too so an odd encoding is not an escape.
		name, err := url.QueryUnescape(key)
		if err != nil {
			name = key
		}
		if credentialQueryParams[name] {
			parts[i] = key + "=" + redactedValue
		}
	}
	return base + "?" + strings.Join(parts, "&")
}

// redactedLogFormatter is gin's default access-log line, with credentials
// taken out of the path first.
func redactedLogFormatter(param gin.LogFormatterParams) string {
	param.Path = redactQuery(param.Path)
	return defaultLogFormat(param)
}

// defaultLogFormat reproduces gin's own default formatter, which gin does not
// export, so the access log reads the same as it did under gin.Default.
func defaultLogFormat(param gin.LogFormatterParams) string {
	var statusColor, methodColor, resetColor, latencyColor string
	if param.IsOutputColor() {
		statusColor = param.StatusCodeColor()
		methodColor = param.MethodColor()
		resetColor = param.ResetColor()
		latencyColor = param.LatencyColor()
	}

	switch {
	case param.Latency > time.Minute:
		param.Latency = param.Latency.Truncate(time.Second * 10)
	case param.Latency > time.Second:
		param.Latency = param.Latency.Truncate(time.Millisecond * 10)
	case param.Latency > time.Millisecond:
		param.Latency = param.Latency.Truncate(time.Microsecond * 10)
	}

	return fmt.Sprintf("[GIN] %v |%s %3d %s|%s %8v %s| %15s |%s %-7s %s %#v\n%s",
		param.TimeStamp.Format("2006/01/02 - 15:04:05"),
		statusColor, param.StatusCode, resetColor,
		latencyColor, param.Latency, resetColor,
		param.ClientIP,
		methodColor, param.Method, resetColor,
		param.Path,
		param.ErrorMessage,
	)
}
