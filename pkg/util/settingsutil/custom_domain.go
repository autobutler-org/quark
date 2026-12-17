package settingsutil

import (
	"errors"
	"fmt"
	"net/netip"
	"strings"
)

const (
	maxHostnameLength = 253
	maxLabelLength    = 63
	minSubdomainParts = 3
)

// ErrInvalidCustomDomain reports a custom domain that is not a valid subdomain
// eligible for a DNS CNAME record pointing at the Quark's MagicDNS hostname.
var ErrInvalidCustomDomain = errors.New("custom domain must be a valid subdomain hostname")

// ValidateCustomDomain validates and normalizes a user-supplied custom domain
// for tailnet-only CNAME remote access (#1558).
//
// It returns the normalized lowercase hostname without a trailing dot, or an
// error wrapping ErrInvalidCustomDomain. Bare apex/single-label hostnames, IP
// addresses, localhost, *.local, *.ts.net, schemes, ports, paths, and invalid
// DNS labels are rejected.
func ValidateCustomDomain(domain string) (string, error) {
	d := strings.TrimSpace(domain)
	if d == "" {
		return "", fmt.Errorf("%w: domain is required", ErrInvalidCustomDomain)
	}
	if strings.Contains(d, "://") {
		return "", fmt.Errorf("%w: omit the http:// or https:// scheme", ErrInvalidCustomDomain)
	}
	if strings.ContainsAny(d, " \t\r\n/:?#@\\*") {
		return "", fmt.Errorf("%w: enter a bare hostname with no scheme, port, path, or wildcard", ErrInvalidCustomDomain)
	}

	d = strings.ToLower(d)
	d = strings.TrimSuffix(d, ".")

	if d == "" || len(d) > maxHostnameLength {
		return "", fmt.Errorf("%w: hostname length must be between 1 and %d characters", ErrInvalidCustomDomain, maxHostnameLength)
	}
	if _, err := netip.ParseAddr(d); err == nil {
		return "", fmt.Errorf("%w: IP addresses are not allowed", ErrInvalidCustomDomain)
	}
	if d == "localhost" || strings.HasSuffix(d, ".localhost") {
		return "", fmt.Errorf("%w: localhost is not allowed", ErrInvalidCustomDomain)
	}
	if d == "local" || strings.HasSuffix(d, ".local") {
		return "", fmt.Errorf("%w: .local hostnames are not allowed", ErrInvalidCustomDomain)
	}
	if d == "ts.net" || strings.HasSuffix(d, ".ts.net") {
		return "", fmt.Errorf("%w: .ts.net hostnames are managed by Tailscale", ErrInvalidCustomDomain)
	}

	labels := strings.Split(d, ".")
	if len(labels) < minSubdomainParts {
		return "", fmt.Errorf("%w: use a subdomain such as home.example.com (bare apex domains cannot use CNAME records)", ErrInvalidCustomDomain)
	}
	for _, label := range labels {
		if !isValidDNSLabel(label) {
			return "", fmt.Errorf("%w: invalid DNS label %q", ErrInvalidCustomDomain, label)
		}
	}

	tld := labels[len(labels)-1]
	if len(tld) < 2 || !hasASCIILetter(tld) {
		return "", fmt.Errorf("%w: top-level domain %q is invalid", ErrInvalidCustomDomain, tld)
	}

	return d, nil
}

func isValidDNSLabel(label string) bool {
	if len(label) == 0 || len(label) > maxLabelLength {
		return false
	}
	if label[0] == '-' || label[len(label)-1] == '-' {
		return false
	}
	for i := 0; i < len(label); i++ {
		b := label[i]
		isLower := b >= 'a' && b <= 'z'
		isDigit := b >= '0' && b <= '9'
		if !isLower && !isDigit && b != '-' {
			return false
		}
	}
	return true
}

func hasASCIILetter(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] >= 'a' && s[i] <= 'z' {
			return true
		}
	}
	return false
}
