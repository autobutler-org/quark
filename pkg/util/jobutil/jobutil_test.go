package jobutil

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

const (
	testKind    = "test"
	testTimeout = 5 * time.Second
	// testHeartbeat is how often a test's queue beats and polls, so a test of
	// what a beat does need not wait ten seconds for one.
	testHeartbeat = 10 * time.Millisecond
)

// fakeHandler reports the configured progress, then blocks until the test
// releases it or the job's context is canceled.
type fakeHandler struct {
	progress []float64
	started  chan json.RawMessage
	release  chan error
	canceled chan struct{}
}

func (f *fakeHandler) run(ctx context.Context, params json.RawMessage, report func(float64)) error {
	f.started <- params
	for _, p := range f.progress {
		report(p)
	}
	select {
	case <-ctx.Done():
		f.canceled <- struct{}{}
		return ctx.Err()
	case err := <-f.release:
		return err
	}
}

type harness struct {
	pgURL    string
	database *db.DatabaseSqlc
	queue    *Queue
	fake     *fakeHandler
	events   <-chan eventbus.Event
}

func newHarness(t *testing.T, progress ...float64) harness {
	t.Helper()
	pgURL := dbtest.PostgresURL(t)
	database, err := db.ConnectToPostgres(pgURL)
	if err != nil {
		t.Fatalf("connect to PostgreSQL: %v", err)
	}
	t.Cleanup(func() { database.Db.Close() })
	h := newInstance(t, database, progress...)
	h.pgURL = pgURL
	return h
}

// newInstance is one Quark process over database: a queue with an event bus
// and a handler of its own.
func newInstance(t *testing.T, database *db.DatabaseSqlc, progress ...float64) harness {
	t.Helper()
	bus := eventbus.New()
	events, unsub := bus.Subscribe("jobutil-test")
	t.Cleanup(unsub)
	fake := &fakeHandler{
		progress: progress,
		started:  make(chan json.RawMessage, 8),
		release:  make(chan error, 8),
		canceled: make(chan struct{}, 8),
	}
	queue := NewQueue(NewQueueParams{Database: database, EventBus: bus})
	queue.heartbeatInterval = testHeartbeat
	queue.Register(RegisterParams{Kind: testKind, Handler: Handler{
		Run: fake.run,
		Validate: func(params json.RawMessage) error {
			if strings.Contains(string(params), "gone") {
				return errors.New("input is gone")
			}
			return nil
		},
	}})
	return harness{database: database, queue: queue, fake: fake, events: events}
}

func (h harness) reset(t *testing.T) {
	t.Helper()
	if _, err := h.database.Db.Exec(`DELETE FROM jobs`); err != nil {
		t.Fatalf("reset jobs: %v", err)
	}
}

// peer is a second instance on the same PostgreSQL schema through a pool of its own.
func (h harness) peer(t *testing.T) harness {
	t.Helper()
	database, err := db.ConnectToPostgres(h.pgURL)
	if err != nil {
		t.Fatalf("connect peer to PostgreSQL: %v", err)
	}
	t.Cleanup(func() { database.Db.Close() })
	p := newInstance(t, database)
	p.pgURL = h.pgURL
	return p
}

// orphan leaves what an instance that died mid-job leaves behind: a row
// running its attempt-th run under an owner that stopped beating an hour ago.
func (h harness) orphan(t *testing.T, n int, attempt int64) db.Job {
	t.Helper()
	ctx := context.Background()
	row, err := h.database.Queries.CreateJob(ctx, db.CreateJobParams{Kind: testKind, Name: "orphan", Params: fmt.Sprintf(`{"n":%d}`, n)})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Queries.ClaimJob(ctx, db.ClaimJobParams{Owner: "dead", ID: row.ID, LaneLimit: 1}); err != nil {
		t.Fatal(err)
	}
	h.stopBeating(t, row.ID, attempt)
	return row
}

func (h harness) stopBeating(t *testing.T, id, attempts int64) {
	t.Helper()
	if _, err := h.database.Db.Exec(
		"UPDATE jobs SET heartbeat_at = CURRENT_TIMESTAMP - INTERVAL '1 hour', attempts = $1 WHERE id = $2", attempts, id,
	); err != nil {
		t.Fatal(err)
	}
}

func (h harness) run(t *testing.T) func() {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		h.queue.Run(ctx)
	}()
	stop := func() {
		cancel()
		select {
		case <-done:
		case <-time.After(testTimeout):
			t.Fatal("Run did not return after its context was canceled")
		}
	}
	t.Cleanup(stop)
	return stop
}

func (h harness) enqueue(t *testing.T, n int) Job {
	t.Helper()
	res, err := h.queue.Enqueue(context.Background(), EnqueueParams{Kind: testKind, Name: "job", Params: map[string]int{"n": n}})
	if err != nil {
		t.Fatal(err)
	}
	return res.Job
}

func (h harness) started(t *testing.T) int {
	t.Helper()
	select {
	case raw := <-h.fake.started:
		var params struct{ N int }
		if err := json.Unmarshal(raw, &params); err != nil {
			t.Fatalf("decode params %s: %v", raw, err)
		}
		return params.N
	case <-time.After(testTimeout):
		t.Fatal("no job started")
		return 0
	}
}

func (h harness) job(t *testing.T, id int64) Job {
	t.Helper()
	res, err := h.queue.Get(context.Background(), GetParams{ID: id})
	if err != nil {
		t.Fatal(err)
	}
	return res.Job
}

func (h harness) waitStatus(t *testing.T, id int64, want Status) Job {
	t.Helper()
	deadline := time.Now().Add(testTimeout)
	for {
		job := h.job(t, id)
		if job.Status == want {
			return job
		}
		if time.Now().After(deadline) {
			t.Fatalf("job %d is %s, want %s", id, job.Status, want)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func (h harness) expectEvents(t *testing.T, kinds ...eventbus.EventKind) []Job {
	t.Helper()
	jobs := make([]Job, 0, len(kinds))
	for _, want := range kinds {
		select {
		case e := <-h.events:
			if e.Kind != want {
				t.Fatalf("event %d is %s, want %s", len(jobs), e.Kind, want)
			}
			jobs = append(jobs, e.Data.(Job))
		case <-time.After(testTimeout):
			t.Fatalf("timed out waiting for event %s", want)
		}
	}
	return jobs
}

func (h harness) finishedJob(t *testing.T, userID int64) Job {
	t.Helper()
	ctx := context.Background()
	res, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: testKind, Name: "job", UserID: userID})
	if err != nil {
		t.Fatal(err)
	}
	canceled, err := h.queue.Cancel(ctx, CancelParams{ID: res.Job.ID})
	if err != nil {
		t.Fatal(err)
	}
	return canceled.Job
}

func (h harness) user(t *testing.T, name string) int64 {
	t.Helper()
	user, err := h.database.Queries.CreateUser(context.Background(),
		db.CreateUserParams{Username: name, PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	return user.ID
}

func (h harness) ids(t *testing.T, params ListParams) []int64 {
	t.Helper()
	params.Kinds = []string{testKind}
	res, err := h.queue.List(context.Background(), params)
	if err != nil {
		t.Fatal(err)
	}
	ids := make([]int64, 0, len(res.Jobs))
	for _, job := range res.Jobs {
		ids = append(ids, job.ID)
	}
	return ids
}

const gatedKind = "gated"

type gatedHandler struct {
	started chan int
	gates   map[int]chan error
	mu      sync.Mutex
	lanes   map[int]string
}

func newGatedHandler(lanes map[int]string) *gatedHandler {
	gates := map[int]chan error{}
	for n := range lanes {
		gates[n] = make(chan error, 1)
	}
	return &gatedHandler{started: make(chan int, len(lanes)), gates: gates, lanes: lanes}
}

func decodeN(raw json.RawMessage) (int, error) {
	var params struct{ N int }
	err := json.Unmarshal(raw, &params)
	return params.N, err
}

func (g *gatedHandler) handler() Handler {
	return Handler{
		Lanes: map[string]int{"encode": 1, "copy": 2},
		Lane: func(_ context.Context, raw json.RawMessage) (string, error) {
			n, err := decodeN(raw)
			if err != nil {
				return "", err
			}
			g.mu.Lock()
			defer g.mu.Unlock()
			if lane, ok := g.lanes[n]; ok {
				return lane, nil
			}
			return "", fmt.Errorf("job %d has no lane", n)
		},
		Run: func(ctx context.Context, raw json.RawMessage, _ func(float64)) error {
			n, err := decodeN(raw)
			if err != nil {
				return err
			}
			g.started <- n
			select {
			case <-ctx.Done():
				return ctx.Err()
			case err := <-g.gates[n]:
				return err
			}
		},
	}
}

func (g *gatedHandler) setLane(n int, lane string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.lanes[n] = lane
}

func (h harness) enqueueGated(t *testing.T, n int) Job {
	t.Helper()
	res, err := h.queue.Enqueue(context.Background(), EnqueueParams{Kind: gatedKind, Name: "gated job", Params: map[string]int{"n": n}})
	if err != nil {
		t.Fatal(err)
	}
	return res.Job
}

func startedSet(t *testing.T, started <-chan int, count int) []int {
	t.Helper()
	ns := make([]int, 0, count)
	for range count {
		select {
		case n := <-started:
			ns = append(ns, n)
		case <-time.After(testTimeout):
			t.Fatalf("only %v started, want %d jobs", ns, count)
		}
	}
	slices.Sort(ns)
	return ns
}

func noneStarts(t *testing.T, started <-chan int) {
	t.Helper()
	select {
	case n := <-started:
		t.Fatalf("job %d started, but its lane was full", n)
	case <-time.After(40 * time.Millisecond):
	}
}

func TestJobSource(t *testing.T) {
	t.Parallel()
	for params, want := range map[string][2]string{
		`{"serial":"USB 1","relPath":"videos/a.mkv","format":"mov"}`: {"USB 1", "videos/a.mkv"},
		`{"relPath":"a.mkv"}`: {"", "a.mkv"},
		`{}`:                  {"", ""},
		`[]`:                  {"", ""},
	} {
		serial, relPath := Job{Params: json.RawMessage(params)}.Source()
		if serial != want[0] || relPath != want[1] {
			t.Errorf("Source of %s = %q, %q, want %q, %q", params, serial, relPath, want[0], want[1])
		}
	}
}

func TestQueue_ValidationAndContract(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()

	t.Run("enqueue rejects unknown kind", func(t *testing.T) {
		shared.reset(t)
		_, err := shared.queue.Enqueue(ctx, EnqueueParams{Kind: "nope", Name: "job"})
		if !errors.Is(err, ErrUnknownKind) {
			t.Fatalf("Enqueue error = %v, want ErrUnknownKind", err)
		}
		res, err := shared.queue.List(ctx, ListParams{Kinds: []string{testKind}})
		if err != nil {
			t.Fatal(err)
		}
		if len(res.Jobs) != 0 {
			t.Fatalf("an unknown kind stored %d job(s)", len(res.Jobs))
		}
	})

	t.Run("list filters by registered kinds", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		h.queue.Register(RegisterParams{Kind: "other", Handler: Handler{Run: h.fake.run}})
		h.enqueue(t, 1)
		if _, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: "other", Name: "other job"}); err != nil {
			t.Fatal(err)
		}
		for _, kinds := range [][]string{nil, {""}, {testKind, ""}} {
			if _, err := h.queue.List(ctx, ListParams{Kinds: kinds}); !errors.Is(err, ErrKindRequired) {
				t.Errorf("List(%q) error = %v, want ErrKindRequired", kinds, err)
			}
		}
		_, err := h.queue.List(ctx, ListParams{Kinds: []string{testKind, "nope"}})
		if !errors.Is(err, ErrUnknownKind) || !strings.Contains(err.Error(), "known kinds: other, test") {
			t.Errorf("List with an unknown kind error = %v, want ErrUnknownKind naming the known kinds", err)
		}
		one, err := h.queue.List(ctx, ListParams{Kinds: []string{testKind}})
		if err != nil {
			t.Fatal(err)
		}
		if len(one.Jobs) != 1 || one.Jobs[0].Kind != testKind {
			t.Errorf("List(test) = %+v, want only the test job", one.Jobs)
		}
		both, err := h.queue.List(ctx, ListParams{Kinds: []string{testKind, "other"}})
		if err != nil {
			t.Fatal(err)
		}
		if len(both.Jobs) != 2 || both.Jobs[0].Kind != "other" || both.Jobs[1].Kind != testKind {
			t.Errorf("List(test, other) = %+v, want both jobs newest first", both.Jobs)
		}
	})

	t.Run("job JSON matches the contract", func(t *testing.T) {
		shared.reset(t)
		job := shared.enqueue(t, 1)
		encoded, err := json.Marshal(job)
		if err != nil {
			t.Fatal(err)
		}
		var fields map[string]any
		if err := json.Unmarshal(encoded, &fields); err != nil {
			t.Fatal(err)
		}
		want := []string{"id", "kind", "lane", "name", "params", "status", "progress", "attempts", "createdAt", "startedAt", "finishedAt", "error", "detail"}
		if _, ok := fields["params"].(map[string]any); !ok {
			t.Errorf("params is not a JSON object: %s", encoded)
		}
		if detail, ok := fields["detail"].(map[string]any); !ok || len(detail) != 0 {
			t.Errorf("detail of a job that saved none is not {}: %s", encoded)
		}
		if len(fields) != len(want) {
			t.Errorf("job JSON has %d fields, want %d: %s", len(fields), len(want), encoded)
		}
		for _, key := range want {
			if _, ok := fields[key]; !ok {
				t.Errorf("job JSON is missing %q: %s", key, encoded)
			}
		}
		if fields["startedAt"] != nil || fields["finishedAt"] != nil {
			t.Errorf("a pending job has timestamps it has not reached: %s", encoded)
		}
		if fields["attempts"] != float64(0) {
			t.Errorf("a job that never ran has attempts %v, want 0", fields["attempts"])
		}
		if _, err := time.Parse(time.RFC3339, fields["createdAt"].(string)); err != nil {
			t.Errorf("createdAt is not RFC 3339: %v", err)
		}
	})

	t.Run("enqueue refuses what the lane hook refuses", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		gated := newGatedHandler(map[int]string{1: "turbo"})
		h.queue.Register(RegisterParams{Kind: gatedKind, Handler: gated.handler()})

		if _, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: gatedKind, Name: "no lane", Params: map[string]int{"n": 2}}); err == nil {
			t.Error("Enqueue succeeded though the Lane hook failed")
		}
		if _, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: gatedKind, Name: "bad lane", Params: map[string]int{"n": 1}}); !errors.Is(err, ErrUnknownLane) {
			t.Errorf("Enqueue into an unregistered lane error = %v, want ErrUnknownLane", err)
		}
		res, err := h.queue.List(ctx, ListParams{Kinds: []string{gatedKind}})
		if err != nil {
			t.Fatal(err)
		}
		if len(res.Jobs) != 0 {
			t.Errorf("refused enqueues stored %d job(s)", len(res.Jobs))
		}
	})
}

func TestQueue_ContextAndLifecycle(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()

	t.Run("runs as the account that queued it", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		user := h.user(t, "bob")
		seen := make(chan int64, 2)
		h.queue.Register(RegisterParams{Kind: "owned", Handler: Handler{
			Run: func(ctx context.Context, _ json.RawMessage, _ func(float64)) error {
				seen <- UserID(ctx)
				return nil
			},
		}})
		stop := h.run(t)
		defer stop()

		for _, want := range []int64{user, 0} {
			res, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: "owned", Name: "job", UserID: want})
			if err != nil {
				t.Fatal(err)
			}
			if res.Job.UserID != want {
				t.Errorf("queued job UserID = %d, want %d", res.Job.UserID, want)
			}
			select {
			case got := <-seen:
				if got != want {
					t.Errorf("UserID(ctx) in the handler = %d, want %d", got, want)
				}
			case <-time.After(testTimeout):
				t.Fatal("the job did not run")
			}
			if stored := h.waitStatus(t, res.Job.ID, StatusCompleted).UserID; stored != want {
				t.Errorf("stored job UserID = %d, want %d", stored, want)
			}
		}
	})

	t.Run("handler sees its job ID", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		seen := make(chan int64, 1)
		h.queue.Register(RegisterParams{Kind: "identified", Handler: Handler{
			Run: func(ctx context.Context, _ json.RawMessage, _ func(float64)) error {
				seen <- JobID(ctx)
				return nil
			},
		}})
		stop := h.run(t)
		defer stop()

		res, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: "identified", Name: "job"})
		if err != nil {
			t.Fatal(err)
		}
		select {
		case got := <-seen:
			if got != res.Job.ID {
				t.Errorf("JobID(ctx) in the handler = %d, want %d", got, res.Job.ID)
			}
		case <-time.After(testTimeout):
			t.Fatal("the job did not run")
		}
	})

	t.Run("completed job lifecycle", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database, 0.5)
		queued := h.enqueue(t, 7)
		stop := h.run(t)
		defer stop()
		if n := h.started(t); n != 7 {
			t.Fatalf("handler got n=%d, want the params the job was queued with", n)
		}
		h.fake.release <- nil

		jobs := h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobProgress, eventbus.EventJobCompleted)
		if jobs[0].Status != StatusPending || jobs[1].Status != StatusRunning || jobs[1].StartedAt == nil {
			t.Errorf("queued/started events = %+v, %+v", jobs[0], jobs[1])
		}
		if jobs[2].Progress != 0.5 {
			t.Errorf("progress event = %v, want 0.5", jobs[2].Progress)
		}
		done := h.job(t, queued.ID)
		if done.Status != StatusCompleted || done.Progress != 1 || done.Attempts != 1 || done.StartedAt == nil || done.FinishedAt == nil {
			t.Errorf("completed job = %+v", done)
		}
	})

	t.Run("jobs in one lane run one at a time oldest first", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		first := h.enqueue(t, 1)
		second := h.enqueue(t, 2)
		stop := h.run(t)
		defer stop()

		if n := h.started(t); n != 1 {
			t.Fatalf("started job %d first, want 1", n)
		}
		select {
		case <-h.fake.started:
			t.Fatal("a second job started while the first was running")
		case <-time.After(40 * time.Millisecond):
		}
		if status := h.job(t, second.ID).Status; status != StatusPending {
			t.Fatalf("second job is %s while the first runs, want pending", status)
		}
		h.fake.release <- nil
		if n := h.started(t); n != 2 {
			t.Fatalf("started job %d second, want 2", n)
		}
		h.fake.release <- nil
		h.waitStatus(t, second.ID, StatusCompleted)

		res, err := h.queue.List(ctx, ListParams{Kinds: []string{testKind}})
		if err != nil {
			t.Fatal(err)
		}
		if len(res.Jobs) != 2 || res.Jobs[0].ID != second.ID || res.Jobs[1].ID != first.ID {
			t.Fatalf("List is not newest first: %+v", res.Jobs)
		}
	})

	t.Run("handler error fails job", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database, 0.25)
		job := h.enqueue(t, 1)
		stop := h.run(t)
		defer stop()
		h.started(t)
		h.fake.release <- errors.New("encoder exploded")

		jobs := h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobProgress, eventbus.EventJobFailed)
		failed := jobs[3]
		if failed.ID != job.ID || failed.Status != StatusFailed || failed.Error != "encoder exploded" || failed.Progress != 0.25 {
			t.Errorf("failed job = %+v", failed)
		}
	})

	t.Run("progress is throttled", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database, 0.001, 0.002, 0.5)
		job := h.enqueue(t, 1)
		stop := h.run(t)
		defer stop()
		h.started(t)

		jobs := h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobProgress, eventbus.EventJobProgress)
		if jobs[2].Progress != 0.001 || jobs[3].Progress != 0.5 {
			t.Errorf("progress events = %v, %v; want 0.001 then 0.5 (0.002 is under the step)", jobs[2].Progress, jobs[3].Progress)
		}
		if saved := h.job(t, job.ID).Progress; saved != 0.5 {
			t.Errorf("saved progress = %v, want 0.5", saved)
		}
		h.fake.release <- nil
		h.expectEvents(t, eventbus.EventJobCompleted)
	})

	t.Run("redact params hides secrets", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		var seenByRun string
		ran := make(chan struct{}, 1)
		h.queue.Register(RegisterParams{
			Kind: "secret",
			Handler: Handler{
				Run: func(_ context.Context, raw json.RawMessage, _ func(float64)) error {
					seenByRun = string(raw)
					ran <- struct{}{}
					return nil
				},
				RedactParams: func(raw json.RawMessage) json.RawMessage {
					return json.RawMessage(`{"redacted":true}`)
				},
			},
		})
		enqueued, err := h.queue.Enqueue(ctx, EnqueueParams{
			Kind: "secret", Name: "secret job", Params: map[string]string{"secretPath": "private/hidden.jpg"},
		})
		if err != nil {
			t.Fatal(err)
		}
		if string(enqueued.Job.Params) != `{"redacted":true}` {
			t.Fatalf("Enqueue params = %s, want redacted", enqueued.Job.Params)
		}
		got, err := h.queue.Get(ctx, GetParams{ID: enqueued.Job.ID})
		if err != nil {
			t.Fatal(err)
		}
		if string(got.Job.Params) != `{"redacted":true}` {
			t.Fatalf("Get params = %s, want redacted", got.Job.Params)
		}
		listed, err := h.queue.List(ctx, ListParams{Kinds: []string{"secret"}})
		if err != nil {
			t.Fatal(err)
		}
		if len(listed.Jobs) != 1 || string(listed.Jobs[0].Params) != `{"redacted":true}` {
			t.Fatalf("List params = %+v, want redacted", listed.Jobs)
		}
		stop := h.run(t)
		defer stop()
		select {
		case <-ran:
		case <-time.After(testTimeout):
			t.Fatal("timed out waiting for job to run")
		}
		h.waitStatus(t, enqueued.Job.ID, StatusCompleted)
		if !strings.Contains(seenByRun, "private/hidden.jpg") {
			t.Fatalf("Run saw %s, want full params", seenByRun)
		}
		jobs := h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobCompleted)
		for _, evtJob := range jobs {
			if strings.Contains(string(evtJob.Params), "private/hidden.jpg") || string(evtJob.Params) != `{"redacted":true}` {
				t.Errorf("event job params = %s, want redacted", evtJob.Params)
			}
		}
	})

	t.Run("has active jobs and update detail", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		h.queue.Register(RegisterParams{
			Kind: "auto-update",
			Handler: Handler{
				Run: func(ctx context.Context, _ json.RawMessage, _ func(float64)) error {
					return h.queue.UpdateDetail(ctx, JobID(ctx), map[string]string{"state": "checking"})
				},
			},
		})
		if active, err := h.queue.HasActiveOtherJobs(ctx, "auto-update"); err != nil || active {
			t.Fatalf("HasActiveOtherJobs (empty) = %v, %v; want false", active, err)
		}
		if active, err := h.queue.HasActiveKind(ctx, "auto-update"); err != nil || active {
			t.Fatalf("HasActiveKind (empty) = %v, %v; want false", active, err)
		}
		updateJob, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: "auto-update", Name: "Update", Params: map[string]string{}})
		if err != nil {
			t.Fatal(err)
		}
		if active, err := h.queue.HasActiveKind(ctx, "auto-update"); err != nil || !active {
			t.Fatalf("HasActiveKind (pending) = %v, %v; want true", active, err)
		}
		if active, err := h.queue.HasActiveOtherJobs(ctx, "auto-update"); err != nil || active {
			t.Fatalf("HasActiveOtherJobs (only self pending) = %v, %v; want false", active, err)
		}
		other := h.enqueue(t, 0)
		if active, err := h.queue.HasActiveOtherJobs(ctx, "auto-update"); err != nil || !active {
			t.Fatalf("HasActiveOtherJobs (other pending) = %v, %v; want true", active, err)
		}
		stop := h.run(t)
		defer stop()
		h.waitStatus(t, updateJob.Job.ID, StatusCompleted)
		h.started(t)
		h.fake.release <- nil
		h.waitStatus(t, other.ID, StatusCompleted)
		got, err := h.queue.Get(ctx, GetParams{ID: updateJob.Job.ID})
		if err != nil {
			t.Fatal(err)
		}
		if string(got.Job.Detail) != `{"state":"checking"}` {
			t.Errorf("Detail = %s; want {\"state\":\"checking\"}", got.Job.Detail)
		}
		if active, err := h.queue.HasActiveOtherJobs(ctx, "auto-update"); err != nil || active {
			t.Fatalf("HasActiveOtherJobs (all completed) = %v, %v; want false", active, err)
		}
	})
}

func TestQueue_CancelAndRetry(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()

	t.Run("cancel pending job", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		job := h.enqueue(t, 1)
		res, err := h.queue.Cancel(ctx, CancelParams{ID: job.ID})
		if err != nil {
			t.Fatal(err)
		}
		if res.Job.Status != StatusCanceled || res.Job.FinishedAt == nil {
			t.Fatalf("canceled job = %+v", res.Job)
		}
		h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobCanceled)
		if _, err := h.queue.Cancel(ctx, CancelParams{ID: job.ID}); !errors.Is(err, ErrJobFinished) {
			t.Errorf("second Cancel error = %v, want ErrJobFinished", err)
		}
		if _, err := h.queue.Cancel(ctx, CancelParams{ID: 9999}); !errors.Is(err, ErrJobNotFound) {
			t.Errorf("Cancel of unknown job error = %v, want ErrJobNotFound", err)
		}
		if _, err := h.queue.Get(ctx, GetParams{ID: 9999}); !errors.Is(err, ErrJobNotFound) {
			t.Errorf("Get of unknown job error = %v, want ErrJobNotFound", err)
		}
		h.enqueue(t, 2)
		stop := h.run(t)
		defer stop()
		if n := h.started(t); n != 2 {
			t.Fatalf("worker started job %d, want 2", n)
		}
	})

	t.Run("cancel running job", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		job := h.enqueue(t, 1)
		stop := h.run(t)
		defer stop()
		h.started(t)

		res, err := h.queue.Cancel(ctx, CancelParams{ID: job.ID})
		if err != nil {
			t.Fatal(err)
		}
		if res.Job.Status != StatusCanceled {
			t.Fatalf("canceled job status = %s", res.Job.Status)
		}
		h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobCanceled)
		h.enqueue(t, 2)
		h.expectEvents(t, eventbus.EventJobQueued, eventbus.EventJobStarted)
		if status := h.job(t, job.ID).Status; status != StatusCanceled {
			t.Errorf("job status = %s after its handler returned, want canceled", status)
		}
	})

	t.Run("cancel invokes OnCancel hook", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		called := make(chan int64, 1)
		h.queue.Register(RegisterParams{
			Kind: "cleanup-kind",
			Handler: Handler{
				Run:      func(context.Context, json.RawMessage, func(float64)) error { return nil },
				OnCancel: func(_ context.Context, id int64, _ json.RawMessage) { called <- id },
			},
		})
		enqueued, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: "cleanup-kind", Name: "pending cleanup", Params: map[string]string{"k": "v"}})
		if err != nil {
			t.Fatal(err)
		}
		if _, err := h.queue.Cancel(ctx, CancelParams{ID: enqueued.Job.ID}); err != nil {
			t.Fatal(err)
		}
		select {
		case id := <-called:
			if id != enqueued.Job.ID {
				t.Fatalf("OnCancel id = %d, want %d", id, enqueued.Job.ID)
			}
		case <-time.After(testTimeout):
			t.Fatal("OnCancel hook was not called")
		}
	})

	t.Run("retry resets the same job", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database, 0.25)
		original := h.enqueue(t, 1)
		stop := h.run(t)
		defer stop()
		h.started(t)
		h.fake.release <- errors.New("boom")
		failed := h.waitStatus(t, original.ID, StatusFailed)
		if failed.Error != "boom" || failed.Progress != 0.25 || failed.Attempts != 1 || failed.StartedAt == nil || failed.FinishedAt == nil {
			t.Fatalf("failed job = %+v, want its run recorded before the retry", failed)
		}
		res, err := h.queue.Retry(ctx, RetryParams{ID: original.ID})
		if err != nil {
			t.Fatal(err)
		}
		reset := res.Job
		if reset.ID != original.ID || !reset.CreatedAt.Equal(original.CreatedAt) || reset.Status != StatusPending ||
			reset.Progress != 0 || reset.Error != "" || reset.StartedAt != nil || reset.FinishedAt != nil {
			t.Fatalf("retried job = %+v, want job %d reset to pending with its createdAt kept", reset, original.ID)
		}
		if reset.Attempts != 1 {
			t.Errorf("attempts after the retry alone = %d, want it left at 1", reset.Attempts)
		}
		if n := h.started(t); n != 1 {
			t.Fatalf("retry ran with n=%d, want the original params", n)
		}
		if attempts := h.job(t, original.ID).Attempts; attempts != 2 {
			t.Errorf("attempts after running again = %d, want 2", attempts)
		}
		h.expectEvents(t,
			eventbus.EventJobQueued, eventbus.EventJobStarted, eventbus.EventJobProgress,
			eventbus.EventJobFailed, eventbus.EventJobQueued, eventbus.EventJobStarted,
		)
		list, err := h.queue.List(ctx, ListParams{Kinds: []string{testKind}})
		if err != nil {
			t.Fatal(err)
		}
		if len(list.Jobs) != 1 {
			t.Errorf("a retry left %d jobs, want the one job reused", len(list.Jobs))
		}
	})

	t.Run("retry refuses jobs that are not failed", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		canceled := h.enqueue(t, 1)
		if _, err := h.queue.Cancel(ctx, CancelParams{ID: canceled.ID}); err != nil {
			t.Fatal(err)
		}
		running := h.enqueue(t, 2)
		pending := h.enqueue(t, 3)
		stop := h.run(t)
		defer stop()
		if n := h.started(t); n != 2 {
			t.Fatalf("started job %d, want 2", n)
		}
		for name, id := range map[string]int64{"canceled": canceled.ID, "running": running.ID, "pending": pending.ID} {
			if _, err := h.queue.Retry(ctx, RetryParams{ID: id}); !errors.Is(err, ErrJobNotRetryable) {
				t.Errorf("Retry of the %s job error = %v, want ErrJobNotRetryable", name, err)
			}
		}
		if _, err := h.queue.Retry(ctx, RetryParams{ID: 9999}); !errors.Is(err, ErrJobNotFound) {
			t.Errorf("Retry of unknown job error = %v, want ErrJobNotFound", err)
		}
		h.fake.release <- nil
		h.waitStatus(t, running.ID, StatusCompleted)
		if _, err := h.queue.Retry(ctx, RetryParams{ID: running.ID}); !errors.Is(err, ErrJobNotRetryable) {
			t.Errorf("Retry of completed job error = %v, want ErrJobNotRetryable", err)
		}
		h.started(t)
		h.fake.release <- errors.New("boom")
		h.waitStatus(t, pending.ID, StatusFailed)
		if _, err := h.queue.Retry(ctx, RetryParams{ID: pending.ID}); err != nil {
			t.Fatal(err)
		}
		if _, err := h.queue.Retry(ctx, RetryParams{ID: pending.ID}); !errors.Is(err, ErrJobNotRetryable) {
			t.Errorf("second Retry error = %v, want ErrJobNotRetryable", err)
		}
	})

	t.Run("retry runs the validate hook", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		res, err := h.queue.Enqueue(ctx, EnqueueParams{Kind: testKind, Name: "job", Params: map[string]bool{"gone": true}})
		if err != nil {
			t.Fatal(err)
		}
		stop := h.run(t)
		defer stop()
		h.started(t)
		h.fake.release <- errors.New("boom")
		h.waitStatus(t, res.Job.ID, StatusFailed)

		if _, err := h.queue.Retry(ctx, RetryParams{ID: res.Job.ID}); !errors.Is(err, ErrRetryRejected) {
			t.Fatalf("Retry error = %v, want ErrRetryRejected", err)
		}
		if status := h.job(t, res.Job.ID).Status; status != StatusFailed {
			t.Errorf("job is %s after a rejected retry, want it left failed", status)
		}
	})

	t.Run("retry picks the lane again", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		gated := newGatedHandler(map[int]string{1: "encode"})
		h.queue.Register(RegisterParams{Kind: gatedKind, Handler: gated.handler()})
		job := h.enqueueGated(t, 1)
		stop := h.run(t)
		defer stop()
		startedSet(t, gated.started, 1)
		gated.gates[1] <- errors.New("boom")
		h.waitStatus(t, job.ID, StatusFailed)

		gated.setLane(1, "copy")
		res, err := h.queue.Retry(ctx, RetryParams{ID: job.ID})
		if err != nil {
			t.Fatal(err)
		}
		if res.Job.Lane != "copy" {
			t.Errorf("retried job lane = %q, want copy", res.Job.Lane)
		}
		startedSet(t, gated.started, 1)
		gated.gates[1] <- errors.New("boom again")
		h.waitStatus(t, job.ID, StatusFailed)

		gated.setLane(1, "turbo")
		if _, err := h.queue.Retry(ctx, RetryParams{ID: job.ID}); !errors.Is(err, ErrRetryRejected) || !errors.Is(err, ErrUnknownLane) {
			t.Errorf("Retry into an unregistered lane error = %v, want ErrRetryRejected wrapping ErrUnknownLane", err)
		}
		if status := h.job(t, job.ID).Status; status != StatusFailed {
			t.Errorf("job is %s after a refused retry, want it left failed", status)
		}
	})
}

func TestQueue_RecoveryAndShutdown(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()

	t.Run("shutdown releases running jobs", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		gated := newGatedHandler(map[int]string{1: "encode", 2: "copy", 3: "copy"})
		h.queue.Register(RegisterParams{Kind: gatedKind, Handler: gated.handler()})
		jobs := []Job{h.enqueueGated(t, 1), h.enqueueGated(t, 2), h.enqueueGated(t, 3)}
		stop := h.run(t)
		startedSet(t, gated.started, 3)
		stop()

		for _, job := range jobs {
			got := h.job(t, job.ID)
			if got.Status != StatusPending || got.StartedAt != nil || got.Error != "" {
				t.Fatalf("job %d after shutdown = %+v, want pending again", job.ID, got)
			}
		}
		stop = h.run(t)
		defer stop()
		startedSet(t, gated.started, 3)
		for n := 1; n <= 3; n++ {
			gated.gates[n] <- nil
		}
		for _, job := range jobs {
			h.waitStatus(t, job.ID, StatusCompleted)
		}
	})

	t.Run("startup reruns dead owner jobs and pending ones", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		orphan := h.orphan(t, 1, 1)
		pending := h.enqueue(t, 2)
		stop := h.run(t)
		defer stop()

		if n := h.started(t); n != 1 {
			t.Fatalf("worker started job %d, want the orphaned job 1", n)
		}
		h.fake.release <- nil
		if got := h.waitStatus(t, orphan.ID, StatusCompleted); got.Attempts != 2 {
			t.Errorf("orphaned job ran %d time(s), want its second", got.Attempts)
		}
		if n := h.started(t); n != 2 {
			t.Fatalf("worker started job %d, want the pending job 2", n)
		}
		h.fake.release <- nil
		h.waitStatus(t, pending.ID, StatusCompleted)
	})

	t.Run("stale job out of attempts fails as interrupted", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		orphan := h.orphan(t, 1, maxAttempts)
		h.enqueue(t, 2)
		stop := h.run(t)
		defer stop()

		if n := h.started(t); n != 2 {
			t.Fatalf("worker started job %d, want the pending job 2", n)
		}
		got := h.job(t, orphan.ID)
		if got.Status != StatusFailed || got.Error != interruptedError || got.FinishedAt == nil {
			t.Fatalf("orphaned job = %+v, want failed as interrupted", got)
		}
		if _, err := h.queue.Retry(ctx, RetryParams{ID: orphan.ID}); err != nil {
			t.Errorf("an interrupted job is not retryable: %v", err)
		}
	})

	t.Run("resumable kind survives past maxAttempts", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		const resumableKind = "google-drive-import"
		started := make(chan int64, 4)
		release := make(chan error, 4)
		h.queue.Register(RegisterParams{
			Kind: resumableKind,
			Handler: Handler{
				Resumable: true,
				Run: func(ctx context.Context, _ json.RawMessage, _ func(float64)) error {
					started <- JobID(ctx)
					select {
					case <-ctx.Done():
						return ctx.Err()
					case err := <-release:
						return err
					}
				},
			},
		})
		enqueued, err := h.queue.Enqueue(ctx, EnqueueParams{
			Kind: resumableKind, Name: "Google Drive import", Params: map[string]string{"relPath": "Google Drive 2026-12-17"},
		})
		if err != nil {
			t.Fatal(err)
		}
		nonResumable := h.orphan(t, 1, maxAttempts)
		if _, err := h.database.Db.ExecContext(ctx,
			`UPDATE jobs SET status = 'running', attempts = $1, owner = 'dead-owner', heartbeat_at = NULL WHERE id = $2`,
			maxAttempts+2, enqueued.Job.ID,
		); err != nil {
			t.Fatal(err)
		}
		stop := h.run(t)
		defer stop()

		select {
		case id := <-started:
			if id != enqueued.Job.ID {
				t.Fatalf("started job %d, want resumable job %d", id, enqueued.Job.ID)
			}
		case <-time.After(testTimeout):
			t.Fatal("resumable job did not requeue and start past maxAttempts")
		}
		release <- nil
		completed := h.waitStatus(t, enqueued.Job.ID, StatusCompleted)
		if completed.Attempts != maxAttempts+3 {
			t.Errorf("completed attempts = %d, want %d", completed.Attempts, maxAttempts+3)
		}
		failed := h.waitStatus(t, nonResumable.ID, StatusFailed)
		if failed.Error != interruptedError {
			t.Errorf("non-resumable orphan error = %q, want %q", failed.Error, interruptedError)
		}
	})
}

func TestQueue_MultiInstance(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()

	t.Run("second instance leaves firsts running job alone", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		job := first.enqueue(t, 1)
		stop1 := first.run(t)
		defer stop1()
		first.started(t)

		second := first.peer(t)
		stop2 := second.run(t)
		defer stop2()
		time.Sleep(3 * testHeartbeat)

		if got := first.job(t, job.ID); got.Status != StatusRunning {
			t.Fatalf("job after a second instance started = %+v, want still running", got)
		}
		first.fake.release <- nil
		first.waitStatus(t, job.ID, StatusCompleted)
		if len(second.fake.started) != 0 {
			t.Error("the second instance ran the first's job as well")
		}
	})

	t.Run("dead owner job picked up by another instance", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		second := first.peer(t)
		orphan := first.orphan(t, 1, 1)
		stop2 := second.run(t)
		defer stop2()

		if n := second.started(t); n != 1 {
			t.Fatalf("the other instance started job %d, want the orphaned job 1", n)
		}
		second.fake.release <- nil
		second.waitStatus(t, orphan.ID, StatusCompleted)
	})

	t.Run("reclaimed job cannot be finished by old owner", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		first.queue.heartbeatInterval = time.Hour
		job := first.enqueue(t, 1)
		stop1 := first.run(t)
		defer stop1()
		first.started(t)
		first.stopBeating(t, job.ID, 1)

		second := first.peer(t)
		stop2 := second.run(t)
		defer stop2()
		second.started(t)

		first.fake.release <- nil
		time.Sleep(3 * testHeartbeat)
		if got := second.job(t, job.ID); got.Status != StatusRunning {
			t.Fatalf("job after its old owner finished = %+v, want still running on the new one", got)
		}
		second.fake.release <- nil
		second.waitStatus(t, job.ID, StatusCompleted)
	})

	t.Run("lane limit holds across instances", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		second := first.peer(t)
		jobs := []Job{first.enqueue(t, 1), first.enqueue(t, 2)}
		stop1 := first.run(t)
		defer stop1()
		stop2 := second.run(t)
		defer stop2()

		startedOn := func() harness {
			t.Helper()
			select {
			case <-first.fake.started:
				return first
			case <-second.fake.started:
				return second
			case <-time.After(testTimeout):
				t.Fatal("no job started on either instance")
				return harness{}
			}
		}
		running := startedOn()
		select {
		case <-first.fake.started:
			t.Fatal("a second job started in a lane of one")
		case <-second.fake.started:
			t.Fatal("a second job started in a lane of one")
		case <-time.After(3 * testHeartbeat):
		}
		running.fake.release <- nil
		startedOn().fake.release <- nil
		for _, job := range jobs {
			first.waitStatus(t, job.ID, StatusCompleted)
		}
	})

	t.Run("concurrent claims hold the lane limit", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		second := first.peer(t)
		instances := []harness{first, second}
		for round := range 40 {
			ids := map[int64]bool{first.enqueue(t, 2*round).ID: true, first.enqueue(t, 2*round+1).ID: true}
			pending, err := first.database.Queries.ListPendingJobs(ctx, db.MarshalStringList([]string{testKind}))
			if err != nil {
				t.Fatal(err)
			}
			var candidates []db.ListPendingJobsRow
			for _, row := range pending {
				if ids[row.ID] {
					candidates = append(candidates, row)
				}
			}
			if len(candidates) != 2 {
				t.Fatalf("round %d: pending = %+v, want the two new jobs", round, candidates)
			}
			var (
				wg      sync.WaitGroup
				mu      sync.Mutex
				claimed []db.Job
			)
			gate := make(chan struct{})
			for i, h := range instances {
				wg.Go(func() {
					<-gate
					row, err := h.queue.claim(ctx, candidates[i], 1)
					if errors.Is(err, sql.ErrNoRows) {
						return
					}
					if err != nil {
						t.Errorf("round %d: claim: %v", round, err)
						return
					}
					mu.Lock()
					claimed = append(claimed, row)
					mu.Unlock()
				})
			}
			close(gate)
			wg.Wait()
			if len(claimed) != 1 {
				t.Fatalf("round %d: %d jobs claimed in a lane of one, want 1", round, len(claimed))
			}
			if _, err := first.database.Queries.FinishJob(ctx, db.FinishJobParams{
				Status: string(StatusCompleted), Progress: 1, ID: claimed[0].ID, Owner: claimed[0].Owner,
			}); err != nil {
				t.Fatal(err)
			}
		}
	})

	t.Run("cancel on another instance stops the handler", func(t *testing.T) {
		shared.reset(t)
		first := newInstance(t, shared.database)
		first.pgURL = shared.pgURL
		job := first.enqueue(t, 1)
		stop1 := first.run(t)
		defer stop1()
		first.started(t)

		second := first.peer(t)
		if _, err := second.queue.Cancel(ctx, CancelParams{ID: job.ID}); err != nil {
			t.Fatal(err)
		}
		select {
		case <-first.fake.canceled:
		case <-time.After(testTimeout):
			t.Fatal("the handler was not stopped on the instance running it")
		}
		if got := first.job(t, job.ID); got.Status != StatusCanceled {
			t.Errorf("job = %+v, want canceled", got)
		}
	})

	t.Run("unknown job kind left pending", func(t *testing.T) {
		shared.reset(t)
		older := newInstance(t, shared.database)
		older.pgURL = shared.pgURL
		futureRow, err := older.database.Queries.CreateJob(ctx, db.CreateJobParams{
			Kind: "future-kind", Name: "from release N+1", Params: `{}`, Lane: "",
		})
		if err != nil {
			t.Fatal(err)
		}
		knownJob := older.enqueue(t, 1)
		stopOlder := older.run(t)
		older.fake.release <- nil
		older.waitStatus(t, knownJob.ID, StatusCompleted)
		stopOlder()

		got, err := older.queue.Get(ctx, GetParams{ID: futureRow.ID})
		if err != nil {
			t.Fatal(err)
		}
		if got.Job.Status != StatusPending || got.Job.Attempts != 0 {
			t.Fatalf("future job on older instance = status %s attempts %d, want pending attempts 0", got.Job.Status, got.Job.Attempts)
		}

		newer := older.peer(t)
		newer.queue.Register(RegisterParams{
			Kind:    "future-kind",
			Handler: Handler{Run: func(_ context.Context, _ json.RawMessage, _ func(float64)) error { return nil }},
		})
		stopNewer := newer.run(t)
		defer stopNewer()
		newer.waitStatus(t, futureRow.ID, StatusCompleted)
	})

	t.Run("running job names configured owner", func(t *testing.T) {
		shared.reset(t)
		queue := NewQueue(NewQueueParams{Database: shared.database, Owner: "pod-alpha:boot1"})
		queue.heartbeatInterval = testHeartbeat
		started := make(chan struct{})
		release := make(chan struct{})
		queue.Register(RegisterParams{Kind: testKind, Handler: Handler{
			Run: func(context.Context, json.RawMessage, func(float64)) error {
				close(started)
				<-release
				return nil
			},
		}})
		h := harness{database: shared.database, queue: queue}
		job := h.enqueue(t, 1)
		stop := h.run(t)
		defer stop()
		defer close(release)
		select {
		case <-started:
		case <-time.After(10 * time.Second):
			t.Fatal("the job never started")
		}
		row, err := shared.database.Queries.GetJob(ctx, job.ID)
		if err != nil {
			t.Fatal(err)
		}
		if row.Owner != "pod-alpha:boot1" {
			t.Errorf("running job's owner = %q, want pod-alpha:boot1", row.Owner)
		}
	})
}

func TestQueue_Lanes(t *testing.T) {
	shared := newHarness(t)

	t.Run("lanes run up to their limits", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		gated := newGatedHandler(map[int]string{1: "encode", 2: "encode", 3: "copy", 4: "copy", 5: "copy"})
		h.queue.Register(RegisterParams{Kind: gatedKind, Handler: gated.handler()})
		jobs := map[int]Job{}
		for n := 1; n <= 5; n++ {
			jobs[n] = h.enqueueGated(t, n)
		}
		if jobs[1].Lane != "encode" || jobs[3].Lane != "copy" {
			t.Fatalf("queued lanes = %q, %q; want encode and copy", jobs[1].Lane, jobs[3].Lane)
		}
		stop := h.run(t)
		defer stop()

		if got := startedSet(t, gated.started, 3); !slices.Equal(got, []int{1, 3, 4}) {
			t.Fatalf("started %v first, want the oldest encode and the two oldest copies [1 3 4]", got)
		}
		noneStarts(t, gated.started)
		gated.gates[3] <- nil
		if got := startedSet(t, gated.started, 1); got[0] != 5 {
			t.Fatalf("job %d started after a copy finished, want copy 5", got[0])
		}
		noneStarts(t, gated.started)
		if _, err := h.queue.Cancel(context.Background(), CancelParams{ID: jobs[1].ID}); err != nil {
			t.Fatal(err)
		}
		if got := startedSet(t, gated.started, 1); got[0] != 2 {
			t.Fatalf("job %d started after the encode was canceled, want encode 2", got[0])
		}
		for _, n := range []int{2, 4, 5} {
			gated.gates[n] <- nil
		}
		for _, n := range []int{2, 3, 4, 5} {
			h.waitStatus(t, jobs[n].ID, StatusCompleted)
		}
	})

	t.Run("busy kind does not block another kind", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		gated := newGatedHandler(map[int]string{1: "encode", 2: "encode"})
		h.queue.Register(RegisterParams{Kind: gatedKind, Handler: gated.handler()})
		h.enqueueGated(t, 1)
		h.enqueueGated(t, 2)
		other := h.enqueue(t, 9)
		stop := h.run(t)
		defer stop()

		if got := startedSet(t, gated.started, 1); got[0] != 1 {
			t.Fatalf("gated job %d started, want 1", got[0])
		}
		if n := h.started(t); n != 9 {
			t.Fatalf("test job %d started, want 9", n)
		}
		h.fake.release <- nil
		h.waitStatus(t, other.ID, StatusCompleted)
	})
}

func TestQueue_PruneAndOwnerFilter(t *testing.T) {
	shared := newHarness(t)
	ctx := context.Background()
	alice, bob := shared.user(t, "alice"), shared.user(t, "bob")

	t.Run("prune keeps each accounts newest finished jobs", func(t *testing.T) {
		shared.reset(t)
		var aliceFinished []int64
		for range MaxFinishedJobsPerAccount + 2 {
			aliceFinished = append(aliceFinished, shared.finishedJob(t, alice).ID)
		}
		bobFinished := shared.finishedJob(t, bob).ID
		systemFinished := shared.finishedJob(t, 0).ID
		pending, err := shared.queue.Enqueue(ctx, EnqueueParams{Kind: testKind, Name: "job", UserID: alice})
		if err != nil {
			t.Fatal(err)
		}
		res, err := shared.queue.Prune(ctx, PruneParams{Now: time.Now()})
		if err != nil {
			t.Fatal(err)
		}
		if res.Removed != 2 {
			t.Errorf("Removed = %d, want the 2 oldest of alice's finished jobs", res.Removed)
		}
		kept := shared.ids(t, ListParams{})
		for _, gone := range aliceFinished[:2] {
			if slices.Contains(kept, gone) {
				t.Errorf("alice's old finished job %d survived the prune", gone)
			}
		}
		for _, want := range append(aliceFinished[2:], bobFinished, systemFinished, pending.Job.ID) {
			if !slices.Contains(kept, want) {
				t.Errorf("job %d was pruned, want it kept", want)
			}
		}
	})

	t.Run("prune drops old finished jobs but never active ones", func(t *testing.T) {
		shared.reset(t)
		h := newInstance(t, shared.database)
		stop := h.run(t)
		defer stop()
		finished := h.finishedJob(t, 0)
		running := h.enqueue(t, 1)
		h.started(t)
		h.waitStatus(t, running.ID, StatusRunning)
		pending := h.enqueue(t, 2)

		notYet, err := h.queue.Prune(ctx, PruneParams{Now: time.Now().Add(FinishedJobMaxAge - time.Hour)})
		if err != nil {
			t.Fatal(err)
		}
		if notYet.Removed != 0 {
			t.Errorf("Removed = %d before the max age, want 0", notYet.Removed)
		}
		later, err := h.queue.Prune(ctx, PruneParams{Now: time.Now().Add(FinishedJobMaxAge + time.Hour)})
		if err != nil {
			t.Fatal(err)
		}
		if later.Removed != 1 {
			t.Errorf("Removed = %d past the max age, want only the finished job", later.Removed)
		}
		if got := h.ids(t, ListParams{}); !slices.Equal(got, []int64{pending.ID, running.ID}) {
			t.Errorf("jobs after the prune = %v, want pending %d and running %d", got, pending.ID, running.ID)
		}
		if _, err := h.queue.Get(ctx, GetParams{ID: finished.ID}); !errors.Is(err, ErrJobNotFound) {
			t.Errorf("Get(pruned job) error = %v, want ErrJobNotFound", err)
		}
		h.fake.release <- nil
		h.waitStatus(t, running.ID, StatusCompleted)
	})

	t.Run("list filters by owner", func(t *testing.T) {
		shared.reset(t)
		aliceJob := shared.finishedJob(t, alice)
		bobJob := shared.finishedJob(t, bob)
		systemJob := shared.finishedJob(t, 0)

		if got := shared.ids(t, ListParams{UserID: alice}); !slices.Equal(got, []int64{aliceJob.ID}) {
			t.Errorf("List(alice) = %v, want only %d", got, aliceJob.ID)
		}
		if got := shared.ids(t, ListParams{}); !slices.Equal(got, []int64{systemJob.ID, bobJob.ID, aliceJob.ID}) {
			t.Errorf("List(every owner) = %v, want every job newest first", got)
		}
	})
}
