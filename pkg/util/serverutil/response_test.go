package serverutil_test

import (
	"fmt"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

func TestConvenienceConstructors(t *testing.T) {
	testErr := fmt.Errorf("test error")

	tests := []struct {
		name      string
		resp      *serverutil.Response
		wantCode  int
		wantError bool
	}{
		{"Ok", serverutil.Ok(), http.StatusOK, false},
		{"Accepted", serverutil.Accepted(), http.StatusAccepted, false},
		{"BadRequest", serverutil.BadRequest(testErr), http.StatusBadRequest, true},
		{"Unauthorized", serverutil.Unauthorized(testErr), http.StatusUnauthorized, true},
		{"NotFound", serverutil.NotFound(testErr), http.StatusNotFound, true},
		{"InternalServerError", serverutil.InternalServerError(testErr), http.StatusInternalServerError, true},
		{"ServiceUnavailable", serverutil.ServiceUnavailable(testErr), http.StatusServiceUnavailable, true},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if tt.resp.StatusCode != tt.wantCode {
				t.Errorf("expected StatusCode %d, got %d", tt.wantCode, tt.resp.StatusCode)
			}
			if tt.resp.ContentType != serverutil.ContentTypeJSON {
				t.Errorf("expected ContentType %s, got %s", serverutil.ContentTypeJSON, tt.resp.ContentType)
			}
			if tt.wantError && tt.resp.Error == nil {
				t.Error("expected Error to be set")
			}
			if !tt.wantError && tt.resp.Error != nil {
				t.Errorf("expected nil Error, got %v", tt.resp.Error)
			}
			if tt.resp.Data != nil {
				t.Errorf("expected nil Data, got %v", tt.resp.Data)
			}
		})
	}
}
