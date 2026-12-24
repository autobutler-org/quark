package backup

// cspell:ignore quotaexceeded insufficientstorage invalidaccesskeyid signaturedoesnotmatch accessdenied nosuchbucket invalidbucketname

import (
	"context"
	"errors"
	"slices"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// OffsiteRepository is where an off-site copy lives and what signs in to it.
// It holds the bucket's access keys in the clear, so it is never stored,
// logged or returned: it lives for one call.
type OffsiteRepository struct {
	// Endpoint is the provider's S3 address, as [normalizeOffsiteEndpoint]
	// leaves it.
	Endpoint string
	Bucket   string
	// Region is what requests are signed for; empty lets restic ask.
	Region          string
	AccessKeyID     string
	SecretAccessKey string
	// UploadLimitKiB is restic's --limit-upload; 0 sets none.
	UploadLimitKiB int
	// DataDir is the Quark's data directory, where the repository's device
	// key is; empty is storageutil.GetDataDir().
	DataDir string
}

// OffsiteRunner is a [ResticRunner] on an off-site repository, which also
// takes the household's Backup Recovery Key.
type OffsiteRunner interface {
	ResticRunner
	// AddKey adds phrase to the repository as another key that opens it.
	// phrase is not stored anywhere but inside the repository's own key
	// file, which restic encrypts under a key derived from it.
	AddKey(ctx context.Context, target vfs.VFS, phrase string) error
}

// OffsiteOpener returns the runner for a repository and the VFS its calls
// take as their target. Production uses [OpenOffsiteRepository]; tests return
// a [FakeResticRunner] and a memory VFS standing in for the bucket.
type OffsiteOpener func(repo OffsiteRepository) (OffsiteRunner, vfs.VFS)

// OpenOffsiteRepository is the production [OffsiteOpener]: the restic binary
// on the repository s3:<endpoint>/<bucket>, encrypted before anything leaves
// the Quark under the same device key the backup drives use
// ([ExecResticRunner.EnsurePasswordFile]). The access keys reach restic in
// its environment only, never on its command line. Its target VFS is nil:
// nothing reads it.
func OpenOffsiteRepository(repo OffsiteRepository) (OffsiteRunner, vfs.VFS) {
	runner := &ExecResticRunner{
		DataDir:    repo.DataDir,
		Repository: "s3:" + repo.Endpoint + "/" + repo.Bucket,
		Env: []string{
			"AWS_ACCESS_KEY_ID=" + repo.AccessKeyID,
			"AWS_SECRET_ACCESS_KEY=" + repo.SecretAccessKey,
			// Half the cores of the smallest board, so a long upload leaves
			// Photos and Files responsive.
			"GOMAXPROCS=2",
		},
	}
	if repo.Region != "" {
		runner.Env = append(runner.Env, "AWS_DEFAULT_REGION="+repo.Region)
	}
	if repo.UploadLimitKiB > 0 {
		runner.GlobalArgs = []string{"--limit-upload", strconv.Itoa(repo.UploadLimitKiB)}
	}
	return runner, nil
}

// initRemote opens the repository at r.Repository, making it when the bucket
// holds none yet. A bucket holding a repository this Quark's device key does
// not open is an error: it is another Quark's, and is left as it is.
func (r *ExecResticRunner) initRemote(ctx context.Context) error {
	out, err := r.execRestic(ctx, r.Repository, []string{"cat", "config", "--no-lock"}, nil)
	if err == nil {
		return nil
	}
	if !strings.Contains(string(out), "Is there a repository at the following location?") {
		return formatResticError("open", out, err)
	}
	if out, err := r.execRestic(ctx, r.Repository, []string{"init", "--json"}, nil); err != nil {
		return formatResticError("init", out, err)
	}
	return nil
}

// offsiteKeyUser and offsiteKeyHost label the Backup Recovery Key's slot in
// restic key list, so it can be told from the device key's.
const (
	offsiteKeyUser = "household"
	offsiteKeyHost = "backup-recovery-key"
)

// AddKey adds phrase as another key of the repository with restic key add.
// The repository is opened with the device key; the new key is read from
// restic's standard input, so it is never in a file, an argument or the
// environment.
func (r *ExecResticRunner) AddKey(ctx context.Context, target vfs.VFS, phrase string) error {
	repoPath, err := r.repoHostPath(ctx, target)
	if err != nil {
		return err
	}
	bin, err := r.findBinary()
	if err != nil {
		return err
	}
	pwFile, err := r.EnsurePasswordFile()
	if err != nil {
		return err
	}
	args := append(slices.Clone(r.GlobalArgs),
		"key", "add", "--new-password-file", "/dev/stdin", "--user", offsiteKeyUser, "--host", offsiteKeyHost)
	run := r.runStdin
	if run == nil {
		run = defaultRunStdin
	}
	if out, err := run(ctx, bin, args, r.resticEnv(repoPath, pwFile), strings.NewReader(phrase+"\n")); err != nil {
		return formatResticError("key add", out, err)
	}
	return nil
}

// weeklyPruneRunner is an off-site repository's runner that removes old
// copies only when due is set: pruning a bucket after every nightly copy
// spends requests and memory for nothing (#4448), so [beginOffsiteRun] sets
// due once [offsitePruneEvery] has passed.
type weeklyPruneRunner struct {
	OffsiteRunner
	due bool
	// pruned is set when ForgetExpired ran.
	pruned bool
}

func (w *weeklyPruneRunner) ForgetExpired(ctx context.Context, target vfs.VFS, newID string) ([]Run, error) {
	if !w.due {
		return nil, nil
	}
	w.pruned = true
	return w.OffsiteRunner.ForgetExpired(ctx, target, newID)
}

// OffsiteFailure names why an off-site copy failed. The app picks its plain
// sentence by it; restic's own words never reach a person.
type OffsiteFailure string

const (
	// OffsiteFailureSignIn is a provider that refused the access keys.
	OffsiteFailureSignIn OffsiteFailure = "sign-in"
	// OffsiteFailureBucket is a bucket that is not there, or that the keys
	// may not use.
	OffsiteFailureBucket OffsiteFailure = "bucket"
	// OffsiteFailureFull is a bucket or account out of space or over its cap.
	OffsiteFailureFull OffsiteFailure = "full"
	// OffsiteFailureUnreachable is a provider the Quark could not reach.
	OffsiteFailureUnreachable OffsiteFailure = "unreachable"
	// OffsiteFailureKey is a bucket holding a backup this Quark's device key
	// does not open: another Quark's.
	OffsiteFailureKey OffsiteFailure = "key"
	// OffsiteFailureOther is anything else.
	OffsiteFailureOther OffsiteFailure = "other"
)

// permanent reports a failure that trying again will not fix: someone has to
// change the keys, the bucket or the plan.
func (f OffsiteFailure) permanent() bool {
	switch f {
	case OffsiteFailureSignIn, OffsiteFailureBucket, OffsiteFailureFull, OffsiteFailureKey:
		return true
	}
	return false
}

// offsiteFailureMarks is what restic and the S3 providers print for each
// failure, lowercased, checked in this order: a refused key also prints the
// "is there a repository" line a missing bucket does.
var offsiteFailureMarks = []struct {
	failure OffsiteFailure
	marks   []string
}{
	{OffsiteFailureKey, []string{"wrong password or no key found"}},
	{OffsiteFailureFull, []string{"storage cap exceeded", "quotaexceeded", "quota exceeded", "insufficientstorage", "no space left", "account limit"}},
	{OffsiteFailureSignIn, []string{
		"access key id you provided does not exist", "invalidaccesskeyid", "signaturedoesnotmatch",
		"signature we calculated does not match", "malformed access key", "invalid credentials", "unauthorized",
		"accessdenied", "access denied", "not entitled", "403 forbidden",
	}},
	{OffsiteFailureBucket, []string{"nosuchbucket", "bucket does not exist", "bucket not found", "invalidbucketname", "404 not found"}},
	{OffsiteFailureUnreachable, []string{
		"no such host", "dial tcp", "connection refused", "connection reset", "i/o timeout", "network is unreachable",
		"tls handshake", "context deadline exceeded", "server misbehaving", "temporary failure in name resolution", "unexpected eof",
	}},
}

// classifyOffsiteFailure reads why an off-site restic call failed from its
// error, which carries restic's output ([formatResticError]).
func classifyOffsiteFailure(err error) OffsiteFailure {
	if errors.Is(err, ErrOffsiteCredentialsUnreadable) {
		return OffsiteFailureSignIn
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return OffsiteFailureUnreachable
	}
	text := strings.ToLower(err.Error())
	for _, kind := range offsiteFailureMarks {
		for _, mark := range kind.marks {
			if strings.Contains(text, mark) {
				return kind.failure
			}
		}
	}
	return OffsiteFailureOther
}

// scrubOffsiteSecrets removes the access keys from text bound for the log:
// a provider may quote the key ID it refused.
func scrubOffsiteSecrets(text string, creds offsiteCredentials) string {
	for _, secret := range []string{creds.SecretAccessKey, creds.AccessKeyID} {
		if secret != "" {
			text = strings.ReplaceAll(text, secret, "[redacted]")
		}
	}
	return text
}
