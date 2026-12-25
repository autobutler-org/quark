package webdav

import (
	"net/url"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// filesMountPath is the internal drive's mount point under Prefix.
const filesMountPath = Prefix + "/files/"

// MountAddress is one copyable server a network drive can connect to.
type MountAddress struct {
	// Kind is "local" (mDNS .local), "lan" (private IP fallback), or "remote".
	Kind  string `json:"kind"`
	Label string `json:"label"`
	// Origin is the https:// server address with no path, which the paths in
	// SetupInfo are appended to.
	Origin string `json:"origin"`
}

// MountDrive is an attached USB drive with a mount point of its own.
type MountDrive struct {
	Serial string `json:"serial"`
	// Path is the percent-encoded mount path, /dav/drives/<serial>/.
	Path string `json:"path"`
}

// SetupInfo is what GET /api/v0/webdav/info returns for the Network drive
// card in Settings.
type SetupInfo struct {
	// Enabled is whether an admin has turned the network drive on. /dav/
	// answers 404 while it is off.
	Enabled bool `json:"enabled"`
	// Username is the name the caller signs in to the mount with.
	Username string `json:"username"`
	// FilesPath is the internal drive's mount path, /dav/files/.
	FilesPath string `json:"filesPath"`
	// HomePath is the caller's own folder, /dav/files/users/<username>/.
	HomePath string `json:"homePath"`
	// ReadScope and ReadWriteScope are the device password scopes /dav/
	// accepts, for POST /auth/device-passwords.
	ReadScope      string         `json:"readScope"`
	ReadWriteScope string         `json:"readWriteScope"`
	Addresses      []MountAddress `json:"addresses"`
	Drives         []MountDrive   `json:"drives"`
}

type router struct {
	deps Deps
}

// NewRouter serves the authenticated /api/v0/webdav/info setup endpoint,
// mounted under the Files app grant.
func NewRouter(deps Deps) serverutil.Router {
	if deps.LANAddresses == nil {
		deps.LANAddresses = tlsutil.LANAddresses
	}
	return &router{deps: deps}
}

var routeOps = map[string]serverutil.OperationSpec{
	"GET /webdav/info": {
		Summary:     "Get network drive setup info",
		Description: "Returns whether an admin has turned the WebDAV network drive on, the caller's username, the mount paths (/dav/files/, the caller's own folder, and one per attached USB drive), the https:// server addresses to put in front of them (home Wi-Fi, LAN IP fallback, and remote access when connected), and the two device password scopes /dav/ accepts (dav:read and dav:read-write) for POST /auth/device-passwords (#5438). The mount refuses plain HTTP, so every address is https. Requires the Files app grant.",
		Tags:        []string{"webdav"},
		Response:    SetupInfo{},
		Errors:      []int{401, 403, 500},
	},
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/webdav/info", r.getSetupInfo),
	}, routeOps)
}

func (r *router) getSetupInfo(c *gin.Context) *serverutil.Response {
	username, ok := ctxutil.Get[string](c, "username")
	if !ok || username == "" {
		return serverutil.Unauthorized(apiutil.ErrNotAuthenticated)
	}

	addresses := []MountAddress{}
	for _, host := range r.deps.LANAddresses() {
		host = strings.TrimSpace(host)
		if host == "" {
			continue
		}
		address := MountAddress{Kind: "lan", Label: "Home Wi-Fi (IP address)", Origin: "https://" + host}
		if strings.HasSuffix(strings.ToLower(host), ".local") {
			address.Kind = "local"
			address.Label = "Home Wi-Fi"
		}
		addresses = append(addresses, address)
	}
	if len(addresses) == 0 && c.Request.Host != "" {
		addresses = append(addresses, MountAddress{Kind: "local", Label: "Home Wi-Fi", Origin: "https://" + c.Request.Host})
	}
	if r.deps.RemoteURL != nil {
		if remote := strings.TrimRight(strings.TrimSpace(r.deps.RemoteURL()), "/"); remote != "" {
			addresses = append(addresses, MountAddress{Kind: "remote", Label: "Remote access", Origin: remote})
		}
	}

	drives := []MountDrive{}
	for serial := range vfs.FilesNamespaces(r.deps.VFSRegistry) {
		if serial != "" {
			drives = append(drives, MountDrive{
				Serial: serial,
				Path:   (&url.URL{Path: Prefix + "/drives/" + serial + "/"}).EscapedPath(),
			})
		}
	}
	slices.SortFunc(drives, func(a, b MountDrive) int { return strings.Compare(a.Serial, b.Serial) })

	return serverutil.Ok().WithData(SetupInfo{
		Enabled:        r.deps.Settings != nil && r.deps.Settings.GetNetworkDriveEnabled(),
		Username:       username,
		FilesPath:      filesMountPath,
		HomePath:       (&url.URL{Path: filesMountPath + "users/" + username + "/"}).EscapedPath(),
		ReadScope:      ScopeRead,
		ReadWriteScope: ScopeReadWrite,
		Addresses:      addresses,
		Drives:         drives,
	})
}
