package v0_settings

import (
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// RemoteAccessRequest is the optional body of an enable. An empty body, or an
// empty authKey, means the Quark fetches its own key.
type RemoteAccessRequest struct {
	// AuthKey overrides the provisioned pre-auth key. It is used only when the
	// Quark has no tailnet enrollment to reuse.
	AuthKey string `json:"authKey,omitempty"`
}

type RemoteAccessResponse struct {
	// Enabled is true only when an admin turned remote access on and setup
	// enrolled this Quark. A stored flag from before that enrollment is not
	// enough (#3611).
	Enabled bool `json:"enabled"`
	// NeedsSetup is true when that stored flag is on but enrollment never
	// finished. The client offers the setup sheet and does not show remote
	// access as on. Nothing here turns it on.
	NeedsSetup bool `json:"needsSetup,omitempty"`
	// Connected is true only once the node has joined the tailnet.
	Connected bool `json:"connected"`
	// RemoteURL is set only when Connected.
	RemoteURL string `json:"remoteUrl,omitempty"`
	// Error is the last start failure, a diagnostic for the log reader rather
	// than copy for a user.
	Error string `json:"error,omitempty"`
	// Household is the Headscale user this Quark enrolled into, set whenever
	// it has enrolled, on or off. The household token is never returned (#4543).
	Household string `json:"household,omitempty"`
	// NodeName is this Quark's node on the tailnet, set alongside Household.
	NodeName string `json:"nodeName,omitempty"`
}

// PairDeviceResponse is what a device needs to join the Quark's household
// and reach the Quark (#2359).
type PairDeviceResponse struct {
	// AuthKey is a single-use Headscale pre-auth key in the Quark's household.
	AuthKey string `json:"authKey"`
	// ControlURL is the Headscale server the device registers with.
	ControlURL string `json:"controlUrl"`
	// QuarkAddress is the Quark's URL on the tailnet.
	QuarkAddress string `json:"quarkAddress"`
}

// PublicSettingsResponse is what GET /settings/public tells someone with no
// session. It is an allowlist: a field is added here on purpose, never by
// serializing settingsutil.Settings, which holds the household token and the
// device id.
type PublicSettingsResponse struct {
	// ThemeColor is the Quark's theme color, or empty when no admin has chosen.
	ThemeColor string `json:"themeColor"`
}

// ListFeaturesResponse is the empty list GET /settings/features answers with
// for client compatibility after all beta feature flags retired (#4596).
type ListFeaturesResponse struct {
	Features []any `json:"features"`
}

type router struct {
	deps Deps
}

func (r *router) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/settings/remote-access", r.getRemoteAccess),
		serverutil.ApiRoute("POST", "/settings/remote-access/devices", r.pairDevice),
		serverutil.ApiRoute("GET", "/settings/features", r.listFeatures),
		serverutil.ApiRoute("GET", "/settings/public", r.getPublicSettings, serverutil.WithAuthExempt()),
		serverutil.ApiRoute("GET", "/settings/me", r.getMySettings),
		serverutil.ApiRoute("PUT", "/settings/me", r.updateMySettings),
		serverutil.ApiRoute("GET", "/settings/photo-map", r.getPhotoMap),
	}, routeOps)
}

// adminRouter holds the routes that change appliance-wide settings or the
// Quark's network exposure.
type adminRouter struct {
	deps Deps
}

func (r *adminRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("POST", "/settings/remote-access", r.enableRemoteAccess),
		serverutil.ApiRoute("DELETE", "/settings/remote-access", r.disableRemoteAccess),
		serverutil.ApiRoute("GET", "/settings/remote-access/paths", r.getRemoteAccessPaths),
		serverutil.ApiRoute("PUT", "/settings/access-requests", r.updateAccessRequests),
		serverutil.ApiRoute("PUT", "/settings/features/:key", r.updateFeature),
		serverutil.ApiRoute("PUT", "/settings/theme-color", r.updateThemeColor),
		serverutil.ApiRoute("PUT", "/settings/photo-map", r.updatePhotoMapDefaults),
	}, routeOps)
}

// accessRequestsSetting is whether the sign-in page takes account requests.
// A pointer, so a body that leaves it out is refused rather than read as off.
type accessRequestsSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// featureSetting is whether a feature flag is on. A pointer, so a body that
// leaves it out is refused rather than read as off.
type featureSetting struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

// themeColorSetting is the Quark's theme color. A pointer, so a body that leaves it
// out is refused rather than read as clearing it.
type themeColorSetting struct {
	ThemeColor *string `json:"themeColor" binding:"required"`
}

// photoMapDefaultsSetting is the photo map's admin defaults. Pointers, so a
// body that leaves one out is refused rather than read as off.
type photoMapDefaultsSetting struct {
	Enabled              *bool `json:"enabled" binding:"required"`
	OpenStreetMapAllowed *bool `json:"openStreetMapAllowed" binding:"required"`
}
