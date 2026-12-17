package gdrive

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

const (
	pendingAuthTTL    = 30 * time.Minute
	maxOAuthErrorBody = 64 * 1024
)

// PendingAuth holds an in-flight PKCE OAuth authorization session on the Quark.
// CodeVerifier never leaves the Quark process.
type PendingAuth struct {
	State        string
	UserID       int64
	CodeVerifier string
	ClientID     string
	ClientSecret string
	RedirectURI  string
	Mode         string
	CreatedAt    time.Time
}

// PendingAuthStore keeps short-lived PKCE authorization sessions in memory.
type PendingAuthStore struct {
	mu       sync.Mutex
	now      func() time.Time
	sessions map[string]PendingAuth
}

// NewPendingAuthStore returns an empty PendingAuthStore.
func NewPendingAuthStore(now func() time.Time) *PendingAuthStore {
	if now == nil {
		now = time.Now
	}
	return &PendingAuthStore{
		now:      now,
		sessions: map[string]PendingAuth{},
	}
}

// Put stores session and evicts expired entries.
func (s *PendingAuthStore) Put(session PendingAuth) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked()
	s.sessions[session.State] = session
}

// Consume retrieves and deletes the session for state belonging to userID.
func (s *PendingAuthStore) Consume(state string, userID int64) (PendingAuth, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.pruneLocked()
	session, ok := s.sessions[state]
	if !ok || session.UserID != userID {
		return PendingAuth{}, ErrAuthSessionNotFound
	}
	delete(s.sessions, state)
	return session, nil
}

func (s *PendingAuthStore) pruneLocked() {
	cutoff := s.now().Add(-pendingAuthTTL)
	for k, v := range s.sessions {
		if v.CreatedAt.Before(cutoff) {
			delete(s.sessions, k)
		}
	}
}

// GeneratePKCE creates a cryptographically random PKCE verifier and its S256
// code challenge (RFC 7636).
func GeneratePKCE() (verifier, challenge string, err error) {
	buf := make([]byte, 48)
	if _, err := rand.Read(buf); err != nil {
		return "", "", fmt.Errorf("generate pkce verifier: %w", err)
	}
	verifier = base64.RawURLEncoding.EncodeToString(buf)
	sum := sha256.Sum256([]byte(verifier))
	challenge = base64.RawURLEncoding.EncodeToString(sum[:])
	return verifier, challenge, nil
}

func generateState() (string, error) {
	buf := make([]byte, 24)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("generate oauth state: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

// StartAuthParams describes a browser OAuth authorization request.
type StartAuthParams struct {
	UserID       int64
	Mode         string
	ClientID     string
	ClientSecret string
	RedirectURI  string
}

// StartAuthResult is returned to the client to open Google's consent screen.
type StartAuthResult struct {
	State       string `json:"state"`
	AuthURL     string `json:"authUrl"`
	RedirectURI string `json:"redirectUri"`
	Mode        string `json:"mode"`
}

// StartAuth initiates a PKCE OAuth authorization session, holding the code
// verifier strictly on the Quark and returning the browser consent URL.
func (s *Service) StartAuth(params StartAuthParams) (StartAuthResult, error) {
	mode := strings.TrimSpace(params.Mode)
	if mode == "" {
		if s.RelayConfigured() && strings.TrimSpace(params.ClientID) == "" {
			mode = AuthModeRelay
		} else {
			mode = AuthModeDesktop
		}
	}

	var clientID, clientSecret, redirectURI string
	switch mode {
	case AuthModeRelay:
		if !s.RelayConfigured() {
			return StartAuthResult{}, ErrRelayNotConfigured
		}
		clientID = s.Config.RelayClientID
		redirectURI = strings.TrimRight(s.Config.RelayURL, "/") + "/callback"
	case AuthModeDesktop:
		clientID = strings.TrimSpace(params.ClientID)
		clientSecret = strings.TrimSpace(params.ClientSecret)
		if clientID == "" {
			return StartAuthResult{}, serverutil.NewHttpError(http.StatusBadRequest, "Google OAuth client ID is required")
		}
		redirectURI = strings.TrimSpace(params.RedirectURI)
		if redirectURI == "" {
			redirectURI = DefaultLoopbackRedirectURI
		}
		parsed, err := url.Parse(redirectURI)
		if err != nil || (parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
			return StartAuthResult{}, serverutil.NewHttpError(http.StatusBadRequest, "redirect URI must be a valid http or https URL")
		}
	default:
		return StartAuthResult{}, serverutil.NewHttpError(http.StatusBadRequest, "unsupported authorization mode")
	}

	verifier, challenge, err := GeneratePKCE()
	if err != nil {
		return StartAuthResult{}, err
	}
	state, err := generateState()
	if err != nil {
		return StartAuthResult{}, err
	}

	authURL, err := BuildAuthURL(s.Config.AuthEndpoint, clientID, redirectURI, challenge, state)
	if err != nil {
		return StartAuthResult{}, err
	}

	s.AuthStore.Put(PendingAuth{
		State:        state,
		UserID:       params.UserID,
		CodeVerifier: verifier,
		ClientID:     clientID,
		ClientSecret: clientSecret,
		RedirectURI:  redirectURI,
		Mode:         mode,
		CreatedAt:    s.Config.Now(),
	})

	return StartAuthResult{
		State:       state,
		AuthURL:     authURL,
		RedirectURI: redirectURI,
		Mode:        mode,
	}, nil
}

// BuildAuthURL constructs the Google OAuth 2.0 consent URL requesting
// drive.readonly with S256 PKCE and offline access.
func BuildAuthURL(endpoint, clientID, redirectURI, codeChallenge, state string) (string, error) {
	u, err := url.Parse(endpoint)
	if err != nil {
		return "", fmt.Errorf("parse auth endpoint: %w", err)
	}
	q := u.Query()
	q.Set("client_id", clientID)
	q.Set("redirect_uri", redirectURI)
	q.Set("response_type", "code")
	q.Set("scope", ScopeReadOnly)
	q.Set("access_type", "offline")
	q.Set("prompt", "consent")
	q.Set("code_challenge", codeChallenge)
	q.Set("code_challenge_method", "S256")
	q.Set("state", state)
	u.RawQuery = q.Encode()
	return u.String(), nil
}

// ParseCodeOrRedirectURL extracts an authorization code from either a pasted
// loopback redirect URL (e.g. http://127.0.0.1/?code=...&state=...) or a bare
// authorization code. It detects policy_enforced (Google Advanced Protection)
// and rejects mismatched state parameters.
func ParseCodeOrRedirectURL(rawInput, expectedState string) (string, error) {
	input := strings.TrimSpace(rawInput)
	if input == "" {
		return "", serverutil.NewHttpError(http.StatusBadRequest, "authorization code or redirect URL is required")
	}

	var values url.Values
	switch {
	case strings.Contains(input, "://"):
		parsed, err := url.Parse(input)
		if err != nil {
			return "", serverutil.NewHttpError(http.StatusBadRequest, "could not parse the pasted redirect URL")
		}
		values = parsed.Query()
	case strings.Contains(input, "code=") || strings.Contains(input, "error="):
		trimmed := strings.TrimPrefix(input, "?")
		parsed, err := url.ParseQuery(trimmed)
		if err != nil {
			return "", serverutil.NewHttpError(http.StatusBadRequest, "could not parse authorization query parameters")
		}
		values = parsed
	default:
		return input, nil
	}

	if errCode := values.Get("error"); errCode != "" {
		return "", classifyOAuthError(errCode, values.Get("error_description"))
	}
	if gotState := values.Get("state"); gotState != "" && expectedState != "" && gotState != expectedState {
		return "", serverutil.NewHttpError(http.StatusBadRequest, "the redirect URL state did not match this authorization session")
	}
	code := strings.TrimSpace(values.Get("code"))
	if code == "" {
		return "", serverutil.NewHttpError(http.StatusBadRequest, "the redirect URL did not contain an authorization code")
	}
	return code, nil
}

type oauthTokenResponse struct {
	AccessToken      string `json:"access_token"`
	RefreshToken     string `json:"refresh_token"`
	ExpiresIn        int64  `json:"expires_in"`
	TokenType        string `json:"token_type"`
	Error            string `json:"error"`
	ErrorDescription string `json:"error_description"`
}

func classifyOAuthError(errCode, description string) error {
	lowerCode := strings.ToLower(strings.TrimSpace(errCode))
	lowerDesc := strings.ToLower(strings.TrimSpace(description))
	if lowerCode == "policy_enforced" ||
		strings.Contains(lowerDesc, "policy_enforced") ||
		strings.Contains(lowerDesc, "advanced protection") {
		return ErrPolicyEnforced
	}
	if lowerCode == "access_denied" {
		return serverutil.NewHttpError(http.StatusForbidden, "Google Drive authorization was denied")
	}
	msg := errCode
	if description != "" {
		msg = fmt.Sprintf("%s: %s", errCode, description)
	}
	if msg == "" {
		msg = "Google OAuth request failed"
	}
	return serverutil.NewHttpError(http.StatusBadRequest, msg)
}

// FetchRelayCode retrieves the one-time authorization code held by the relay
// server for state. The PKCE verifier remains on the Quark so the relay cannot
// mint tokens.
func (s *Service) FetchRelayCode(ctx context.Context, state string) (string, error) {
	if !s.RelayConfigured() {
		return "", ErrRelayNotConfigured
	}
	u := strings.TrimRight(s.Config.RelayURL, "/") + "/code?state=" + url.QueryEscape(state)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return "", fmt.Errorf("build relay request: %w", err)
	}
	resp, err := s.Config.HTTPClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("contact OAuth relay: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxOAuthErrorBody))
	if err != nil {
		return "", fmt.Errorf("read relay response: %w", err)
	}
	var payload struct {
		Code             string `json:"code"`
		Error            string `json:"error"`
		ErrorDescription string `json:"error_description"`
	}
	_ = json.Unmarshal(body, &payload)
	if payload.Error != "" {
		return "", classifyOAuthError(payload.Error, payload.ErrorDescription)
	}
	if resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusAccepted {
		return "", serverutil.NewHttpError(http.StatusConflict, "authorization has not completed in the browser yet; finish approving access and try again")
	}
	if resp.StatusCode != http.StatusOK {
		return "", serverutil.NewHttpError(http.StatusBadGateway, fmt.Sprintf("OAuth relay returned status %d", resp.StatusCode))
	}
	if strings.TrimSpace(payload.Code) == "" {
		return "", serverutil.NewHttpError(http.StatusBadGateway, "OAuth relay returned an empty authorization code")
	}
	return strings.TrimSpace(payload.Code), nil
}

// ExchangeCode exchanges an authorization code and Quark-held PKCE verifier for
// an access + refresh token pair.
func (s *Service) ExchangeCode(ctx context.Context, session PendingAuth, code string) (TokenRecord, error) {
	form := url.Values{
		"grant_type":    {"authorization_code"},
		"code":          {code},
		"client_id":     {session.ClientID},
		"redirect_uri":  {session.RedirectURI},
		"code_verifier": {session.CodeVerifier},
	}
	if session.ClientSecret != "" {
		form.Set("client_secret", session.ClientSecret)
	}
	tokResp, err := postTokenForm(ctx, s.Config.HTTPClient, s.Config.OAuthBaseURL, form)
	if err != nil {
		return TokenRecord{}, err
	}
	if tokResp.RefreshToken == "" {
		return TokenRecord{}, serverutil.NewHttpError(
			http.StatusBadRequest,
			"Google did not return a refresh token; revoke previous app access or re-approve consent",
		)
	}
	expiry := s.Config.Now().Add(time.Duration(tokResp.ExpiresIn) * time.Second)
	return TokenRecord{
		RefreshToken: tokResp.RefreshToken,
		AccessToken:  tokResp.AccessToken,
		Expiry:       expiry,
		ClientID:     session.ClientID,
		ClientSecret: session.ClientSecret,
		OAuthBaseURL: s.Config.OAuthBaseURL,
	}, nil
}

// RefreshAccessToken mints a fresh access token using the persisted refresh
// token.
func RefreshAccessToken(ctx context.Context, httpClient *http.Client, oauthBaseURL string, rec TokenRecord, now func() time.Time) (TokenRecord, error) {
	if rec.RefreshToken == "" {
		return TokenRecord{}, ErrTokenMissing
	}
	base := oauthBaseURL
	if base == "" {
		base = rec.OAuthBaseURL
	}
	if base == "" {
		base = DefaultOAuthBaseURL
	}
	form := url.Values{
		"grant_type":    {"refresh_token"},
		"refresh_token": {rec.RefreshToken},
		"client_id":     {rec.ClientID},
	}
	if rec.ClientSecret != "" {
		form.Set("client_secret", rec.ClientSecret)
	}
	tokResp, err := postTokenForm(ctx, httpClient, base, form)
	if err != nil {
		return TokenRecord{}, err
	}
	if tokResp.AccessToken == "" {
		return TokenRecord{}, errors.New("oauth refresh response contained no access token")
	}
	updated := rec
	updated.AccessToken = tokResp.AccessToken
	if tokResp.RefreshToken != "" {
		updated.RefreshToken = tokResp.RefreshToken
	}
	if now == nil {
		now = time.Now
	}
	updated.Expiry = now().Add(time.Duration(tokResp.ExpiresIn) * time.Second)
	return updated, nil
}

// RevokeToken revokes a refresh token at Google's OAuth revoke endpoint.
func RevokeToken(ctx context.Context, httpClient *http.Client, oauthBaseURL, refreshToken string) error {
	if refreshToken == "" {
		return nil
	}
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 15 * time.Second}
	}
	if oauthBaseURL == "" {
		oauthBaseURL = DefaultOAuthBaseURL
	}
	form := url.Values{"token": {refreshToken}}
	endpoint := strings.TrimRight(oauthBaseURL, "/") + "/revoke"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, strings.NewReader(form.Encode()))
	if err != nil {
		return fmt.Errorf("build revoke request: %w", err)
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := httpClient.Do(req)
	if err != nil {
		return fmt.Errorf("revoke Google token: %w", err)
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, maxOAuthErrorBody))
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusBadRequest {
		return fmt.Errorf("revoke Google token returned status %d", resp.StatusCode)
	}
	return nil
}

// RevokeAndDelete revokes the stored refresh token for tokenID at Google and
// removes the local token file regardless of whether revocation succeeded.
func (s *Service) RevokeAndDelete(ctx context.Context, tokenID string) error {
	if tokenID == "" {
		return nil
	}
	rec, err := s.TokenStore.Load(tokenID)
	if errors.Is(err, ErrTokenMissing) {
		return nil
	}
	var revokeErr error
	if err == nil && rec.RefreshToken != "" {
		base := rec.OAuthBaseURL
		if base == "" {
			base = s.Config.OAuthBaseURL
		}
		revokeCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		revokeErr = RevokeToken(revokeCtx, s.Config.HTTPClient, base, rec.RefreshToken)
		cancel()
	}
	delErr := s.TokenStore.Delete(tokenID)
	return errors.Join(revokeErr, delErr)
}

func postTokenForm(ctx context.Context, httpClient *http.Client, oauthBaseURL string, form url.Values) (oauthTokenResponse, error) {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 30 * time.Second}
	}
	if oauthBaseURL == "" {
		oauthBaseURL = DefaultOAuthBaseURL
	}
	endpoint := strings.TrimRight(oauthBaseURL, "/") + "/token"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, strings.NewReader(form.Encode()))
	if err != nil {
		return oauthTokenResponse{}, fmt.Errorf("build token request: %w", err)
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := httpClient.Do(req)
	if err != nil {
		return oauthTokenResponse{}, fmt.Errorf("contact Google OAuth: %w", err)
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(io.LimitReader(resp.Body, maxOAuthErrorBody))
	if err != nil {
		return oauthTokenResponse{}, fmt.Errorf("read Google OAuth response: %w", err)
	}
	var parsed oauthTokenResponse
	_ = json.Unmarshal(body, &parsed)
	if parsed.Error != "" {
		return oauthTokenResponse{}, classifyOAuthError(parsed.Error, parsed.ErrorDescription)
	}
	if resp.StatusCode != http.StatusOK {
		return oauthTokenResponse{}, serverutil.NewHttpError(
			http.StatusBadGateway,
			fmt.Sprintf("Google OAuth returned status %d", resp.StatusCode),
		)
	}
	return parsed, nil
}
