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
