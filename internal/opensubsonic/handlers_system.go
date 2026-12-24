package opensubsonic

// cspell:ignore formPost apiKeyAuthentication tokenInfo

import (
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

func (h *handler) handlePing(c *gin.Context) {
	h.writeOK(c, nil)
}

func (h *handler) handleGetLicense(c *gin.Context) {
	h.writeOK(c, func(r *response) {
		r.License = &licenseBody{Valid: true}
	})
}

func (h *handler) handleGetOpenSubsonicExtensions(c *gin.Context) {
	h.writeOK(c, func(r *response) {
		r.Extensions = []extension{
			{Name: "formPost", Versions: []int{1}},
			{Name: "apiKeyAuthentication", Versions: []int{1}},
		}
	})
}

func (h *handler) handleTokenInfo(c *gin.Context) {
	if requestAuthMode(c) != authModeAPIKey {
		h.writeError(c, errCodeInvalidAPIKey, "API key authentication is required for tokenInfo")
		return
	}
	username, _ := ctxutil.Get[string](c, "username")
	h.writeOK(c, func(r *response) {
		r.TokenInfo = &tokenInfoBody{Username: username}
	})
}
