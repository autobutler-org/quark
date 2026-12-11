package system

import (
	"context"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/ssh"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"unicode"
)

func (r *sshRouter) addSSHKey(c *gin.Context) *serverutil.Response {
	var req addSSHKeyBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	result, err := AddKey(AddKeyParams{System: r.deps.SSHSystem, Key: req.Key})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok().WithStatusCode(http.StatusCreated).WithData(result)
}

func (r *sshRouter) clearSSHPassword(c *gin.Context) *serverutil.Response {
	if err := ClearPassword(c.Request.Context(), ClearPasswordParams{System: r.deps.SSHSystem}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *sshRouter) getSSHStatus(c *gin.Context) *serverutil.Response {
	result, err := GetStatus(c.Request.Context(), GetStatusParams{System: r.deps.SSHSystem})
	if err != nil {
		return serverutil.ErrorResponse(err)
	}
	keys := result.Keys
	if keys == nil {
		keys = []Key{}
	}
	return serverutil.Ok().WithData(sshStatusResponse{
		Available: result.Available,
		Reason:    string(result.Reason),
		Enabled:   result.Enabled,
		Keys:      keys,
	})
}

var sshRouteOps = map[string]serverutil.OperationSpec{
	"PUT /ssh/enabled": {
		Summary:         "Turn SSH access on or off",
		Description:     "Starts sshd and opens port 22, or stops sshd and closes the port. The choice survives a reboot. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         setSSHEnabledBody{},
		RequestRequired: true,
		RequestDesc:     "Whether SSH access should be on",
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /ssh/keys": {
		Summary:     "Stop a public key signing in over SSH",
		Description: "Removes the allowed key with the given SHA256 fingerprint. The fingerprint is a query parameter because it can contain a slash. Admin-only.",
		Tags:        []string{"ssh"},
		Params: []serverutil.ParamSpec{
			{Name: "fingerprint", In: "query", Required: true, Description: "SHA256 fingerprint, as SHA256:..."},
		},
		Errors: []int{400, 401, 403, 404, 409, 500},
	},
	"POST /ssh/keys": {
		Summary:         "Allow a public key to sign in over SSH",
		Description:     "Adds one OpenSSH public key to those allowed to sign in as quark. Options such as command= are dropped. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         addSSHKeyBody{},
		RequestRequired: true,
		RequestDesc:     "The public key",
		ResponseStatus:  201,
		Response:        Key{},
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"DELETE /ssh/password": {
		Summary:     "Clear the SSH login password",
		Description: "Removes the quark login account's password, so only allowed keys can sign in. Admin-only.",
		Tags:        []string{"ssh"},
		Errors:      []int{401, 403, 409, 500},
	},
	"PUT /ssh/password": {
		Summary:         "Set the SSH login password",
		Description:     "Sets the password for the quark login account. Quark does not store it. At least 12 characters, no control characters. Admin-only.",
		Tags:            []string{"ssh"},
		Request:         setSSHPasswordBody{},
		RequestRequired: true,
		RequestDesc:     "The new password",
		Errors:          []int{400, 401, 403, 409, 500},
	},
	"GET /ssh/status": {
		Summary:     "Get SSH access status",
		Description: "Whether SSH access can be managed on this Quark (and why not), whether sshd is running, and the public keys allowed to sign in as quark. Admin-only.",
		Tags:        []string{"ssh"},
		Response:    sshStatusResponse{},
		Errors:      []int{401, 403, 500},
	},
}

func (r *sshRouter) removeSSHKey(c *gin.Context) *serverutil.Response {
	fingerprint := c.Query("fingerprint")
	if fingerprint == "" {
		return serverutil.BadRequest(errors.New("fingerprint is required"))
	}
	if err := RemoveKey(RemoveKeyParams{System: r.deps.SSHSystem, Fingerprint: fingerprint}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *sshRouter) setSSHEnabled(c *gin.Context) *serverutil.Response {
	var req setSSHEnabledBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := SetEnabled(c.Request.Context(), SetEnabledParams{System: r.deps.SSHSystem, Enabled: *req.Enabled}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

func (r *sshRouter) setSSHPassword(c *gin.Context) *serverutil.Response {
	var req setSSHPasswordBody
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(err)
	}
	if err := SetPassword(c.Request.Context(), SetPasswordParams{System: r.deps.SSHSystem, Password: req.Password}); err != nil {
		return serverutil.ErrorResponse(err)
	}
	return serverutil.Ok()
}

// SSHDeps holds the dependencies required by the SSH sshRouter.
type SSHDeps struct {
	SSHSystem SSHSystem
}

// NewSSHRouter returns the SSH access routes. Mount it behind
// middleware.RequireAdmin: they open a shell login to the device (#2131).
func NewSSHRouter(deps SSHDeps) serverutil.Router {
	return &sshRouter{deps: deps}
}

type sshRouter struct {
	deps SSHDeps
}

func (r *sshRouter) Routes() []*serverutil.Route {
	return serverutil.AttachOperations([]*serverutil.Route{
		serverutil.ApiRoute("GET", "/ssh/status", r.getSSHStatus),
		serverutil.ApiRoute("PUT", "/ssh/enabled", r.setSSHEnabled),
		serverutil.ApiRoute("POST", "/ssh/keys", r.addSSHKey),
		serverutil.ApiRoute("DELETE", "/ssh/keys", r.removeSSHKey),
		serverutil.ApiRoute("PUT", "/ssh/password", r.setSSHPassword),
		serverutil.ApiRoute("DELETE", "/ssh/password", r.clearSSHPassword),
	}, sshRouteOps)
}

// sshStatusResponse is whether SSH access can be managed, whether it is on,
// and which keys may sign in as quark.
type sshStatusResponse struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: unsupported_os,
	// not_service, sshd_missing, helper_missing or no_login_shell.
	Reason  string `json:"reason,omitempty"`
	Enabled bool   `json:"enabled"`
	Keys    []Key  `json:"keys"`
}

type setSSHEnabledBody struct {
	Enabled *bool `json:"enabled" binding:"required"`
}

type addSSHKeyBody struct {
	// Key is one public key line, as in id_ed25519.pub.
	Key string `json:"key" binding:"required"`
}

type setSSHPasswordBody struct {
	Password string `json:"password" binding:"required"`
}

const (
	// SSHHelperPath is the root-owned helper that performs the privileged steps.
	// It sits outside the self-updatable /opt/quark/bin so the service cannot
	// rewrite what root runs.
	SSHHelperPath = "/usr/local/libexec/quark/ssh-access"

	// AuthorizedKeysPath holds the public keys allowed to sign in as quark.
	// It lives under the service's own data directory so the service can edit
	// it without root, whether or not the account has a home directory.
	AuthorizedKeysPath = "/var/lib/quark/.ssh/authorized_keys"

	// LoginUser is the only account SSH lets in.
	LoginUser = "quark"

	// MinPasswordLength is the shortest login password accepted. Longer than
	// an app password, since this one guards a shell reachable on the network.
	MinPasswordLength = 12

	// MaxPasswordLength bounds what is piped to chpasswd.
	MaxPasswordLength = 1024
)

// Reason says why SSH access cannot be managed on this Quark.
type Reason string

const (
	// ReasonNone means SSH access can be managed.
	ReasonNone Reason = ""
	// ReasonUnsupportedOS means the Quark is not running on Linux.
	ReasonUnsupportedOS Reason = "unsupported_os"
	// ReasonNotService means Quark is not running as its installed systemd
	// service, as the quark user, from /opt/quark/bin.
	ReasonNotService Reason = "not_service"
	// ReasonSSHDMissing means the OpenSSH server is not installed.
	ReasonSSHDMissing Reason = "sshd_missing"
	// ReasonHelperMissing means `quark install` has not written SSHHelperPath.
	ReasonHelperMissing Reason = "helper_missing"
	// ReasonNoLoginShell means the quark account's shell refuses logins.
	ReasonNoLoginShell Reason = "no_login_shell"
)

var (
	// ErrSSHUnavailable is returned by every change while SSH access cannot be
	// managed; GetStatus says why.
	ErrSSHUnavailable error = serverutil.NewHttpError(http.StatusConflict, "SSH access can't be managed on this Quark")
	// ErrInvalidKey is a key that is not one OpenSSH public key.
	ErrInvalidKey error = serverutil.NewHttpError(http.StatusBadRequest, "that is not an SSH public key")
	// ErrKeyExists is a key that is already allowed.
	ErrKeyExists error = serverutil.NewHttpError(http.StatusConflict, "that key is already allowed")
	// ErrKeyNotFound is a fingerprint no allowed key has.
	ErrKeyNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no allowed key has that fingerprint")
	// ErrPasswordTooShort is a password under MinPasswordLength characters.
	ErrPasswordTooShort error = serverutil.NewHttpError(http.StatusBadRequest, "password must be at least 12 characters")
	// ErrInvalidPassword is a password too long or holding control characters.
	ErrInvalidPassword error = serverutil.NewHttpError(http.StatusBadRequest, "password is too long or contains control characters")
)

// SSHSystem is everything sshutil touches on the host, so tests can swap it.
type SSHSystem struct {
	// Unavailable reports why SSH access cannot be managed, or ReasonNone.
	Unavailable func() Reason
	// Run runs a command with stdin (which may be nil) and returns its
	// combined output.
	Run func(ctx context.Context, stdin io.Reader, name string, args ...string) ([]byte, error)
	// AuthorizedKeysPath is the authorized_keys file to manage.
	AuthorizedKeysPath string
}

// DefaultSSHSystem is the real host.
func DefaultSSHSystem() SSHSystem {
	return SSHSystem{
		Unavailable:        sshUnavailableReason,
		Run:                runSSHCommand,
		AuthorizedKeysPath: AuthorizedKeysPath,
	}
}

// Key is one public key allowed to sign in.
type Key struct {
	// Type is the key algorithm, such as ssh-ed25519.
	Type string `json:"type"`
	// Fingerprint is the SHA256 fingerprint, as `ssh-keygen -l` prints it.
	Fingerprint string `json:"fingerprint"`
	// Comment is the text after the key, often user@host. May be empty.
	Comment string `json:"comment"`
}

type GetStatusParams struct {
	System SSHSystem
}

type GetStatusResult struct {
	// Available is whether SSH access can be managed here at all.
	Available bool
	// Reason says why not, when Available is false.
	Reason Reason
	// Enabled is whether sshd is running now.
	Enabled bool
	// Keys are the public keys allowed to sign in.
	Keys []Key
}

// GetStatus reports whether SSH access is on, and who may sign in. It needs no
// root. Whether a password is set is not reported: reading that takes root.
func GetStatus(ctx context.Context, params GetStatusParams) (GetStatusResult, error) {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return GetStatusResult{Reason: reason}, nil
	}
	keys, err := listKeys(params.System.AuthorizedKeysPath)
	if err != nil {
		return GetStatusResult{}, err
	}
	// is-active succeeds when either unit is active; the socket counts, since
	// socket activation is how some Debian releases run sshd.
	_, activeErr := params.System.Run(ctx, nil, "systemctl", "is-active", "--quiet", "ssh.service", "ssh.socket")
	return GetStatusResult{Available: true, Enabled: activeErr == nil, Keys: keys}, nil
}

type SetEnabledParams struct {
	System  SSHSystem
	Enabled bool
}

// SetEnabled starts sshd and opens port 22, or stops it and closes the port.
// Either way the choice survives a reboot.
func SetEnabled(ctx context.Context, params SetEnabledParams) error {
	action := "disable"
	if params.Enabled {
		action = "enable"
	}
	return runHelper(ctx, params.System, nil, action)
}

type AddKeyParams struct {
	System SSHSystem
	// Key is one line in authorized_keys format: type, base64 key, comment.
	Key string
}

// AddKey allows a public key to sign in. Options such as command= are not
// accepted; the key is stored as its type, key and comment only.
func AddKey(params AddKeyParams) (Key,

	error) {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return Key{},

			ErrSSHUnavailable
	}
	line, key, err := normalizeKey(params.Key)
	if err != nil {
		return Key{},

			err
	}
	lines, err := readLines(params.System.AuthorizedKeysPath)
	if err != nil {
		return Key{},

			err
	}
	for _, existing := range lines {
		if k, ok := parseLine(existing); ok && k.Fingerprint == key.Fingerprint {
			return Key{},

				ErrKeyExists
		}
	}
	if err := writeLines(params.System.AuthorizedKeysPath, append(lines, line)); err != nil {
		return Key{},

			err
	}
	return key, nil
}

type RemoveKeyParams struct {
	System      SSHSystem
	Fingerprint string
}

// RemoveKey stops the key with Fingerprint from signing in.
func RemoveKey(params RemoveKeyParams) error {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return ErrSSHUnavailable
	}
	lines, err := readLines(params.System.AuthorizedKeysPath)
	if err != nil {
		return err
	}
	kept := make([]string, 0, len(lines))
	for _, line := range lines {
		if k, ok := parseLine(line); ok && k.Fingerprint == params.Fingerprint {
			continue
		}
		kept = append(kept, line)
	}
	if len(kept) == len(lines) {
		return ErrKeyNotFound
	}
	return writeLines(params.System.AuthorizedKeysPath, kept)
}

type SetPasswordParams struct {
	System   SSHSystem
	Password string
}

// SetPassword sets the quark login account's password. It goes to the helper
// on stdin, never on a command line, and is not stored or logged.
func SetPassword(ctx context.Context, params SetPasswordParams) error {
	if err := validatePassword(params.Password); err != nil {
		return err
	}
	return runHelper(ctx, params.System, stdinLine(params.Password), "set-password")
}

type ClearPasswordParams struct {
	System SSHSystem
}

// ClearPassword removes the quark login account's password, so only keys can
// sign in.
func ClearPassword(ctx context.Context, params ClearPasswordParams) error {
	return runHelper(ctx, params.System, nil, "clear-password")
}

// maxKeyLength bounds one submitted key line. A 16384-bit RSA key, the largest
// ssh-keygen makes, is under 3 KiB.
const maxKeyLength = 16 * 1024

func runSSHCommand(ctx context.Context, stdin io.Reader, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stdin = stdin
	return cmd.CombinedOutput()
}

// runHelper runs one helper action through `sudo -n`, which fails rather than
// prompting when the sudoers entry is missing.
func runHelper(ctx context.Context, system SSHSystem, stdin io.Reader, action string) error {
	if reason := system.Unavailable(); reason != ReasonNone {
		return ErrSSHUnavailable
	}
	out, err := system.Run(ctx, stdin, "sudo", "-n", SSHHelperPath, action)
	if err != nil {
		return fmt.Errorf("ssh-access %s: %w: %s", action, err, strings.TrimSpace(string(out)))
	}
	return nil
}

func stdinLine(s string) io.Reader {
	return strings.NewReader(s + "\n")
}

func validatePassword(password string) error {
	if len([]rune(password)) < MinPasswordLength {
		return ErrPasswordTooShort
	}
	if len(password) > MaxPasswordLength || strings.IndexFunc(password, unicode.IsControl) >= 0 {
		return ErrInvalidPassword
	}
	return nil
}

// normalizeKey parses one submitted key and returns the line to store — type,
// base64 key and comment, with any options dropped — and its description.
func normalizeKey(raw string) (string, Key, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" || len(trimmed) > maxKeyLength || strings.ContainsAny(trimmed, "\r\n") {
		return "", Key{}, ErrInvalidKey
	}
	pub, comment, _, rest, err := ssh.ParseAuthorizedKey([]byte(trimmed))
	if err != nil || len(rest) > 0 {
		return "", Key{}, ErrInvalidKey
	}
	line := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(pub)))
	if comment != "" {
		line += " " + comment
	}
	return line, describeKey(pub, comment), nil
}

func describeKey(pub ssh.PublicKey, comment string) Key {
	return Key{Type: pub.Type(), Fingerprint: ssh.FingerprintSHA256(pub), Comment: comment}
}

// parseLine describes one authorized_keys line, or reports false for a blank
// line, a comment, or anything else that is not a key.
func parseLine(line string) (Key, bool) {
	trimmed := strings.TrimSpace(line)
	if trimmed == "" || strings.HasPrefix(trimmed, "#") {
		return Key{}, false
	}
	pub, comment, _, _, err := ssh.ParseAuthorizedKey([]byte(trimmed))
	if err != nil {
		return Key{}, false
	}
	return describeKey(pub, comment), true
}

func listKeys(path string) ([]Key, error) {
	lines, err := readLines(path)
	if err != nil {
		return nil, err
	}
	keys := make([]Key, 0, len(lines))
	for _, line := range lines {
		if k, ok := parseLine(line); ok {
			keys = append(keys, k)
		}
	}
	return keys, nil
}

// readLines reads authorized_keys whole. Its size is bounded by us, not a
// user: every line in it came through AddKey. A missing file has no lines.
func readLines(path string) ([]string, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", path, err)
	}
	var lines []string
	for line := range strings.SplitSeq(string(data), "\n") {
		if strings.TrimSpace(line) != "" {
			lines = append(lines, line)
		}
	}
	return lines, nil
}

// writeLines replaces authorized_keys atomically: a temp file in the same
// directory, then a rename, so sshd never reads half a file. The directory is
// 0700 and the file 0600, which sshd's StrictModes requires.
func writeLines(path string, lines []string) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create %s: %w", dir, err)
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return fmt.Errorf("set permissions on %s: %w", dir, err)
	}
	tmp, err := os.CreateTemp(dir, ".authorized_keys-*")
	if err != nil {
		return fmt.Errorf("create temp file in %s: %w", dir, err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	content := ""
	if len(lines) > 0 {
		content = strings.Join(lines, "\n") + "\n"
	}
	if _, err := tmp.WriteString(content); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("write %s: %w", tmp.Name(), err)
	}
	if err := tmp.Chmod(0o600); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("set permissions on %s: %w", tmp.Name(), err)
	}
	if err := tmp.Sync(); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("sync %s: %w", tmp.Name(), err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("close %s: %w", tmp.Name(), err)
	}
	if err := os.Rename(tmp.Name(), path); err != nil {
		return fmt.Errorf("replace %s: %w", path, err)
	}
	return nil
}
