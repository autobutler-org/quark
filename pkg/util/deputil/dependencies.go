package deputil

import (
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
	"github.com/autobutler-org/quark/pkg/util/repairutil"
	"github.com/autobutler-org/quark/pkg/util/sshutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/util/workerutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

type dependencies struct {
	accessCache     *accessutil.Cache
	authRateLimiter *ratelimitutil.Limiter
	background      sync.WaitGroup
	byTypeCache     *fileutil.ByTypeCache
	chatRateLimiter *ratelimitutil.Limiter
	loginGuard      *ratelimitutil.LoginGuard
	pairRateLimiter *ratelimitutil.Limiter

	database       *db.DatabaseSqlc
	downloadTokens *downloadutil.TokenStore
	photoUnlocks   *visibilityutil.UnlockStore
	zipSlots       *downloadutil.ZipSlots
	eventBus       *eventbus.Bus
	fileIndex      *indexutil.FileIndex
	fileVersions   *fileversionutil.Store
	photoEdits     *photoeditutil.Store
	photoPresets   *photopresetutil.Store
	sshSystem      sshutil.System
	hostnameSystem hostnameutil.System
	repairSystem   repairutil.System
	ioSemaphore    *iosemutil.Semaphore
	photoIndex     *photoutil.IndexControl
	storageService *storageutil.StorageService
	uploadSessions *uploadutil.SessionStore
	vfsRegistry    vfs.Registry
	metadataStore  vfs.MetadataStore
	jobQueue       *jobutil.Queue
	worker         workerutil.Worker
}

func (d *dependencies) JobQueue() *jobutil.Queue {
	return d.jobQueue
}

func (d *dependencies) WithJobQueue(q *jobutil.Queue) Dependencies {
	d.jobQueue = q
	return d
}

func (d *dependencies) SSHSystem() sshutil.System {
	return d.sshSystem
}

func (d *dependencies) WithSSHSystem(system sshutil.System) Dependencies {
	d.sshSystem = system
	return d
}

func (d *dependencies) HostnameSystem() hostnameutil.System {
	return d.hostnameSystem
}

func (d *dependencies) WithHostnameSystem(system hostnameutil.System) Dependencies {
	d.hostnameSystem = system
	return d
}

func (d *dependencies) RepairSystem() repairutil.System {
	return d.repairSystem
}

func (d *dependencies) WithRepairSystem(system repairutil.System) Dependencies {
	d.repairSystem = system
	return d
}

func (d *dependencies) ByTypeCache() *fileutil.ByTypeCache {
	return d.byTypeCache
}

func (d *dependencies) WithByTypeCache(cache *fileutil.ByTypeCache) Dependencies {
	d.byTypeCache = cache
	return d
}

func (d *dependencies) WithDatabase(database *db.DatabaseSqlc) Dependencies {
	d.database = database
	return d
}

func (d *dependencies) WithEventBus(b *eventbus.Bus) Dependencies {
	d.eventBus = b
	return d
}

func (d *dependencies) WithFileIndex(idx *indexutil.FileIndex) Dependencies {
	d.fileIndex = idx
	return d
}

func (d *dependencies) FileVersions() *fileversionutil.Store {
	return d.fileVersions
}

func (d *dependencies) PhotoEdits() *photoeditutil.Store {
	return d.photoEdits
}

func (d *dependencies) WithPhotoEdits(store *photoeditutil.Store) Dependencies {
	d.photoEdits = store
	return d
}

func (d *dependencies) PhotoPresets() *photopresetutil.Store {
	return d.photoPresets
}

func (d *dependencies) WithPhotoPresets(store *photopresetutil.Store) Dependencies {
	d.photoPresets = store
	return d
}

func (d *dependencies) WithFileVersions(store *fileversionutil.Store) Dependencies {
	d.fileVersions = store
	return d
}

func (d *dependencies) WithStorageService(s *storageutil.StorageService) Dependencies {
	d.storageService = s
	return d
}

func (d *dependencies) WithWorker(worker workerutil.Worker) Dependencies {
	d.worker = worker
	return d
}

func (d *dependencies) AuthRateLimiter() *ratelimitutil.Limiter {
	return d.authRateLimiter
}

func (d *dependencies) Background() *sync.WaitGroup {
	return &d.background
}

func (d *dependencies) ChatRateLimiter() *ratelimitutil.Limiter {
	return d.chatRateLimiter
}

func (d *dependencies) WithChatRateLimiter(limiter *ratelimitutil.Limiter) Dependencies {
	d.chatRateLimiter = limiter
	return d
}

func (d *dependencies) PairDeviceRateLimiter() *ratelimitutil.Limiter {
	return d.pairRateLimiter
}

func (d *dependencies) WithPairDeviceRateLimiter(limiter *ratelimitutil.Limiter) Dependencies {
	d.pairRateLimiter = limiter
	return d
}

func (d *dependencies) LoginGuard() *ratelimitutil.LoginGuard {
	return d.loginGuard
}

func (d *dependencies) WithLoginGuard(guard *ratelimitutil.LoginGuard) Dependencies {
	d.loginGuard = guard
	return d
}

func (d *dependencies) AccessCache() *accessutil.Cache {
	return d.accessCache
}

func (d *dependencies) WithAccessCache(cache *accessutil.Cache) Dependencies {
	d.accessCache = cache
	return d
}

func (d *dependencies) Database() *db.DatabaseSqlc {
	return d.database
}

func (d *dependencies) EventBus() *eventbus.Bus {
	return d.eventBus
}

func (d *dependencies) FileIndex() *indexutil.FileIndex {
	return d.fileIndex
}

func (d *dependencies) IOSemaphore() *iosemutil.Semaphore {
	return d.ioSemaphore
}

func (d *dependencies) WithIOSemaphore(sem *iosemutil.Semaphore) Dependencies {
	d.ioSemaphore = sem
	return d
}

func (d *dependencies) PhotoIndex() *photoutil.IndexControl {
	return d.photoIndex
}

func (d *dependencies) WithPhotoIndex(control *photoutil.IndexControl) Dependencies {
	d.photoIndex = control
	return d
}

func (d *dependencies) StorageService() *storageutil.StorageService {
	return d.storageService
}

func (d *dependencies) DownloadTokens() *downloadutil.TokenStore {
	return d.downloadTokens
}

func (d *dependencies) PhotoUnlocks() *visibilityutil.UnlockStore {
	return d.photoUnlocks
}

func (d *dependencies) WithPhotoUnlocks(store *visibilityutil.UnlockStore) Dependencies {
	d.photoUnlocks = store
	return d
}

func (d *dependencies) WithDownloadTokens(store *downloadutil.TokenStore) Dependencies {
	d.downloadTokens = store
	return d
}

func (d *dependencies) ZipSlots() *downloadutil.ZipSlots {
	return d.zipSlots
}

func (d *dependencies) WithZipSlots(slots *downloadutil.ZipSlots) Dependencies {
	d.zipSlots = slots
	return d
}

func (d *dependencies) UploadSessions() *uploadutil.SessionStore {
	return d.uploadSessions
}

func (d *dependencies) WithUploadSessions(store *uploadutil.SessionStore) Dependencies {
	d.uploadSessions = store
	return d
}

func (d *dependencies) MetadataStore() vfs.MetadataStore {
	return d.metadataStore
}

func (d *dependencies) WithMetadataStore(s vfs.MetadataStore) Dependencies {
	d.metadataStore = s
	return d
}

func (d *dependencies) VFSRegistry() vfs.Registry {
	return d.vfsRegistry
}

func (d *dependencies) WithVFSRegistry(r vfs.Registry) Dependencies {
	d.vfsRegistry = r
	return d
}

func (d *dependencies) Worker() workerutil.Worker {
	return d.worker
}
