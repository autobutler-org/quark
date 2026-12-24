package backup

// cspell:ignore backblazeb

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// OffsiteSerial stands where a backup drive's serial does for the off-site
// copy (#4448): it names the copy's lock, its run cache row, its database
// dump staging folder, and the target of the snapshot-backup job that writes
// it. No drive has it, so nothing that lists drives ever meets it.
const OffsiteSerial = "offsite-cloud"

const (
	// offsiteTargetKey is the settings row holding the off-site copy's
	// [offsiteTarget] as JSON. No row, an empty one, or one nobody can read is
	// a Quark with no off-site copy set up.
	offsiteTargetKey = "offsiteTarget:cloud"
	// offsiteStateKey is the settings row holding how the copies have gone,
	// an [offsiteState] as JSON.
	offsiteStateKey = "offsiteState:cloud"
)

// The storage providers setup offers. They differ only in the hints the app
// shows and in the region restic signs requests for: every one is reached
// through restic's s3: backend.
const (
	OffsiteProviderB2 = "backblaze-b2"
	OffsiteProviderR2 = "cloudflare-r2"
	OffsiteProviderS3 = "s3"
)

// The schedules an off-site copy can follow.
const (
	// OffsiteScheduleOvernight copies every night between
	// [offsiteWindowStartHour] and [offsiteWindowEndHour], and stops when the
	// window closes so the household's daytime internet is left alone.
	OffsiteScheduleOvernight = "overnight"
	// OffsiteScheduleDaily copies once every 24 hours, whenever it is due.
	OffsiteScheduleDaily = "daily"
	// OffsiteScheduleWeekly copies once a week, inside the overnight window.
	OffsiteScheduleWeekly = "weekly"
)

// The upload speeds an off-site copy can be held to.
const (
	// OffsiteSpeedGentle leaves room for video calls on a 10 Mbps uplink.
	OffsiteSpeedGentle = "gentle"
	// OffsiteSpeedFaster finishes sooner without flooding the home router.
	OffsiteSpeedFaster = "faster"
	// OffsiteSpeedUnlimited sets no limit.
	OffsiteSpeedUnlimited = "unlimited"
)

// offsiteSpeedsKiB is restic's --limit-upload for each speed, in KiB/s: 4 Mbps
// and 25 Mbps. Unlimited passes no limit.
var offsiteSpeedsKiB = map[string]int{
	OffsiteSpeedGentle:    500,
	OffsiteSpeedFaster:    3125,
	OffsiteSpeedUnlimited: 0,
}

// offsiteRecoveryKeyWords is how many words a Backup Recovery Key has: 128
// bits, as an account's recovery phrase.
const offsiteRecoveryKeyWords = authutil.RecoveryPhraseWords

// offsiteBucketName is what restic's s3: backend can address as a path-style
// bucket: 3 to 63 letters, digits, dots and dashes, starting and ending with a
// letter or digit. Backblaze B2 keeps the case a name was made with.
var offsiteBucketName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]{1,61}[A-Za-z0-9]$`)

// The requests setting up an off-site copy refuses. The messages are written
// for the person filling in the form, and travel to the app unchanged.
var (
	ErrOffsiteProvider    error = serverutil.NewHttpError(http.StatusBadRequest, "Choose Backblaze B2, Cloudflare R2, or another S3-compatible provider.")
	ErrOffsiteEndpoint    error = serverutil.NewHttpError(http.StatusBadRequest, "The storage address isn't one Quark can use. Copy it from your provider's bucket page; it looks like s3.us-west-004.backblazeb2.com.")
	ErrOffsiteBucket      error = serverutil.NewHttpError(http.StatusBadRequest, "The bucket name isn't one Quark can use. It is 3 to 63 letters, numbers, dots and dashes.")
	ErrOffsiteAccessKey   error = serverutil.NewHttpError(http.StatusBadRequest, "Enter the key ID and the key your provider gave you for this bucket.")
	ErrOffsiteSchedule    error = serverutil.NewHttpError(http.StatusBadRequest, "Choose overnight, daily or weekly.")
	ErrOffsiteSpeed       error = serverutil.NewHttpError(http.StatusBadRequest, "Choose gentle, faster or unlimited.")
	ErrOffsiteTimeZone    error = serverutil.NewHttpError(http.StatusBadRequest, "Quark couldn't tell what time zone you are in.")
	ErrOffsiteRecoveryKey error = serverutil.NewHttpError(http.StatusBadRequest, "The Backup Recovery Key must be the 16 words shown during setup.")
	// ErrOffsiteNotSetUp reports an action on an off-site copy nobody set up.
	ErrOffsiteNotSetUp error = serverutil.NewHttpError(http.StatusNotFound, "Off-site backup isn't set up.")
	// ErrOffsiteBusy reports turning the off-site copy off while it is copying.
	ErrOffsiteBusy error = serverutil.NewHttpError(http.StatusConflict, "A copy is running. Wait for it to finish, or stop it in Jobs, then try again.")
)

// offsiteTarget is the off-site copy as its settings row holds it. Nothing in
// it is secret in the clear: Credentials is sealed under the Quark's machine
// key ([sealOffsiteCredentials]), and the Backup Recovery Key is never stored.
type offsiteTarget struct {
	Provider string `json:"provider"`
	// Endpoint is the provider's S3 address, always https and with no path.
	Endpoint string `json:"endpoint"`
	Bucket   string `json:"bucket"`
	// Region is what restic signs requests for; empty lets restic ask the
	// provider.
	Region   string `json:"region,omitempty"`
	Schedule string `json:"schedule"`
	Speed    string `json:"speed"`
	// TimeZone is the IANA zone the overnight window is in: the admin's, as
	// their app named it at setup.
	TimeZone string `json:"timeZone"`
	// Credentials is the sealed access key pair.
	Credentials string `json:"credentials"`
	// RecoveryKeyAddedAt is when the household's Backup Recovery Key was added
	// to this repository as its second key. The zero time means it has none.
	RecoveryKeyAddedAt time.Time `json:"recoveryKeyAddedAt,omitzero"`
}

// configured reports whether the row holds a target at all.
func (t offsiteTarget) configured() bool {
	return t.Endpoint != "" && t.Bucket != ""
}

// sameRepository reports whether other names the repository t does.
func (t offsiteTarget) sameRepository(other offsiteTarget) bool {
	return t.Endpoint == other.Endpoint && t.Bucket == other.Bucket
}

// location is the zone the overnight window is in, UTC when the stored name
// is one this Quark's zone database no longer knows.
func (t offsiteTarget) location() *time.Location {
	if zone, err := time.LoadLocation(t.TimeZone); err == nil && t.TimeZone != "" && t.TimeZone != "Local" {
		return zone
	}
	return time.UTC
}

// offsiteState is how the off-site copies have gone.
type offsiteState struct {
	// LastStartedAt is when a copy was last queued, by the schedule or by hand.
	LastStartedAt time.Time `json:"lastStartedAt,omitzero"`
	// LastSuccessAt is when a copy last finished whole.
	LastSuccessAt time.Time `json:"lastSuccessAt,omitzero"`
	// PausedAt is when a copy last stopped because the overnight window
	// closed. What it uploaded stays, and the next night continues from it.
	PausedAt time.Time `json:"pausedAt,omitzero"`
	// LastFailureAt and Failure describe the last copy that failed, and
	// Failures counts the failures since the last success or pause.
	LastFailureAt time.Time      `json:"lastFailureAt,omitzero"`
	Failure       OffsiteFailure `json:"failure,omitempty"`
	Failures      int            `json:"failures,omitempty"`
	// LastPrunedAt is when old copies were last removed from the bucket.
	LastPrunedAt time.Time `json:"lastPrunedAt,omitzero"`
}

// normalizeOffsiteEndpoint turns what a person pasted from their provider's
// bucket page into the https address restic is given: a bare host gets
// https://, a trailing slash goes, and anything else — http, a path, a query,
// a user name — is [ErrOffsiteEndpoint].
func normalizeOffsiteEndpoint(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" || strings.ContainsAny(raw, " \t\r\n") {
		return "", ErrOffsiteEndpoint
	}
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil ||
		u.RawQuery != "" || u.Fragment != "" || (u.Path != "" && u.Path != "/") {
		return "", ErrOffsiteEndpoint
	}
	return "https://" + strings.ToLower(u.Host), nil
}

// normalizeOffsiteRecoveryKey returns the Backup Recovery Key as restic is
// given it: its 16 words in lowercase, one space apart. Anything that is not
// 16 words of the recovery word list is [ErrOffsiteRecoveryKey].
func normalizeOffsiteRecoveryKey(raw string) (string, error) {
	words := strings.Fields(strings.ToLower(raw))
	if len(words) != offsiteRecoveryKeyWords {
		return "", ErrOffsiteRecoveryKey
	}
	for _, word := range words {
		if !authutil.IsRecoveryWord(word) {
			return "", ErrOffsiteRecoveryKey
		}
	}
	return strings.Join(words, " "), nil
}

// validOffsiteSecret reports whether s can be half of an access key pair:
// something, of a sane length, with nothing a provider never puts in a key.
func validOffsiteSecret(s string) bool {
	if s == "" || len(s) > 256 {
		return false
	}
	for _, r := range s {
		if r <= ' ' || r == 0x7f {
			return false
		}
	}
	return true
}

// validateOffsiteTarget checks everything about a target but its access keys
// and returns it as it would be stored, without credentials. An empty speed
// is the schedule's own: faster overnight, gentle when a copy may run by day.
func validateOffsiteTarget(provider, endpoint, bucket, region, schedule, speed, timeZone string) (offsiteTarget, error) {
	switch provider {
	case OffsiteProviderB2, OffsiteProviderR2, OffsiteProviderS3:
	default:
		return offsiteTarget{}, ErrOffsiteProvider
	}
	endpoint, err := normalizeOffsiteEndpoint(endpoint)
	if err != nil {
		return offsiteTarget{}, err
	}
	bucket = strings.TrimSpace(bucket)
	if !offsiteBucketName.MatchString(bucket) {
		return offsiteTarget{}, ErrOffsiteBucket
	}
	region = strings.TrimSpace(region)
	if region == "" && provider == OffsiteProviderR2 {
		// R2 has one region, and refuses a request signed for any other.
		region = "auto"
	}
	if len(region) > 64 || strings.ContainsFunc(region, func(r rune) bool {
		return (r < 'a' || r > 'z') && (r < '0' || r > '9') && r != '-'
	}) {
		return offsiteTarget{}, ErrOffsiteEndpoint
	}
	switch schedule {
	case OffsiteScheduleOvernight, OffsiteScheduleDaily, OffsiteScheduleWeekly:
	default:
		return offsiteTarget{}, ErrOffsiteSchedule
	}
	if speed == "" {
		speed = OffsiteSpeedFaster
		if schedule == OffsiteScheduleDaily {
			speed = OffsiteSpeedGentle
		}
	}
	if _, ok := offsiteSpeedsKiB[speed]; !ok {
		return offsiteTarget{}, ErrOffsiteSpeed
	}
	// "Local" and "" are the server's own zone, which says nothing about the
	// household's night.
	if _, err := time.LoadLocation(timeZone); err != nil || timeZone == "" || timeZone == "Local" {
		return offsiteTarget{}, ErrOffsiteTimeZone
	}
	return offsiteTarget{
		Provider: provider, Endpoint: endpoint, Bucket: bucket, Region: region,
		Schedule: schedule, Speed: speed, TimeZone: timeZone,
	}, nil
}

// readOffsiteTarget reads the off-site copy's settings row. No row, or one
// nobody can read, is the zero target, which is not configured.
func readOffsiteTarget(ctx context.Context, queries db.Querier) (offsiteTarget, error) {
	var target offsiteTarget
	if err := readOffsiteRow(ctx, queries, offsiteTargetKey, &target); err != nil {
		return offsiteTarget{}, err
	}
	return target, nil
}

// readOffsiteState reads how the copies have gone; the zero state before any.
func readOffsiteState(ctx context.Context, queries db.Querier) (offsiteState, error) {
	var state offsiteState
	if err := readOffsiteRow(ctx, queries, offsiteStateKey, &state); err != nil {
		return offsiteState{}, err
	}
	return state, nil
}

func readOffsiteRow(ctx context.Context, queries db.Querier, key string, into any) error {
	value, err := queries.GetSetting(ctx, key)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("read %s: %w", key, err)
	}
	// A row nobody can read is left as the zero value.
	_ = json.Unmarshal([]byte(value), into)
	return nil
}

func writeOffsiteRow(ctx context.Context, queries db.Querier, key string, row any) error {
	value, err := json.Marshal(row)
	if err != nil {
		return err
	}
	if err := queries.SetSetting(ctx, db.SetSettingParams{Key: key, Value: string(value)}); err != nil {
		return fmt.Errorf("save %s: %w", key, err)
	}
	return nil
}
