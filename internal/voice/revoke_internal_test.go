package voice

import (
	"io"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/testkit"
)

// faults stands between Quark and LiveKit, and answers calls of one method
// itself.
type faults struct {
	http.RoundTripper
	method string
	// answer is the status to give the nth call, from 0, or 0 to pass it on.
	answer func(n int) int

	mu sync.Mutex
	// bodies is what each call of method asked for.
	bodies []string
}

// inject puts faults in front of LiveKit. Call it before making the Quark,
// which has to be gone before this is undone.
func inject(t *testing.T, method string, answer func(n int) int) *faults {
	t.Helper()
	f := &faults{RoundTripper: client.Transport, method: method, answer: answer}
	client.Transport = f
	t.Cleanup(func() { client.Transport = f.RoundTripper })
	return f
}

func (f *faults) RoundTrip(r *http.Request) (*http.Response, error) {
	if !strings.HasSuffix(r.URL.Path, "/"+f.method) {
		return f.RoundTripper.RoundTrip(r)
	}
	raw, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, err
	}
	r = r.Clone(r.Context())
	r.Body = io.NopCloser(strings.NewReader(string(raw)))
	f.mu.Lock()
	n := len(f.bodies)
	f.bodies = append(f.bodies, string(raw))
	f.mu.Unlock()
	if status := f.answer(n); status != 0 {
		return &http.Response{StatusCode: status, Body: http.NoBody, Request: r}, nil
	}
	return f.RoundTripper.RoundTrip(r)
}

func (f *faults) asked() []string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]string(nil), f.bodies...)
}

// TestServer_RevokeRetries has LiveKit fail to remove carol, or to take away
// her right to talk (#6017). It is stopped only when it goes on failing.
func TestServer_RevokeRetries(t *testing.T) {
	const passOn = 0
	for _, method := range []string{"RemoveParticipant", "UpdateParticipant"} {
		for name, then := range map[string]int{"then works": passOn, "then has no such person": http.StatusNotFound, "keeps failing": http.StatusServiceUnavailable} {
			t.Run(method+" "+name, func(t *testing.T) {
				f := inject(t, method, func(n int) int {
					if n == 0 {
						return http.StatusServiceUnavailable
					}
					return then
				})
				q := newLiveQuark(t)
				plans := q.channel("plans", talks...)
				bob, _ := q.enter(plans, "bob")
				carol, _ := q.enter(plans, "carol")
				q.connected(plans, "bob")
				q.connected(plans, "carol")
				bob.talk("bob")
				carol.hears("bob")
				carol.talk("carol")
				bob.hears("carol")
				lk := q.voice.current()

				if method == "UpdateParticipant" {
					q.allow(plans, listens...)
				} else {
					q.expect(http.StatusNoContent, http.MethodPost, "/chat/channels/"+roomName(plans)+"/room/remove", "bob",
						map[string]any{"userId": q.users["carol"], "joinId": joinIDOf("carol")}, nil)
				}

				if then == http.StatusServiceUnavailable {
					select {
					case <-lk.done:
					case <-time.After(10 * time.Second):
						t.Fatal("LiveKit still runs, with carol's access unchanged")
					}
					if n := len(f.asked()); n < 3 {
						t.Errorf("LiveKit was stopped after %d tries", n)
					}
					return
				}
				testkit.Eventually(t, 5*time.Second, func() bool { return len(f.asked()) == 2 })
				if then == passOn {
					bob.silent()
				} else {
					time.Sleep(revokeWithin)
				}
				select {
				case <-lk.done:
					t.Error("LiveKit was stopped")
				case <-bob.ended:
					t.Error("bob was cut off")
				default:
				}
				if n := len(f.asked()); n != 2 {
					t.Errorf("LiveKit was asked %d times, want 2", n)
				}
			})
		}
	}
}

// TestServer_RevokeSlow has LiveKit sit on a change of carol's access. Bob
// leaves and joins meanwhile, and carol ends with the access she has by then
// rather than the one LiveKit was asked for first.
func TestServer_RevokeSlow(t *testing.T) {
	release := make(chan struct{})
	free := sync.OnceFunc(func() { close(release) })
	f := inject(t, "UpdateParticipant", func(n int) int {
		if n == 0 {
			select {
			case <-release:
			case <-time.After(callTimeout):
			}
			return http.StatusServiceUnavailable
		}
		return 0
	})
	q := newLiveQuark(t)
	t.Cleanup(free)
	plans := q.channel("plans", talks...)
	q.enter(plans, "bob")
	q.enter(plans, "carol")
	q.connected(plans, "carol")

	q.allow(plans, listens...)
	testkit.Eventually(t, 5*time.Second, func() bool { return len(f.asked()) == 1 })
	began := time.Now()
	q.leave(plans, "bob")
	bob, _ := q.enter(plans, "bob")
	q.allow(plans, talks...)
	testkit.Eventually(t, 5*time.Second, func() bool {
		canTalk, _ := q.rooms.Holds(q.joinOf(plans, "carol"))
		return canTalk
	})
	if took := time.Since(began); took > callTimeout/2 {
		t.Errorf("the others waited %s on carol", took)
	}
	free()
	testkit.Eventually(t, 5*time.Second, func() bool { return len(f.asked()) >= 3 })
	time.Sleep(revokeWithin / 2)
	for i, body := range f.asked()[1:] {
		if !strings.Contains(body, `"canPublish":true`) {
			t.Errorf("call %d asked for %s, want carol to talk", i+1, body)
		}
	}
	select {
	case <-bob.ended:
		t.Error("bob was cut off")
	default:
	}
}
