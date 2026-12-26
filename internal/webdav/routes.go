package webdav

// cspell:ignore webdavs

import (
	"context"
	"net/http"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// Prefix is the URL prefix where WebDAV is mounted, outside /api/v1.
const Prefix = "/dav"

// FilesMountPath is the internal drive's WebDAV mount path under Prefix.
const FilesMountPath = Prefix + "/files/"

// Advertiser publishes or withdraws local _webdavs._tcp mDNS discovery while
// the WebDAV network drive is enabled (#5501).
type Advertiser interface {
	SetEnabled(ctx context.Context, enabled bool) error
}

// Deps holds the narrow dependencies wired into the WebDAV server.
type Deps struct {
	Advertiser   Advertiser
	Background   *sync.WaitGroup
	Credentials  CredentialVerifier
	Database     *db.DatabaseSqlc
	EventBus     *eventbus.Bus
	FileVersions *versions.Store
	// LANAddresses lists home-network hosts for the setup info. Nil reads
	// tlsutil.LANAddresses.
	LANAddresses func() []string
	Locks        *LockManager
	LoginGuard   *ratelimitutil.LoginGuard
	// RemoteURL returns the Quark's private remote-access base URL when
	// connected, or "" when remote access is off.
	RemoteURL   func() string
	Settings    *settingsutil.Store
	Storage     *storageutil.StorageService
	VFSRegistry vfs.Registry
}

var davMethods = []string{
	http.MethodOptions,
	http.MethodGet,
	http.MethodHead,
	http.MethodPost,
	http.MethodPut,
	http.MethodDelete,
	"MKCOL",
	"MOVE",
	"COPY",
	"PROPFIND",
	"PROPPATCH",
	"LOCK",
	"UNLOCK",
}

// Register mounts the WebDAV endpoints at /dav and /dav/* directly on engine,
// outside /api/v1, with a dedicated authentication and transport middleware
// chain so requireAuth needs zero carve-outs.
func Register(engine *gin.Engine, deps Deps) {
	h := &handler{
		deps:          deps,
		fallbackLocks: NewLockManager(),
	}
	mw := h.middleware()
	for _, method := range davMethods {
		engine.Handle(method, Prefix, mw, h.dispatch)
		engine.Handle(method, Prefix+"/*rest", mw, h.dispatch)
	}
	if deps.Advertiser != nil {
		enabled := deps.Settings != nil && deps.Settings.GetNetworkDriveEnabled()
		_ = deps.Advertiser.SetEnabled(context.Background(), enabled)
	}
}

type handler struct {
	deps          Deps
	fallbackLocks *LockManager
}
