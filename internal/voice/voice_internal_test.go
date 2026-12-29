package voice

import (
	"encoding/base64"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/chat"
)

func TestToken(t *testing.T) {
	t.Parallel()
	now := time.Now()
	video := grant{RoomJoin: true, Room: "7", CanSubscribe: true, CanPublishSources: []string{"microphone"}}
	token := sign("secret", "3:00", video, now)

	c, err := verify("secret", token, now)
	if err != nil || c.Subject != "3:00" || !c.Video.RoomJoin || c.Video.Room != "7" || c.Video.CanPublish {
		t.Errorf("verify = %+v, %v", c, err)
	}
	if _, err := verify("secret", token, now.Add(tokenLife)); err == nil {
		t.Error("a token still opened its room after a minute")
	}
	parts := strings.Split(token, ".")
	payload, _ := base64.RawURLEncoding.DecodeString(parts[1])
	// LiveKit reads each of these as allowed when it is missing.
	for _, denied := range []string{`"canPublish":false`, `"canPublishData":false`} {
		if !strings.Contains(string(payload), denied) {
			t.Errorf("payload %s does not say %s", payload, denied)
		}
	}
	edited := base64.RawURLEncoding.EncodeToString([]byte(strings.Replace(string(payload), `"room":"7"`, `"room":"8"`, 1)))
	for name, bad := range map[string]string{
		"another secret": sign("other", "3:00", video, now),
		"another room":   parts[0] + "." + edited + "." + parts[2],
		"no signature":   parts[0] + "." + parts[1] + ".",
		"no dots":        "token",
		"empty":          "",
	} {
		if _, err := verify("secret", bad, now); err == nil {
			t.Errorf("verify accepted a token with %s", name)
		}
	}
}

func TestParseJoin(t *testing.T) {
	t.Parallel()
	join := chat.RoomJoin{ChannelID: 7, UserID: 3, JoinID: base64.StdEncoding.EncodeToString(make([]byte, chat.JoinIDBytes))}
	if who := identity(join); who != "3:"+strings.Repeat("00", chat.JoinIDBytes) {
		t.Errorf("identity = %q", who)
	}
	if got, ok := parseJoin(roomName(join.ChannelID), identity(join)); !ok || got != join {
		t.Errorf("parseJoin = %+v, %v, want %+v", got, ok, join)
	}
	for _, bad := range [][2]string{{"x", identity(join)}, {"7", "3"}, {"7", "3:00"}, {"7", "x:" + strings.Repeat("00", chat.JoinIDBytes)}, {"", ""}} {
		if got, ok := parseJoin(bad[0], bad[1]); ok {
			t.Errorf("parseJoin(%q, %q) = %+v, want it refused", bad[0], bad[1], got)
		}
	}
}

func TestSupported(t *testing.T) {
	t.Parallel()
	for out, want := range map[string]bool{
		"livekit-server version 1.14.1\n": true,
		"livekit-server version 1.14.0\n": false,
		"livekit-server version 1.9.12\n": false,
		"livekit-server version 1.15.0\n": true,
		"livekit-server version 2.0.0\n":  false,
		"something else":                  false,
	} {
		if _, ok := supported(out); ok != want {
			t.Errorf("supported(%q) = %v, want %v", out, ok, want)
		}
	}
}
