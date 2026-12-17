package doctorutil

import (
	"fmt"
	"strings"
	"time"
)

// RenderText formats report as a human-readable plain-text diagnostic summary
// suitable for printing from `quark doctor`.
func RenderText(report Report) string {
	var b strings.Builder

	totalProblems := report.Summary.Degraded + report.Summary.Unavailable
	if totalProblems == 0 {
		fmt.Fprintf(&b, "Quark Doctor — All %d feature(s) available\n", report.Summary.OK)
	} else {
		fmt.Fprintf(&b, "Quark Doctor — %d ok, %d degraded, %d unavailable\n",
			report.Summary.OK, report.Summary.Degraded, report.Summary.Unavailable)
	}
	if !report.CheckedAt.IsZero() {
		fmt.Fprintf(&b, "Checked: %s\n", report.CheckedAt.UTC().Format(time.RFC3339))
	}

	b.WriteString("\nFeatures:\n")
	for _, f := range report.Features {
		fmt.Fprintf(&b, "  [%s] %s (%s)\n", statusBadge(f.Status), f.Name, f.ID)
		if f.Status != StatusOK && f.Impact != "" {
			fmt.Fprintf(&b, "      %s\n", f.Impact)
		}
	}

	// Build a lookup from check ID to affected feature names for deduped fixes.
	checkFeatures := make(map[string][]string)
	for _, f := range report.Features {
		if f.Status == StatusOK {
			continue
		}
		for _, cid := range f.Checks {
			checkFeatures[cid] = append(checkFeatures[cid], f.Name)
		}
	}

	var failing []Check
	for _, ch := range report.Checks {
		if ch.Status != StatusOK {
			failing = append(failing, ch)
		}
	}

	if len(failing) > 0 {
		b.WriteString("\nRecommended fixes:\n")
		for _, ch := range failing {
			fmt.Fprintf(&b, "  - %s [%s]: %s\n", ch.Name, statusBadge(ch.Status), ch.Detail)
			if unlocked := checkFeatures[ch.ID]; len(unlocked) > 0 {
				fmt.Fprintf(&b, "      Unlocks: %s\n", strings.Join(unlocked, ", "))
			}
			if ch.Fix != nil {
				if ch.Fix.Summary != "" {
					fmt.Fprintf(&b, "      Fix: %s\n", ch.Fix.Summary)
				}
				if ch.Fix.Command != "" {
					fmt.Fprintf(&b, "      Run: %s\n", ch.Fix.Command)
				}
				if ch.Fix.URL != "" {
					fmt.Fprintf(&b, "      Docs: %s\n", ch.Fix.URL)
				}
			}
		}
	}

	return b.String()
}

func statusBadge(s Status) string {
	switch s {
	case StatusOK:
		return "OK"
	case StatusDegraded:
		return "DEGRADED"
	case StatusUnavailable:
		return "UNAVAILABLE"
	default:
		return strings.ToUpper(string(s))
	}
}
