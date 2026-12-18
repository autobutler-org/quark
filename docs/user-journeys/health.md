# Health Journeys

Covers the Quark admin page's Health tab (`/admin/health`) — system metrics and status for the quark device.

---

### JN-HE-001: View health dashboard

**Preconditions:** User is logged in. Quark is reachable.

**Steps:**

1. Navigate to `/admin/health`.

**Expected result:**

- Health metrics are displayed: CPU usage, disk usage, memory, temperature, uptime, etc.
- Values are current (fetched on load).

**Notes:**

- **Quark admin** in the drawer opens `/admin`, which lands on this tab. The old `/health` address redirects here.
- The page was called System until #4213. Old `/system` links still work: `/system` opens this tab, and
  `/system/<tab>` opens the same tab under `/admin` in one step, keeping the rest of the address.
- Under the bar, one line reads "Everything here changes the Quark for the whole household. Your own settings are
  under Settings." It shows on every tab. The drawer row has its own icon, a shield with a gear, not the chip that
  System used.
- The Quark admin page has six tabs, in this order: **Health**, **People**, **Storage**, **Network**, **Maintenance** and
  **Jobs** (#4152). On a phone the tab row scrolls sideways and keeps the open tab in view.
- Admins only (#4151). Other accounts get no **Quark admin** row in the drawer, and a link here lands them in Files
  with the note "Only an admin can open that page." shown.

---

### JN-HE-002: Auto-refresh health metrics

**Preconditions:** User is on `/admin/health`.

**Steps:**

1. Wait 15 seconds (the configured auto-refresh interval).

**Expected result:**

- Metrics update automatically without a manual refresh.
- No visible flash or layout shift during refresh.

**Notes:**

- Only while this tab is on screen: on the Storage or Jobs tab, Health stops polling.

---

### JN-HE-003: Manually refresh health metrics

**Preconditions:** User is on `/admin/health`.

**Steps:**

1. Tap the **Refresh** button in the app bar.

**Expected result:**

- Metrics refresh immediately.
- A loading indicator is shown during the fetch.

---

### JN-HE-004: Health page when quark is unreachable

**Preconditions:** Quark is offline or the host is misconfigured.

**Steps:**

1. Navigate to `/admin/health`.

**Expected result:**

- An error message is shown explaining the quark cannot be reached.
- No crash or blank screen.

---

### JN-HE-005: Health page with no host configured

**Preconditions:** No host is configured in settings.

**Steps:**

1. Navigate to `/admin/health`.

**Expected result:**

- Empty state or prompt to configure a host is shown.
- No error thrown.

---

### JN-HE-006: View Features availability on the Health tab

**Preconditions:** User is logged in as an admin. Quark is reachable and supports `GET /api/v0/doctor`.

**Steps:**

1. Navigate to `/admin/health`.
2. Scroll below the **System** metrics to the **Features** section.

**Expected result:**

- Header reads **Features** with the subtitle "What this Quark can do with the software it has installed."
- A summary line reads "All features available" when everything works, or "<N> features need attention" when any capability is degraded or unavailable, alongside a "Last checked …" timestamp.
- Degraded (amber, labeled "Limited") and unavailable features appear first with their plain-English impact.
- Recommended fixes are deduplicated by underlying check so one install command appears once and names every feature it unlocks.
- Working features start collapsed behind a "<N> working" expander.
- Missing optional software does not flip the overall Health status banner to unhealthy.

---

### JN-HE-007: Copy a fix command from Features

**Preconditions:** User is on `/admin/health` and at least one feature has a recommended fix command.

**Steps:**

1. Locate the fix card under **How to fix**.
2. Tap the **Copy** icon button beside the shell command.

**Expected result:**

- The command is copied to the clipboard and a confirmation toast ("Command copied") appears.
- When clipboard access is unavailable (for example, an insecure HTTP web origin), the button is disabled with a tooltip explaining why.

---

### JN-HE-008: Re-check feature availability after installing software

**Preconditions:** User is on `/admin/health` after installing an optional host package (for example, `restic` or `dcraw`).

**Steps:**

1. Tap **Re-check** in the **Features** section header.

**Expected result:**

- The app requests `GET /api/v0/doctor?refresh=true` to force a fresh host probe instead of reading the cached report.
- While the check is in flight, existing features remain visible and the button shows a spinner ("Checking…").
- When the probe completes, the feature statuses, fixes, and "Last checked …" timestamp update in place.

---

### JN-HE-009: Expand working features and degrade cleanly on older backends

**Preconditions:** User is on `/admin/health`.

**Steps:**

1. Tap the **<N> working** expander row.
2. Against an older Quark backend whose `GET /api/v0/doctor` returns HTTP 404, open `/admin/health`.

**Expected result:**

- Expanding **<N> working** reveals each working feature with its plain-English description; tapping again collapses it.
- On a 404 from an older backend, the **Features** section stays hidden with no error banner or crash, and system metrics continue to render normally.
- Unknown feature or check IDs returned by a newer backend render from their own strings without client-side lookups or errors.
