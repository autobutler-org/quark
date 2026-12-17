package settings

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"
)

// customDomainLookupTimeout bounds live DNS CNAME verification so an
// unresponsive upstream resolver never hangs Settings.
const customDomainLookupTimeout = 3 * time.Second

// Custom domain verification states returned in CustomDomainResponse.Status.
const (
	// CustomDomainStatusUnconfigured means no custom domain has been saved.
	CustomDomainStatusUnconfigured = "unconfigured"
	// CustomDomainStatusPendingTarget means a custom domain is saved, but
	// remote access is not connected with a MagicDNS hostname yet.
	CustomDomainStatusPendingTarget = "pending_target"
	// CustomDomainStatusNotPropagated means DNS did not return a CNAME record
	// for the custom domain yet (or the lookup failed/timed out).
	CustomDomainStatusNotPropagated = "not_propagated"
	// CustomDomainStatusMismatch means DNS returned a CNAME pointing somewhere
	// other than the Quark's MagicDNS hostname.
	CustomDomainStatusMismatch = "mismatch"
	// CustomDomainStatusVerified means DNS returned a CNAME matching the
	// Quark's MagicDNS hostname.
	CustomDomainStatusVerified = "verified"
)

// CNAMEResolver resolves the canonical name (CNAME) for a hostname.
// *net.Resolver satisfies this interface.
type CNAMEResolver interface {
	LookupCNAME(ctx context.Context, host string) (string, error)
}

// CustomDomainRecord describes the DNS CNAME record an admin creates at their
// DNS provider to point their custom domain at this Quark's MagicDNS hostname.
type CustomDomainRecord struct {
	// Type is always "CNAME".
	Type string `json:"type"`
	// Name is the configured custom subdomain.
	Name string `json:"name"`
	// Target is the Quark's MagicDNS hostname.
	Target string `json:"target"`
}

// CustomDomainResponse reports the configured custom domain, expected MagicDNS
// CNAME target, record setup instructions, and live DNS verification state
// (#1558).
type CustomDomainResponse struct {
	// Domain is the configured custom subdomain, or empty when unset.
	Domain string `json:"domain"`
	// CNAMETarget is the Quark's MagicDNS hostname when connected and known.
	CNAMETarget string `json:"cnameTarget,omitempty"`
	// Configured is true when a custom domain has been saved.
	Configured bool `json:"configured"`
	// Verified is true only when live CNAME resolution matches CNAMETarget.
	Verified bool `json:"verified"`
	// ResolvedTarget is the normalized CNAME target returned by DNS when found.
	ResolvedTarget string `json:"resolvedTarget,omitempty"`
	// Status is one of unconfigured, pending_target, not_propagated, mismatch,
	// or verified.
	Status string `json:"status"`
	// Error describes why DNS verification did not succeed, when applicable.
	Error string `json:"error,omitempty"`
	// Record gives the exact DNS CNAME record to create, set when both Domain
	// and CNAMETarget are known.
	Record *CustomDomainRecord `json:"record,omitempty"`
}

// InspectCustomDomain checks live DNS CNAME propagation for domain against
// cnameTarget using resolver (defaulting to net.DefaultResolver). It never
// caches a previous verification result, so DNS changes are always observed on
// demand.
func InspectCustomDomain(ctx context.Context, domain, cnameTarget string, resolver CNAMEResolver) CustomDomainResponse {
	domain = normalizeHostname(domain)
	cnameTarget = normalizeHostname(cnameTarget)

	resp := CustomDomainResponse{
		Domain:      domain,
		CNAMETarget: cnameTarget,
		Configured:  domain != "",
	}
	if !resp.Configured {
		resp.Status = CustomDomainStatusUnconfigured
		return resp
	}
	if cnameTarget == "" {
		resp.Status = CustomDomainStatusPendingTarget
		return resp
	}

	resp.Record = &CustomDomainRecord{
		Type:   "CNAME",
		Name:   domain,
		Target: cnameTarget,
	}

	if resolver == nil {
		resolver = net.DefaultResolver
	}
	lookupCtx, cancel := context.WithTimeout(ctx, customDomainLookupTimeout)
	defer cancel()

	cname, err := resolver.LookupCNAME(lookupCtx, domain)
	if err != nil {
		resp.Status = CustomDomainStatusNotPropagated
		if errors.Is(err, context.DeadlineExceeded) || errors.Is(lookupCtx.Err(), context.DeadlineExceeded) {
			resp.Error = "DNS lookup timed out"
		} else {
			resp.Error = "DNS CNAME record not found yet"
		}
		return resp
	}

	resolved := normalizeHostname(cname)
	if resolved == "" || resolved == domain {
		resp.Status = CustomDomainStatusNotPropagated
		resp.Error = "no CNAME record found for this domain yet"
		return resp
	}

	resp.ResolvedTarget = resolved
	if resolved == cnameTarget {
		resp.Verified = true
		resp.Status = CustomDomainStatusVerified
		return resp
	}

	resp.Status = CustomDomainStatusMismatch
	resp.Error = fmt.Sprintf("CNAME points to %s instead of %s", resolved, cnameTarget)
	return resp
}

// normalizeHostname lowercases host and strips surrounding whitespace and a
// trailing DNS root dot.
func normalizeHostname(host string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
}
