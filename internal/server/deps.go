// cspell:ignore identityutil

package server

import (
	"context"
	"crypto/tls"
	"fmt"
	"log"
	"sync"
	"sync/atomic"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/cast"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/internal/voice"
	"github.com/autobutler-org/quark/internal/webdav"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/doctorutil"
	"github.com/autobutler-org/quark/pkg/util/downloadutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/identityutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"

	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// Chat write limits, per account and per route (#2485): posting a message,
// creating a key version, and uploading key grants each get their own bucket.
const (
	ChatWriteRate  = 10
	ChatWriteBurst = 100
)

// ChatPresenceGrace is how long an account stays online in chat after its
// last events socket closes (#4636), so a phone changing networks does not
// flicker offline and back.
const ChatPresenceGrace = 30 * time.Second

// Deps is the concrete bundle of services wired into the HTTP server and its
// narrow per-router constructors.
type Deps struct {
	AccessCache     *accessutil.Cache
	AuthRateLimiter *ratelimitutil.Limiter
	Background      sync.WaitGroup
	// Cast runs the slideshows shown on TVs (#4191).
	Cast *cast.Manager
	// Certificate returns the certificate the server serves, set by
	// StartServer; nil for plain HTTP. A connect code carries its fingerprint
	// (#2345).
	Certificate     func(*tls.ClientHelloInfo) (*tls.Certificate, error)
	ChatRateLimiter *ratelimitutil.Limiter
	ChatPresence    *chat.PresenceTracker
	// ChatRooms knows who is in each chat voice room (#5934).
	ChatRooms *chat.RoomTracker
	// Voice passes the sound of the chat voice rooms along (#5935). It starts
	// nothing until someone joins one.
	Voice *voice.Server
	// OpenApps knows which push devices have the app open (#5901).
	OpenApps               *push.OpenApps
	Database               *db.DatabaseSqlc
	Doctor                 *doctorutil.Cache
	DownloadTokens         *downloadutil.TokenStore
	EventBus               *eventbus.Bus
	FeedSync               *feeds.SyncEngine
	FileIndex              *indexutil.FileIndex
	FileVersions           *versions.Store
	GDrive                 *gdrive.Service
	GuestUploadRateLimiter *ratelimitutil.Limiter
	HostnameSystem         system.HostnameSystem
	// Identity is the Quark's server identity key (#3217), nil when it could
	// not be loaded; the identity routes then answer 503.
	Identity    *identityutil.Identity
	IOSemaphore *iosemutil.Semaphore
	JobQueue    *jobutil.Queue
	// Lensfun matches photo EXIF against external lensfun XML profiles (#4510).
	Lensfun            *photos.LensfunSource
	LoginGuard         *ratelimitutil.LoginGuard
	OpdsLoginGuard     *ratelimitutil.LoginGuard
	KosyncLoginGuard   *ratelimitutil.LoginGuard
	SubsonicLoginGuard *ratelimitutil.LoginGuard
	// MapPacks is where the offline map tile pack is downloaded from and
	// installed to (#4278).
	MapPacks *photos.MapPackSource
	// BookDictionaries is where per-language .qdict book dictionary packs are
	// downloaded from and installed to (#4879).
	BookDictionaries *books.BookLookupPackSource
	// MultiInstance disables single-host features (remote access, USB storage
	// hardware management, SSH, hostname, host restart, Avahi queries) when
	// multiple instances share one PostgreSQL database and files root (#2969).
	MultiInstance bool
	// SharedHost hides the settings of the machine Quark runs on (USB storage,
	// SSH, the hostname, Bluetooth) when Quark is one service among others
	// there, as under the NixOS services.quark module (#5458). Unlike
	// MultiInstance it leaves casting, remote access and TLS alone.
	SharedHost            bool
	OTASystem             system.OTASystem
	AutoUpdater           *system.AutoUpdater
	BluetoothBus          system.BluetoothBus
	BluetoothRateLimiter  *ratelimitutil.Limiter
	PairDeviceRateLimiter *ratelimitutil.Limiter
	PhotoEdits            *photos.EditStore
	PhotoIndex            *photos.IndexControl
	PhotoPresets          *photos.PresetStore
	PhotoUnlocks          *visibilityutil.UnlockStore
	// PushRelayURL is the stateless zero-knowledge APNs wake relay URL
	// (#5523). Empty disables outbound wakes.
	PushRelayURL string
	// Ready gates GET /api/v1/health/ready (#2970): false during startup and
	// once graceful shutdown begins. Nil skips the lifecycle gate in unit tests.
	Ready  *atomic.Bool
	Remote *settings.Manager
	// Shutdown is closed when StartServer begins graceful shutdown so open
	// /api/v1/events WebSockets close with StatusServiceRestart (1012).
	Shutdown          chan struct{}
	Settings          *settingsutil.Store
	SSHSystem         system.SSHSystem
	StorageService    *storageutil.StorageService
	UploadSessions    *files.SessionStore
	VFSRegistry       vfs.Registry
	VideoEdits        *videos.EditStore
	WebDAVAdvertiser  *system.WebDAVAdvertiser
	WebDAVCredentials webdav.CredentialVerifier
	WebDAVLocks       *webdav.LockManager
	ZipSlots          *downloadutil.ZipSlots
}

// NewDeps creates a Deps struct with in-memory stores, rate limiters, and host
// system handles initialized and ready to use without a database or disk.
func NewDeps() *Deps {
	d := &Deps{
		Cast:                   cast.NewManager(),
		UploadSessions:         files.NewSessionStore(files.NewSessionStoreParams{}),
		DownloadTokens:         downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{}),
		PhotoUnlocks:           visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{}),
		ZipSlots:               downloadutil.NewZipSlots(downloadutil.ZipSlotsParams{}),
		FileVersions:           versions.NewStore(versions.NewStoreParams{}),
		GDrive:                 gdrive.NewService(gdrive.Config{}),
		PhotoEdits:             photos.NewEditStore(),
		PhotoPresets:           photos.NewPresetStore(),
		VideoEdits:             videos.NewEditStore(),
		WebDAVLocks:            webdav.NewLockManager(),
		AuthRateLimiter:        ratelimitutil.New(),
		LoginGuard:             ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{}),
		OpdsLoginGuard:         ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{KeyNamespace: "opds"}),
		KosyncLoginGuard:       ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{KeyNamespace: "kosync"}),
		SubsonicLoginGuard:     ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{KeyNamespace: "subsonic"}),
		AccessCache:            accessutil.NewCache(accessutil.CacheParams{}),
		ChatRateLimiter:        ratelimitutil.NewWithRate(ChatWriteRate, ChatWriteBurst),
		GuestUploadRateLimiter: ratelimitutil.NewWithRate(albums.GuestUploadRate, albums.GuestUploadBurst),
		PairDeviceRateLimiter:  ratelimitutil.NewWithRate(settings.PairDeviceRate, settings.PairDeviceBurst),
		SSHSystem:              system.DefaultSSHSystem(),
		BluetoothBus:           system.DefaultBluetoothBus(),
		BluetoothRateLimiter:   ratelimitutil.NewWithRate(system.BluetoothRate, system.BluetoothBurst),
		HostnameSystem:         system.DefaultHostnameSystem(),
		OTASystem:              system.DefaultOTASystem(),
		PhotoIndex:             photos.NewIndexControl(),
		Lensfun:                photos.NewLensfunSource(""),
		MapPacks:               photos.NewMapPackSource(),
		BookDictionaries:       books.NewBookLookupPackSource(),
		Remote:                 settings.NewManager(nil),
	}
	d.WebDAVAdvertiser = system.NewWebDAVAdvertiser(system.WebDAVAdvertiserParams{
		Bus:     system.DefaultAvahiWebDAVBus(),
		TLSPort: servingTLSPort,
		Hostname: func() (string, error) {
			if d.HostnameSystem.Hostname == nil {
				return "", nil
			}
			return d.HostnameSystem.Hostname()
		},
	})
	d.Doctor = doctorutil.NewCache(doctorutil.NewCacheParams{
		RunParams: func() doctorutil.RunParams {
			return doctorutil.RunParams{
				Lensfun:  d.Lensfun,
				Settings: d.Settings,
				Remote:   d.Remote,
			}
		},
	})
	return d
}

// DepsOptions configures production dependency initialization.
type DepsOptions struct {
	// MultiInstance disables single-host hardware probing and host controls.
	MultiInstance bool
	// PushRelayURL overrides the default push wake relay URL ("off" disables).
	PushRelayURL string
	// SharedHost disables the host controls and USB drives alone (#5458).
	SharedHost bool
}

// DefaultDeps builds the production server dependency bundle connected to the
// database, storage service, VFS registry, settings store, and remote manager.
func DefaultDeps() (*Deps, error) {
	return DefaultDepsWithOptions(DepsOptions{})
}

// DefaultDepsWithOptions builds the production server dependency bundle with
// optional mode configuration.
func DefaultDepsWithOptions(opts DepsOptions) (*Deps, error) {
	deps := NewDeps()
	deps.PushRelayURL = push.ResolveRelayURL(opts.PushRelayURL)
	if opts.MultiInstance {
		deps.WithMultiInstance()
	}
	if opts.SharedHost {
		deps.WithSharedHost()
	}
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
	deps.Remote = settings.NewManager(settingsStore)
	// A key that cannot be loaded does not stop the server: the identity
	// routes answer 503 and the log says why.
	if deps.Identity, err = identityutil.LoadOrCreate(storageutil.GetDataDir()); err != nil {
		log.Printf("[identity] %v", err)
	}

	detector := storageutil.NewDetector()
	if !deps.managesDrives() {
		detector = storageutil.NewSingleRootDetector()
	}
	svc := storageutil.NewStorageService(detector)
	deps.StorageService = svc
	registry := vfs.NewRegistry()
	_ = registry.Register(vfs.Namespace{
		ID:          vfs.FilesNamespace(""),
		Description: "Primary vault file store (files)",
	}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace("")))
	if deps.managesDrives() {
		syncDevices := func() {
			_, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc})
			if err != nil {
				log.Printf("[vfs] failed to sync device namespaces: %v", err)
			}
		}
		svc.OnDevicesChanged(syncDevices)
		syncDevices()
	}
	deps.VFSRegistry = registry
	deps.UploadSessions = files.NewSessionStore(files.NewSessionStoreParams{
		Database: database,
		Registry: registry,
	})
	deps.DownloadTokens = downloadutil.NewTokenStore(downloadutil.NewTokenStoreParams{
		Database: database,
	})
	deps.LoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database: database,
	})
	deps.OpdsLoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "opds",
	})
	deps.KosyncLoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "kosync",
	})
	deps.SubsonicLoginGuard = ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{
		Database:     database,
		KeyNamespace: "subsonic",
	})
	deps.FileVersions = versions.NewStore(versions.NewStoreParams{
		Database: database,
	})
	deps.EventBus = eventbus.New()
	deps.OpenApps = push.NewOpenApps()
	deps.FeedSync = feeds.NewSyncEngine(feeds.DefaultSyncConfig(database, deps.EventBus))
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{
		Database: database,
		EventBus: deps.EventBus,
		Owner:    storageutil.InstanceOwner(),
	})
	deps.IOSemaphore = iosemutil.New()
	deps.AutoUpdater = deps.ensureAutoUpdater()
	deps.Voice = voice.NewServer(serverutil.VoicePort(), serverutil.VoiceAddress())
	deps.ChatRooms = chat.NewRoomTracker(chat.NewRoomTrackerParams{
		Database: deps.Database, EventBus: deps.EventBus, Audio: deps.Voice,
	})
	deps.Voice.Follow(deps.ChatRooms)
	return deps.WithChatPresence(ChatPresenceGrace), nil
}

// ensureAutoUpdater returns d.AutoUpdater or constructs one wired to d's
// settings, job queue, event bus, upload store, and OTASystem (#3113).
func (d *Deps) ensureAutoUpdater() *system.AutoUpdater {
	if d.AutoUpdater != nil {
		return d.AutoUpdater
	}
	var activeUploads func() int
	if d.UploadSessions != nil {
		activeUploads = d.UploadSessions.ActiveCount
	}
	var hasActiveJobs func(context.Context) (bool, error)
	if d.JobQueue != nil {
		q := d.JobQueue
		hasActiveJobs = func(ctx context.Context) (bool, error) {
			return q.HasActiveOtherJobs(ctx, system.AutoUpdateKind)
		}
	}
	d.AutoUpdater = system.NewAutoUpdater(system.AutoUpdaterParams{
		Settings:      d.Settings,
		JobQueue:      d.JobQueue,
		EventBus:      d.EventBus,
		OTASystem:     d.OTASystem,
		ActiveUploads: activeUploads,
		HasActiveJobs: hasActiveJobs,
	})
	return d.AutoUpdater
}

// WithMultiInstance configures d for multi-instance mode: host-level SSH,
// hostname, Bluetooth, and Avahi operations are disabled so no replica mutates
// host state or regenerates self-signed TLS certificates (#2969). It returns d.
func (d *Deps) WithMultiInstance() *Deps {
	d.MultiInstance = true
	d.WebDAVAdvertiser = system.NoopWebDAVAdvertiser()
	return d.withoutHostControls(system.ReasonMultiInstance)
}

func servingTLSPort() int {
	if !serverutil.ServingTLS() {
		return 0
	}
	return serverutil.ServingPort()
}

// WithSharedHost configures d for a machine Quark does not manage (#5458):
// SSH, the hostname and Bluetooth report shared_host and are never touched,
// and no USB drive is probed, mounted or watched. It returns d.
func (d *Deps) WithSharedHost() *Deps {
	d.SharedHost = true
	// MultiInstance turns the same controls off, and its reason is the one a
	// client already explains.
	if d.MultiInstance {
		return d
	}
	return d.withoutHostControls(system.ReasonSharedHost)
}

func (d *Deps) withoutHostControls(reason system.Reason) *Deps {
	d.SSHSystem = system.UnavailableSSHSystem(reason)
	d.HostnameSystem = system.UnavailableHostnameSystem(reason)
	d.BluetoothBus = system.UnavailableBluetoothBus(reason)
	return d
}

// managesDrives reports whether d probes, mounts and watches the USB drives of
// the machine it runs on.
func (d *Deps) managesDrives() bool {
	return !d.MultiInstance && !d.SharedHost
}

// WithChatPresence gives d a chat presence tracker (#4636) over its database
// and event bus, which have to be set first, keeping an account online for
// grace after its last events socket closes. It returns d.
func (d *Deps) WithChatPresence(grace time.Duration) *Deps {
	d.ChatPresence = chat.NewPresenceTracker(chat.NewPresenceTrackerParams{
		Database: d.Database,
		EventBus: d.EventBus,
		Grace:    grace,
	})
	return d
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
