// Package deputil carries the server's dependency graph: the Dependencies
// interface every layer is handed, and the constructors that build it either
// empty (for tests) or wired to the real database, storage, and VFS.
package deputil

import (
	"fmt"
	"log"
	"sync"

	"github.com/autobutler-org/quark/internal/db"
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
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/util/workerutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Chat write limits, per account and per route (#2485): posting a message,
// creating a key version, and uploading key grants each get their own
// bucket. They are far above what the app sends: a burst of 100 covers 100
// messages pasted at once, or grant refills for 25,600 members (256 grants per
// upload) after a rotation, and then 10 a second sustained.
const (
	// ChatWriteRate is the sustained requests per second.
	ChatWriteRate = 10
	// ChatWriteBurst is how many requests may arrive at once.
	ChatWriteBurst = 100
)

type Dependencies interface {
	// AccessCache shares each account's access between its event streams
	// (#2764).
	AccessCache() *accessutil.Cache
	AuthRateLimiter() *ratelimitutil.Limiter
	// Background owns work a request starts and leaves running after its
	// response, such as the connected-device record. Wait on it before
	// closing the database (#2772).
	Background() *sync.WaitGroup
	// ByTypeCache keeps the /files/by-type walk between requests until the
	// file tree changes (#1780). Nil caches nothing.
	ByTypeCache() *fileutil.ByTypeCache
	// ChatRateLimiter limits chat writes per account; keys are the account
	// and route.
	ChatRateLimiter() *ratelimitutil.Limiter
	Database() *db.DatabaseSqlc
	DownloadTokens() *downloadutil.TokenStore
	// PhotoUnlocks holds the sessions whose private photo collection is
	// open (#3499).
	PhotoUnlocks() *visibilityutil.UnlockStore
	EventBus() *eventbus.Bus
	FileIndex() *indexutil.FileIndex
	// FileVersions keeps each file's version history (#1173).
	FileVersions() *fileversionutil.Store
	// PhotoEdits keeps each edited photo's original beside it (#4163).
	PhotoEdits() *photoeditutil.Store
	// PhotoPresets keeps each account's photo edit presets (#4205).
	PhotoPresets() *photopresetutil.Store
	HostnameSystem() hostnameutil.System
	IOSemaphore() *iosemutil.Semaphore
	JobQueue() *jobutil.Queue
	// LoginGuard locks out an address or account after repeated failed
	// sign-ins. It is in memory only, so no lockout travels with a drive
	// (#1861).
	LoginGuard() *ratelimitutil.LoginGuard
	// PairDeviceRateLimiter limits remote-access device keys per account;
	// keys are the username (#3785).
	PairDeviceRateLimiter() *ratelimitutil.Limiter
	// PhotoIndex is the photo library index pass's status and pause flag
	// (#3556), in memory only.
	PhotoIndex() *photoutil.IndexControl
	RepairSystem() repairutil.System
	SSHSystem() sshutil.System
	StorageService() *storageutil.StorageService
	UploadSessions() *uploadutil.SessionStore
	Worker() workerutil.Worker
	// ZipSlots caps how many folder zips are built at once (#2757). Nil
	// caps nothing.
	ZipSlots() *downloadutil.ZipSlots
	WithAccessCache(cache *accessutil.Cache) Dependencies
	WithByTypeCache(cache *fileutil.ByTypeCache) Dependencies
	WithChatRateLimiter(limiter *ratelimitutil.Limiter) Dependencies
	WithDatabase(database *db.DatabaseSqlc) Dependencies
	WithDownloadTokens(store *downloadutil.TokenStore) Dependencies
	WithPhotoUnlocks(store *visibilityutil.UnlockStore) Dependencies
	WithEventBus(b *eventbus.Bus) Dependencies
	WithFileIndex(idx *indexutil.FileIndex) Dependencies
	WithFileVersions(store *fileversionutil.Store) Dependencies
	WithPhotoEdits(store *photoeditutil.Store) Dependencies
	WithPhotoPresets(store *photopresetutil.Store) Dependencies
	WithHostnameSystem(system hostnameutil.System) Dependencies
	WithIOSemaphore(sem *iosemutil.Semaphore) Dependencies
	WithJobQueue(q *jobutil.Queue) Dependencies
	WithLoginGuard(guard *ratelimitutil.LoginGuard) Dependencies
	WithPairDeviceRateLimiter(limiter *ratelimitutil.Limiter) Dependencies
	WithPhotoIndex(control *photoutil.IndexControl) Dependencies
	WithRepairSystem(system repairutil.System) Dependencies
	WithSSHSystem(system sshutil.System) Dependencies
	MetadataStore() vfs.MetadataStore
	VFSRegistry() vfs.Registry
	WithMetadataStore(s vfs.MetadataStore) Dependencies
	WithStorageService(s *storageutil.StorageService) Dependencies
	WithUploadSessions(store *uploadutil.SessionStore) Dependencies
	WithVFSRegistry(r vfs.Registry) Dependencies
	WithWorker(worker workerutil.Worker) Dependencies
	WithZipSlots(slots *downloadutil.ZipSlots) Dependencies
}

func NewDependencies() Dependencies {
	// The upload session store is built here rather than in
	// DefaultDependencies so every dependency graph — every test engine
	// included — has a non-nil store. It allocates a map and nothing else:
	// no goroutine, no directory. StartSweeper, called once from server
	// startup, is what gives it a heartbeat (#1629).
	//
	// The rate limiters are built here for the same reason: they used to be
	// package-level globals in the middleware packages, so every graph — tests
	// included — needs a non-nil one, and the server's single graph keeps them
	// alive process-wide (#1674).
	return &dependencies{
		uploadSessions: uploadutil.NewSessionStore(uploadutil.NewSessionStoreParams{}),
		// downloadTokens is built here for the same reason: a map and nothing
		// else, swept lazily on each issue (#2226).
		downloadTokens: downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{}),
		// photoUnlocks is a map and nothing else: a restart locks every
		// private collection, which errs the safe way (#3499).
		photoUnlocks: visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{}),
		// zipSlots is a channel and nothing else, sized from the cores; see
		// downloadutil.DefaultZipSlots (#2757).
		zipSlots: downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{}),
		// fileVersions is a set of mutexes and nothing else until server
		// startup calls its Watch (#1173).
		fileVersions: fileversionutil.NewStore(fileversionutil.NewStoreParams{}),
		photoEdits:   photoeditutil.NewStore(),
		photoPresets: photopresetutil.NewStore(),
		// authRateLimiter protects auth endpoints (login, setup, recover) from
		// brute-force attacks. Shared across all requests — 5 req/s per IP, burst 10.
		authRateLimiter: ratelimitutil.New(),
		// loginGuard locks out repeated failed sign-ins; see
		// ratelimitutil.DefaultPairThreshold for the policy.
		loginGuard: ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{}),
		// accessCache holds at most accessutil.CacheCapacity accounts' access,
		// each loaded once per change for all of its event streams (#2764).
		accessCache: accessutil.NewCache(accessutil.CacheParams{}),
		// chatRateLimiter caps chat writes per account, well above the app's
		// own traffic; see ChatWriteRate.
		chatRateLimiter: ratelimitutil.NewWithRate(ChatWriteRate, ChatWriteBurst),
		// pairRateLimiter keeps one account from spending the household's
		// device-key budget; see remoteutil.PairDeviceBurst.
		pairRateLimiter: ratelimitutil.NewWithRate(remoteutil.PairDeviceRate, remoteutil.PairDeviceBurst),
		// sshSystem is the real host. It runs nothing until an admin asks, and
		// reports itself unavailable anywhere but the installed service (#2131).
		sshSystem: sshutil.DefaultSystem(),
		// repairSystem is the real host too: it reports itself unavailable
		// anywhere but the installed service with a current unit (#2121).
		repairSystem: repairutil.DefaultSystem(),
		// hostnameSystem is the real host as well, and likewise renames
		// nothing anywhere but the installed service (#2344).
		hostnameSystem: hostnameutil.DefaultSystem(),
		// photoIndex is a mutex and counters, reported into by the photo
		// hash backfill (#3556).
		photoIndex: photoutil.NewIndexControl(),
	}
}

func DefaultDependencies() (Dependencies, error) {
	deps := NewDependencies()                                // coverage: ignore - requires database connection
	if database, err := db.ConnectToDatabase(); err == nil { // coverage: ignore - requires database connection success
		deps.WithDatabase(database)
		// A settings.json that cannot be imported does not stop the server:
		// settingsutil stays unbound and its getters answer off.
		if err := settingsutil.Bind(database); err != nil {
			log.Printf("[settings] %v", err)
		}
	} else { // coverage: ignore - requires database connection failure
		return nil, fmt.Errorf("failed to connect to database: %w", err)
	}
	svc := storageutil.NewStorageService(storageutil.NewDetector()) // coverage: ignore
	deps.WithStorageService(svc)                                    // coverage: ignore
	registry := vfs.NewRegistry()                                   // coverage: ignore
	_ = registry.Register(vfs.Namespace{                            // coverage: ignore
		ID:          vfs.FilesNamespace(""),             // coverage: ignore
		Description: "Primary vault file store (files)", // coverage: ignore
	}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))) // coverage: ignore
	// One namespace per other managed device, now and whenever the device set
	// changes (#2639).
	syncDevices := func() { // coverage: ignore
		_, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}) // coverage: ignore
		if err != nil {                                                                                      // coverage: ignore
			log.Printf("[vfs] failed to sync device namespaces: %v", err) // coverage: ignore
		} // coverage: ignore
	} // coverage: ignore
	svc.OnDevicesChanged(syncDevices)                                      // coverage: ignore
	syncDevices()                                                          // coverage: ignore
	deps.WithVFSRegistry(registry)                                         // coverage: ignore
	deps.WithMetadataStore(vfs.NewSQLiteMetadataStore(deps.Database().Db)) // coverage: ignore
	deps.WithEventBus(eventbus.New())                                      // coverage: ignore
	deps.WithJobQueue(jobutil.NewQueue(jobutil.NewQueueParams{             // coverage: ignore
		Database: deps.Database(), // coverage: ignore
		EventBus: deps.EventBus(), // coverage: ignore
	})) // coverage: ignore
	deps.WithIOSemaphore(iosemutil.New()) // coverage: ignore
	return deps, nil                      // coverage: ignore - requires database connection
}
