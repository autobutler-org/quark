package system

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/gin-gonic/gin"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"
)

func (r *hostnameRouter) getHostname(c *gin.Context) *serverutil.Response {
	result, err := GetHostname(c.Request.Context(), GetHostnameParams{System: r.deps.HostnameSystem})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithData(hostnameResponse{
		Available:          result.Available,
		Reason:             string(result.Reason),
		Hostname:           result.Hostname,
		AdvertisedHostname: result.AdvertisedHostname,
	})
}

// maxBodyBytes bounds the rename body, which holds one short name.
const maxBodyBytes = 1024

// HostnameDeps holds the dependencies used by the hostname hostnameRouter.
type HostnameDeps struct {
	EventBus       *eventbus.Bus
	HostnameSystem HostnameSystem
}

// NewHostnameRouter returns the hostname routes. Mount it behind
// middleware.RequireAdmin: a rename moves the device to a new address for
// everyone using it (#2344).
func NewHostnameRouter(deps HostnameDeps) serverutil.Router {
	return &hostnameRouter{deps: deps}
}

var hostnameRouteOps = map[string]serverutil.OperationSpec{
	"GET /hostname": {
		Summary:     "Get the device hostname",
		Description: "The device's hostname, the name it answers to on the local network when that differs (another device already had the name, so Avahi took the next free one), and whether this Quark can be renamed. A Quark that is not the installed Linux service reports available false with a reason. Admin-only.",
		Tags:        []string{"hostname"},
		Response:    hostnameResponse{},
		Errors:      []int{401, 403, 500},
	},
	"PUT /hostname": {
		Summary:         "Rename the device",
		Description:     "Sets the device's hostname with no reboot, and publishes hostname_changed. The device then answers to the new name under .local, advertises itself as \"Quark on\" that name, and serves a regenerated TLS certificate that covers the new name, so an app that saved the old address has to move to the new one. hostname is one RFC 1123 label: 1 to 63 lowercase letters, digits or hyphens, with at least one letter and no hyphen at either end. advertisedHostname in the answer differs from hostname when another device already had the name; that can take a second to show, so read GET /hostname afterwards. Admin-only.",
		Tags:            []string{"hostname"},
		Request:         setHostnameBody{},
		RequestRequired: true,
		RequestDesc:     "The new hostname",
		Response:        hostnameResponse{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
}

func (r *hostnameRouter) setHostname(c *gin.Context) *serverutil.Response {
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxBodyBytes)
	var body setHostnameBody
	if err := c.ShouldBindJSON(&body); err != nil {
		return serverutil.BadRequest(fmt.Errorf("invalid request body: %w", err))
	}
	result, err := SetHostname(c.Request.Context(), SetHostnameParams{
		System:   r.deps.HostnameSystem,
		Hostname: body.Hostname,
	})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	if r.deps.EventBus != nil {
		r.deps.EventBus.Publish(eventbus.Event{
			Kind: eventbus.EventHostnameChanged,
			Data: eventbus.HostnameChanged{Hostname: result.Hostname, AdvertisedHostname: result.AdvertisedHostname},
		})
	}
	return serverutil.Ok().WithData(hostnameResponse{
		Available:          true,
		Hostname:           result.Hostname,
		AdvertisedHostname: result.AdvertisedHostname,
	})
}

type hostnameRouter struct {
	deps HostnameDeps
}

func (r *hostnameRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/hostname", r.getHostname),
		serverutil.ApiRoute("PUT", "/hostname", r.setHostname),
	}, hostnameRouteOps)
}

// hostnameResponse is what the device is called and whether it can be
// renamed.
type hostnameResponse struct {
	// Available is whether this Quark can be renamed.
	Available bool `json:"available"`
	// Reason is why not, when available is false: unsupported_os, not_service
	// or helper_missing.
	Reason string `json:"reason,omitempty"`
	// Hostname is the system hostname.
	Hostname string `json:"hostname"`
	// AdvertisedHostname is the name the device answers to on the network,
	// without the .local suffix. It differs from hostname when another device
	// already had the name, and is absent when Avahi does not say.
	AdvertisedHostname string `json:"advertisedHostname,omitempty"`
}

type setHostnameBody struct {
	// Hostname is 1 to 63 lowercase letters, digits or hyphens, with at least
	// one letter and no hyphen at either end.
	Hostname string `json:"hostname" binding:"required"`
}

const (
	// HostnameHelperPath is the root-owned helper that performs the rename. It sits
	// outside the self-updatable /opt/quark/bin so the service cannot rewrite
	// what root runs.
	HostnameHelperPath = "/usr/local/libexec/quark/set-hostname"

	// MaxHostnameLength is the longest hostname accepted: one DNS label.
	MaxHostnameLength = 63
)

var (
	// ErrHostnameUnavailable is returned by SetHostname while this Quark cannot be
	// renamed; GetHostname says why.
	ErrHostnameUnavailable error = serverutil.NewHttpError(http.StatusConflict, "this Quark can't be renamed")
	// ErrInvalidHostname is a name that is not one RFC 1123 label.
	ErrInvalidHostname error = serverutil.NewHttpError(http.StatusBadRequest, "hostname must be 1 to 63 lowercase letters, digits or hyphens, contain a letter, and not start or end with a hyphen")
)

// HostnameSystem is everything hostnameutil touches on the host, so tests can swap it.
type HostnameSystem struct {
	// Unavailable reports why this Quark cannot be renamed, or ReasonNone.
	Unavailable func() Reason
	// Hostname reads the system hostname.
	Hostname func() (string, error)
	// Run runs a command with stdin (which may be nil) and returns its
	// combined output. It never goes through a shell.
	Run func(ctx context.Context, stdin io.Reader, name string, args ...string) ([]byte, error)
	// RefreshCertificate regenerates the TLS certificate when it does not
	// name the current hostname.
	RefreshCertificate func() error
}

// DefaultHostnameSystem is the real host.
func DefaultHostnameSystem() HostnameSystem {
	return HostnameSystem{
		Unavailable: hostnameUnavailableReason,
		Hostname:    os.Hostname,
		Run:         runHostnameCommand,
		RefreshCertificate: func() error {
			_, _, err := tlsutil.EnsureSelfSignedCert(storageutil.GetDataDir())
			return err
		},
	}
}

type GetHostnameParams struct {
	System HostnameSystem
}

type GetHostnameResult struct {
	// Available is whether this Quark can be renamed at all.
	Available bool
	// Reason says why not, when Available is false.
	Reason Reason
	// Hostname is the system hostname.
	Hostname string
	// AdvertisedHostname is the name Avahi answers to on the network, without
	// the .local suffix. It differs from Hostname when another device already
	// had the name: Avahi then takes the next free one, such as quark-2. It is
	// empty when Avahi does not say, and always when Available is false.
	AdvertisedHostname string
}

// GetHostname reports what this Quark is called and whether it can be
// renamed. It needs no root.
func GetHostname(ctx context.Context, params GetHostnameParams) (GetHostnameResult, error) {
	hostname, err := params.System.Hostname()
	if err != nil {
		return GetHostnameResult{}, fmt.Errorf("read hostname: %w", err)
	}
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return GetHostnameResult{Reason: reason, Hostname: hostname}, nil
	}
	return GetHostnameResult{
		Available:          true,
		Hostname:           hostname,
		AdvertisedHostname: advertisedHostname(ctx, params.System),
	}, nil
}

type SetHostnameParams struct {
	System HostnameSystem
	// Hostname is the new name: one RFC 1123 label, already lowercase.
	Hostname string
}

type SetHostnameResult struct {
	// Hostname is the system hostname now.
	Hostname string
	// AdvertisedHostname is the name Avahi answers to once the rename is
	// done; see GetHostnameResult. Avahi notices a name another device holds
	// about a second after it starts, so a collision can show up here only on
	// a later GetHostname.
	AdvertisedHostname string
}

// SetHostname renames this Quark with no reboot: the system hostname and
// /etc/hosts, then Avahi, so <name>.local resolves and DNS-SD advertises
// `Quark on <name>`, then the TLS certificate, so it covers <name> and
// <name>.local. Clients that saved the old address have to find the Quark
// again.
func SetHostname(ctx context.Context, params SetHostnameParams) (SetHostnameResult, error) {
	if err := validateHostname(params.Hostname); err != nil {
		return SetHostnameResult{}, err
	}
	system := params.System
	if reason := system.Unavailable(); reason != ReasonNone {
		return SetHostnameResult{}, ErrHostnameUnavailable
	}
	// The helper changes several things in turn, so a caller that hangs up
	// must not stop it halfway.
	helperCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), helperTimeout)
	defer cancel()
	// `sudo -n` fails rather than prompting when the sudoers entry is missing.
	out, err := system.Run(helperCtx, strings.NewReader(params.Hostname+"\n"), "sudo", "-n", HostnameHelperPath)
	if err != nil {
		return SetHostnameResult{}, fmt.Errorf("set-hostname: %w: %s", err, strings.TrimSpace(string(out)))
	}
	// The rename is done, so a certificate that could not be regenerated is
	// not a failed rename: https://<name>.local fails verification until the
	// next start, which checks the SANs again.
	if err := system.RefreshCertificate(); err != nil {
		slog.Warn("hostname changed but the TLS certificate was not regenerated", "hostname", params.Hostname, "error", err)
	}
	return SetHostnameResult{
		Hostname:           params.Hostname,
		AdvertisedHostname: advertisedHostname(helperCtx, system),
	}, nil
}

const (
	// helperTimeout bounds the whole rename: the hostname, then an Avahi restart.
	helperTimeout = 30 * time.Second
	// avahiTimeout bounds asking Avahi for its name, which is one D-Bus call.
	avahiTimeout = 3 * time.Second
)

func runHostnameCommand(ctx context.Context, stdin io.Reader, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = stdin
	return cmd.CombinedOutput()
}

// validateHostname accepts one RFC 1123 label, lowercase only: letters,
// digits and hyphens, 1 to MaxHostnameLength long, no hyphen at either end. The root
// helper applies the same rules again, since it is the one sudo trusts. Two
// names that fit the label are refused as well: a bare number, which resolvers
// read as an IP address, and localhost.
func validateHostname(name string) error {
	if name == "" || len(name) > MaxHostnameLength || name == "localhost" {
		return ErrInvalidHostname
	}
	if name[0] == '-' || name[len(name)-1] == '-' {
		return ErrInvalidHostname
	}
	hasLetter := false
	for i := 0; i < len(name); i++ {
		c := name[i]
		switch {
		case c >= 'a' && c <= 'z':
			hasLetter = true
		case c >= '0' && c <= '9', c == '-':
		default:
			return ErrInvalidHostname
		}
	}
	if !hasLetter {
		return ErrInvalidHostname
	}
	return nil
}

// advertisedHostname asks Avahi over D-Bus which name it answers to, or
// returns "" when it does not say: Avahi is not installed or not running.
// Any account may make this call, and --auto-start=no keeps it from starting
// a stopped daemon. busctl ships with systemd, so it needs no avahi-utils.
func advertisedHostname(ctx context.Context, system HostnameSystem) string {
	ctx, cancel := context.WithTimeout(ctx, avahiTimeout)
	defer cancel()
	out, err := system.Run(ctx, nil, "busctl", "--system", "--auto-start=no", "--json=short",
		"call", "org.freedesktop.Avahi", "/", "org.freedesktop.Avahi.Server", "GetHostName")
	if err != nil {
		return ""
	}
	var reply struct {
		Data []string `json:"data"`
	}
	if err := json.Unmarshal(bytes.TrimSpace(out), &reply); err != nil || len(reply.Data) != 1 {
		return ""
	}
	return reply.Data[0]
}
