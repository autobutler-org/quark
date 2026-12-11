package server

import (
	"fmt"
	"log"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/hostnameutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/repairutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Chat write limits, per account and per route (#2485): posting a message,
// creating a key version, and uploading key grants each get their own bucket.
const (
	ChatWriteRate  = 10
	ChatWriteBurst = 100
)

// Deps is the concrete bundle of services wired into the HTTP server and its
// narrow per-router constructors.
type Deps struct {
	AccessCache           *accessutil.Cache
	AuthRateLimiter       *ratelimitutil.Limiter
	Background            sync.WaitGroup
	ByTypeCache           *fileutil.ByTypeCache
	ChatRateLimiter       *ratelimitutil.Limiter
	Database              *db.DatabaseSqlc
	DownloadTokens        *downloadutil.TokenStore
	EventBus              *eventbus.Bus
	FileIndex             *indexutil.FileIndex
	FileVersions          *fileversionutil.Store
	HostnameSystem        hostnameutil.System
	IOSemaphore           *iosemutil.Semaphore
	JobQueue              *jobutil.Queue
	LoginGuard            *ratelimitutil.LoginGuard
	MetadataStore         vfs.MetadataStore
	PairDeviceRateLimiter *ratelimitutil.Limiter
	PhotoEdits            *photoeditutil.Store
	PhotoIndex            *photoutil.IndexControl
	PhotoPresets          *photopresetutil.Store
	PhotoUnlocks          *visibilityutil.UnlockStore
	Remote                *remoteutil.Manager
	RepairSystem          repairutil.System
	Settings              *settingsutil.Store
	SSHSystem             sshutil.System
	StorageService        *storageutil.StorageService
	UploadSessions        *uploadutil.SessionStore
	VFSRegistry           vfs.Registry
	ZipSlots              *downloadutil.ZipSlots
}

// NewDeps creates a Deps struct with in-memory stores, rate limiters, and host
// system handles initialized and ready to use without a database or disk.
func NewDeps() *Deps {
	return &Deps{
		UploadSessions:        uploadutil.NewSessionStore(uploadutil.NewSessionStoreParams{}),
		DownloadTokens:        downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{}),
		PhotoUnlocks:          visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{}),
		ZipSlots:              downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{}),
		FileVersions:          fileversionutil.NewStore(fileversionutil.NewStoreParams{}),
		PhotoEdits:            photoeditutil.NewStore(),
		PhotoPresets:          photopresetutil.NewStore(),
		AuthRateLimiter:       ratelimitutil.New(),
		LoginGuard:            ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{}),
		AccessCache:           accessutil.NewCache(accessutil.CacheParams{}),
		ChatRateLimiter:       ratelimitutil.NewWithRate(ChatWriteRate, ChatWriteBurst),
		PairDeviceRateLimiter: ratelimitutil.NewWithRate(remoteutil.PairDeviceRate, remoteutil.PairDeviceBurst),
		SSHSystem:             sshutil.DefaultSystem(),
		RepairSystem:          repairutil.DefaultSystem(),
		HostnameSystem:        hostnameutil.DefaultSystem(),
		PhotoIndex:            photoutil.NewIndexControl(),
		Remote:                remoteutil.NewManager(nil),
	}
}

// DefaultDeps builds the production server dependency bundle connected to the
// database, storage service, VFS registry, settings store, and remote manager.
func DefaultDeps() (*Deps, error) {
	deps := NewDeps()
	database, err := db.ConnectToDatabase()
	if err != nil {
		return nil, fmt.Errorf("failed to connect to database: %w", err)
	}
	deps.Database = database
	// A settings.json that cannot be imported does not stop the server:
	// Settings stays unbound and its getters answer off.
	settingsStore, err := settingsutil.Open(database, "")
	if err != nil {
		log.Printf("[settings] %v", err)
	}
	deps.Settings = settingsStore
	deps.Remote = remoteutil.NewManager(settingsStore)

	svc := storageutil.NewStorageService(storageutil.NewDetector())
	deps.StorageService = svc
	registry := vfs.NewRegistry()
	_ = registry.Register(vfs.Namespace{
		ID:          vfs.FilesNamespace(""),
		Description: "Primary vault file store (files)",
	}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace("")))
	syncDevices := func() {
		_, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc})
		if err != nil {
			log.Printf("[vfs] failed to sync device namespaces: %v", err)
		}
	}
	svc.OnDevicesChanged(syncDevices)
	syncDevices()
	deps.VFSRegistry = registry
	deps.MetadataStore = vfs.NewSQLiteMetadataStore(database.Db)
	deps.EventBus = eventbus.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{
		Database: database,
		EventBus: deps.EventBus,
	})
	deps.IOSemaphore = iosemutil.New()
	return deps, nil
}

// MiddlewareConfig builds the narrow middleware.Config from deps and policies.
func (d *Deps) MiddlewareConfig(policies *serverutil.RoutePolicies) middleware.Config {
	return middleware.Config{
		Database:        d.Database,
		AuthRateLimiter: d.AuthRateLimiter,
		LoginGuard:      d.LoginGuard,
		DownloadTokens:  d.DownloadTokens,
		Background:      &d.Background,
		Policies:        policies,
	}
}
