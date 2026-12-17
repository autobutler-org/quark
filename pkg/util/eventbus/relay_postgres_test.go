package eventbus_test

import (
	"context"
	"encoding/json"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func TestPostgresRelayCrossInstanceDelivery(t *testing.T) {
	dbA, dbB := dbtest.NewDBPair(t)

	busA := eventbus.New()
	busB := eventbus.New()

	var resyncsB atomic.Int32
	relayA := eventbus.NewPostgresRelay(eventbus.PostgresRelayConfig{
		Bus: busA,
		DB:  dbA.Db,
	})
	relayB := eventbus.NewPostgresRelay(eventbus.PostgresRelayConfig{
		Bus:      busB,
		DB:       dbB.Db,
		OnResync: func() { resyncsB.Add(1) },
	})

	ctx, cancel := context.WithCancel(context.Background())
	doneA, doneB := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(doneA)
		relayA.Run(ctx)
	}()
	go func() {
		defer close(doneB)
		relayB.Run(ctx)
	}()
	defer func() {
		cancel()
		<-doneA
		<-doneB
	}()

	readyCtx, readyCancel := context.WithTimeout(ctx, 5*time.Second)
	defer readyCancel()
	if err := relayA.WaitReady(readyCtx); err != nil {
		t.Fatalf("relayA WaitReady: %v", err)
	}
	if err := relayB.WaitReady(readyCtx); err != nil {
		t.Fatalf("relayB WaitReady: %v", err)
	}

	chA, unsubA := busA.Subscribe("sub-a")
	defer unsubA()
	chB, unsubB := busB.Subscribe("sub-b")
	defer unsubB()

	// 1. File upload event crosses from A to B without duplicating on A.
	busA.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: "users/admin/live.txt"})
	localA := receive(t, chA)
	remoteB := receive(t, chB)
	if localA.Path != "users/admin/live.txt" || remoteB.Path != "users/admin/live.txt" || remoteB.Kind != eventbus.EventUpload {
		t.Fatalf("upload mismatch: local=%+v remote=%+v", localA, remoteB)
	}
	if remoteB.Seq != 1 || busB.Seq() != 1 {
		t.Fatalf("busB Seq = %d (evt %d), want 1", busB.Seq(), remoteB.Seq)
	}

	// 2. Chat event with json:"-" Audience crosses with exact concrete type.
	busA.Publish(eventbus.Event{
		Kind: eventbus.EventChatMessageCreated,
		Data: eventbus.ChatMessageChanged{
			ChannelID: 4,
			MessageID: 99,
			Message:   json.RawMessage(`{"id":99,"ciphertext":"YWJj"}`),
			Audience:  []int64{10, 20},
		},
	})
	_ = receive(t, chA)
	gotChat := receive(t, chB)
	chatData, ok := gotChat.Data.(eventbus.ChatMessageChanged)
	if !ok {
		t.Fatalf("got %T, want ChatMessageChanged", gotChat.Data)
	}
	if chatData.ChannelID != 4 || chatData.MessageID != 99 || !reflect.DeepEqual(chatData.Audience, []int64{10, 20}) {
		t.Fatalf("unexpected ChatMessageChanged: %+v", chatData)
	}

	// 3. Job event preserves json:"-" UserID and concrete Job type.
	busA.Publish(eventbus.Event{
		Kind: eventbus.EventJobCompleted,
		Data: eventbus.Job{
			ID:     77,
			Kind:   "video_transcode",
			Status: "completed",
			UserID: 42,
			Params: json.RawMessage(`{"serial":"","relPath":"users/bob/v.mp4"}`),
		},
	})
	_ = receive(t, chA)
	gotJob := receive(t, chB)
	jobData, ok := gotJob.Data.(eventbus.Job)
	if !ok || jobData.ID != 77 || jobData.UserID != 42 {
		t.Fatalf("got %#v, want Job{ID: 77, UserID: 42}", gotJob.Data)
	}

	// 4. Oversized event downgrades to resync and invokes OnResync on peer.
	busA.Publish(eventbus.Event{
		Kind: eventbus.EventChatMessageCreated,
		Data: eventbus.ChatMessageChanged{
			ChannelID: 4,
			MessageID: 100,
			Message:   map[string]any{"ciphertext": strings.Repeat("x", eventbus.MaxRelayPayloadBytes+500)},
			Audience:  []int64{10},
		},
	})
	_ = receive(t, chA)
	gotResync := receive(t, chB)
	if gotResync.Kind != eventbus.EventResync {
		t.Fatalf("oversized event delivered %q, want %q", gotResync.Kind, eventbus.EventResync)
	}
	if resyncsB.Load() != 1 {
		t.Fatalf("relayB OnResync called %d times, want 1", resyncsB.Load())
	}

	// Confirm A did not receive echoes of its own four events.
	select {
	case echo := <-chA:
		t.Fatalf("busA received unexpected echo of its own event: %+v", echo)
	case <-time.After(150 * time.Millisecond):
	}
}
