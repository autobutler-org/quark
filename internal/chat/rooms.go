package chat

import (
	"cmp"
	"context"
	"database/sql"
	"encoding/base64"
	"errors"
	"log"
	"maps"
	"net/http"
	"slices"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// Voice room limits (#5934).
const (
	// MaxRoomMembers is how many accounts one voice room holds. It stands
	// until the device test (#5844) has a measured number.
	MaxRoomMembers = 8
	// RoomGrace is how long a join may take to connect, and how long someone
	// whose audio connection dropped stays listed.
	RoomGrace = 30 * time.Second
	// RoomMessageInterval is the shortest time between two joins of the same
	// direct message that ask the app to post "Ada is in voice".
	RoomMessageInterval = 5 * time.Minute
	// JoinIDBytes is the size of a joinId.
	JoinIDBytes = 16
	// MaxAnnouncementBytes caps a sealed announcement.
	MaxAnnouncementBytes = 2 << 10
	// MaxRoomRequestBytes caps a join's or leave's body: the announcement in
	// base64 plus room for the JSON around it.
	MaxRoomRequestBytes = 4 << 10
	// roomRetry is how long after a failed permission check it runs again.
	roomRetry = 5 * time.Second
)

var (
	// ErrInvalidJoinID reports a joinId that isn't 16 bytes of base64.
	ErrInvalidJoinID error = serverutil.NewHttpError(http.StatusBadRequest, "a joinId is 16 random bytes in base64")
	// ErrInvalidAnnouncement reports an empty announcement or one over
	// MaxAnnouncementBytes.
	ErrInvalidAnnouncement error = serverutil.NewHttpError(http.StatusBadRequest, "an announcement has 1 byte to 2 KiB, in base64")
	// ErrRoomAnonymous reports joining in an anonymous channel, where a voice
	// would give a person away.
	ErrRoomAnonymous error = serverutil.NewHttpError(http.StatusConflict, "an anonymous channel has no voice room")
	// ErrRoomMultiInstance reports joining in multi-instance mode: who is in
	// a room lives in one process.
	ErrRoomMultiInstance error = serverutil.NewHttpError(http.StatusConflict, "voice rooms are unavailable in multi-instance mode")
	// ErrRoomFull reports a room already holding MaxRoomMembers.
	ErrRoomFull error = serverutil.NewHttpError(http.StatusConflict, "this voice room is full")
	// ErrJoinIDTaken reports a joinId someone else in the room is using.
	ErrJoinIDTaken error = serverutil.NewHttpError(http.StatusConflict, "someone in this room already has that joinId; make a new one")
	// ErrTakenOut reports an app coming back by itself after someone took its
	// account out. The answer carries TakenOutReason.
	ErrTakenOut error = serverutil.NewHttpError(http.StatusConflict, "someone took you out of this voice room; join again to go back")
	// ErrVoiceUnavailable reports joining while the audio server isn't
	// installed or doesn't start. The answer carries VoiceUnavailableReason.
	ErrVoiceUnavailable error = serverutil.NewHttpError(http.StatusConflict, "voice is unavailable on this Quark; run `quark doctor` on it to see what to install")
)

// VoiceUnavailableReason is the reason in the 409 for ErrVoiceUnavailable.
const VoiceUnavailableReason = "voice_unavailable"

// TakenOutReason is the reason in the 409 for ErrTakenOut.
const TakenOutReason = "taken_out"

// SignalPath is where an app opens its audio connection, on the Quark it
// joined through (#5935).
const SignalPath = "/api/v1/chat/rooms/signal/"

// RoomJoin names one account's join of one channel's voice room.
type RoomJoin struct {
	ChannelID int64
	UserID    int64
	// JoinID is JoinIDBytes in base64.
	JoinID string
}

// RoomAudio is what the RoomTracker tells the server passing the sound along.
// Remove and SetCanTalk may name a join that never connected, and come after
// the tracker's own change, so Holds already gives what the join may do. They
// are called with locks held that others join under, so an implementation must
// not wait on the server in them. It may call Connected and Disconnected from
// inside them.
type RoomAudio interface {
	// Open gets a room ready and returns the token that connects join to it,
	// before the join is listed. It returns ErrVoiceUnavailable when the
	// server isn't installed or doesn't start.
	Open(ctx context.Context, join RoomJoin, canTalk bool) (token string, err error)
	// ServeSignal passes the connection an app opens at path, under
	// SignalPath, on to the server. userID is the signed-in account.
	ServeSignal(w http.ResponseWriter, r *http.Request, userID int64, path string)
	// Remove ends a join's connection.
	Remove(join RoomJoin)
	// SetCanTalk starts or stops forwarding a join's sound.
	SetCanTalk(join RoomJoin, canTalk bool)
}

// RoomTracker knows who is in each channel's voice room (#5934). An account
// is in one room at a time, under one joinId. It lives in memory alone:
// nothing is stored or logged, and a restart empties every room.
//
// A change to who is in a room, or to someone's joinId, publishes
// chat_room_changed to the channel's readers.
type RoomTracker struct {
	database *db.DatabaseSqlc
	bus      *eventbus.Bus
	audio    RoomAudio

	// access is held from reading someone's permissions until the tracker
	// reflects them, so a join racing a revocation can't outlive it.
	// ponytail: one lock for every room, held over a query. Lock per channel
	// if joins ever wait on each other.
	access sync.Mutex
	// publishing serializes publish, so the last event about a room always
	// says who is in it now.
	publishing sync.Mutex
	mu         sync.Mutex
	// rooms is each occupied room's members in the order they joined. An
	// empty room has no entry.
	rooms map[int64][]*occupant
	// asked is when each direct message last answered postMessage, for the
	// last RoomMessageInterval.
	asked map[int64]time.Time
	// takenOut is who was taken out of which room and hasn't joined it anew,
	// so that an app that was reconnecting doesn't undo it.
	takenOut map[stay]bool
}

// stay is an account in a channel's room, whatever its joinId.
type stay struct{ channelID, userID int64 }

// occupant is one account in one room.
type occupant struct {
	userID       int64
	joinID       string
	announcement []byte
	joinedAt     time.Time
	canTalk      bool
	// expiry removes the occupant while it has no audio connection, and is
	// nil while it has one.
	expiry *time.Timer
}

// NewRoomTrackerParams configures a RoomTracker.
type NewRoomTrackerParams struct {
	// Database finds who may be in a room and who may hear a change.
	Database *db.DatabaseSqlc
	// EventBus hears chat_room_changed. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Audio is told who to cut off. Nil tells no one.
	Audio RoomAudio
}

// NewRoomTracker returns a tracker with every room empty.
func NewRoomTracker(params NewRoomTrackerParams) *RoomTracker {
	return &RoomTracker{
		database: params.Database,
		bus:      params.EventBus,
		audio:    params.Audio,
		rooms:    map[int64][]*occupant{},
		asked:    map[int64]time.Time{},
		takenOut: map[stay]bool{},
	}
}

// Connected says a join's audio connection is up, so it stays until it
// disconnects or leaves. A join the tracker no longer holds, because it took
// longer than RoomGrace or was removed meanwhile, is sent back to
// RoomAudio.Remove: nobody listens without being listed.
func (t *RoomTracker) Connected(join RoomJoin) {
	t.mu.Lock()
	o := t.held(join)
	if o != nil && o.expiry != nil {
		o.expiry.Stop()
		o.expiry = nil
	}
	t.mu.Unlock()
	if o == nil && t.audio != nil {
		t.audio.Remove(join)
	}
}

// Disconnected says a join's audio connection dropped. It stays listed for
// RoomGrace while the app reconnects. A join the tracker doesn't hold is
// ignored.
func (t *RoomTracker) Disconnected(join RoomJoin) {
	t.mu.Lock()
	defer t.mu.Unlock()
	if o := t.held(join); o != nil && o.expiry == nil {
		t.expire(join.ChannelID, o)
	}
}

// Holds reports whether a join is listed, and whether it may talk.
func (t *RoomTracker) Holds(join RoomJoin) (canTalk, held bool) {
	t.mu.Lock()
	defer t.mu.Unlock()
	o := t.held(join)
	return o != nil && o.canTalk, o != nil
}

// Others reports whether an account other than userID is in any room.
func (t *RoomTracker) Others(userID int64) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	for _, room := range t.rooms {
		if slices.ContainsFunc(room, func(o *occupant) bool { return o.userID != userID }) {
			return true
		}
	}
	return false
}

// Empty takes everyone out of every room, as when the audio server stopped
// and took their connections with it.
func (t *RoomTracker) Empty() {
	var removed []RoomJoin
	t.mu.Lock()
	for channelID := range t.rooms {
		removed = append(removed, t.remove(channelID, func(*occupant) bool { return true })...)
	}
	t.mu.Unlock()
	t.settle(removed)
}

// Watch subscribes to the events that can change who may be in a room and
// returns the loop that acts on them until ctx is done: access_changed (a
// group gained or lost an account), account_changed (an account was turned
// off or deleted) and chat_channel_changed. Run the loop in its own
// goroutine for the life of the server.
func (t *RoomTracker) Watch(ctx context.Context) (run func()) {
	if t == nil || t.bus == nil || t.database == nil {
		return func() {}
	}
	events, unsubscribe := t.bus.Subscribe("chat-rooms")
	return func() {
		defer unsubscribe()
		var retry <-chan time.Time
		check := func(channels []int64) {
			if err := t.recheck(ctx, channels); err != nil && ctx.Err() == nil {
				log.Printf("[chat] checking voice room permissions: %v", err)
				retry = time.After(roomRetry)
			}
		}
		for {
			select {
			case <-ctx.Done():
				return
			case <-retry:
				retry = nil
				check(t.Occupied())
			case evt, ok := <-events:
				if !ok {
					return
				}
				switch evt.Kind {
				case eventbus.EventChatChannelChanged:
					if changed, ok := evt.Data.(eventbus.ChatChannelChanged); ok {
						check([]int64{changed.ChannelID})
					}
				case eventbus.EventAccessChanged, eventbus.EventAccountChanged, eventbus.EventResync:
					check(t.Occupied())
				}
			}
		}
	}
}

// recheck removes everyone in channels who may no longer read them, and turns
// talking on or off for those whose send_messages changed. It checks every
// channel even when one fails, and returns the failures.
func (t *RoomTracker) recheck(ctx context.Context, channels []int64) error {
	var failed error
	for _, channelID := range channels {
		if len(t.userIDs(channelID)) == 0 {
			continue
		}
		failed = errors.Join(failed, t.recheckRoom(ctx, channelID))
	}
	return failed
}

// recheckRoom is recheck for one channel.
func (t *RoomTracker) recheckRoom(ctx context.Context, channelID int64) error {
	t.access.Lock()
	defer t.access.Unlock()
	perms, err := roomPerms(ctx, t.database.Queries, channelID)
	if err != nil {
		return err
	}
	var talk []occupant
	t.mu.Lock()
	removed := t.remove(channelID, func(o *occupant) bool { return !perms[o.userID].Has(PermReadMessages) })
	for _, o := range t.rooms[channelID] {
		if can := perms[o.userID].Has(PermSendMessages); can != o.canTalk {
			o.canTalk = can
			talk = append(talk, *o)
		}
	}
	t.mu.Unlock()
	if t.audio != nil {
		for _, o := range talk {
			t.audio.SetCanTalk(RoomJoin{channelID, o.userID, o.joinID}, o.canTalk)
		}
	}
	t.settle(removed)
	return nil
}

// joinParams is one checked join.
type joinParams struct {
	channelID    int64
	userID       int64
	joinID       string
	announcement []byte
	canTalk      bool
	rejoin       bool
	direct       bool
}

// join puts an account in a room, out of any it was in, and reports whether
// its app should post the direct message's "in voice" message. A room with no
// place left changes nothing. The same join sent again, as when its answer
// was lost, keeps its place and its connection.
func (t *RoomTracker) join(params joinParams) (postMessage bool, err error) {
	t.mu.Lock()
	who := stay{params.channelID, params.userID}
	if params.rejoin && t.takenOut[who] {
		t.mu.Unlock()
		return false, ErrTakenOut
	}
	room := t.rooms[params.channelID]
	others := 0
	for _, o := range room {
		if o.userID == params.userID {
			continue
		}
		if o.joinID == params.joinID {
			t.mu.Unlock()
			return false, ErrJoinIDTaken
		}
		others++
	}
	if others >= MaxRoomMembers {
		t.mu.Unlock()
		return false, ErrRoomFull
	}
	delete(t.takenOut, who)
	now := time.Now()
	if params.direct && len(room) == 0 && !params.rejoin {
		maps.DeleteFunc(t.asked, func(_ int64, at time.Time) bool { return now.Sub(at) >= RoomMessageInterval })
		if _, recent := t.asked[params.channelID]; !recent {
			t.asked[params.channelID] = now
			postMessage = true
		}
	}
	same := t.find(params.channelID, params.joinID)
	var removed []RoomJoin
	for channelID := range t.rooms {
		removed = append(removed, t.remove(channelID, func(o *occupant) bool { return o.userID == params.userID && o != same })...)
	}
	if same != nil {
		same.announcement = params.announcement
		same.canTalk = params.canTalk
	} else {
		o := &occupant{
			userID: params.userID, joinID: params.joinID, announcement: params.announcement,
			joinedAt: now, canTalk: params.canTalk,
		}
		t.expire(params.channelID, o)
		t.rooms[params.channelID] = append(t.rooms[params.channelID], o)
	}
	t.mu.Unlock()
	t.settle(removed, params.channelID)
	return postMessage, nil
}

// leave takes an account's join out of a room, and does nothing when it isn't
// in it.
func (t *RoomTracker) leave(channelID, userID int64, joinID string) {
	t.mu.Lock()
	removed := t.remove(channelID, func(o *occupant) bool { return o.userID == userID && o.joinID == joinID })
	t.mu.Unlock()
	t.settle(removed)
}

// takeOut is leave, asked by someone else: the account's app may not come back
// by itself.
func (t *RoomTracker) takeOut(join RoomJoin) {
	t.mu.Lock()
	removed := t.remove(join.ChannelID, func(o *occupant) bool { return o.userID == join.UserID && o.joinID == join.JoinID })
	if len(removed) > 0 {
		t.takenOut[stay{join.ChannelID, join.UserID}] = true
	}
	t.mu.Unlock()
	t.settle(removed)
}

// expire removes o after RoomGrace unless it connects first. Call it with mu
// held.
func (t *RoomTracker) expire(channelID int64, o *occupant) {
	var timer *time.Timer
	timer = time.AfterFunc(RoomGrace, func() {
		t.mu.Lock()
		// Connecting inside the grace period stopped or replaced this timer.
		removed := t.remove(channelID, func(other *occupant) bool { return other == o && o.expiry == timer })
		t.mu.Unlock()
		t.settle(removed)
	})
	o.expiry = timer
}

// find is the join in a room, or nil. Call it with mu held.
func (t *RoomTracker) find(channelID int64, joinID string) *occupant {
	for _, o := range t.rooms[channelID] {
		if o.joinID == joinID {
			return o
		}
	}
	return nil
}

// held is the join in its room, when it is that account's, or nil. Call it
// with mu held.
func (t *RoomTracker) held(join RoomJoin) *occupant {
	if o := t.find(join.ChannelID, join.JoinID); o != nil && o.userID == join.UserID {
		return o
	}
	return nil
}

// remove takes the matching occupants out of a room and returns their joins,
// for settle once mu is released. Call it with mu held.
func (t *RoomTracker) remove(channelID int64, match func(*occupant) bool) []RoomJoin {
	var removed []RoomJoin
	left := slices.DeleteFunc(t.rooms[channelID], func(o *occupant) bool {
		if !match(o) {
			return false
		}
		if o.expiry != nil {
			o.expiry.Stop()
		}
		removed = append(removed, RoomJoin{channelID, o.userID, o.joinID})
		return true
	})
	if len(left) == 0 {
		delete(t.rooms, channelID)
	} else {
		t.rooms[channelID] = left
	}
	return removed
}

// settle cuts off the removed joins and publishes every room they were in,
// along with changed. Call it with mu released.
func (t *RoomTracker) settle(removed []RoomJoin, changed ...int64) {
	for _, join := range removed {
		if t.audio != nil {
			t.audio.Remove(join)
		}
		if !slices.Contains(changed, join.ChannelID) {
			changed = append(changed, join.ChannelID)
		}
	}
	for _, channelID := range changed {
		t.publish(channelID)
	}
}

// publish tells a channel's readers who is in its room now. It reads the room
// when it sends rather than when it was called, so two changes racing each
// other still end on the right one. A failed lookup publishes nothing: the
// app catches up from GET /chat/rooms.
func (t *RoomTracker) publish(channelID int64) {
	if t.database == nil || t.bus == nil {
		return
	}
	t.publishing.Lock()
	defer t.publishing.Unlock()
	audience, err := readers(context.Background(), t.database.Queries, channelID)
	if err != nil || len(audience) == 0 {
		return
	}
	t.bus.Publish(eventbus.Event{Kind: eventbus.EventChatRoomChanged, Data: eventbus.ChatRoomChanged{
		ChannelID: channelID,
		UserIDs:   t.userIDs(channelID),
		Audience:  audience,
	}})
}

// Occupied lists the channels with someone in their room, in id order.
func (t *RoomTracker) Occupied() []int64 {
	t.mu.Lock()
	defer t.mu.Unlock()
	return slices.Sorted(maps.Keys(t.rooms))
}

// userIDs lists the accounts in a room in the order they joined.
func (t *RoomTracker) userIDs(channelID int64) []int64 {
	ids := []int64{}
	for _, member := range t.room(channelID).Members {
		ids = append(ids, member.UserID)
	}
	return ids
}

// room is who is in a room, in the order they joined.
func (t *RoomTracker) room(channelID int64) Room {
	t.mu.Lock()
	defer t.mu.Unlock()
	room := Room{ChannelID: channelID, Members: []RoomMember{}}
	for _, o := range t.rooms[channelID] {
		room.Members = append(room.Members, RoomMember{
			UserID: o.userID, JoinID: o.joinID, Announcement: o.announcement, JoinedAt: o.joinedAt,
		})
	}
	return room
}

// roomPerms is each active account's effective set on a channel. A channel
// that doesn't exist has none.
func roomPerms(ctx context.Context, queries db.Querier, channelID int64) (map[int64]Perms, error) {
	users, err := memberUsers(ctx, queries, channelID)
	perms := make(map[int64]Perms, len(users))
	for _, user := range users {
		perms[user.UserID] = user.Perms
	}
	return perms, err
}

// RoomMember is one account in a voice room.
type RoomMember struct {
	UserID int64 `json:"userId"`
	// JoinID is the 16 random bytes, in base64, the account's app picked for
	// this join.
	JoinID string `json:"joinId"`
	// Announcement is the app's sealed announcement, which the Quark can't
	// read.
	Announcement []byte    `json:"announcement"`
	JoinedAt     time.Time `json:"joinedAt"`
}

// Room is who is in one channel's voice room, in the order they joined.
type Room struct {
	ChannelID int64        `json:"channelId"`
	Members   []RoomMember `json:"members"`
}

// RoomOccupants is the accounts in one occupied voice room, in the order they
// joined.
type RoomOccupants struct {
	ChannelID int64   `json:"channelId"`
	UserIDs   []int64 `json:"userIds"`
}

// ListRoomsResult is the occupied voice rooms the caller may see, in channel
// id order.
type ListRoomsResult struct {
	Rooms []RoomOccupants `json:"rooms"`
	// Available is whether this Quark has voice rooms at all. False means
	// every join is refused.
	Available bool `json:"available"`
}

// ListRooms returns the occupied rooms of the channels principal reads. An
// admin outside a channel doesn't see its room. multiInstance says rooms are
// not available.
func ListRooms(ctx context.Context, database *db.DatabaseSqlc, tracker *RoomTracker, principal accessutil.Principal, multiInstance bool) (ListRoomsResult, error) {
	if database == nil {
		return ListRoomsResult{}, accessutil.ErrNoDatabase
	}
	channels, err := namedReadableChannels(ctx, database.Queries, principal.UserID)
	if err != nil {
		return ListRoomsResult{}, err
	}
	rooms := []RoomOccupants{}
	for _, channelID := range channels {
		if ids := tracker.userIDs(channelID); len(ids) > 0 {
			rooms = append(rooms, RoomOccupants{ChannelID: channelID, UserIDs: ids})
		}
	}
	slices.SortFunc(rooms, func(a, b RoomOccupants) int { return cmp.Compare(a.ChannelID, b.ChannelID) })
	return ListRoomsResult{Rooms: rooms, Available: !multiInstance}, nil
}

// GetRoom returns who is in a channel's voice room. Anyone who doesn't read
// the channel gets ErrChannelNotFound, admins included.
func GetRoom(ctx context.Context, database *db.DatabaseSqlc, tracker *RoomTracker, principal accessutil.Principal, channelID int64) (Room, error) {
	if database == nil {
		return Room{}, accessutil.ErrNoDatabase
	}
	if _, err := memberPerms(ctx, database.Queries, principal, channelID); err != nil {
		return Room{}, err
	}
	return tracker.room(channelID), nil
}

// JoinRoomParams puts the caller in a channel's voice room.
type JoinRoomParams struct {
	Ctx       context.Context
	Database  *db.DatabaseSqlc
	Tracker   *RoomTracker
	Principal accessutil.Principal
	ChannelID int64
	// JoinID is JoinIDBytes random bytes, new for each join.
	JoinID []byte
	// Announcement is opaque, 1 to MaxAnnouncementBytes long.
	Announcement []byte
	// Rejoin says the app is reconnecting rather than joining afresh.
	Rejoin bool
	// MultiInstance refuses the join.
	MultiInstance bool
}

// JoinRoomResult is the room as the caller joined it.
type JoinRoomResult struct {
	Room Room `json:"room"`
	// CanTalk is whether the caller holds send_messages; without it they
	// only listen.
	CanTalk bool `json:"canTalk"`
	// PostMessage asks the app to post the message that says the caller is
	// in voice.
	PostMessage bool `json:"postMessage"`
	// URL is where the app opens its audio connection: a path on the Quark
	// it joined through.
	URL string `json:"url"`
	// Token connects this join to this room, and is good for a minute.
	Token string `json:"token"`
}

// JoinRoom puts the caller in a channel's voice room, out of any other they
// were in on any device. It needs read_messages: anyone else gets
// ErrChannelNotFound, admins included.
func JoinRoom(params JoinRoomParams) (JoinRoomResult, error) {
	if params.Database == nil {
		return JoinRoomResult{}, accessutil.ErrNoDatabase
	}
	t, queries := params.Tracker, params.Database.Queries
	t.access.Lock()
	defer t.access.Unlock()
	perms, err := roomPerms(params.Ctx, queries, params.ChannelID)
	if err != nil {
		return JoinRoomResult{}, err
	}
	mine := perms[params.Principal.UserID]
	if !mine.Has(PermReadMessages) {
		return JoinRoomResult{}, ErrChannelNotFound
	}
	channel, err := queries.GetChatChannel(params.Ctx, params.ChannelID)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return JoinRoomResult{}, ErrChannelNotFound
	case err != nil:
		return JoinRoomResult{}, err
	case channel.Anonymous != 0:
		return JoinRoomResult{}, ErrRoomAnonymous
	case params.MultiInstance:
		return JoinRoomResult{}, ErrRoomMultiInstance
	case len(params.JoinID) != JoinIDBytes:
		return JoinRoomResult{}, ErrInvalidJoinID
	case len(params.Announcement) == 0 || len(params.Announcement) > MaxAnnouncementBytes:
		return JoinRoomResult{}, ErrInvalidAnnouncement
	}
	canTalk := mine.Has(PermSendMessages)
	join := RoomJoin{params.ChannelID, params.Principal.UserID, base64.StdEncoding.EncodeToString(params.JoinID)}
	var token string
	if t.audio != nil {
		// The first join waits here, with access held, while the server
		// starts. Nobody is in a room then, so no one's removal waits on it.
		if token, err = t.audio.Open(params.Ctx, join, canTalk); err != nil {
			return JoinRoomResult{}, err
		}
	}
	postMessage, err := t.join(joinParams{
		channelID:    join.ChannelID,
		userID:       join.UserID,
		joinID:       join.JoinID,
		announcement: params.Announcement,
		canTalk:      canTalk,
		rejoin:       params.Rejoin,
		direct:       channel.Kind == KindDirect,
	})
	if err != nil {
		return JoinRoomResult{}, err
	}
	return JoinRoomResult{
		Room: t.room(params.ChannelID), CanTalk: canTalk, PostMessage: postMessage, URL: SignalPath, Token: token,
	}, nil
}

// LeaveRoom takes the caller's join out of a channel's voice room. Not being
// in it is not an error. Anyone who doesn't read the channel gets
// ErrChannelNotFound, admins included.
func LeaveRoom(ctx context.Context, database *db.DatabaseSqlc, tracker *RoomTracker, principal accessutil.Principal, channelID int64, joinID []byte) error {
	if database == nil {
		return accessutil.ErrNoDatabase
	}
	if _, err := memberPerms(ctx, database.Queries, principal, channelID); err != nil {
		return err
	}
	if len(joinID) != JoinIDBytes {
		return ErrInvalidJoinID
	}
	tracker.leave(channelID, principal.UserID, base64.StdEncoding.EncodeToString(joinID))
	return nil
}

// TakeOutOfRoom ends another account's join of a channel's voice room, named
// by its joinId so that a later one is left alone. A join that already ended
// is not an error. It needs send_messages. Anyone who doesn't read the channel
// gets ErrChannelNotFound, admins included.
func TakeOutOfRoom(ctx context.Context, database *db.DatabaseSqlc, tracker *RoomTracker, principal accessutil.Principal, channelID, userID int64, joinID []byte) error {
	if database == nil {
		return accessutil.ErrNoDatabase
	}
	perms, err := memberPerms(ctx, database.Queries, principal, channelID)
	if err != nil {
		return err
	}
	if !perms.Has(PermSendMessages) {
		return ErrForbidden
	}
	if len(joinID) != JoinIDBytes {
		return ErrInvalidJoinID
	}
	tracker.takeOut(RoomJoin{channelID, userID, base64.StdEncoding.EncodeToString(joinID)})
	return nil
}
