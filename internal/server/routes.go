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
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/healthutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"

	"github.com/gin-gonic/gin"
)

//go:embed public
var public embed.FS

func setupRoutes(engine *gin.Engine, systemCollector *healthutil.Collector, deps deputil.Dependencies) error {
	setupRouters(engine, systemCollector, deps)
	return setupStaticRoutes(engine)
}

func setupRouters(engine *gin.Engine, systemCollector *healthutil.Collector, deps deputil.Dependencies) {
	group := engine.Group("/api/v0")
	apiRouters := []serverutil.Router{
		v0_access.NewRouter(),
		v0_auth.NewRouter(),
		v0_books.NewRouter(),
		v0_calendar.NewRouter(),
		v0_chat.NewRouter(),
		v0_files.NewRouter(),
		v0_files.NewSlidesRouter(),
		v0_devices.NewRouter(),
		v0_events.NewRouter(),
		v0_health.NewRouter(systemCollector),
		v0_jobs.NewRouter(),
		v0_music.NewRouter(),
		v0_notifications.NewRouter(),
		v0_albums.NewRouter(),
		v0_favorites.NewRouter(),
		v0_feeds.NewRouter(),
		v0_photos.NewRouter(),
		v0_playback.NewRouter(),
		v0_previews.NewRouter(),
		v0_settings.NewRouter(),
		v0_storage.NewRouter(),
		v0_tags.NewRouter(),
		v0_thumbnails.NewRouter(),
		v0_trash.NewRouter(),
		v0_users.NewRouter(),
		v0_vault.NewRouter(),
		v0_version.NewRouter(),
		v0_versions.NewRouter(),
		v0_videos.NewRouter(),
	}
	for _, r := range apiRouters {
		serverutil.RegisterRouterWithGroup(group, r)
	}

	// Admin-only routes — wrapped with RequireAdmin middleware.
	adminGroup := group.Group("", middleware.RequireAdmin(deps))
	serverutil.RegisterRouterWithGroup(adminGroup, v0_admin.NewRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_devices.NewAdminRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_hostname.NewRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_music.NewAdminRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_photos.NewAdminRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_settings.NewAdminRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_ssh.NewRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_storage.NewAdminRouter())
	serverutil.RegisterRouterWithGroup(adminGroup, v0_version.NewAdminRouter())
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
