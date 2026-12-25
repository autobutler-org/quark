package webdav

import (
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

// Prefix is the URL prefix where WebDAV is mounted, outside /api/v0.
const Prefix = "/dav"

// Deps holds the narrow dependencies wired into the WebDAV server.
type Deps struct {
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
// outside /api/v0, with a dedicated authentication and transport middleware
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
}

type handler struct {
	deps          Deps
	fallbackLocks *LockManager
}
