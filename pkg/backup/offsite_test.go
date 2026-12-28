package backup

// cspell:ignore backblazeb

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

// testRecoveryKey is 16 words of the recovery word list.
const testRecoveryKey = "abandon ability able about above absent absorb abstract absurd abuse access accident account accuse achieve acid"

const (
	testAccessKeyID = "0041a2b3c4d5e6f0000000001"
	testSecretKey   = "K004SecretSecretSecretSecretSecret"
)

func TestValidateOffsiteTarget(t *testing.T) {
	t.Parallel()
	valid := func() []string {
		return []string{OffsiteProviderB2, "s3.us-west-004.backblazeb2.com", "smith-family-quark", "", OffsiteScheduleOvernight, "", "America/Chicago"}
	}
	cases := []struct {
		name   string
		change func(f []string)
		want   error
		check  func(t *testing.T, got offsiteTarget)
	}{
		{name: "a bare host gets https, and overnight is faster", change: func([]string) {}, check: func(t *testing.T, got offsiteTarget) {
			if got.Endpoint != "https://s3.us-west-004.backblazeb2.com" || got.Speed != OffsiteSpeedFaster || got.Region != "" {
				t.Errorf("got %+v", got)
			}
		}},
		{name: "a pasted https address loses its slash and case", change: func(f []string) { f[1] = " HTTPS://S3.Example.com/ " }, check: func(t *testing.T, got offsiteTarget) {
			if got.Endpoint != "https://s3.example.com" {
				t.Errorf("endpoint = %q", got.Endpoint)
			}
		}},
		{name: "daily is gentle", change: func(f []string) { f[4] = OffsiteScheduleDaily }, check: func(t *testing.T, got offsiteTarget) {
			if got.Speed != OffsiteSpeedGentle {
				t.Errorf("speed = %q, want gentle", got.Speed)
			}
		}},
		{name: "R2 is signed for auto", change: func(f []string) { f[0] = OffsiteProviderR2 }, check: func(t *testing.T, got offsiteTarget) {
			if got.Region != "auto" {
				t.Errorf("region = %q, want auto", got.Region)
			}
		}},
		{name: "unknown provider", change: func(f []string) { f[0] = "dropbox" }, want: ErrOffsiteProvider},
		{name: "plain http", change: func(f []string) { f[1] = "http://s3.example.com" }, want: ErrOffsiteEndpoint},
		{name: "a path", change: func(f []string) { f[1] = "https://s3.example.com/bucket" }, want: ErrOffsiteEndpoint},
		{name: "a user name", change: func(f []string) { f[1] = "https://key:secret@s3.example.com" }, want: ErrOffsiteEndpoint},
		{name: "a query", change: func(f []string) { f[1] = "https://s3.example.com?x=1" }, want: ErrOffsiteEndpoint},
		{name: "no endpoint", change: func(f []string) { f[1] = "" }, want: ErrOffsiteEndpoint},
		{name: "a restic option in the region", change: func(f []string) { f[3] = "us east;rm" }, want: ErrOffsiteEndpoint},
		{name: "short bucket", change: func(f []string) { f[2] = "ab" }, want: ErrOffsiteBucket},
		{name: "bucket with a slash", change: func(f []string) { f[2] = "family/quark" }, want: ErrOffsiteBucket},
		{name: "bucket starting with a dash", change: func(f []string) { f[2] = "-family" }, want: ErrOffsiteBucket},
		{name: "unknown schedule", change: func(f []string) { f[4] = "hourly" }, want: ErrOffsiteSchedule},
		{name: "unknown speed", change: func(f []string) { f[5] = "ludicrous" }, want: ErrOffsiteSpeed},
		{name: "no time zone", change: func(f []string) { f[6] = "" }, want: ErrOffsiteTimeZone},
		{name: "the server's own zone", change: func(f []string) { f[6] = "Local" }, want: ErrOffsiteTimeZone},
		{name: "an unknown zone", change: func(f []string) { f[6] = "Mars/Olympus" }, want: ErrOffsiteTimeZone},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := valid()
			tc.change(f)
			got, err := validateOffsiteTarget(f[0], f[1], f[2], f[3], f[4], f[5], f[6])
			if !errors.Is(err, tc.want) {
				t.Fatalf("err = %v, want %v", err, tc.want)
			}
			if tc.want != nil && serverutil.HTTPStatusOf(err) != 400 {
				t.Errorf("status = %d, want 400", serverutil.HTTPStatusOf(err))
			}
			if tc.check != nil {
				tc.check(t, got)
			}
		})
	}
}

func TestNormalizeOffsiteRecoveryKey(t *testing.T) {
	t.Parallel()
	got, err := normalizeOffsiteRecoveryKey("  Abandon ability\table about above absent absorb abstract\nabsurd abuse access accident account accuse achieve ACID ")
	if err != nil || got != testRecoveryKey {
		t.Fatalf("normalized = %q, %v; want the 16 words one space apart", got, err)
	}
	for name, phrase := range map[string]string{
		"15 words":       strings.TrimSuffix(testRecoveryKey, " acid"),
		"17 words":       testRecoveryKey + " acid",
		"a foreign word": strings.Replace(testRecoveryKey, "acid", "hunter2", 1),
		"empty":          "",
	} {
		if _, err := normalizeOffsiteRecoveryKey(phrase); !errors.Is(err, ErrOffsiteRecoveryKey) {
			t.Errorf("%s: err = %v, want ErrOffsiteRecoveryKey", name, err)
		}
	}
}

// The access keys are stored sealed under a 0600 machine key beside the other
// machine secrets, open again on this Quark, and open nowhere else.
func TestOffsiteCredentials_SealedUnderTheMachineKey(t *testing.T) {
	t.Parallel()
	dataDir := t.TempDir()
	creds := offsiteCredentials{AccessKeyID: testAccessKeyID, SecretAccessKey: testSecretKey}
	sealed, err := sealOffsiteCredentials(dataDir, creds)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(sealed, testAccessKeyID) || strings.Contains(sealed, testSecretKey) {
		t.Fatalf("sealed value holds a key in the clear: %q", sealed)
	}
	info, err := os.Stat(OffsiteCredsKeyPath(dataDir))
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("machine key = %v, %v; want a 0600 file", info, err)
	}
	if rel, _ := filepath.Rel(dataDir, OffsiteCredsKeyPath(dataDir)); rel != filepath.Join("secrets", "offsite-creds.key") {
		t.Errorf("machine key at %q, want secrets/offsite-creds.key", rel)
	}

	if got, err := openOffsiteCredentials(dataDir, sealed); err != nil || got != creds {
		t.Fatalf("open = %+v, %v; want the keys back", got, err)
	}
	again, _ := sealOffsiteCredentials(dataDir, creds)
	if again == sealed {
		t.Error("sealing twice gave the same value: the nonce is not random")
	}

	// A replacement Quark has a machine key of its own.
	if _, err := openOffsiteCredentials(t.TempDir(), sealed); !errors.Is(err, ErrOffsiteCredentialsUnreadable) {
		t.Errorf("open on another Quark = %v, want ErrOffsiteCredentialsUnreadable", err)
	}
	tampered := sealed[:len(sealed)-4] + "AAA="
	for name, value := range map[string]string{"tampered": tampered, "empty": "", "not base64": "!!"} {
		if _, err := openOffsiteCredentials(dataDir, value); !errors.Is(err, ErrOffsiteCredentialsUnreadable) {
			t.Errorf("%s: err = %v, want ErrOffsiteCredentialsUnreadable", name, err)
		}
	}
}

// resticCall is one invocation of the restic binary a test recorded.
type resticCall struct {
	args  []string
	env   []string
	stdin string
}

// recordingOffsite opens repo with the production opener and replaces the
// restic binary with respond, recording every call.
func recordingOffsite(t *testing.T, repo OffsiteRepository, respond func(args []string) ([]byte, error)) (*ExecResticRunner, *[]resticCall) {
	t.Helper()
	opened, fsys := OpenOffsiteRepository(repo)
	if fsys != nil {
		t.Fatalf("target VFS = %v, want nil: the bucket has none", fsys)
	}
	runner := opened.(*ExecResticRunner)
	var calls []resticCall
	runner.lookPath = func(string) (string, error) { return "/usr/bin/restic", nil }
	runner.run = func(_ context.Context, _ string, args []string, env []string, _ func(string)) ([]byte, error) {
		calls = append(calls, resticCall{args: slices.Clone(args), env: slices.Clone(env)})
		return respond(args)
	}
	runner.runStdin = func(_ context.Context, _ string, args []string, env []string, stdin io.Reader) ([]byte, error) {
		typed, _ := io.ReadAll(stdin)
		calls = append(calls, resticCall{args: slices.Clone(args), env: slices.Clone(env), stdin: string(typed)})
		return respond(args)
	}
	return runner, &calls
}

func testOffsiteRepository(dataDir string) OffsiteRepository {
	return OffsiteRepository{
		Endpoint: "https://s3.us-west-004.backblazeb2.com", Bucket: "smith-family-quark", Region: "us-west-004",
		AccessKeyID: testAccessKeyID, SecretAccessKey: testSecretKey, UploadLimitKiB: 500, DataDir: dataDir,
	}
}

// The bucket's repository is encrypted under the Quark's own device key, the
// access keys reach restic in its environment only, and the Backup Recovery
// Key reaches it on standard input only: it is in no argument, no
// environment variable and no file on the Quark.
func TestOpenOffsiteRepository_KeysNeverOnTheCommandLineOrDisk(t *testing.T) {
	t.Parallel()
	dataDir := t.TempDir()
	runner, calls := recordingOffsite(t, testOffsiteRepository(dataDir), func(args []string) ([]byte, error) {
		if slices.Contains(args, "cat") {
			return []byte("Fatal: repository does not exist: unable to open config file: Stat: The specified key does not exist.\nIs there a repository at the following location?\ns3:https://s3.us-west-004.backblazeb2.com/smith-family-quark"), errors.New("exit status 10")
		}
		return nil, nil
	})
	ctx := context.Background()
	if err := runner.Init(ctx, nil); err != nil {
		t.Fatalf("Init: %v", err)
	}
	if err := runner.AddKey(ctx, nil, testRecoveryKey); err != nil {
		t.Fatalf("AddKey: %v", err)
	}

	var commands []string
	for _, call := range *calls {
		if len(call.args) < 3 || call.args[0] != "--limit-upload" || call.args[1] != "500" {
			t.Fatalf("args = %q, want them to start with --limit-upload 500", call.args)
		}
		commands = append(commands, call.args[2])
		joined := strings.Join(call.args, " ")
		for _, secret := range []string{testAccessKeyID, testSecretKey, "abandon", "acid"} {
			if strings.Contains(joined, secret) {
				t.Errorf("restic %s was given %q on its command line: %q", call.args[2], secret, joined)
			}
		}
		env := strings.Join(call.env, "\n")
		for _, want := range []string{
			"RESTIC_REPOSITORY=s3:https://s3.us-west-004.backblazeb2.com/smith-family-quark",
			"RESTIC_PASSWORD_FILE=" + filepath.Join(dataDir, "restic.key"),
			"AWS_ACCESS_KEY_ID=" + testAccessKeyID,
			"AWS_SECRET_ACCESS_KEY=" + testSecretKey,
			"AWS_DEFAULT_REGION=us-west-004",
		} {
			if !slices.Contains(call.env, want) {
				t.Errorf("restic %s environment lacks %q", call.args[2], strings.SplitN(want, "=", 2)[0])
			}
		}
		if strings.Contains(env, "abandon") {
			t.Errorf("restic %s was given the Backup Recovery Key in its environment", call.args[2])
		}
	}
	if !slices.Equal(commands, []string{"cat", "init", "key"}) {
		t.Fatalf("restic commands = %q, want cat, init, key", commands)
	}
	keyAdd := (*calls)[2]
	if want := []string{"key", "add", "--new-password-file", "/dev/stdin", "--user", "household", "--host", "backup-recovery-key"}; !slices.Equal(keyAdd.args[2:], want) {
		t.Errorf("key add args = %q, want %q", keyAdd.args[2:], want)
	}
	if keyAdd.stdin != testRecoveryKey+"\n" {
		t.Errorf("key add stdin = %q, want the 16 words", keyAdd.stdin)
	}

	// The device key is the only key on disk, and it is not the recovery key.
	err := filepath.WalkDir(dataDir, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		content, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if strings.Contains(string(content), "abandon") {
			t.Errorf("%s holds the Backup Recovery Key", path)
		}
		if info, _ := d.Info(); info.Mode().Perm() != 0o600 {
			t.Errorf("%s is %o, want 0600", path, info.Mode().Perm())
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// A bucket already holding a repository this Quark's key does not open is
// another Quark's: it is refused, and nothing is initialized over it.
func TestOpenOffsiteRepository_AnotherQuarksBucketIsLeftAlone(t *testing.T) {
	t.Parallel()
	runner, calls := recordingOffsite(t, testOffsiteRepository(t.TempDir()), func([]string) ([]byte, error) {
		return []byte("Fatal: wrong password or no key found"), errors.New("exit status 12")
	})
	err := runner.Init(context.Background(), nil)
	if err == nil || classifyOffsiteFailure(err) != OffsiteFailureKey {
		t.Fatalf("Init = %v, want a key failure", err)
	}
	if len(*calls) != 1 {
		t.Errorf("restic ran %d times, want only the open", len(*calls))
	}
}

func TestClassifyOffsiteFailure(t *testing.T) {
	t.Parallel()
	cases := map[string]OffsiteFailure{
		"restic init failed: Fatal: create repository at s3:... failed: client.BucketExists: The AWS Access Key Id you provided does not exist in our records.": OffsiteFailureSignIn,
		"restic backup failed: Save(<data/1234>) returned error: SignatureDoesNotMatch":                                                                         OffsiteFailureSignIn,
		"restic open failed: Fatal: unable to open config file: Stat: Access Denied.\nIs there a repository at the following location?":                         OffsiteFailureSignIn,
		"restic init failed: Fatal: create repository failed: client.MakeBucket: NoSuchBucket: The specified bucket does not exist":                             OffsiteFailureBucket,
		"restic backup failed: Save(<data/1234>) returned error, retrying: Cannot upload files, storage cap exceeded":                                           OffsiteFailureFull,
		"restic backup failed: Fatal: unable to open config file: Stat: Get \"https://s3.example.com/\": dial tcp: lookup s3.example.com: no such host":         OffsiteFailureUnreachable,
		"restic open failed: Fatal: wrong password or no key found":                                                                                             OffsiteFailureKey,
		"restic backup failed: Fatal: unable to save snapshot: something new":                                                                                   OffsiteFailureOther,
	}
	for text, want := range cases {
		if got := classifyOffsiteFailure(errors.New(text)); got != want {
			t.Errorf("classify(%q) = %s, want %s", text, got, want)
		}
	}
	if got := classifyOffsiteFailure(fmt.Errorf("restic open failed: %w", context.DeadlineExceeded)); got != OffsiteFailureUnreachable {
		t.Errorf("a timeout = %s, want unreachable", got)
	}
	if got := classifyOffsiteFailure(ErrOffsiteCredentialsUnreadable); got != OffsiteFailureSignIn {
		t.Errorf("unreadable keys = %s, want sign-in", got)
	}
	for failure, permanent := range map[OffsiteFailure]bool{
		OffsiteFailureSignIn: true, OffsiteFailureBucket: true, OffsiteFailureFull: true, OffsiteFailureKey: true,
		OffsiteFailureUnreachable: false, OffsiteFailureOther: false,
	} {
		if failure.permanent() != permanent {
			t.Errorf("%s permanent = %v, want %v", failure, failure.permanent(), permanent)
		}
	}
	if got := scrubOffsiteSecrets("refused "+testAccessKeyID+" with "+testSecretKey, offsiteCredentials{AccessKeyID: testAccessKeyID, SecretAccessKey: testSecretKey}); strings.Contains(got, testAccessKeyID) || strings.Contains(got, testSecretKey) {
		t.Errorf("scrubbed = %q, still holds a key", got)
	}
}

func TestOffsiteSchedule(t *testing.T) {
	t.Parallel()
	chicago, err := time.LoadLocation("America/Chicago")
	if err != nil {
		t.Fatal(err)
	}
	at := func(day, hour, minute int) time.Time {
		return time.Date(2026, 11, day, hour, minute, 0, 0, chicago)
	}
	overnight := offsiteTarget{Schedule: OffsiteScheduleOvernight, TimeZone: "America/Chicago"}
	weekly := offsiteTarget{Schedule: OffsiteScheduleWeekly, TimeZone: "America/Chicago"}
	daily := offsiteTarget{Schedule: OffsiteScheduleDaily, TimeZone: "America/Chicago"}

	cases := []struct {
		name     string
		target   offsiteTarget
		state    offsiteState
		now      time.Time
		wantDue  bool
		wantNext time.Time
	}{
		{name: "overnight, never copied, by day", target: overnight, now: at(10, 14, 0), wantNext: at(11, 1, 0)},
		{name: "overnight, never copied, in the window", target: overnight, now: at(10, 2, 0), wantDue: true, wantNext: at(10, 2, 0)},
		{name: "overnight, copied this window", target: overnight, state: offsiteState{LastSuccessAt: at(10, 1, 30)}, now: at(10, 3, 0), wantNext: at(11, 1, 0)},
		{name: "overnight, copied last night", target: overnight, state: offsiteState{LastSuccessAt: at(9, 3, 0)}, now: at(10, 1, 0), wantDue: true, wantNext: at(10, 1, 0)},
		{name: "overnight, window just closed", target: overnight, state: offsiteState{LastSuccessAt: at(9, 3, 0)}, now: at(10, 6, 0), wantNext: at(11, 1, 0)},
		{name: "overnight, failed 20 minutes ago", target: overnight, state: offsiteState{LastStartedAt: at(10, 1, 40)}, now: at(10, 2, 0), wantNext: at(10, 2, 0)},
		{name: "overnight, failed over an hour ago", target: overnight, state: offsiteState{LastStartedAt: at(10, 1, 0)}, now: at(10, 2, 5), wantDue: true, wantNext: at(10, 2, 5)},
		{name: "weekly, copied three nights ago", target: weekly, state: offsiteState{LastSuccessAt: at(7, 2, 0)}, now: at(10, 2, 0), wantNext: at(13, 1, 0)},
		{name: "weekly, copied a week ago", target: weekly, state: offsiteState{LastSuccessAt: at(3, 2, 0)}, now: at(10, 2, 0), wantDue: true, wantNext: at(10, 2, 0)},
		{name: "weekly, a week ago, by day", target: weekly, state: offsiteState{LastSuccessAt: at(3, 2, 0)}, now: at(10, 12, 0), wantNext: at(11, 1, 0)},
		{name: "daily, never copied", target: daily, now: at(10, 14, 0), wantDue: true, wantNext: at(10, 14, 0)},
		{name: "daily, copied 5 hours ago", target: daily, state: offsiteState{LastSuccessAt: at(10, 9, 0)}, now: at(10, 14, 0), wantNext: at(11, 9, 0)},
		{name: "daily, copied yesterday", target: daily, state: offsiteState{LastSuccessAt: at(9, 9, 0)}, now: at(10, 14, 0), wantDue: true, wantNext: at(10, 14, 0)},
		{name: "daily, failed an hour ago", target: daily, state: offsiteState{LastStartedAt: at(10, 13, 0)}, now: at(10, 14, 0), wantNext: at(10, 14, 0)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := offsiteDue(tc.target, tc.state, tc.now); got != tc.wantDue {
				t.Errorf("due = %v, want %v", got, tc.wantDue)
			}
			if got := offsiteNextCopy(tc.target, tc.state, tc.now); !got.Equal(tc.wantNext) {
				t.Errorf("next copy = %s, want %s", got.In(chicago), tc.wantNext)
			}
		})
	}

	// A copy stops when the window it started in closes; a daily one, or one
	// started by hand in the afternoon, runs until it is done.
	if end, ok := offsiteWindowEnd(overnight, at(10, 2, 0)); !ok || !end.Equal(at(10, 6, 0)) {
		t.Errorf("window end at 02:00 = %s, %v; want 06:00", end, ok)
	}
	if _, ok := offsiteWindowEnd(overnight, at(10, 14, 0)); ok {
		t.Error("a copy started by hand at 14:00 has a window end")
	}
	if _, ok := offsiteWindowEnd(daily, at(10, 2, 0)); ok {
		t.Error("a daily copy has a window end")
	}
	// A zone this Quark no longer knows falls back to UTC rather than failing.
	if loc := (offsiteTarget{TimeZone: "Mars/Olympus"}).location(); loc != time.UTC {
		t.Errorf("unknown zone = %v, want UTC", loc)
	}
}

func TestOffsiteStatus_States(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	ago := func(d time.Duration) time.Time { return now.Add(-d) }
	day := 24 * time.Hour
	nightly := offsiteTarget{Endpoint: "https://s3.example.com", Bucket: "family", Schedule: OffsiteScheduleOvernight, TimeZone: "UTC"}
	weekly := nightly
	weekly.Schedule = OffsiteScheduleWeekly
	cases := []struct {
		name   string
		target offsiteTarget
		state  offsiteState
		jobID  string
		want   OffsiteCopyState
	}{
		{name: "never copied", target: nightly, want: OffsiteWaiting},
		{name: "copying", target: nightly, state: offsiteState{Failures: 3, Failure: OffsiteFailureSignIn}, jobID: "7", want: OffsiteCopying},
		{name: "copied last night", target: nightly, state: offsiteState{LastSuccessAt: ago(10 * time.Hour)}, want: OffsiteCurrent},
		{name: "13 days old", target: nightly, state: offsiteState{LastSuccessAt: ago(13 * day)}, want: OffsiteCurrent},
		{name: "14 days old", target: nightly, state: offsiteState{LastSuccessAt: ago(14 * day)}, want: OffsiteBehind},
		{name: "weekly, 20 days old", target: weekly, state: offsiteState{LastSuccessAt: ago(20 * day)}, want: OffsiteCurrent},
		{name: "weekly, 35 days old", target: weekly, state: offsiteState{LastSuccessAt: ago(35 * day)}, want: OffsiteBehind},
		{name: "first upload paused at dawn", target: nightly, state: offsiteState{PausedAt: ago(6 * time.Hour)}, want: OffsitePaused},
		{name: "paused, then finished", target: nightly, state: offsiteState{PausedAt: ago(30 * time.Hour), LastSuccessAt: ago(8 * time.Hour)}, want: OffsiteCurrent},
		{name: "one unreachable night", target: nightly, state: offsiteState{Failures: 1, Failure: OffsiteFailureUnreachable, LastFailureAt: ago(time.Hour)}, want: OffsiteRetrying},
		{name: "two unreachable nights", target: nightly, state: offsiteState{Failures: 2, Failure: OffsiteFailureUnreachable, LastFailureAt: ago(time.Hour)}, want: OffsiteFailed},
		{name: "keys refused once", target: nightly, state: offsiteState{Failures: 1, Failure: OffsiteFailureSignIn, LastFailureAt: ago(time.Hour)}, want: OffsiteFailed},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := offsiteStatus(tc.target, tc.state, tc.jobID, now)
			if got.State != tc.want {
				t.Errorf("state = %s, want %s", got.State, tc.want)
			}
			if (got.NextCopyAt == nil) != (tc.jobID != "") {
				t.Errorf("nextCopyAt = %v with job %q", got.NextCopyAt, tc.jobID)
			}
			if (got.Failure != "") != (tc.want == OffsiteRetrying || tc.want == OffsiteFailed) {
				t.Errorf("failure = %q in state %s", got.Failure, got.State)
			}
		})
	}
}
