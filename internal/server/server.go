// Package server assembles the HTTP server: the gin engine and its middleware, every /api/v0 router (mounted in
// routes.go), Swagger, and the embedded web build served as a single-page app.
package server

// cspell:ignore photoexportutil

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"maps"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	// Registers the generated spec that ginSwagger serves at /swagger/doc.json.
	_ "github.com/autobutler-org/quark/docs/swagger"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/albumexportutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/autoaddutil"
	"github.com/autobutler-org/quark/pkg/util/chatutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/fileutil"
	"github.com/autobutler-org/quark/pkg/util/fileversionutil"
	"github.com/autobutler-org/quark/pkg/util/grouputil"
	"github.com/autobutler-org/quark/pkg/util/healthutil"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoexportutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
	"github.com/autobutler-org/quark/pkg/util/provisionutil"
	"github.com/autobutler-org/quark/pkg/util/remoteutil"
	"github.com/autobutler-org/quark/pkg/util/requestlogutil"
	"github.com/autobutler-org/quark/pkg/util/resetutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/thumbnailutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
	"github.com/autobutler-org/quark/pkg/util/workerutil"

	"github.com/gin-gonic/gin"
	swaggerfiles "github.com/swaggo/files"
	ginSwagger "github.com/swaggo/gin-swagger"
)

// setupServices starts the background services. The returned func stops the
// job worker and waits for it, so a job interrupted by shutdown cleans up and
// is back in the queue before the process exits.
func setupServices(deps deputil.Dependencies) (*backup.SyncWorker, func(), error) {
	if err := storageutil.SetupFilesDir(); err != nil {
		return nil, nil, fmt.Errorf("failed to setup files directory: %w", err)
	}
	if err := importLegacyState(deps); err != nil {
		return nil, nil, err
	}
	repairHomes(deps)
	tagAnonymousPollAnswers(deps)
	go func() {
		if err := deps.Worker().Process(); err != nil {
			log.Printf("[server] worker stopped: %v", err)
		}
	}()
	jobs := deps.JobQueue()
	jobs.Register(jobutil.RegisterParams{
		Kind: transcodeutil.Kind,
		Handler: transcodeutil.NewHandler(transcodeutil.NewHandlerParams{
			Storage:  deps.StorageService(),
			Registry: deps.VFSRegistry(),
			Database: deps.Database(),
			EventBus: deps.EventBus(),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: backup.Kind,
		Handler: backup.NewHandler(backup.NewHandlerParams{
			Database:    deps.Database(),
			Storage:     deps.StorageService(),
			Registry:    deps.VFSRegistry(),
			EventBus:    deps.EventBus(),
			IOSemaphore: deps.IOSemaphore().For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: backup.RestoreKind,
		Handler: backup.NewRestoreHandler(backup.NewRestoreHandlerParams{
			Registry:    deps.VFSRegistry(),
			EventBus:    deps.EventBus(),
			IOSemaphore: deps.IOSemaphore().For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: albumexportutil.Kind,
		Handler: albumexportutil.NewHandler(albumexportutil.NewHandlerParams{
			Database:    deps.Database(),
			Storage:     deps.StorageService(),
			Registry:    deps.VFSRegistry(),
			EventBus:    deps.EventBus(),
			IOSemaphore: deps.IOSemaphore().For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: photoexportutil.Kind,
		Handler: photoexportutil.NewHandler(photoexportutil.NewHandlerParams{
			Database:    deps.Database(),
			Storage:     deps.StorageService(),
			Registry:    deps.VFSRegistry(),
			EventBus:    deps.EventBus(),
			IOSemaphore: deps.IOSemaphore().For(iosemutil.Decode),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: photopresetutil.ApplyKind,
		Handler: photopresetutil.NewApplyHandler(photopresetutil.NewApplyHandlerParams{
			Database:    deps.Database(),
			Storage:     deps.StorageService(),
			Registry:    deps.VFSRegistry(),
			EventBus:    deps.EventBus(),
			Edits:       deps.PhotoEdits(),
			IOSemaphore: deps.IOSemaphore().For(iosemutil.Decode),
		}),
	})
	// The music indexer's rescan is a job, so it registers before the queue
	// runs; its event loop starts beside the content indexer below.
	music := newMusicIndexer(deps)
	jobs.Register(jobutil.RegisterParams{Kind: musicRescanKind, Handler: music.rescanHandler()})
	jobsCtx, cancelJobs := context.WithCancel(context.Background())
	jobsDone := make(chan struct{})
	go func() {
		defer close(jobsDone)
		jobs.Run(jobsCtx)
	}()
	stopJobs := func() {
		cancelJobs()
		<-jobsDone
	}
	go func() {
		if err := deps.Worker().LogErrors(); err != nil {
			log.Printf("[server] worker error logger stopped: %v", err)
		}
	}()
	syncWorker := backup.NewSyncWorker(backup.SyncWorkerParams{
		Bus:         deps.EventBus(),
		Registry:    deps.VFSRegistry(),
		Queries:     deps.Database().Queries,
		IOSemaphore: deps.IOSemaphore().For(iosemutil.Copy),
	})
	syncWorker.Start()

	// Bring the file index in line with the disk and start watching for
	// changes, off the path to binding the listener: until the walk is done,
	// searches answer from what the database already holds (#2956). All
	// event-dispatch logic lives in FileIndex.BuildAndWatch.
	idx := indexutil.NewFileIndex(deps.Database())
	go idx.BuildAndWatch(indexutil.BuildAndWatchParams{
		Bus: deps.EventBus(), Registry: deps.VFSRegistry(), Storage: deps.StorageService(),
	})
	deps.WithFileIndex(idx)

	// Keep the Docs and Sheets listings between requests until a file event
	// says the tree changed (#1780).
	byType := fileutil.NewByTypeCache()
	byType.Watch(deps.EventBus())
	deps.WithByTypeCache(byType)

	// Keep each file's version history beside it as it is moved, and drop it
	// once the file leaves the trash for good (#1173).
	deps.FileVersions().Watch(fileversionutil.WatchParams{
		Bus: deps.EventBus(), Registry: deps.VFSRegistry(),
	})

	// Keep each edited photo's original beside it as the photo is moved, and
	// drop it once the photo leaves the trash for good (#4163).
	deps.PhotoEdits().Watch(photoeditutil.WatchParams{
		Bus: deps.EventBus(), Registry: deps.VFSRegistry(),
	})

	// Fill the albums with an auto-add rule as photos arrive (#3568).
	go autoaddutil.Watch(autoaddutil.WatchParams{
		Bus: deps.EventBus(),
		Fill: autoaddutil.FillParams{
			Ctx: context.Background(), Database: deps.Database(), Storage: deps.StorageService(),
			Registry: deps.VFSRegistry(), Index: idx,
		},
	})

	// Start the FTS5 content indexer — indexes uploaded text files and
	// removes entries for deleted/moved files.
	go startContentIndexer(deps)

	// Keep the music library in step with the file tree, and announce its
	// changes as music_library_changed (#2982).
	go music.run(deps)

	// Tell chat key holders when a group or account change leaves a member
	// waiting for a channel key (#2417).
	go chatutil.WatchKeyNeeds(chatutil.WatchKeyNeedsParams{
		Ctx: context.Background(), Database: deps.Database(), EventBus: deps.EventBus(),
	})

	// Index files that were already on disk. The event-driven indexer above
	// only sees writes that happen while it is running, so without this pass
	// existing documents are never searchable.
	go backfillContentIndex(deps)

	// Generate each new photo's grid thumbnail before a client asks for it,
	// one at a time and yielding the decode slots to requests (#4219).
	warmer := thumbnailutil.NewWarmer(thumbnailutil.WarmerParams{
		Queries: deps.Database().Queries, Registry: deps.VFSRegistry(), IOSemaphore: deps.IOSemaphore(),
	})
	go warmer.Run(context.Background())
	warmer.Watch(context.Background(), deps.EventBus())

	// Hash the library photos duplicate detection has no hashes for, one at a
	// time under the IO semaphore, and then queue every photo's thumbnail.
	go backfillPhotoHashes(deps, warmer)

	go usbDeviceMonitor(deps)

	// The periodic tasks below each run once per interval across every
	// instance on the database, not once per instance (#2966): an instance
	// that starts inside another's interval skips its turn.

	// Purge expired sessions every 24 hours. (#1330)
	// GetSession already filters on expires_at, so stale rows are not a security
	// issue — but they accumulate forever otherwise on a busy instance.
	go func() {
		purge := func() {
			if db := deps.Database(); db != nil {
				ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
				defer cancel()
				if err := authutil.PurgeExpiredSessions(ctx, db.Queries); err != nil {
					log.Printf("[auth] expired session purge failed: %v", err)
				}
			}
		}
		workerutil.RunPeriodically(context.Background(), workerutil.RunPeriodicallyParams{
			Queries: deps.Database().Queries, Name: "session-purge", Interval: 24 * time.Hour, Run: purge,
		})
	}()

	// Delete trashed items older than storageutil.TrashRetentionDays, hourly,
	// on every device namespace in the registry
	// (#1814, #2641). The purge publishes trash_changed for each device it
	// touched.
	go func() {
		purge := func() {
			res, err := trashutil.PurgeExpired(trashutil.PurgeExpiredParams{
				Registry: deps.VFSRegistry(),
				EventBus: deps.EventBus(),
			})
			if err != nil {
				log.Printf("[trash] expired trash purge failed: %v", err)
			}
			// Rows go with what the sweep deleted for good (#1905).
			for _, removed := range res.Removed {
				if _, rowErr := accessutil.DeleteRows(accessutil.DeleteRowsParams{
					Ctx:          context.Background(),
					Database:     deps.Database(),
					EventBus:     deps.EventBus(),
					DeviceSerial: removed.DeviceSerial,
					Paths:        []string{removed.Path},
				}); rowErr != nil {
					log.Printf("[trash] could not delete access rows for %s: %v", removed.Path, rowErr)
				}
			}
			if res.Purged > 0 {
				log.Printf("[trash] purged %d expired item(s)", res.Purged)
			}
		}
		workerutil.RunPeriodically(context.Background(), workerutil.RunPeriodicallyParams{
			Queries: deps.Database().Queries, Name: "trash-purge", Interval: time.Hour, Run: purge,
		})
	}()

	// Prune connected devices and finished jobs past their caps and max ages,
	// hourly (#2756).
	go func() {
		prune := func() {
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			if res, err := deviceutil.PruneConnectedDevices(ctx, deviceutil.PruneConnectedDevicesParams{Database: deps.Database()}); err != nil {
				log.Printf("[devices] connected device prune failed: %v", err)
			} else if res.Removed > 0 {
				log.Printf("[devices] pruned %d connected device(s)", res.Removed)
			}
			if res, err := jobs.Prune(ctx, jobutil.PruneParams{}); err != nil {
				log.Printf("[jobs] finished job prune failed: %v", err)
			} else if res.Removed > 0 {
				log.Printf("[jobs] pruned %d finished job(s)", res.Removed)
			}
		}
		workerutil.RunPeriodically(context.Background(), workerutil.RunPeriodicallyParams{
			Queries: deps.Database().Queries, Name: "device-and-job-prune", Interval: time.Hour, Run: prune,
		})
	}()

	// Start the scheduled backups that are due (#3984): every 15 minutes, and
	// whenever the device set changes, so an overdue backup drive starts
	// within one USB poll of being plugged in. This listener is registered
	// after the VFS namespace sync, so the drive's namespace is there. Two
	// triggers at once queue one backup: the jobs table allows one per target.
	startDueBackups := func() {
		ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
		if _, err := backup.StartDueBackups(backup.StartDueBackupsParams{
			Ctx: ctx, Queries: deps.Database().Queries, Registry: deps.VFSRegistry(),
			Queue: jobs, Storage: deps.StorageService(),
		}); err != nil {
			log.Printf("[backup] start scheduled backups: %v", err)
		}
	}
	if svc := deps.StorageService(); svc != nil {
		svc.OnDevicesChanged(func() { go startDueBackups() })
	}
	go workerutil.RunPeriodically(context.Background(), workerutil.RunPeriodicallyParams{
		Queries: deps.Database().Queries, Name: "backup-schedule", Interval: 15 * time.Minute, Run: startDueBackups,
	})

	// Give the resumable upload sessions their heartbeat. The store itself is
	// built in deputil.NewDependencies so every dependency graph has one, but
	// only a real server should be running a goroutine over it — an abandoned
	// chunked upload leaks its staged bytes until this sweeps them (#1629).
	if sessions := deps.UploadSessions(); sessions != nil {
		sessions.StartSweeper(context.Background(), uploadutil.DefaultSweepInterval)
	}

	return syncWorker, stopJobs, nil
}

// repairHomes gives any account that has no home one, at every startup
// (#1908). An account whose approval predates homes being created has no owner
// row anywhere, which the access layer reads as "may write nowhere", so this
// is what makes such an account usable again. It then gives every group,
// everyone included, its folder the same way (#2016). Both are idempotent, so
// a Quark with nothing to repair pays one query for each.
func repairHomes(deps deputil.Dependencies) {
	database := deps.Database()
	if database == nil {
		return
	}
	files, err := authutil.InternalFiles(deps.VFSRegistry())
	if err != nil {
		log.Printf("[auth] cannot repair homes: %v", err)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	result, err := authutil.RepairHomes(ctx, authutil.RepairHomesParams{
		Database: database,
		Files:    files,
	})
	if len(result.Repaired) > 0 {
		log.Printf("[auth] gave %d account(s) their home: %v", len(result.Repaired), result.Repaired)
	}
	if err != nil {
		log.Printf("[auth] home repair stopped early: %v", err)
	}
	// Group folders, the everyone group's included, are repaired the same way
	// and at the same moment (#2016).
	groups, err := grouputil.RepairGroupFolders(ctx, grouputil.RepairGroupFoldersParams{
		Database: database,
		Files:    files,
	})
	if len(groups.Repaired) > 0 {
		log.Printf("[groups] gave %d group(s) their folder: %v", len(groups.Repaired), groups.Repaired)
	}
	if err != nil {
		log.Printf("[groups] group folder repair stopped early: %v", err)
	}
}

// importLegacyState moves the state an older Quark kept as files in the data
// directory into the database: the account request history and each
// account's own settings (#3083). Each import retires its file, so on every
// later start this finds nothing. Both are tried, so one that fails does not
// hold the other back.
func importLegacyState(deps deputil.Dependencies) error {
	ctx := context.Background()
	queries := deps.Database().Queries
	dataDir := storageutil.GetDataDir()
	_, historyErr := requestlogutil.Import(ctx, requestlogutil.ImportParams{Queries: queries, DataDir: dataDir})
	_, settingsErr := usersettingsutil.Import(ctx, usersettingsutil.ImportParams{Queries: queries, DataDir: dataDir})
	if err := errors.Join(historyErr, settingsErr); err != nil {
		return fmt.Errorf("failed to import state from the data directory: %w", err)
	}
	return nil
}

// tagAnonymousPollAnswers swaps the account id on every anonymous poll answer
// stored before migration 052 for its voter tag (#3942). The key is in the
// data directory, so no migration can. Once done, each later start finds
// nothing; one that fails is logged and tried again on the next start.
func tagAnonymousPollAnswers(deps deputil.Dependencies) {
	result, err := chatutil.TagAnonymousPollAnswers(chatutil.TagAnonymousPollAnswersParams{
		Ctx: context.Background(), Queries: deps.Database().Queries, DataDir: storageutil.GetDataDir(),
	})
	if result.Tagged+result.Dropped > 0 {
		log.Printf("[chat] gave %d anonymous poll answer(s) voter tags in place of account ids, and dropped %d superseded",
			result.Tagged, result.Dropped)
	}
	if err != nil {
		log.Printf("[chat] anonymous poll answers still name accounts: %v", err)
	}
}

// clearDataTmp empties <DataDir>/tmp and logs what it freed, so an orphan
// left by a crash shows up in the logs rather than only in disk usage.
func clearDataTmp(when string) {
	result, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{DataDir: storageutil.GetDataDir()})
	if err != nil {
		log.Printf("[tmp] %s: failed to clear the data dir's tmp: %v", when, err)
	}
	if result.Removed > 0 {
		log.Printf("[tmp] %s: removed %d item(s), %d bytes (%.1f MB), from the data dir's tmp",
			when, result.Removed, result.Bytes, storageutil.BytesToMB(uint64(result.Bytes)))
	}
}

// usbDeviceMonitor polls for newly connected USB storage devices and
// auto-mounts them via storageutil.AutoMountDevice so they are immediately
// operational without manual user intervention. When the set of mounted USB
// devices changes any other way — a drive pulled out, or on macOS a volume
// the OS mounted — it invalidates the device cache, which re-syncs the VFS
// device namespaces (#2639, #3957).
func usbDeviceMonitor(deps deputil.Dependencies) {
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()

	autoMounter := newUsbAutoMounter(storageutil.AutoMountDevice)

	// An enumeration failure is usually permanent, so log it on transition
	// rather than on every 5s tick — otherwise one bad host produces 17k
	// identical lines a day and buries everything else (#1788).
	lastErr := ""

	// The serials mounted at the last tick; nil until the first one.
	var mounted map[string]bool

	for range ticker.C {
		devices, err := storageutil.MonitorUsbDevices()
		if err != nil {
			if err.Error() != lastErr {
				lastErr = err.Error()
				log.Printf("[storage] usbDeviceMonitor: failed to list USB devices: %v", err)
			}
			continue
		}
		lastErr = ""

		nowMounted := mountedUsbSerials(devices)
		if mounted != nil && !maps.Equal(mounted, nowMounted) {
			deps.StorageService().InvalidateDeviceCache()
		}
		mounted = nowMounted

		for _, outcome := range autoMounter.mount(devices) {
			serial := outcome.device.GetSerial()
			result, err := outcome.result, outcome.err
			if err != nil {
				log.Printf("[storage] usbDeviceMonitor: failed to auto-mount %s: %v", serial, err)
				if result == nil {
					continue // mount itself failed — wait for another device appearance
				}
				// Mount succeeded but data-dir init failed — still mark handled.
			}
			if result == nil {
				continue // device became mounted between enumeration and the attempt
			}

			deps.StorageService().InvalidateDeviceCache()
			log.Printf("[storage] auto-mounted new device %s at %s", serial, result.MountTargetPath)
		}
	}
}

type usbAutoMountOutcome struct {
	device storageutil.UsbDevice
	result *storageutil.AutoMountResult
	err    error
}

// usbAutoMounter remembers each physical appearance it has considered. A
// failed mount must not be attempted again on every five-second poll: sudo may
// count each non-interactive authentication failure toward an account lockout
// (#3433). Once a device disappears, the same serial may be tried again when
// it is reconnected.
type usbAutoMounter struct {
	handled     map[string]string
	mountDevice func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error)
}

func newUsbAutoMounter(
	mountDevice func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error),
) *usbAutoMounter {
	return &usbAutoMounter{
		handled:     make(map[string]string),
		mountDevice: mountDevice,
	}
}

func (m *usbAutoMounter) mount(devices []storageutil.UsbDevice) []usbAutoMountOutcome {
	present := make(map[string]string, len(devices))
	for _, device := range devices {
		if serial := device.GetSerial(); serial != "" {
			present[serial] = device.GetPath()
		}
	}
	for serial, identity := range m.handled {
		currentIdentity, ok := present[serial]
		if !ok || currentIdentity != identity {
			delete(m.handled, serial)
		}
	}

	var outcomes []usbAutoMountOutcome
	for _, device := range devices {
		serial := device.GetSerial()
		identity := device.GetPath()
		handledIdentity, handled := m.handled[serial]
		if serial == "" || handled && handledIdentity == identity {
			continue
		}
		m.handled[serial] = identity
		if device.GetMountPath() != "" {
			continue
		}

		result, err := m.mountDevice(device)
		outcomes = append(outcomes, usbAutoMountOutcome{device: device, result: result, err: err})
	}
	return outcomes
}

// mountedUsbSerials is the set of serials of the USB devices that are mounted.
func mountedUsbSerials(devices []storageutil.UsbDevice) map[string]bool {
	out := make(map[string]bool, len(devices))
	for _, device := range devices {
		if serial := device.GetSerial(); serial != "" && device.GetMountPath() != "" {
			out[serial] = true
		}
	}
	return out
}

func setupSwagger(router *gin.Engine) {
	router.GET("/swagger", func(c *gin.Context) {
		c.Redirect(302, "/swagger/index.html")
	})
	router.GET("/swagger/", func(c *gin.Context) {
		c.Redirect(302, "/swagger/index.html")
	})
	router.GET("/swagger/:any", ginSwagger.WrapHandler(swaggerfiles.Handler))
}

// StartOptions controls optional server startup behavior.
type StartOptions struct {
	// Insecure disables TLS and serves over plain HTTP.
	// Use only for local development.
	Insecure bool
	// TLSCert and TLSKey name an operator-supplied certificate pair. Both or
	// neither: with neither, a self-signed pair is generated under the data
	// dir. The pair is reloaded when it changes on disk.
	TLSCert string
	TLSKey  string
}

// certificateGetter checks opts and returns the GetCertificate that serves
// HTTPS and the cert file it reads. An operator pair is used as given and
// nothing is written under dataDir; otherwise a self-signed pair is ensured
// there. It returns a nil getter for an insecure server.
func certificateGetter(opts StartOptions, dataDir string) (func(*tls.ClientHelloInfo) (*tls.Certificate, error), string, error) {
	operator := opts.TLSCert != "" || opts.TLSKey != ""
	switch {
	case operator && opts.Insecure:
		return nil, "", errors.New("--insecure serves plain HTTP and cannot be combined with --tls-cert or --tls-key; drop one")
	case opts.TLSCert != "" && opts.TLSKey == "":
		return nil, "", errors.New("--tls-cert is set without --tls-key (QUARK_TLS_KEY); pass both or neither")
	case opts.TLSKey != "" && opts.TLSCert == "":
		return nil, "", errors.New("--tls-key is set without --tls-cert (QUARK_TLS_CERT); pass both or neither")
	case opts.Insecure:
		return nil, "", nil
	}
	certFile, keyFile := opts.TLSCert, opts.TLSKey
	if !operator {
		var err error
		if certFile, keyFile, err = tlsutil.EnsureSelfSignedCert(dataDir); err != nil {
			return nil, "", fmt.Errorf("failed to provision TLS cert: %w", err)
		}
	}
	// The getter picks up a pair replaced while the server runs: a self-signed
	// one regenerated by a rename (#2344), or an operator's rotated cert.
	get, err := tlsutil.CertificateGetter(certFile, keyFile)
	if err != nil {
		if operator {
			return nil, "", fmt.Errorf("--tls-cert %s and --tls-key %s do not load as a key pair: %w", certFile, keyFile, err)
		}
		return nil, "", fmt.Errorf("failed to load TLS key pair: %w", err)
	}
	return get, certFile, nil
}

// newEngine builds the gin engine every route is mounted on.
func newEngine() (*gin.Engine, error) {
	proxies, err := serverutil.TrustedProxies()
	if err != nil {
		return nil, err
	}
	// gin.Default, but with an access log and a panic log that redact ?token=
	// and ?downloadToken= (#2152).
	router := gin.New()
	router.Use(serverutil.AccessLogger(), serverutil.Recovery(gin.DefaultErrorWriter))
	// Disable automatic redirects so unmatched routes (e.g. /health, /photos)
	// fall through to the NoRoute SPA handler instead of 301-redirecting to /.
	router.RedirectTrailingSlash = false
	router.RedirectFixedPath = false
	// gin trusts X-Forwarded-For from every peer by default, which lets any
	// client pick the IP the login rate limiter keys on. Believe it only from
	// the configured proxies: loopback, where the tsnet proxy connects from,
	// unless QUARK_TRUSTED_PROXIES says otherwise.
	cidrs := make([]string, 0, len(proxies))
	for _, n := range proxies {
		cidrs = append(cidrs, n.String())
	}
	if err := router.SetTrustedProxies(cidrs); err != nil {
		return nil, fmt.Errorf("QUARK_TRUSTED_PROXIES: %w", err)
	}
	return router, nil
}

func StartServer(deps deputil.Dependencies, opts StartOptions) error {
	// First, before any worker or upload session can write to it: whatever is
	// in the data dir's tmp was stranded by a previous run.
	clearDataTmp("startup")

	// Before any service starts, so a bad flag or pair stops startup at once.
	getCertificate, certFile, err := certificateGetter(opts, storageutil.GetDataDir())
	if err != nil {
		return err
	}
	if opts.TLSCert != "" {
		// A rename must not write a self-signed pair the server never reads.
		hostnameSystem := deps.HostnameSystem()
		hostnameSystem.RefreshCertificate = func() error { return nil }
		deps.WithHostnameSystem(hostnameSystem)
	}

	if result, err := updateutil.RemoveStaleBackups(updateutil.RemoveStaleBackupsParams{}); err != nil {
		log.Printf("[update] failed to remove stale binary backups: %v", err)
	} else if len(result.Removed) > 0 {
		log.Printf("[update] removed %d stale binary backup(s) from %s", len(result.Removed), os.TempDir())
	}

	systemCollector, err := healthutil.Register()
	if err != nil {
		return fmt.Errorf("failed to initialize system collector: %w", err)
	}

	// Before anything is built on the install: a factory reset, served by this
	// instance or by another on the same database, restarts this process, so
	// no cache, index or cached "setup is done" outlives the
	// install it was built for (#3085).
	if _, err := resetutil.Watch(context.Background(), resetutil.WatchParams{
		Queries: deps.Database().Queries,
		OnReset: func() {
			log.Println("[server] this install was factory reset; restarting")
			updateutil.ExitForRestart()
		},
	}); err != nil {
		return fmt.Errorf("failed to watch for a factory reset: %w", err)
	}

	deps.WithWorker(workerutil.NewWorker())
	syncWorker, stopJobs, err := setupServices(deps)
	if err != nil {
		return fmt.Errorf("failed to setup services: %w", err)
	}

	router, err := newEngine()
	if err != nil {
		return err
	}

	// In TLS mode the server binds to HTTPS_PORT (default 443); in insecure
	// mode it binds to PORT (default 8080). The two env vars are intentionally
	// separate so that in-place upgrades on existing installations do not
	// require a service-file edit.
	var portNum int
	if opts.Insecure {
		portNum = serverutil.ServerPort()
	} else {
		portNum = serverutil.ServerHttpsPort()
	}
	port := fmt.Sprintf("%d", portNum)
	// Record the real bound address so the remote-access proxy (which can also
	// be started later, from the settings API) targets the right port and
	// protocol instead of guessing.
	serverutil.SetServingAddr(portNum, !opts.Insecure)

	// A failure here is recorded by remoteutil and reported by GET
	// /settings/remote-access. The setting stays on: the user asked for remote
	// access, and Settings shows it as on but failing (#1815). The persisted
	// tsnet state is reused; a key is provisioned only when there is none
	// (#1876). In the background, so a slow provisioning service cannot hold
	// up the server's own listener.
	if settingsutil.GetRemoteAccess() {
		go func() {
			if err := remoteutil.EnsureStarted(portNum, !opts.Insecure, func() (string, error) {
				result, err := provisionutil.Enroll()
				return result.AuthKey, err
			}); err != nil {
				log.Printf("[remote] failed to start: %v", err)
			}
		}()
	}

	// Graceful shutdown: stop tsnet and telemetry on SIGINT/SIGTERM.
	go func() {
		quit := make(chan os.Signal, 1)
		signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
		<-quit
		log.Println("[server] shutting down...")
		syncWorker.Stop()
		stopJobs()
		remoteutil.Stop()
		// os.Exit skips the sweeper's own shutdown, so staged partial uploads
		// are dropped here or they outlive the process.
		if sessions := deps.UploadSessions(); sessions != nil {
			_ = sessions.Close()
		}
		clearDataTmp("shutdown")
		os.Exit(0)
	}()

	// IMPORTANT: middleware.Use MUST be called before setupRoutes
	middleware.Use(router, deps)
	if err := setupRoutes(router, systemCollector, deps); err != nil {
		return fmt.Errorf("failed to set up routes: %w", err)
	}
	setupSwagger(router)

	if opts.Insecure {
		log.Println("[server] WARNING: TLS disabled — running in insecure HTTP mode")
		srv := serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{Handler: router.Handler()})
		srv.Addr = fmt.Sprintf(":%s", port)
		if err := srv.ListenAndServe(); err != nil {
			return err
		}
	} else {
		// TLS 1.3 minimum. Go negotiates X25519MLKEM768 hybrid PQC key
		// exchange in TLS 1.3 sessions with no extra configuration.
		tlsCfg := &tls.Config{
			GetCertificate: getCertificate,
			MinVersion:     tls.VersionTLS13,
		}

		addr := fmt.Sprintf(":%s", port)
		ln, err := net.Listen("tcp", addr)
		if err != nil {
			return fmt.Errorf("failed to bind TLS listener on %s: %w", addr, err)
		}
		// ServeTLS with empty paths takes the certificate from TLSConfig, and
		// NewHTTPServer offers h2 there, so a browser multiplexes its
		// requests over one connection instead of opening six (#2755).
		srv := serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{
			Handler:   router.Handler(),
			TLSConfig: tlsCfg,
		})

		log.Printf("[server] TLS 1.3+ and HTTP/2 enabled — cert: %s", certFile)
		if err := srv.ServeTLS(ln, "", ""); err != nil {
			return err
		}
	}

	return nil
}
