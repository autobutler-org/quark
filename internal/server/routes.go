package server

import (
	"embed"
	"io/fs"
	"log/slog"

	v0_access "github.com/autobutler-org/quark/internal/server/api/v0/access"
	v0_admin "github.com/autobutler-org/quark/internal/server/api/v0/admin"
	v0_albums "github.com/autobutler-org/quark/internal/server/api/v0/albums"
	v0_auth "github.com/autobutler-org/quark/internal/server/api/v0/auth"
	v0_books "github.com/autobutler-org/quark/internal/server/api/v0/books"
	v0_calendar "github.com/autobutler-org/quark/internal/server/api/v0/calendar"
	v0_chat "github.com/autobutler-org/quark/internal/server/api/v0/chat"
	v0_devices "github.com/autobutler-org/quark/internal/server/api/v0/devices"
	v0_events "github.com/autobutler-org/quark/internal/server/api/v0/events"
	v0_favorites "github.com/autobutler-org/quark/internal/server/api/v0/favorites"
	v0_feeds "github.com/autobutler-org/quark/internal/server/api/v0/feeds"
	v0_files "github.com/autobutler-org/quark/internal/server/api/v0/files"
	v0_health "github.com/autobutler-org/quark/internal/server/api/v0/health"
	v0_hostname "github.com/autobutler-org/quark/internal/server/api/v0/hostname"
	v0_jobs "github.com/autobutler-org/quark/internal/server/api/v0/jobs"
	v0_music "github.com/autobutler-org/quark/internal/server/api/v0/music"
	v0_notifications "github.com/autobutler-org/quark/internal/server/api/v0/notifications"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	v0_playback "github.com/autobutler-org/quark/internal/server/api/v0/playback"
	v0_previews "github.com/autobutler-org/quark/internal/server/api/v0/previews"
	v0_settings "github.com/autobutler-org/quark/internal/server/api/v0/settings"
	v0_ssh "github.com/autobutler-org/quark/internal/server/api/v0/ssh"
	v0_storage "github.com/autobutler-org/quark/internal/server/api/v0/storage"
	v0_tags "github.com/autobutler-org/quark/internal/server/api/v0/tags"
	v0_thumbnails "github.com/autobutler-org/quark/internal/server/api/v0/thumbnails"
	v0_trash "github.com/autobutler-org/quark/internal/server/api/v0/trash"
	v0_users "github.com/autobutler-org/quark/internal/server/api/v0/users"
	v0_vault "github.com/autobutler-org/quark/internal/server/api/v0/vault"
	v0_version "github.com/autobutler-org/quark/internal/server/api/v0/version"
	v0_versions "github.com/autobutler-org/quark/internal/server/api/v0/versions"
	v0_videos "github.com/autobutler-org/quark/internal/server/api/v0/videos"
	"github.com/autobutler-org/quark/internal/server/frame"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/pkg/util/healthutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
)

//go:embed public
var public embed.FS

func setupRoutes(engine *gin.Engine, systemCollector *healthutil.Collector, deps *Deps, policies *serverutil.RoutePolicies) error {
	setupRouters(engine, systemCollector, deps, policies)
	return setupStaticRoutes(engine)
}

func setupRouters(engine *gin.Engine, systemCollector *healthutil.Collector, deps *Deps, policies *serverutil.RoutePolicies) huma.API {
	api := newHumaAPI(engine)
	storageDeps := v0_storage.Deps{
		Database:    deps.Database,
		EventBus:    deps.EventBus,
		JobQueue:    deps.JobQueue,
		Storage:     deps.StorageService,
		VFSRegistry: deps.VFSRegistry,
	}
	settingsDeps := v0_settings.Deps{
		Database:              deps.Database,
		EventBus:              deps.EventBus,
		PairDeviceRateLimiter: deps.PairDeviceRateLimiter,
		Remote:                deps.Remote,
		Settings:              deps.Settings,
	}

	group := engine.Group("/api/v0")
	apiRouters := []serverutil.Router{
		v0_access.NewRouter(v0_access.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
			Storage:  deps.StorageService,
		}),
		v0_auth.NewRouter(v0_auth.Deps{
			AuthRateLimiter: deps.AuthRateLimiter,
			Database:        deps.Database,
			EventBus:        deps.EventBus,
			LoginGuard:      deps.LoginGuard,
			Settings:        deps.Settings,
			Storage:         deps.StorageService,
			VFSRegistry:     deps.VFSRegistry,
		}),
		v0_books.NewRouter(v0_books.Deps{
			Database:    deps.Database,
			FileIndex:   deps.FileIndex,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		v0_calendar.NewRouter(v0_calendar.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
		v0_chat.NewRouter(v0_chat.Deps{
			ChatRateLimiter: deps.ChatRateLimiter,
			Database:        deps.Database,
			EventBus:        deps.EventBus,
		}),
		v0_files.NewRouter(v0_files.Deps{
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
		v0_files.NewSlidesRouter(v0_files.SlidesDeps{
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		v0_devices.NewRouter(v0_devices.Deps{
			Database: deps.Database,
		}),
		v0_events.NewRouter(v0_events.Deps{
			AccessCache: deps.AccessCache,
			Database:    deps.Database,
			EventBus:    deps.EventBus,
			Storage:     deps.StorageService,
		}),
		v0_health.NewRouter(v0_health.Deps{
			Collector: systemCollector,
			Database:  deps.Database,
		}),
		v0_jobs.NewRouter(v0_jobs.Deps{
			Database: deps.Database,
			JobQueue: deps.JobQueue,
			Storage:  deps.StorageService,
		}),
		v0_music.NewRouter(v0_music.Deps{
			Database: deps.Database,
			JobQueue: deps.JobQueue,
			Storage:  deps.StorageService,
		}),
		v0_notifications.NewRouter(v0_notifications.Deps{
			Database: deps.Database,
		}),
		v0_albums.NewRouter(v0_albums.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileIndex:    deps.FileIndex,
			JobQueue:     deps.JobQueue,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		v0_favorites.NewRouter(v0_favorites.Deps{
			Database:     deps.Database,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
		}),
		v0_feeds.NewRouter(v0_feeds.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
		v0_photos.NewRouter(v0_photos.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileIndex:    deps.FileIndex,
			IOSemaphore:  deps.IOSemaphore,
			JobQueue:     deps.JobQueue,
			PhotoEdits:   deps.PhotoEdits,
			PhotoPresets: deps.PhotoPresets,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		v0_playback.NewRouter(v0_playback.Deps{
			Database:    deps.Database,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		v0_previews.NewRouter(v0_previews.Deps{
			Database:    deps.Database,
			IOSemaphore: deps.IOSemaphore,
			Storage:     deps.StorageService,
			VFSRegistry: deps.VFSRegistry,
		}),
		v0_settings.NewRouter(settingsDeps),
		v0_storage.NewRouter(storageDeps),
		v0_tags.NewRouter(v0_tags.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
		}),
		v0_thumbnails.NewRouter(v0_thumbnails.Deps{
			Database:     deps.Database,
			IOSemaphore:  deps.IOSemaphore,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		v0_trash.NewRouter(v0_trash.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		v0_users.NewRouter(v0_users.Deps{
			EventBus: deps.EventBus,
		}),
		v0_vault.NewRouter(v0_vault.Deps{
			Database: deps.Database,
			EventBus: deps.EventBus,
		}),
		v0_version.NewRouter(),
		v0_versions.NewRouter(v0_versions.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			FileVersions: deps.FileVersions,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
		v0_videos.NewRouter(v0_videos.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			JobQueue:     deps.JobQueue,
			PhotoUnlocks: deps.PhotoUnlocks,
			Storage:      deps.StorageService,
			VFSRegistry:  deps.VFSRegistry,
		}),
	}
	for _, r := range apiRouters {
		policies.RegisterRouterHuma(api, group, r)
	}

	// Admin-only routes — wrapped with RequireAdmin middleware.
	adminGroup := group.Group("", middleware.RequireAdmin(deps.Database))
	adminRouters := []serverutil.Router{
		v0_admin.NewRouter(v0_admin.Deps{
			Database:     deps.Database,
			EventBus:     deps.EventBus,
			RepairSystem: deps.RepairSystem,
			VFSRegistry:  deps.VFSRegistry,
			Settings:     deps.Settings,
		}),
		v0_devices.NewAdminRouter(v0_devices.Deps{
			Database: deps.Database,
		}),
		v0_hostname.NewRouter(v0_hostname.Deps{
			EventBus:       deps.EventBus,
			HostnameSystem: deps.HostnameSystem,
		}),
		v0_music.NewAdminRouter(v0_music.AdminDeps{
			JobQueue: deps.JobQueue,
		}),
		v0_photos.NewAdminRouter(v0_photos.AdminDeps{
			EventBus:   deps.EventBus,
			PhotoIndex: deps.PhotoIndex,
		}),
		v0_settings.NewAdminRouter(settingsDeps),
		v0_ssh.NewRouter(v0_ssh.Deps{
			SSHSystem: deps.SSHSystem,
		}),
		v0_storage.NewAdminRouter(storageDeps),
		v0_version.NewAdminRouter(),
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
