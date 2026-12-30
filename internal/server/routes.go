package server

import (
	"context"
	"embed"
	"io"
	"io/fs"
	"log/slog"

	"github.com/autobutler-org/quark/internal/access"
	"github.com/autobutler-org/quark/internal/admin"
	"github.com/autobutler-org/quark/internal/albums"
	"github.com/autobutler-org/quark/internal/audit"
	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/calendar"
	"github.com/autobutler-org/quark/internal/camera"
	"github.com/autobutler-org/quark/internal/cast"
	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/computers"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/favorites"
	"github.com/autobutler-org/quark/internal/feeds"
	"github.com/autobutler-org/quark/internal/kosync"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/notifications"
	"github.com/autobutler-org/quark/internal/opds"
	"github.com/autobutler-org/quark/internal/opensubsonic"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/reading"
	"github.com/autobutler-org/quark/internal/system"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/gdrive"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/push"
	"github.com/autobutler-org/quark/internal/takeout"

	"github.com/autobutler-org/quark/internal/server/frame"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/sharedlibrary"
	"github.com/autobutler-org/quark/internal/shares"
	"github.com/autobutler-org/quark/internal/sites"
	"github.com/autobutler-org/quark/internal/storage"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/internal/users"
	"github.com/autobutler-org/quark/internal/vault"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/internal/webdav"

	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/transcodeutil"

	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
)

//go:embed public
var public embed.FS

func setupRoutes(engine *gin.Engine, systemCollector *system.Collector, deps *Deps, policies *serverutil.RoutePolicies) error {
	setupRouters(engine, systemCollector, deps, policies)
	return setupStaticRoutes(engine)
}

func setupRouters(engine *gin.Engine, systemCollector *system.Collector, deps *Deps, policies *serverutil.RoutePolicies) huma.API {
	engine.Use(onlyLegacyRoutes)
	api := newHumaAPI(engine)
	// What each account is playing (#4720): reported to the music router, and
	// read by the thumbnail router so a frame can show that one track's cover.
	nowPlaying := music.NewNowPlayingStore()
	storageDeps := storage.Deps{
		Database:      deps.Database,
		EventBus:      deps.EventBus,
		JobQueue:      deps.JobQueue,
		Storage:       deps.StorageService,
		VFSRegistry:   deps.VFSRegistry,
		MultiInstance: deps.MultiInstance,
		SharedHost:    deps.SharedHost,
	}
	// Only a restore from a backup drive reads it, and says so if it is
	// missing.
	storageDeps.DBConfig, _ = db.ConfigFromEnv()
	autoUpdater := deps.ensureAutoUpdater()
	settingsDeps := settings.Deps{
		Database:               deps.Database,
		EventBus:               deps.EventBus,
		NetworkDriveAdvertiser: deps.WebDAVAdvertiser,
		PairDeviceRateLimiter:  deps.PairDeviceRateLimiter,
		Remote:                 deps.Remote,
		Settings:               deps.Settings,
		MultiInstance:          deps.MultiInstance,
		SummaryHealth: func(ctx context.Context) *settings.SummaryHealth {
			if systemCollector == nil {
				return nil
			}
			status := systemCollector.CurrentHealth()
			if deps.Database != nil {
				system.CheckDatabase(ctx, deps.Database.Db, &status)
			}
			var free uint64
			if status.DiskTotalBytes > status.DiskUsedBytes {
				free = status.DiskTotalBytes - status.DiskUsedBytes
			}
			return &settings.SummaryHealth{
				Healthy:        status.Healthy,
				Alerts:         status.Alerts,
				DiskFreeBytes:  free,
				DiskTotalBytes: status.DiskTotalBytes,
			}
		},
		SummaryProtection: func(ctx context.Context) (string, error) {
			return storage.ProtectionLevel(ctx, storageDeps)
		},
		SummaryUpdates: func(ctx context.Context) *settings.SummaryUpdates {
			if autoUpdater == nil {
				return nil
			}
			st := autoUpdater.Status(ctx)
			return &settings.SummaryUpdates{
				Available:     st.Available,
				State:         st.State,
				StagedVersion: st.StagedVersion,
			}
		},
	}
	sharedLibraryDeps := sharedlibrary.Deps{
		Database:     deps.Database,
		EventBus:     deps.EventBus,
		PhotoUnlocks: deps.PhotoUnlocks,
		Settings:     deps.Settings,
		Storage:      deps.StorageService,
		VFSRegistry:  deps.VFSRegistry,
	}

	shareDeps := shares.Deps{
		AuthRateLimiter: deps.AuthRateLimiter,
		Database:        deps.Database,
		EventBus:        deps.EventBus,
		Storage:         deps.StorageService,
		VFSRegistry:     deps.VFSRegistry,
		ZipSlots:        deps.ZipSlots,
	}
	// Expiring public share links are served outside /api, to recipients with no session (#1338).
	shares.Register(engine, shareDeps)

	var beginDirectUpload func() func()
	if deps.UploadSessions != nil {
		beginDirectUpload = deps.UploadSessions.BeginDirectUpload
	}
	albumDeps := albums.Deps{
		AuthRateLimiter:        deps.AuthRateLimiter,
		BeginDirectUpload:      beginDirectUpload,
		Database:               deps.Database,
		EventBus:               deps.EventBus,
		FileIndex:              deps.FileIndex,
		GuestUploadRateLimiter: deps.GuestUploadRateLimiter,
		JobQueue:               deps.JobQueue,
		PhotoUnlocks:           deps.PhotoUnlocks,
		Storage:                deps.StorageService,
		VFSRegistry:            deps.VFSRegistry,
	}
	// Write-only album guest upload links are served outside /api at /u/:token (#4183).
	albums.RegisterGuestUploads(engine, albumDeps)

	remoteURL := func() string {
		if deps.Remote == nil || deps.MultiInstance {
			return ""
		}
		st := deps.Remote.Status()
		if !st.Connected {
			return ""
		}
		return st.RemoteURL
	}

	// WebDAV network-drive access is served outside /api with its own dedicated
	// Basic-auth and transport middleware chain (#3700). It signs in with
	// per-device passwords from the shared device_passwords table (#5438).
	webdavDeps := webdav.Deps{
		Advertiser:   deps.WebDAVAdvertiser,
		Background:   &deps.Background,
		Credentials:  deps.WebDAVCredentials,
		Database:     deps.Database,
		EventBus:     deps.EventBus,
		FileVersions: deps.FileVersions,
		Locks:        deps.WebDAVLocks,
		LoginGuard:   deps.LoginGuard,
		RemoteURL:    remoteURL,
		Settings:     deps.Settings,
		Storage:      deps.StorageService,
		VFSRegistry:  deps.VFSRegistry,
	}
	if webdavDeps.Credentials == nil && deps.Database != nil {
		webdavDeps.Credentials = webdav.NewDevicePasswordVerifier(deps.Database.Queries)
	}
	webdav.Register(engine, webdavDeps)

	opensubsonicDeps := opensubsonic.Deps{
		Database:    deps.Database,
		EventBus:    deps.EventBus,
		IOSemaphore: deps.IOSemaphore,
		LoginGuard:  deps.SubsonicLoginGuard,
		NowPlaying:  nowPlaying,
		Settings:    deps.Settings,
		Storage:     deps.StorageService,
		VFSRegistry: deps.VFSRegistry,
		RemoteURL:   remoteURL,
	}
	// OpenSubsonic music API is served outside /api/v1 at /rest/* behind its
	// own dedicated token+salt / apiKey device-password middleware (#3003).
	opensubsonic.Register(engine, opensubsonicDeps)

	// Every endpoint is mounted here, under /api/v1, and a new one is /api/v1
	// only. /api/v0 answers for the endpoints that existed before the move, for
	// installed clients: legacyAPI serves those listed in legacy_v0_routes.txt
	// from the same /api/v1 routes. Never add a route to that list (#1355).
	group := engine.Group(apiPrefix)
	// Routes not tied to a single drawer app stay accessible to every signed-in
	// account (each handler still enforces its own path, ownership, or admin checks).
	apiRouters := []serverutil.Router{
		access.NewRouter(access.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
			Storage:  deps.StorageService,
		}),
		shares.NewRouter(shareDeps),
		auth.NewRouter(auth.Deps{
			AuthRateLimiter: deps.AuthRateLimiter,
			Certificate:     deps.Certificate,
			Database:        deps.Database,
			EventBus:        deps.EventBus,
			LoginGuard:      deps.LoginGuard,
			QuarkName: func(ctx context.Context) string {
				return system.QuarkName(ctx, deps.HostnameSystem)
			},
			Settings:    deps.Settings,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		system.NewDevicesRouter(system.DevicesDeps{
			Database: deps.Database,
		}),
		system.NewEventsRouter(system.EventsDeps{
			AccessCache: deps.AccessCache,
			Background:  &deps.Background,
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			Presence:    deps.ChatPresence,
			OpenApps:    deps.OpenApps,
			Shutdown:    deps.Shutdown,
			Storage:     deps.StorageService,
		}),
		system.NewDoctorRouter(system.DoctorDeps{
			Doctor: deps.Doctor,
		}),
		system.NewHealthRouter(system.HealthDeps{
			Collector: systemCollector,
			Database:  deps.Database,
			Ready:     deps.Ready,
		}),
		system.NewIdentityRouter(system.IdentityDeps{
			Identity:       deps.Identity,
			HostnameSystem: deps.HostnameSystem,
		}),
		system.NewJobsRouter(system.JobsDeps{
			Database: deps.Database,
			JobQueue: deps.JobQueue,
			Storage:  deps.StorageService,
		}),
		opensubsonic.NewRouter(opensubsonicDeps),
		audit.NewRouter(audit.Deps{Database: deps.Database}),
		notifications.NewRouter(notifications.Deps{
			Database:    deps.Database,
			JobQueue:    deps.JobQueue,
			VFSRegistry: deps.VFSRegistry,
		}),
		push.NewRouter(push.Deps{
			Database: deps.Database,
			RelayURL: deps.PushRelayURL,
		}),
		settings.NewRouter(settingsDeps),
		sharedlibrary.NewSettingsRouter(sharedLibraryDeps),
		storage.NewRouter(storageDeps),
		storage.NewDriveRestoreRouter(storageDeps),
		users.NewRouter(users.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
		system.NewVersionRouter(system.VersionDeps{
			MultiInstance: deps.MultiInstance,
		}),
	}
	for _, r := range apiRouters {
		policies.RegisterRouterHuma(api, group, r)
	}

	// Grantable app routers — wrapped with RequireApp middleware (#4115).
	mountAppRouters := func(apps []string, routers ...serverutil.Router) {
		appGroup := group.Group("", middleware.RequireApp(deps.Database, apps...))
		for _, r := range routers {
			policies.RegisterRouterHuma(api, appGroup, r)
		}
	}

	mountAppRouters(
		[]string{authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides, authutil.AppBooks, authutil.AppMusic, authutil.AppVideos},
		files.NewRouter(files.Deps{
			Background:     &deps.Background,
			Database:       deps.Database,
			DownloadTokens: deps.DownloadTokens,
			EventBus:       deps.EventBus,
			FileIndex:      deps.FileIndex,
			FileVersions:   deps.FileVersions,
			IOSemaphore:    deps.IOSemaphore,
			PhotoUnlocks:   deps.PhotoUnlocks,
			Storage:        deps.StorageService,
			UploadSessions: deps.UploadSessions,
			VFSRegistry:    deps.VFSRegistry,
			ZipSlots:       deps.ZipSlots,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppFiles, authutil.AppSlides},
		files.NewSlidesRouter(files.SlidesDeps{
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppFiles, authutil.AppDocs, authutil.AppSheets, authutil.AppSlides},
		versions.NewRouter(versions.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileVersions: deps.FileVersions,
			JobQueue:     deps.JobQueue,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
	)

	siteDeps := sites.Deps{
		Database:    deps.Database,
		Storage:     deps.StorageService,
		VFSRegistry: deps.VFSRegistry,
	}
	// Published folders are served outside /api, to visitors with no session.
	sites.Register(engine, siteDeps)
	mountAppRouters([]string{authutil.AppFiles}, sites.NewRouter(siteDeps), webdav.NewRouter(webdavDeps))

	mountAppRouters(
		[]string{authutil.AppFiles},
		files.NewPreviewsRouter(files.PreviewsDeps{
			Database:     deps.Database,
			FileVersions: deps.FileVersions,
			IOSemaphore:  deps.IOSemaphore,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		computers.NewRouter(computers.Deps{
			Database:    deps.Database,
			VFSRegistry: deps.VFSRegistry,
		}),
		files.NewTagsRouter(files.TagsDeps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
		}),
		trash.NewRouter(trash.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		gdrive.NewRouter(gdrive.Deps{
			Database:    deps.Database,
			JobQueue:    deps.JobQueue,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
			Service:     deps.GDrive,
		}),
	)

	thumbnailsRouter := thumbnails.NewRouter(thumbnails.Deps{
		Database:     deps.Database,
		IOSemaphore:  deps.IOSemaphore,
		NowPlaying:   nowPlaying,
		PhotoUnlocks: deps.PhotoUnlocks,
		Storage:      deps.StorageService,
		VFSRegistry:  deps.VFSRegistry,
	})
	mountAppRouters(
		[]string{authutil.AppPhotos},
		cast.NewRouter(cast.Deps{
			Database:      deps.Database,
			Manager:       deps.Cast,
			MultiInstance: deps.MultiInstance,
			PhotoUnlocks:  deps.PhotoUnlocks,
			Storage:       deps.StorageService,
			Thumbnails:    thumbnailsRouter,
		}),
		albums.NewRouter(albumDeps),
		favorites.NewRouter(favorites.Deps{
			Database:     deps.Database,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
		}),
		takeout.NewRouter(takeout.Deps{
			Database:    deps.Database,
			JobQueue:    deps.JobQueue,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		photos.NewRouter(photos.Deps{
			Background:   &deps.Background,
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileIndex:    deps.FileIndex,
			IOSemaphore:  deps.IOSemaphore,
			JobQueue:     deps.JobQueue,
			Lensfun:      deps.Lensfun,
			MapPacks:     deps.MapPacks,
			PhotoEdits:   deps.PhotoEdits,
			PhotoIndex:   deps.PhotoIndex,
			PhotoPresets: deps.PhotoPresets,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		sharedlibrary.NewRouter(sharedLibraryDeps),
		photos.NewTagsRouter(photos.TagsDeps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
		}),
	)

	// Files, Photos and Books play music too: a track opened in Files, a
	// slideshow's soundtrack, an audiobook (#5325).
	mountAppRouters(
		[]string{authutil.AppMusic, authutil.AppFiles, authutil.AppPhotos, authutil.AppBooks},
		music.NewRouter(music.Deps{
			Background:   &deps.Background,
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileVersions: deps.FileVersions,
			JobQueue:     deps.JobQueue,
			NowPlaying:   nowPlaying,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		music.NewLyricsLookupRouter(music.LyricsLookupDeps{
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			Settings:    deps.Settings,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppFeeds},
		feeds.NewRouter(feeds.Deps{
			Database:   deps.Database,
			EventBus:   deps.EventBus,
			SyncEngine: deps.FeedSync,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppCalendar},
		calendar.NewRouter(calendar.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
			Settings: deps.Settings,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppChat},
		chat.NewRouter(chat.Deps{
			ChatRateLimiter: deps.ChatRateLimiter,
			Database:        deps.Database,
			EventBus:        deps.EventBus,
			Presence:        deps.ChatPresence,
			Rooms:           deps.ChatRooms,
			MultiInstance:   deps.MultiInstance && !serverutil.VoiceSingleServing(),
		}),
	)

	mountAppRouters(
		[]string{authutil.AppVault},
		vault.NewRouter(vault.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
	)

	opdsDeps := opds.Deps{
		Database:    deps.Database,
		IOSemaphore: deps.IOSemaphore,
		LoginGuard:  deps.OpdsLoginGuard,
		Storage:     deps.StorageService,
		VFSRegistry: deps.VFSRegistry,
		RemoteURL:   remoteURL,
	}
	// OPDS 1.2 (/opds) and OPDS 2.0 (/opds/v2) book catalogs are served outside
	// /api/v1 behind their shared Basic device-password middleware (#4921, #5483).
	opds.Register(engine, opdsDeps)

	kosyncDeps := kosync.Deps{
		Database:    deps.Database,
		LoginGuard:  deps.KosyncLoginGuard,
		Storage:     deps.StorageService,
		VFSRegistry: deps.VFSRegistry,
		RemoteURL:   remoteURL,
	}
	// KOReader Progress sync (kosync) is served outside /api/v1 at /kosync/*
	// behind its own x-auth-user / x-auth-key device-password middleware (#4922).
	kosync.Register(engine, kosyncDeps)

	mountAppRouters(
		[]string{authutil.AppBooks},
		books.NewRouter(books.Deps{
			Database:     deps.Database,
			Dictionaries: deps.BookDictionaries,
			EncodeCover:  photos.EncodeBookCover,
			EventBus:     deps.EventBus,
			FileIndex:    deps.FileIndex,
			IOSemaphore:  deps.IOSemaphore,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		opds.NewRouter(opdsDeps),
		kosync.NewRouter(kosyncDeps),
		reading.NewRouter(reading.Deps{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
	)

	// A book's cover is a thumbnail too (#4888): the handler narrows each
	// file kind to the apps it belongs to.
	mountAppRouters(
		[]string{authutil.AppFiles, authutil.AppPhotos, authutil.AppBooks, authutil.AppMusic, authutil.AppVideos},
		thumbnailsRouter,
	)

	mountAppRouters(
		[]string{authutil.AppFiles, authutil.AppPhotos, authutil.AppBooks, authutil.AppMusic, authutil.AppVideos},
		playback.NewRouter(playback.Deps{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
	)

	mountAppRouters(
		[]string{authutil.AppVideos, authutil.AppFiles, authutil.AppPhotos},
		videos.NewRouter(videos.Deps{
			Database:              deps.Database,
			Edits:                 deps.VideoEdits,
			EventBus:              deps.EventBus,
			JobQueue:              deps.JobQueue,
			PhotoUnlocks:          deps.PhotoUnlocks,
			Storage:               deps.StorageService,
			VFSRegistry:           deps.VFSRegistry,
			ListEmbeddedSubtitles: listEmbeddedSubtitles,
			CountEmbeddedChapters: countEmbeddedChapters,
		}),
	)

	// Admin-only routes — wrapped with RequireAdmin middleware.
	adminGroup := group.Group("", middleware.RequireAdmin(deps.Database))
	adminRouters := []serverutil.Router{
		admin.NewRouter(admin.Deps{
			Certificate: deps.Certificate,
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			QuarkName: func(ctx context.Context) string {
				return system.QuarkName(ctx, deps.HostnameSystem)
			},
			VFSRegistry:   deps.VFSRegistry,
			Settings:      deps.Settings,
			MultiInstance: deps.MultiInstance,
			Updater:       autoUpdater,
		}),
		audit.NewAdminRouter(audit.Deps{Database: deps.Database}),
		system.NewDevicesAdminRouter(system.DevicesDeps{
			Database: deps.Database,
		}),
		system.NewHostnameRouter(system.HostnameDeps{
			EventBus:         deps.EventBus,
			HostnameSystem:   deps.HostnameSystem,
			WebDAVAdvertiser: deps.WebDAVAdvertiser,
		}),
		music.NewAdminRouter(music.AdminDeps{
			JobQueue: deps.JobQueue,
		}),
		music.NewLyricsLookupAdminRouter(music.LyricsLookupAdminDeps{
			Settings: deps.Settings,
		}),
		photos.NewAdminRouter(photos.AdminDeps{
			EventBus:   deps.EventBus,
			JobQueue:   deps.JobQueue,
			MapPacks:   deps.MapPacks,
			PhotoIndex: deps.PhotoIndex,
		}),
		books.NewAdminRouter(books.AdminDeps{
			Dictionaries: deps.BookDictionaries,
			EventBus:     deps.EventBus,
			JobQueue:     deps.JobQueue,
		}),
		settings.NewAdminRouter(settingsDeps),
		sharedlibrary.NewAdminRouter(sharedLibraryDeps),
		system.NewSSHRouter(system.SSHDeps{
			SSHSystem: deps.SSHSystem,
		}),
		system.NewBluetoothRouter(system.BluetoothDeps{
			Bus:      deps.BluetoothBus,
			EventBus: deps.EventBus,
			Limiter:  deps.BluetoothRateLimiter,
		}),
		system.NewUpdatesRouter(system.UpdatesDeps{
			Updater: autoUpdater,
		}),
		storage.NewAdminRouter(storageDeps),
		camera.NewAdminRouter(camera.Deps{
			Database:      deps.Database,
			JobQueue:      deps.JobQueue,
			Storage:       deps.StorageService,
			VFSRegistry:   deps.VFSRegistry,
			MultiInstance: deps.MultiInstance,
			SharedHost:    deps.SharedHost,
		}),
	}
	for _, r := range adminRouters {
		policies.RegisterRouterHuma(api, adminGroup, r)
	}
	return api
}

func setupStaticRoutes(engine *gin.Engine) error {
	// /frame is its own small page, not part of the Flutter build. It is a real route, so the fallback below never sees it.
	frame.Register(engine)
	web, err := fs.Sub(public, "public")
	if err != nil {
		return err
	}
	if _, err := fs.Stat(web, "index.html"); err != nil {
		slog.Warn("No embedded index.html — SPA fallback disabled (dev mode?)")
	}
	engine.NoRoute(serveWebApp(web))
	return nil
}

func listEmbeddedSubtitles(src io.ReaderAt, size int64) ([]transcodeutil.SubtitleTrack, error) {
	subs, err := (playback.ContainerSubtitles{}).ListEmbeddedSubtitles(src, size)
	if err != nil {
		return nil, err
	}
	out := make([]transcodeutil.SubtitleTrack, len(subs))
	for i, s := range subs {
		out[i] = transcodeutil.SubtitleTrack{
			Language: s.Language,
			Label:    s.Label,
			Codec:    s.Codec,
		}
	}
	return out, nil
}

func countEmbeddedChapters(src io.ReaderAt, size int64) (int, error) {
	chapters, err := (playback.ContainerChapters{}).ReadEmbeddedChapters(src, size)
	if err != nil {
		return 0, err
	}
	return len(chapters), nil
}
