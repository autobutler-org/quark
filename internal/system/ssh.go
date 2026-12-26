package system

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/ssh"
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
		Description:     "Starts or stops sshd.service over systemd D-Bus and persists the choice across reboots. Admin-only.",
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
	}, sshRouteOps)
}

// sshStatusResponse is whether SSH access can be managed, whether it is on,
// and which keys may sign in as quark.
type sshStatusResponse struct {
	Available bool `json:"available"`
	// Reason is why not, when available is false: unsupported_os,
	// not_service, no_login_shell, multi_instance, or shared_host.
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

const (
	// AuthorizedKeysPath holds the public keys allowed to sign in as quark.
	// It lives under the service's own data directory so the service can edit
	// it without root, whether or not the account has a home directory.
	AuthorizedKeysPath = "/var/lib/quark/.ssh/authorized_keys"

	// EnabledFlagPath persists whether SSH access should start at boot so
	// NixOS's sshd unit can gate startup with ConditionPathExists instead of
	// mutating read-only unit symlinks.
	EnabledFlagPath = "/var/lib/quark/ssh-enabled"

	// LoginUser is the only account SSH lets in.
	LoginUser = "quark"
)

// Reason says why a host feature cannot be managed on this Quark.
type Reason string

const (
	// ReasonNone means the feature can be managed.
	ReasonNone Reason = ""
	// ReasonUnsupportedOS means the Quark is not running on Linux.
	ReasonUnsupportedOS Reason = "unsupported_os"
	// ReasonNotService means Quark is not running under systemd.
	ReasonNotService Reason = "not_service"
	// ReasonNoLoginShell means the quark account's shell refuses logins.
	ReasonNoLoginShell Reason = "no_login_shell"
	// ReasonMultiInstance means the server is running in multi-instance mode,
	// where host-level controls are managed by infrastructure instead (#2969).
	ReasonMultiInstance Reason = "multi_instance"
	// ReasonSharedHost means Quark is one service among others on a machine it
	// does not manage, such as under the NixOS services.quark module (#5458).
	ReasonSharedHost Reason = "shared_host"
)

var (
	// ErrSSHUnavailable is returned by every change while SSH access cannot be
	// managed; GetStatus says why.
	ErrSSHUnavailable error = serverutil.NewHttpError(http.StatusConflict, "SSH access can't be managed on this Quark")
	// ErrSSHMultiInstance is returned by SSH mutations in multi-instance mode.
	ErrSSHMultiInstance error = serverutil.NewHttpError(http.StatusConflict, "SSH access is unavailable in multi-instance mode; manage host access through your infrastructure")
	// ErrInvalidKey is a key that is not one OpenSSH public key.
	ErrInvalidKey error = serverutil.NewHttpError(http.StatusBadRequest, "that is not an SSH public key")
	// ErrKeyExists is a key that is already allowed.
	ErrKeyExists error = serverutil.NewHttpError(http.StatusConflict, "that key is already allowed")
	// ErrKeyNotFound is a fingerprint no allowed key has.
	ErrKeyNotFound error = serverutil.NewHttpError(http.StatusNotFound, "no allowed key has that fingerprint")
)

// SSHSystem is everything SSH access management touches on the host, so tests can swap it.
type SSHSystem struct {
	// Unavailable reports why SSH access cannot be managed, or ReasonNone.
	Unavailable func() Reason
	// IsActive reports whether sshd.service is active via org.freedesktop.systemd1.
	IsActive func(ctx context.Context) (bool, error)
	// SetUnitEnabled starts or stops sshd.service via org.freedesktop.systemd1.
	SetUnitEnabled func(ctx context.Context, enabled bool) error
	// AuthorizedKeysPath is the authorized_keys file to manage.
	AuthorizedKeysPath string
	// EnabledFlagPath persists the enabled state across reboots when non-empty.
	EnabledFlagPath string
}

// DefaultSSHSystem is the real host.
func DefaultSSHSystem() SSHSystem {
	return SSHSystem{
		Unavailable:        sshUnavailableReason,
		IsActive:           dbusSSHIsActive,
		SetUnitEnabled:     dbusSSHSetEnabled,
		AuthorizedKeysPath: AuthorizedKeysPath,
		EnabledFlagPath:    EnabledFlagPath,
	}
}

// UnavailableSSHSystem disables SSH host management for reason, in
// multi-instance mode (#2969) and on a shared host (#5458), without touching
// systemd or authorized_keys.
func UnavailableSSHSystem(reason Reason) SSHSystem {
	return SSHSystem{
		Unavailable: func() Reason { return reason },
	}
}

func sshUnavailableError(reason Reason) error {
	if reason == ReasonMultiInstance {
		return ErrSSHMultiInstance
	}
	return ErrSSHUnavailable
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
// root.
func GetStatus(ctx context.Context, params GetStatusParams) (GetStatusResult, error) {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return GetStatusResult{Reason: reason}, nil
	}
	keys, err := listKeys(params.System.AuthorizedKeysPath)
	if err != nil {
		return GetStatusResult{}, err
	}
	active, err := params.System.IsActive(ctx)
	if err != nil {
		return GetStatusResult{}, err
	}
	return GetStatusResult{Available: true, Enabled: active, Keys: keys}, nil
}

type SetEnabledParams struct {
	System  SSHSystem
	Enabled bool
}

// SetEnabled starts or stops sshd.service over systemd D-Bus and persists
// the choice via EnabledFlagPath so it survives reboots without mutating
// read-only unit symlinks.
func SetEnabled(ctx context.Context, params SetEnabledParams) error {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return sshUnavailableError(reason)
	}
	flagPath := params.System.EnabledFlagPath
	var existed bool
	if flagPath != "" {
		_, statErr := os.Stat(flagPath)
		if statErr != nil && !errors.Is(statErr, os.ErrNotExist) {
			return fmt.Errorf("stat %s: %w", flagPath, statErr)
		}
		existed = statErr == nil
		if params.Enabled {
			if err := writeEnabledFlag(flagPath); err != nil {
				return err
			}
		} else if err := removeEnabledFlag(flagPath); err != nil {
			return err
		}
	}
	err := params.System.SetUnitEnabled(ctx, params.Enabled)
	if err != nil && flagPath != "" {
		if params.Enabled && !existed {
			_ = os.Remove(flagPath)
		} else if !params.Enabled && existed {
			_ = writeEnabledFlag(flagPath)
		}
	}
	return err
}

type AddKeyParams struct {
	System SSHSystem
	// Key is one line in authorized_keys format: type, base64 key, comment.
	Key string
}

// AddKey allows a public key to sign in. Options such as command= are not
// accepted; the key is stored as its type, key and comment only.
func AddKey(params AddKeyParams) (Key, error) {
	if reason := params.System.Unavailable(); reason != ReasonNone {
		return Key{}, sshUnavailableError(reason)
	}
	line, key, err := normalizeKey(params.Key)
	if err != nil {
		return Key{}, err
	}
	lines, err := readLines(params.System.AuthorizedKeysPath)
	if err != nil {
		return Key{}, err
	}
	for _, existing := range lines {
		if k, ok := parseLine(existing); ok && k.Fingerprint == key.Fingerprint {
			return Key{}, ErrKeyExists
		}
	}
	if err := writeLines(params.System.AuthorizedKeysPath, append(lines, line)); err != nil {
		return Key{}, err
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
		return sshUnavailableError(reason)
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

// maxKeyLength bounds one submitted key line. A 16384-bit RSA key, the largest
// ssh-keygen makes, is under 3 KiB.
const maxKeyLength = 16 * 1024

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

func writeEnabledFlag(path string) error {
	return writeFileAtomic(path, ".ssh-enabled-*", "enabled\n", 0o755, 0o644, false)
}

func removeEnabledFlag(path string) error {
	if err := os.Remove(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return fmt.Errorf("remove %s: %w", path, err)
	}
	return nil
}

// writeLines replaces authorized_keys atomically: a temp file in the same
// directory, then a rename, so sshd never reads half a file. The directory is
// 0700 and the file 0600, which sshd's StrictModes requires.
func writeLines(path string, lines []string) error {
	content := ""
	if len(lines) > 0 {
		content = strings.Join(lines, "\n") + "\n"
	}
	return writeFileAtomic(path, ".authorized_keys-*", content, 0o700, 0o600, true)
}

func writeFileAtomic(path, tmpPattern, content string, dirMode, fileMode os.FileMode, enforceDirMode bool) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, dirMode); err != nil {
		return fmt.Errorf("create %s: %w", dir, err)
	}
	if enforceDirMode {
		if err := os.Chmod(dir, dirMode); err != nil {
			return fmt.Errorf("set permissions on %s: %w", dir, err)
		}
	}
	tmp, err := os.CreateTemp(dir, tmpPattern)
	if err != nil {
		return fmt.Errorf("create temp file in %s: %w", dir, err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	if _, err := tmp.WriteString(content); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("write %s: %w", tmp.Name(), err)
	}
	if err := tmp.Chmod(fileMode); err != nil {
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
