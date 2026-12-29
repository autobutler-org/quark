// Package server assembles the HTTP server: the gin engine and its middleware, every /api/v1 router (mounted in
// routes.go), Huma OpenAPI 3.1 docs, and the embedded web build served as a single-page app.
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
	"net/http"
	"os/signal"
	"path/filepath"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"

	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/gdrive"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/shares"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/takeout"
	"github.com/autobutler-org/quark/pkg/util/deviceutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/tlsutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"

	"github.com/gin-gonic/gin"
)

const shutdownTimeout = 20 * time.Second

// readinessDrainGrace is how long graceful shutdown waits after flipping
// /api/v1/health/ready to 503 and closing event WebSockets before closing the
// HTTP listener, giving load balancers time to observe the failed readiness
// probe and drain traffic (#2970).
var readinessDrainGrace = time.Second

// swappableHandler delegates requests to its current http.Handler so
// StartServer can open the HTTP listener and serve liveness (200) / readiness
// (503) before database migrations and background services finish starting.
type swappableHandler struct {
	current atomic.Pointer[http.Handler]
}

func newSwappableHandler(initial http.Handler) *swappableHandler {
	h := &swappableHandler{}
	h.current.Store(&initial)
	return h
}

func (h *swappableHandler) Swap(next http.Handler) {
	h.current.Store(&next)
}

func (h *swappableHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	(*h.current.Load()).ServeHTTP(w, r)
}

func startupProbeHandler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		if r.Method == http.MethodGet && r.URL.Path == "/api/v1/health/live" {
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte(`{"status":"ok"}`))
			return
		}
		w.WriteHeader(http.StatusServiceUnavailable)
		_, _ = w.Write([]byte(`{"error":"server is starting"}`))
	})
}

// serviceRuntime owns the root context and WaitGroup for every background
// worker started by setupServices so shutdown cancels and drains them cleanly.
type serviceRuntime struct {
	cancel    context.CancelFunc
	wg        sync.WaitGroup
	ingestion *ingestionSystem
	deps      *Deps
}

func (r *serviceRuntime) goLoop(fn func()) {
	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		fn()
	}()
}

// stop cancels the service context, stops non-context services, and waits up
// to timeout for every tracked background goroutine to finish. It reports
// whether all workers drained before timeout.
func (r *serviceRuntime) stop(timeout time.Duration) bool {
	if r == nil {
		return true
	}
	r.cancel()
	if r.ingestion != nil {
		r.ingestion.stop()
	}
	if r.deps != nil && r.deps.UploadSessions != nil {
		_ = r.deps.UploadSessions.Close()
	}
	if r.deps != nil && r.deps.WebDAVAdvertiser != nil {
		_ = r.deps.WebDAVAdvertiser.Close()
	}
	if r.deps != nil {
		r.deps.Voice.Close()
	}

	done := make(chan struct{})
	go func() {
		defer close(done)
		r.wg.Wait()
		if r.deps != nil {
			r.deps.Background.Wait()
		}
	}()
	if timeout <= 0 {
		<-done
		return true
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-done:
		return true
	case <-timer.C:
		log.Printf("[server] timed out after %s waiting for background workers to stop", timeout)
		return false
	}
}

// setupServices starts all background services under parentCtx. Calling stop on
// the returned runtime cancels every worker and waits for them to drain.
func setupServices(parentCtx context.Context, deps *Deps) (*serviceRuntime, error) {
	if err := storageutil.SetupFilesDir(); err != nil {
		return nil, fmt.Errorf("failed to setup files directory: %w", err)
	}
	ctx, cancel := context.WithCancel(parentCtx)
	if err := importLegacyState(ctx, deps); err != nil {
		cancel()
		return nil, err
	}
	repairHomes(ctx, deps)
	tagAnonymousPollAnswers(ctx, deps)

	// Build the unified file ingestion pipeline (file_index + content FTS,
	// music, photo hashes/EXIF, and royalty-free thumbnail warming) before
	// starting the job queue so music_rescan is registered first.
	ingestion := newIngestion(deps)

	jobs := deps.JobQueue
	jobs.Register(jobutil.RegisterParams{
		Kind: videos.Kind,
		Handler: videos.NewHandler(videos.NewHandlerParams{
			Storage:  deps.StorageService,
			Registry: deps.VFSRegistry,
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: videos.TrimKind,
		Handler: videos.NewTrimHandler(videos.NewTrimHandlerParams{
			Storage:  deps.StorageService,
			Registry: deps.VFSRegistry,
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: videos.EditKind,
		Handler: videos.NewEditHandler(videos.NewEditHandlerParams{
			Storage:  deps.StorageService,
			Registry: deps.VFSRegistry,
			Database: deps.Database,
			EventBus: deps.EventBus,
			Edits:    deps.VideoEdits,
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: backup.Kind,
		Handler: backup.NewHandler(backup.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: backup.RestoreKind,
		Handler: backup.NewRestoreHandler(backup.NewRestoreHandlerParams{
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: backup.DriveRestoreKind,
		Handler: backup.NewDriveRestoreHandler(backup.NewDriveRestoreHandlerParams{
			Database:    deps.Database,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: albums.Kind,
		Handler: albums.NewHandler(albums.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: photos.Kind,
		Handler: photos.NewHandler(photos.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Decode),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: takeout.Kind,
		Handler: takeout.NewHandler(takeout.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: gdrive.Kind,
		Handler: gdrive.NewHandler(gdrive.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
			Service:     deps.GDrive,
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: photos.ApplyKind,
		Handler: photos.NewApplyHandler(photos.NewApplyHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			Edits:       deps.PhotoEdits,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Decode),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind:    photos.MapPackKind,
		Handler: deps.MapPacks.InstallHandler(deps.EventBus),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind:    books.BookLookupPackJobKind,
		Handler: deps.BookDictionaries.InstallHandler(deps.EventBus),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: camera.Kind,
		Handler: camera.NewHandler(camera.NewHandlerParams{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			Registry:    deps.VFSRegistry,
			EventBus:    deps.EventBus,
			IOSemaphore: deps.IOSemaphore.For(iosemutil.Copy),
		}),
	})
	jobs.Register(jobutil.RegisterParams{
		Kind: versions.RetentionKind,
		Handler: versions.NewRetentionHandler(versions.NewRetentionHandlerParams{
			Store: deps.FileVersions, Registry: deps.VFSRegistry,
		}),
	})
	jobs.Register(jobutil.RegisterParams{Kind: musicRescanKind, Handler: ingestion.music.rescanHandler()})
	updater := deps.ensureAutoUpdater()
	jobs.Register(jobutil.RegisterParams{
		Kind:    system.AutoUpdateKind,
		Handler: updater.JobHandler(),
	})

	rt := &serviceRuntime{
		cancel:    cancel,
		ingestion: ingestion,
		deps:      deps,
	}

	// Relay eventbus events and cache invalidations across instances over
	// PostgreSQL LISTEN/NOTIFY (#2965). Wait briefly for LISTEN before HTTP
	// starts serving so early cross-instance traffic is not missed.
	if deps.Database != nil && deps.Database.Db != nil && deps.EventBus != nil {
		var onResync func()
		if deps.AccessCache != nil {
			onResync = deps.AccessCache.Invalidate
		}
		relay := eventbus.NewPostgresRelay(eventbus.PostgresRelayConfig{
			Bus:      deps.EventBus,
			DB:       deps.Database.Db,
			OriginID: storageutil.InstanceOwner(),
			OnResync: onResync,
		})
		rt.goLoop(func() { relay.Run(ctx) })
		readyCtx, readyCancel := context.WithTimeout(ctx, 2*time.Second)
		if err := relay.WaitReady(readyCtx); err != nil && ctx.Err() == nil {
			log.Printf("[events] cross-instance relay not ready yet (will keep reconnecting): %v", err)
		}
		readyCancel()
	}

	rt.goLoop(func() { jobs.Run(ctx) })
	ingestion.start(ctx, rt.goLoop)

	// Keep each file's version history beside it as it is moved, and drop it
	// once the file leaves the trash for good (#1173).
	deps.FileVersions.Watch(versions.WatchParams{
		Ctx: ctx, Bus: deps.EventBus, Registry: deps.VFSRegistry,
	})

	// Keep each edited photo's original beside it as the photo is moved, and
	// drop it once the photo leaves the trash for good (#4163).
	deps.PhotoEdits.Watch(photos.WatchParams{
		Ctx: ctx, Bus: deps.EventBus, Registry: deps.VFSRegistry,
	})

	// Fill the albums with an auto-add rule as photos arrive (#3568).
	rt.goLoop(func() {
		albums.Watch(albums.WatchParams{
			Bus: deps.EventBus,
			Fill: albums.FillParams{
				Ctx: ctx, Database: deps.Database, Storage: deps.StorageService,
				Registry: deps.VFSRegistry, Index: deps.FileIndex,
			},
		})
	})

	// Tell chat key holders when a group or account change leaves a member
	// waiting for a channel key (#2417).
	rt.goLoop(func() {
		chat.WatchKeyNeeds(chat.WatchKeyNeedsParams{
			Ctx: ctx, Database: deps.Database, EventBus: deps.EventBus,
		})
	})

	// Take people out of voice rooms they may no longer read (#5934).
	rt.goLoop(deps.ChatRooms.Watch(ctx))

	// Post local Quark system notices into the configured household chat
	// channel when enabled (#3566, #5550).
	rt.goLoop(func() {
		chat.WatchSystemNotices(chat.WatchSystemNoticesParams{
			Ctx: ctx, Database: deps.Database, EventBus: deps.EventBus,
		})
	})

	// Deliver zero-knowledge APNs wake pings on new chat messages (#5523).
	// Sends zero outbound traffic when no iPhone or Mac has registered a token.
	if pushDispatcher := push.NewDispatcher(push.DispatcherConfig{
		Database: deps.Database,
		EventBus: deps.EventBus,
		RelayURL: deps.PushRelayURL,
		OpenApps: deps.OpenApps,
	}); pushDispatcher != nil {
		rt.goLoop(func() { pushDispatcher.Run(ctx) })
	}

	if deps.managesDrives() {
		rt.goLoop(func() { watchUsbDevices(ctx, deps) })
	}

	// The periodic tasks below each run once per interval across every
	// instance on the database, not once per instance (#2966): an instance
	// that starts inside another's interval skips its turn.

	// Purge expired sessions every 24 hours. (#1330)
	rt.goLoop(func() {
		purge := func() {
			if db := deps.Database; db != nil {
				taskCtx, taskCancel := context.WithTimeout(ctx, 10*time.Second)
				defer taskCancel()
				if err := authutil.PurgeExpiredSessions(taskCtx, db.Queries); err != nil && ctx.Err() == nil {
					log.Printf("[auth] expired session purge failed: %v", err)
				}
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "session-purge", 24*time.Hour, purge)
	})

	// Purge revoked device passwords past the 90-day grace window every 24 hours (#4921).
	rt.goLoop(func() {
		purge := func() {
			if db := deps.Database; db != nil {
				taskCtx, taskCancel := context.WithTimeout(ctx, 10*time.Second)
				defer taskCancel()
				if err := authutil.PurgeRevokedDevicePasswords(taskCtx, db.Queries); err != nil && ctx.Err() == nil {
					log.Printf("[auth] revoked device password purge failed: %v", err)
				}
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "device-password-purge", 24*time.Hour, purge)
	})

	// Trim audit log events past their year of retention, daily (#5416).
	rt.goLoop(func() {
		sweep := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, time.Minute)
			defer taskCancel()
			n, err := audit.Sweep(taskCtx, deps.Database.Queries, time.Now())
			if err != nil && ctx.Err() == nil {
				log.Printf("[audit] retention sweep failed: %v", err)
			}
			if n > 0 {
				log.Printf("[audit] removed %d old event(s)", n)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "audit-retention", 24*time.Hour, sweep)
	})

	// Delete chat messages older than their channel's auto-delete period,
	// hourly, through the same path as a delete by hand (#4361).
	rt.goLoop(func() {
		purge := func() {
			res, err := chat.PurgeExpiredMessages(chat.PurgeExpiredMessagesParams{
				Ctx:      ctx,
				Database: deps.Database,
				EventBus: deps.EventBus,
				DataDir:  storageutil.GetDataDir(),
			})
			if err != nil && ctx.Err() == nil {
				log.Printf("[chat] auto-delete sweep failed: %v", err)
			}
			if res.Deleted > 0 {
				log.Printf("[chat] auto-deleted %d expired message(s)", res.Deleted)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "chat-retention-purge", time.Hour, purge)
	})

	// Remove chat attachment files no row names, daily (#5244).
	rt.goLoop(func() {
		sweep := func() {
			n, err := chat.SweepOrphanAttachmentFiles(ctx, deps.Database.Queries, storageutil.GetDataDir())
			if err != nil && ctx.Err() == nil {
				log.Printf("[chat] orphan attachment sweep failed: %v", err)
			}
			if n > 0 {
				log.Printf("[chat] removed %d orphaned attachment file(s)", n)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "chat-orphan-attachments", 24*time.Hour, sweep)
	})

	// Delete trashed items older than storageutil.TrashRetentionDays, hourly,
	// on every device namespace in the registry (#1814, #2641).
	rt.goLoop(func() {
		purge := func() {
			res, err := trash.PurgeExpired(trash.PurgeExpiredParams{
				Registry: deps.VFSRegistry,
				EventBus: deps.EventBus,
			})
			if err != nil {
				log.Printf("[trash] expired trash purge failed: %v", err)
			}
			// Rows go with what the sweep deleted for good (#1905).
			for _, removed := range res.Removed {
				if _, rowErr := accessutil.DeleteRows(accessutil.DeleteRowsParams{
					Ctx:          ctx,
					Database:     deps.Database,
					EventBus:     deps.EventBus,
					DeviceSerial: removed.DeviceSerial,
					Paths:        []string{removed.Path},
				}); rowErr != nil && ctx.Err() == nil {
					log.Printf("[trash] could not delete access rows for %s: %v", removed.Path, rowErr)
				}
				trash.DropBookEdits(ctx, deps.Database, removed.DeviceSerial, []string{removed.Path})
			}
			if res.Purged > 0 {
				log.Printf("[trash] purged %d expired item(s)", res.Purged)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "trash-purge", time.Hour, purge)
	})

	// Prune connected devices and finished jobs past their caps and max ages,
	// hourly (#2756).
	rt.goLoop(func() {
		prune := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, 30*time.Second)
			defer taskCancel()
			if res, err := deviceutil.PruneConnectedDevices(taskCtx, deviceutil.PruneConnectedDevicesParams{Database: deps.Database}); err != nil && ctx.Err() == nil {
				log.Printf("[devices] connected device prune failed: %v", err)
			} else if res.Removed > 0 {
				log.Printf("[devices] pruned %d connected device(s)", res.Removed)
			}
			if res, err := jobs.Prune(taskCtx, jobutil.PruneParams{}); err != nil && ctx.Err() == nil {
				log.Printf("[jobs] finished job prune failed: %v", err)
			} else if res.Removed > 0 {
				log.Printf("[jobs] pruned %d finished job(s)", res.Removed)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "device-and-job-prune", time.Hour, prune)
	})

	// Start the scheduled backups that are due (#3984): every 15 minutes, and
	// whenever the device set changes, so an overdue backup drive starts
	// within one USB poll of being plugged in.
	startDueBackups := func() {
		taskCtx, taskCancel := context.WithTimeout(ctx, time.Minute)
		defer taskCancel()
		if _, err := backup.StartDueBackups(backup.StartDueBackupsParams{
			Ctx: taskCtx, Queries: deps.Database.Queries, Registry: deps.VFSRegistry,
			Queue: jobs, Storage: deps.StorageService,
		}); err != nil && ctx.Err() == nil {
			log.Printf("[backup] start scheduled backups: %v", err)
		}
	}
	if svc := deps.StorageService; svc != nil && deps.managesDrives() {
		// Tell admins' apps the drives changed, so a camera card plugged in
		// is offered without waiting for the next refresh (#4186).
		svc.OnDevicesChanged(func() {
			deps.EventBus.Publish(eventbus.Event{Kind: eventbus.EventDevicesChanged})
		})
		backupDue := make(chan struct{}, 1)
		svc.OnDevicesChanged(func() {
			select {
			case backupDue <- struct{}{}:
			default:
			}
		})
		rt.goLoop(func() {
			for {
				select {
				case <-ctx.Done():
					return
				case <-backupDue:
					startDueBackups()
				}
			}
		})
	}
	rt.goLoop(func() {
		runPeriodically(ctx, deps.Database.Queries, "backup-schedule", 15*time.Minute, startDueBackups)
	})

	// Check the newest run on each attached backup drive after a backup onto
	// it and at most weekly otherwise (#4447), in a loop of its own so a long
	// restic check never holds up a scheduled backup's start.
	rt.goLoop(func() {
		checkDueBackups := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, 6*time.Hour)
			defer taskCancel()
			if _, err := backup.CheckDueBackups(backup.CheckDueBackupsParams{
				Ctx: taskCtx, Queries: deps.Database.Queries, Registry: deps.VFSRegistry, EventBus: deps.EventBus,
			}); err != nil && ctx.Err() == nil {
				log.Printf("[backup] check backups: %v", err)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "backup-check", 15*time.Minute, checkDueBackups)
	})

	// Give the resumable upload sessions their heartbeat (#1629).
	if sessions := deps.UploadSessions; sessions != nil {
		sessions.StartSweeper(ctx, files.DefaultSweepInterval)
	}

	// Poll due feed subscriptions every 5 minutes (#3715). Each feed enforces
	// its own poll interval, Cache-Control: max-age floor, jitter, and
	// exponential backoff via next_fetch_at.
	rt.goLoop(func() {
		syncDue := func() {
			if deps.Database == nil {
				return
			}
			engine := deps.FeedSync
			if engine == nil {
				engine = feeds.NewSyncEngine(feeds.DefaultSyncConfig(deps.Database, deps.EventBus))
			}
			taskCtx, taskCancel := context.WithTimeout(ctx, 10*time.Minute)
			defer taskCancel()
			res, err := engine.SyncDue(taskCtx)
			if err != nil && ctx.Err() == nil {
				log.Printf("[feeds] scheduled sync failed: %v", err)
				return
			}
			if res.FeedsPolled > 0 {
				log.Printf("[feeds] synced %d feed(s): %d new, %d not modified, %d failed",
					res.FeedsPolled, res.NewEntries, res.NotModified, res.Failures)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "feed-sync", 5*time.Minute, syncDue)
	})

	// Read due followed calendars (#4882) beside the feed sync, on the same
	// worker and through the same fetcher. Each calendar keeps its own
	// next_fetch_at: the interval it asks for, an hour to a day, or six hours.
	rt.goLoop(func() {
		follower := calendar.NewFollower(calendar.FollowerConfig{Database: deps.Database, EventBus: deps.EventBus})
		syncDue := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, 30*time.Minute)
			defer taskCancel()
			res, err := follower.SyncDue(taskCtx)
			if err != nil && ctx.Err() == nil {
				// The error never carries a calendar's address.
				log.Printf("[calendar] followed calendar sync failed: %v", err)
				return
			}
			if res.Read > 0 {
				log.Printf("[calendar] read %d followed calendar(s): %d changed, %d failed", res.Read, res.Changed, res.Failed)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "calendar-follow-sync", 5*time.Minute, syncDue)
	})

	// Check whether an automatic Quark update is due during the admin's quiet
	// hour (#3113). The job itself defers while uploads, backups, or other
	// background jobs are running.
	rt.goLoop(func() {
		checkDueUpdate := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, time.Minute)
			defer taskCancel()
			if res, err := updater.Tick(taskCtx); err != nil && ctx.Err() == nil {
				log.Printf("[updates] scheduled update check failed: %v", err)
			} else if res.Action == system.TickEnqueued {
				log.Printf("[updates] queued scheduled automatic update job %d", res.JobID)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "auto-update-check", 5*time.Minute, checkDueUpdate)
	})

	// Permanently remove calendar events soft-deleted more than 30 days ago,
	// hourly (#4828).
	rt.goLoop(func() {
		purge := func() {
			if deps.Database == nil {
				return
			}
			taskCtx, taskCancel := context.WithTimeout(ctx, 30*time.Second)
			defer taskCancel()
			res, err := calendar.PurgeDeletedEvents(taskCtx, calendar.PurgeDeletedEventsParams{
				Queries: deps.Database.Queries,
			})
			if err != nil && ctx.Err() == nil {
				log.Printf("[calendar] deleted event purge failed: %v", err)
				return
			}
			if res.Purged > 0 {
				log.Printf("[calendar] purged %d expired deleted event(s)", res.Purged)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "calendar-deleted-purge", time.Hour, purge)
	})

	// Permanently remove public share links expired more than 30 days ago,
	// hourly (#1338).
	rt.goLoop(func() {
		purge := func() {
			if deps.Database == nil {
				return
			}
			taskCtx, taskCancel := context.WithTimeout(ctx, 30*time.Second)
			defer taskCancel()
			res, err := shares.PurgeExpired(taskCtx, shares.PurgeExpiredParams{
				Database: deps.Database,
				EventBus: deps.EventBus,
			})
			if err != nil && ctx.Err() == nil {
				log.Printf("[shares] expired link purge failed: %v", err)
				return
			}
			if res.Purged > 0 {
				log.Printf("[shares] purged %d expired share link(s)", res.Purged)
			}
		}
		runPeriodically(ctx, deps.Database.Queries, "share-links-purge", time.Hour, purge)
	})

	// Reap orphaned .vfs-write-* (and .quark-probe-*) temp files older than
	// 24h across the shared files root and attached devices, and reap stale
	// sibling tmp/<other> directories, coordinated via maintenance_runs so one
	// instance runs the sweep per interval (#2968).
	rt.goLoop(func() {
		reap := func() {
			taskCtx, taskCancel := context.WithTimeout(ctx, 15*time.Minute)
			defer taskCancel()
			reapStaleFileTemps(taskCtx, deps.StorageService)
		}
		runPeriodically(ctx, deps.Database.Queries, "stale-write-temp-reap", time.Hour, reap)
	})

	return rt, nil
}

// repairHomes gives any account that has no home one, at every startup
// (#1908). An account whose approval predates homes being created has no owner
// row anywhere, which the access layer reads as "may write nowhere", so this
// is what makes such an account usable again. It then gives every group,
// everyone included, its folder the same way (#2016). Both are idempotent, so
// a Quark with nothing to repair pays one query for each.
func repairHomes(parentCtx context.Context, deps *Deps) {
	database := deps.Database
	if database == nil {
		return
	}
	files, err := authutil.InternalFiles(deps.VFSRegistry)
	if err != nil {
		log.Printf("[auth] cannot repair homes: %v", err)
		return
	}
	ctx, cancel := context.WithTimeout(parentCtx, 30*time.Second)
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
	groups, err := admin.RepairGroupFolders(ctx, admin.RepairGroupFoldersParams{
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
func importLegacyState(ctx context.Context, deps *Deps) error {
	queries := deps.Database.Queries
	dataDir := storageutil.GetDataDir()
	_, historyErr := admin.Import(ctx, admin.ImportParams{Queries: queries, DataDir: dataDir})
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
func tagAnonymousPollAnswers(ctx context.Context, deps *Deps) {
	result, err := chat.TagAnonymousPollAnswers(chat.TagAnonymousPollAnswersParams{
		Ctx: ctx, Queries: deps.Database.Queries, DataDir: storageutil.GetDataDir(),
	})
	if result.Tagged+result.Dropped > 0 {
		log.Printf("[chat] gave %d anonymous poll answer(s) voter tags in place of account ids, and dropped %d superseded",
			result.Tagged, result.Dropped)
	}
	if err != nil {
		log.Printf("[chat] anonymous poll answers still name accounts: %v", err)
	}
}

// lockInstance claims the operator's QUARK_INSTANCE_ID for this process
// (#5625). Two processes with one id share a tmp directory, so without the
// lock the second to start would delete the first one's staged uploads. A
// generated id is unique already and gets no lock: lockInstance returns nil,
// which is safe to release.
func lockInstance(ctx context.Context, database *db.DatabaseSqlc) (*db.InstanceLock, error) {
	id := storageutil.ConfiguredInstanceID()
	if id == "" {
		return nil, nil
	}
	lock, err := db.LockInstanceID(ctx, db.LockInstanceIDParams{Database: database, InstanceID: id})
	if errors.Is(err, db.ErrInstanceIDInUse) {
		return nil, fmt.Errorf("%w: another Quark on this database is running as %q. Give each instance its own %s",
			err, id, storageutil.InstanceIDEnvVar)
	}
	return lock, err
}

// clearDataTmp cleans this instance's own <DataDir>/tmp/<instanceID> subtree
// and, on startup, reaps stale sibling/legacy entries older than 24h, logging
// what was freed (#2968).
func clearDataTmp(when string) {
	params := storageutil.ClearTmpDirParams{DataDir: storageutil.GetDataDir()}
	if when == "shutdown" {
		params.StaleTTL = -1
	}
	result, err := storageutil.ClearTmpDir(params)
	if err != nil {
		log.Printf("[tmp] %s: failed to clear the data dir's tmp: %v", when, err)
	}
	if result.Removed > 0 {
		log.Printf("[tmp] %s: removed %d item(s), %d bytes (%.1f MB), from the data dir's tmp",
			when, result.Removed, result.Bytes, storageutil.BytesToMB(uint64(result.Bytes)))
	}
}

// reapStaleFileTemps removes orphaned .vfs-write-* temps older than 24h from
// every mounted files root and reaps stale sibling tmp/<other> directories from
// their data dirs (#2968).
func reapStaleFileTemps(ctx context.Context, storage *storageutil.StorageService) {
	dataDir := storageutil.GetDataDir()
	filesRoots := []string{storageutil.ConstructFilesDir(dataDir)}
	dataRoots := []string{dataDir}
	if storage != nil {
		if devices, err := storage.GetManagedRoots(); err == nil {
			for _, dev := range devices {
				if dev.FilesDir != "" {
					filesRoots = append(filesRoots, dev.FilesDir)
				}
				if dev.DataDir != "" {
					dataRoots = append(dataRoots, dev.DataDir)
				}
			}
		}
	}

	seenFiles := make(map[string]bool, len(filesRoots))
	for _, root := range filesRoots {
		key := filepath.Clean(root)
		if resolved, err := filepath.EvalSymlinks(key); err == nil {
			key = resolved
		}
		if seenFiles[key] {
			continue
		}
		seenFiles[key] = true
		res, err := storageutil.ReapStaleWriteTemps(ctx, storageutil.ReapStaleWriteTempsParams{Root: root})
		if err != nil && ctx.Err() == nil {
			log.Printf("[tmp] stale write-temp reap under %s failed: %v", root, err)
		}
		if res.Removed > 0 {
			log.Printf("[tmp] reaped %d stale temp(s), %d bytes (%.1f MB), under %s",
				res.Removed, res.Bytes, storageutil.BytesToMB(uint64(res.Bytes)), root)
		}
	}

	seenData := make(map[string]bool, len(dataRoots))
	for _, dir := range dataRoots {
		key := filepath.Clean(dir)
		if resolved, err := filepath.EvalSymlinks(key); err == nil {
			key = resolved
		}
		if seenData[key] {
			continue
		}
		seenData[key] = true
		res, err := storageutil.ClearTmpDir(storageutil.ClearTmpDirParams{
			DataDir:  dir,
			KeepSelf: true,
		})
		if err != nil && ctx.Err() == nil {
			log.Printf("[tmp] stale sibling tmp reap under %s failed: %v", dir, err)
		}
		if res.Removed > 0 {
			log.Printf("[tmp] reaped %d stale sibling tmp item(s), %d bytes (%.1f MB), under %s",
				res.Removed, res.Bytes, storageutil.BytesToMB(uint64(res.Bytes)), dir)
		}
	}
}

// watchUsbDevices listens for USB storage hotplug events via udisks2 D-Bus
// signals and auto-mounts newly connected drives via storageutil.AutoMountDevice
// so they are immediately operational without manual user intervention. On
// startup it performs one initial scan for drives already attached. When the
// set of mounted USB devices changes — a drive plugged in, unmounted, or pulled
// out — it invalidates the device cache, which re-syncs the VFS device
// namespaces (#2639, #3957). On non-Linux hosts or when udisks2 is unavailable,
// it exits cleanly with no polling.
func watchUsbDevices(ctx context.Context, deps *Deps) {
	events, err := storageutil.WatchUsbDevices(ctx)
	if err != nil {
		log.Printf("[storage] watchUsbDevices: hotplug watch unavailable: %v", err)
	}
	watchUsbDevicesWith(
		ctx,
		func() ([]storageutil.UsbDevice, error) { return storageutil.ListUsbDevices(true) },
		events,
		func(device storageutil.UsbDevice) (*storageutil.AutoMountResult, error) {
			// Until the Quark has an account, a drive just plugged in may be
			// the household's only backup: it is mounted read-only, and left
			// that way when it holds one (#5226).
			setUp, err := authutil.IsSetupComplete(ctx, deps.Database.Queries)
			if err != nil || !setUp {
				return storageutil.AutoMountDeviceForRestore(device)
			}
			return storageutil.AutoMountDevice(device)
		},
		deps.StorageService.InvalidateDeviceCache,
	)
}

func watchUsbDevicesWith(
	ctx context.Context,
	listDevices func() ([]storageutil.UsbDevice, error),
	events <-chan storageutil.UsbWatchEvent,
	mountDevice func(storageutil.UsbDevice) (*storageutil.AutoMountResult, error),
	invalidate func(),
) {
	autoMounter := newUsbAutoMounter(mountDevice)

	// The serials mounted as of the last scan or hotplug event; nil until the
	// initial startup scan finishes.
	var mounted map[string]bool

	reconcile := func(devices []storageutil.UsbDevice) {
		nowMounted := mountedUsbSerials(devices)
		changed := mounted != nil && !maps.Equal(mounted, nowMounted)
		mounted = nowMounted

		for _, outcome := range autoMounter.mount(devices) {
			serial := outcome.device.GetSerial()
			result, err := outcome.result, outcome.err
			if err != nil {
				log.Printf("[storage] watchUsbDevices: failed to auto-mount %s: %v", serial, err)
				if result == nil {
					continue // mount itself failed — wait for another device appearance
				}
				// Mount succeeded but data-dir init failed — still mark handled.
			}
			if result == nil {
				continue // device became mounted between enumeration and the attempt
			}

			mounted[serial] = true
			changed = true
			log.Printf("[storage] auto-mounted new device %s at %s", serial, result.MountTargetPath)
		}

		if changed {
			invalidate()
		}
	}

	if devices, err := listDevices(); err != nil {
		log.Printf("[storage] watchUsbDevices: initial device scan failed: %v", err)
	} else {
		reconcile(devices)
	}

	if events == nil {
		return
	}

	for {
		select {
		case <-ctx.Done():
			return
		case ev, ok := <-events:
			if !ok {
				return
			}
			reconcile(ev.Devices)
		}
	}
}

type usbAutoMountOutcome struct {
	device storageutil.UsbDevice
	result *storageutil.AutoMountResult
	err    error
}

// usbAutoMounter remembers each physical appearance it has considered so a
// failed mount is not retried on unrelated hotplug events (#3433). Once a
// device disappears, the same serial may be tried again when it is reconnected.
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

// StartOptions controls optional server startup behavior.
type StartOptions struct {
	// Insecure disables TLS and serves over plain HTTP.
	// Use only for local development.
	Insecure bool
	// MultiInstance runs behind a load balancer that terminates TLS: serves
	// plain HTTP without writing self-signed certificates and disables
	// single-host features (#2969, #3086).
	MultiInstance bool
	// SharedHost hides the settings of the machine Quark runs on, which it
	// does not manage (#5458). It changes nothing else.
	SharedHost bool
	// TLSCert and TLSKey name an operator-supplied certificate pair. Both or
	// neither: with neither, a self-signed pair is generated under the data
	// dir. The pair is reloaded when it changes on disk.
	TLSCert string
	TLSKey  string
	// PushRelayURL overrides the default zero-knowledge APNs wake relay URL.
	// Set to "off" to disable outbound wakes (#5523).
	PushRelayURL string
}

// ValidateStartOptions rejects invalid combinations of TLS and mode flags
// before database connections or background services start.
func ValidateStartOptions(opts StartOptions) error {
	operator := opts.TLSCert != "" || opts.TLSKey != ""
	switch {
	case operator && opts.MultiInstance:
		return errors.New("--multi-instance terminates TLS at the load balancer and cannot be combined with --tls-cert or --tls-key; drop one")
	case operator && opts.Insecure:
		return errors.New("--insecure serves plain HTTP and cannot be combined with --tls-cert or --tls-key; drop one")
	case opts.TLSCert != "" && opts.TLSKey == "":
		return errors.New("--tls-cert is set without --tls-key (QUARK_TLS_KEY); pass both or neither")
	case opts.TLSKey != "" && opts.TLSCert == "":
		return errors.New("--tls-key is set without --tls-cert (QUARK_TLS_CERT); pass both or neither")
	default:
		return nil
	}
}

// certificateGetter checks opts and returns the GetCertificate that serves
// HTTPS and the cert file it reads. An operator pair is used as given and
// nothing is written under stateDir; otherwise a self-signed pair is ensured
// there. It returns a nil getter for plain HTTP (--insecure or --multi-instance).
func certificateGetter(opts StartOptions, stateDir string) (func(*tls.ClientHelloInfo) (*tls.Certificate, error), string, error) {
	if err := ValidateStartOptions(opts); err != nil {
		return nil, "", err
	}
	if opts.MultiInstance || opts.Insecure {
		return nil, "", nil
	}
	operator := opts.TLSCert != "" || opts.TLSKey != ""
	certFile, keyFile := opts.TLSCert, opts.TLSKey
	if !operator {
		var err error
		if certFile, keyFile, err = tlsutil.EnsureSelfSignedCert(stateDir); err != nil {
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

func StartServer(deps *Deps, opts StartOptions) error {
	if deps != nil && (opts.MultiInstance || deps.MultiInstance) {
		opts.MultiInstance = true
		deps.WithMultiInstance()
	}
	if deps != nil && (opts.SharedHost || deps.SharedHost) {
		deps.WithSharedHost()
	}

	// Before opening a listener or touching the database, so a bad TLS flag or
	// key pair stops startup at once.
	getCertificate, certFile, err := certificateGetter(opts, storageutil.GetStateDir())
	if err != nil {
		return err
	}

	// One address when QUARK_LISTEN_ADDRESS names it, every interface otherwise.
	listenAddress, err := serverutil.ListenAddress()
	if err != nil {
		return err
	}

	// In TLS mode the server binds to HTTPS_PORT (default 443); in plain HTTP
	// mode (--insecure or --multi-instance) it binds to PORT (default 8080).
	// The two env vars are intentionally separate so that in-place upgrades on
	// existing installations do not require a service-file edit.
	plainHTTP := opts.Insecure || opts.MultiInstance
	var portNum int
	if plainHTTP {
		portNum = serverutil.ServerPort()
	} else {
		portNum = serverutil.ServerHttpsPort()
	}
	port := fmt.Sprintf("%d", portNum)
	// Record the real bound address so the remote-access proxy (which can also
	// be started later, from the settings API) targets the right port and
	// protocol instead of guessing.
	serverutil.SetServingAddr(portNum, !plainHTTP)

	addr := net.JoinHostPort(listenAddress, port)
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("failed to bind listener on %s: %w", addr, err)
	}
	if tcpAddr, ok := ln.Addr().(*net.TCPAddr); ok && tcpAddr.Port > 0 {
		portNum = tcpAddr.Port
		serverutil.SetServingAddr(portNum, !plainHTTP)
	}

	// Bind and serve liveness (200) / readiness (503) immediately so load
	// balancers and supervisors can probe the instance while migrations and
	// background services start (#2970).
	handler := newSwappableHandler(startupProbeHandler())
	served := legacyAPI(handler)
	var srv *http.Server
	var serve func() error
	if plainHTTP {
		if opts.MultiInstance {
			log.Println("[server] Multi-instance mode enabled — serving plain HTTP (TLS terminated at load balancer)")
		} else {
			log.Println("[server] WARNING: TLS disabled — running in insecure HTTP mode")
		}
		srv = serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{Handler: served})
		serve = func() error { return srv.Serve(ln) }
	} else {
		// TLS 1.3 minimum. Go negotiates X25519MLKEM768 hybrid PQC key
		// exchange in TLS 1.3 sessions with no extra configuration.
		tlsCfg := &tls.Config{
			GetCertificate: getCertificate,
			MinVersion:     tls.VersionTLS13,
		}
		// ServeTLS with empty paths takes the certificate from TLSConfig, and
		// NewHTTPServer offers h2 there, so a browser multiplexes its
		// requests over one connection instead of opening six (#2755).
		srv = serverutil.NewHTTPServer(serverutil.NewHTTPServerParams{
			Handler:   served,
			TLSConfig: tlsCfg,
		})
		log.Printf("[server] TLS 1.3+ and HTTP/2 enabled — cert: %s", certFile)
		serve = func() error { return srv.ServeTLS(ln, "", "") }
	}

	serveErr := make(chan error, 1)
	go func() {
		serveErr <- serve()
	}()
	closeListener := func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdownCtx)
		if err := <-serveErr; err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Printf("[server] HTTP server exit: %v", err)
		}
	}

	// Root signal-canceled context shared across all background workers,
	// watchers, periodic maintenance loops, and the HTTP listener.
	ctx, stopSignals := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stopSignals()

	// The one name this process goes by in its tmp directory, its job and
	// maintenance rows and the events it relays (#3088).
	log.Printf("[server] instance id %s (owner %s)", storageutil.InstanceID(), storageutil.InstanceOwner())

	if deps == nil {
		deps, err = DefaultDepsWithOptions(DepsOptions{
			MultiInstance: opts.MultiInstance,
			PushRelayURL:  opts.PushRelayURL,
			SharedHost:    opts.SharedHost,
		})
		if err != nil {
			closeListener()
			return fmt.Errorf("failed to initialize dependencies: %w", err)
		}
	}
	instanceLock, err := lockInstance(ctx, deps.Database)
	if err != nil {
		closeListener()
		return err
	}

	// Before any worker or upload session can write to it, and only once the
	// instance id is this process's alone: whatever is in the data dir's tmp
	// was stranded by a previous run.
	clearDataTmp("startup")

	if opts.MultiInstance || deps.MultiInstance {
		opts.MultiInstance = true
		deps.WithMultiInstance()
	}
	if deps.Ready == nil {
		deps.Ready = &atomic.Bool{}
	}
	deps.Ready.Store(false)
	if deps.Shutdown == nil {
		deps.Shutdown = make(chan struct{})
	}
	var closeShutdownOnce sync.Once
	signalShutdown := func() {
		deps.Ready.Store(false)
		closeShutdownOnce.Do(func() {
			close(deps.Shutdown)
		})
	}

	deps.Certificate = getCertificate
	if opts.TLSCert != "" || opts.MultiInstance {
		// A rename must not write a self-signed pair the server never reads.
		deps.HostnameSystem.RefreshCertificate = func() error { return nil }
	}

	systemCollector, err := system.Register()
	if err != nil {
		closeListener()
		return fmt.Errorf("failed to initialize system collector: %w", err)
	}

	// Before anything is built on the install: a factory reset, served by this
	// instance or by another on the same database, restarts this process, so
	// no cache, index or cached "setup is done" outlives the
	// install it was built for (#3085).
	if _, err := watchInstallReset(ctx, deps.Database.Queries, 0, func() {
		log.Println("[server] this install was factory reset; restarting")
		admin.ExitForRestart()
	}); err != nil {
		closeListener()
		return fmt.Errorf("failed to watch for a factory reset: %w", err)
	}

	rt, err := setupServices(ctx, deps)
	if err != nil {
		closeListener()
		return fmt.Errorf("failed to setup services: %w", err)
	}
	shutdownAll := func(budget time.Duration) {
		stopSignals()
		signalShutdown()
		// Before the workers go: a TV would be left on its last photo.
		deps.Cast.Close()
		if deps.WebDAVAdvertiser != nil {
			_ = deps.WebDAVAdvertiser.Close()
		}
		rt.stop(budget)
		deps.Remote.Stop()
		clearDataTmp("shutdown")
		instanceLock.Release()
	}

	router, err := newEngine()
	if err != nil {
		closeListener()
		shutdownAll(shutdownTimeout)
		return err
	}

	// IMPORTANT: middleware.Use MUST be called before setupRoutes.
	// policies is shared by pointer and populated as setupRoutes mounts routers.
	policies := serverutil.NewRoutePolicies()
	middleware.Use(router, deps.MiddlewareConfig(policies))
	if err := setupRoutes(router, systemCollector, deps, policies); err != nil {
		closeListener()
		shutdownAll(shutdownTimeout)
		return fmt.Errorf("failed to set up routes: %w", err)
	}
	setupDocsRedirects(router)

	// Publish readiness and swap in the full application router atomically once
	// startup has finished, unless a shutdown signal already arrived.
	if ctx.Err() == nil {
		deps.Ready.Store(true)
		handler.Swap(router.Handler())
	}

	// A failure here is recorded by settings.Manager and reported by GET
	// /settings/remote-access. The setting stays on: the user asked for remote
	// access, and Settings shows it as on but failing (#1815). Persisted
	// tailscaled state is reused; a key is provisioned only when there is none
	// (#1876). In the background, so a slow provisioning service cannot hold
	// up the server's own listener. Disabled in multi-instance mode, where
	// external traffic enters through a load balancer (#2969).
	//
	// KeepConnected runs even with remote access off, since an admin can turn
	// it on later.
	if !opts.MultiInstance {
		go func() {
			if ctx.Err() != nil {
				return
			}
			enroll := func() (string, error) {
				result, err := settings.Enroll(deps.Settings)
				return result.AuthKey, err
			}
			if deps.Settings.GetRemoteAccess() {
				if err := deps.Remote.EnsureStarted(portNum, !plainHTTP, enroll); err != nil {
					log.Printf("[remote] failed to start: %v", err)
				}
			}
			deps.Remote.KeepConnected(ctx, enroll)
		}()
	}

	select {
	case <-ctx.Done():
		log.Println("[server] shutting down...")
		stopSignals()
		signalShutdown()
		deadline := time.Now().Add(shutdownTimeout)
		if readinessDrainGrace > 0 {
			time.Sleep(readinessDrainGrace)
		}
		shutdownCtx, cancelShutdown := context.WithDeadline(context.Background(), deadline)
		defer cancelShutdown()
		if err := srv.Shutdown(shutdownCtx); err != nil {
			log.Printf("[server] HTTP shutdown: %v", err)
		}
		if err := <-serveErr; err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Printf("[server] HTTP server exit: %v", err)
		}
		remaining := max(time.Until(deadline), time.Second)
		shutdownAll(remaining)
		return nil
	case err := <-serveErr:
		shutdownAll(shutdownTimeout)
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	}
}
