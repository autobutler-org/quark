package serverutil

import (
	"testing"
)

func TestServerPorts(t *testing.T) {
	cases := []struct {
		name   string
		envKey string
		envVal string
		fn     func() int
		want   int
	}{
		{"http default", "PORT", "", ServerPort, 8080},
		{"http from env", "PORT", "9090", ServerPort, 9090},
		{"http invalid env", "PORT", "not-a-number", ServerPort, 8080},
		{"https default", "HTTPS_PORT", "", ServerHttpsPort, 443},
		{"https from env", "HTTPS_PORT", "8443", ServerHttpsPort, 8443},
		{"https invalid env", "HTTPS_PORT", "bad", ServerHttpsPort, 443},
		{"cast default", "QUARK_CAST_PORT", "", CastPort, DefaultCastPort},
		{"cast from env", "QUARK_CAST_PORT", "41999", CastPort, 41999},
		{"cast invalid env", "QUARK_CAST_PORT", "bad", CastPort, DefaultCastPort},
		{"cast out of range", "QUARK_CAST_PORT", "70000", CastPort, DefaultCastPort},
		{"voice default", "QUARK_VOICE_PORT", "", VoicePort, DefaultVoicePort},
		{"voice from env", "QUARK_VOICE_PORT", "42000", VoicePort, 42000},
		{"voice out of range", "QUARK_VOICE_PORT", "0", VoicePort, DefaultVoicePort},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv(tc.envKey, tc.envVal)
			if got := tc.fn(); got != tc.want {
				t.Errorf("%s = %d; want %d", tc.name, got, tc.want)
			}
		})
	}
}

func TestVoiceSingleServing(t *testing.T) {
	for value, want := range map[string]bool{"": false, "false": false, "yes please": false, "true": true, " 1 ": true} {
		t.Setenv("QUARK_VOICE_SINGLE_SERVING", value)
		if got := VoiceSingleServing(); got != want {
			t.Errorf("VoiceSingleServing() with %q = %v; want %v", value, got, want)
		}
	}
}

func TestVoiceAddress(t *testing.T) {
	for value, want := range map[string]string{"": "", "  ": "", " quark.example.com ": "quark.example.com", "203.0.113.7": "203.0.113.7"} {
		t.Setenv("QUARK_VOICE_ADDRESS", value)
		if got := VoiceAddress(); got != want {
			t.Errorf("VoiceAddress() with %q = %q; want %q", value, got, want)
		}
	}
}

func TestSetServingAddr_AndRead(t *testing.T) {
	// Reset after test to avoid polluting other tests in the same process.
	t.Cleanup(func() { SetServingAddr(0, false) })

	SetServingAddr(7443, true)

	if got := ServingPort(); got != 7443 {
		t.Errorf("ServingPort() = %d; want 7443", got)
	}
	if !ServingTLS() {
		t.Error("ServingTLS() = false; want true")
	}
}

func TestServingPort_FallbackToHttpsWhenTLS(t *testing.T) {
	t.Cleanup(func() { SetServingAddr(0, false) })
	t.Setenv("HTTPS_PORT", "443")

	// Simulate server not yet started (port=0) but TLS mode set.
	SetServingAddr(0, true)

	if got := ServingPort(); got != 443 {
		t.Errorf("ServingPort() = %d; want 443 (HTTPS fallback)", got)
	}
}

func TestServingPort_FallbackToHttpWhenNoTLS(t *testing.T) {
	t.Cleanup(func() { SetServingAddr(0, false) })
	t.Setenv("PORT", "8080")

	SetServingAddr(0, false)

	if got := ServingPort(); got != 8080 {
		t.Errorf("ServingPort() = %d; want 8080 (HTTP fallback)", got)
	}
}

func TestListenAddress(t *testing.T) {
	cases := []struct {
		name    string
		env     string
		want    string
		wantErr bool
	}{
		{"unset is every interface", "", "", false},
		{"blank is every interface", "  ", "", false},
		{"loopback", "127.0.0.1", "127.0.0.1", false},
		{"surrounding space", " 192.168.1.5 ", "192.168.1.5", false},
		{"IPv6", "::1", "::1", false},
		{"host name", "localhost", "", true},
		{"address with a port", "127.0.0.1:8080", "", true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv(ListenAddressEnv, tc.env)
			got, err := ListenAddress()
			if (err != nil) != tc.wantErr {
				t.Fatalf("ListenAddress() error = %v; wantErr %v", err, tc.wantErr)
			}
			if got != tc.want {
				t.Errorf("ListenAddress() = %q; want %q", got, tc.want)
			}
		})
	}
}
