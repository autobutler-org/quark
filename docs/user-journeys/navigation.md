# Navigation Journeys

Covers the navigation drawer every top-level page opens from its brand button: which destinations it lists, in what
order, and which ones a given account sees.

---

### JN-NV-001: The drawer leads with the apps

**Preconditions:** Logged in as an admin. Calendar, Chat, and Slides are always listed.

**Steps:**

1. On Files, tap the brand button to open the drawer.
2. Read the rows from top to bottom, scrolling if the screen is shorter than the list.
3. Tap **Photos**, then open the drawer again.

**Expected result:**

- Under the header that names the Quark, an **Apps** heading, then the apps in this order: **Files**, **Photos**,
  **Music**, **Videos**, **Calendar**, **Docs**, **Sheets**, **Slides**, **Books**, **Feeds**, **Chat**, **Vault**.
- A hairline and a **Manage** heading follow, then **Settings**. People, storage, health and the rest of the Quark's
  upkeep are sections of Settings, with no rows of their own (#4152, #5166).
- There is no **Trash** row. Files and Photos lead to the trash (JN-TR-001).
- **Apps** and **Manage** are headings, not rows: tapping one does nothing, and a screen reader announces it as a
  heading.
- In step 1 **Files** is marked as the current page. After step 3 the app is on `/photos` and **Photos** is marked.
- Tapping the row for the current page closes the drawer and stays on the page.

**Notes:**

- This is the order until the account makes its own (JN-NV-003). It is the same on a phone and on a desktop window.
- On a phone the header is the Quark's name alone, with the switcher's arrows when more than one Quark is saved. A
  wider window adds the Quark wordmark above the name and the address below it.
- Left-handed mode moves the drawer to the right edge (JN-ST-033). The rows, the heading and their order do not
  change.

---

### JN-NV-002: The drawer hides what an account cannot open

**Preconditions:** Logged in as a member who is not an admin.

**Steps:**

1. Open the drawer.
2. Read the rows from top to bottom.

**Expected result:**

- The apps are **Files**, **Photos**, **Music**, **Videos**, **Calendar**, **Docs**, **Sheets**, **Slides**, **Books**, **Feeds**, **Chat**,
  **Vault**. **Vault** opens the account's own vault (JN-VT-000).
- The **Manage** heading is still there, with **Settings** under it.

**Notes:**

- A row for a feature still in beta appears or disappears without a reload when an admin turns that beta on or off.
  Slides, Calendar, and Chat stay listed. Changing the account's admin role changes which sections Settings lists,
  not the drawer (JN-USR-003, JN-USR-004).
- Hiding a row decides what the drawer shows and nothing more. Opening a hidden page by its address is refused
  separately.

---

### JN-NV-003: Reorder the apps in the drawer

**Preconditions:** Logged in, with several apps enabled and nothing pinned (JN-ST-044).

**Steps:**

1. Open the drawer and tap an app. Open the drawer again.
2. Press an app for about half a second and let go.
3. Hold **Music** for about a second, until it lifts, then drag it above **Files** and let go.
4. Close and reopen the app, then sign in to the same account on another device.
5. Pin two apps (JN-ST-044), open the drawer, and drag one pinned app above the other.
6. Open **More apps** and drag one of its apps to another place in it.

**Expected result:**

- No app row has a menu button. Steps 1 and 2 open the app and move nothing.
- In step 3 the phone gives a short buzz as the row lifts, and **Music** stays where it is dropped. Any app can go
  anywhere in the list, and nothing gets pinned.
- After step 4 the order is the same after the restart and on the other device.
- After step 5 **Settings › Account › Pinned apps** shows the same new order.
- In step 6 the app moves within **More apps**. An app cannot be dragged between the two lists: pinning does that.
- **Settings** under **Manage** does not move.

**Notes:**

- A row lifts after 800 ms, longer than a phone's usual long press, so it does not happen by accident (#5264).
- A screen reader offers Move up, Move down, Move to the start and Move to the end on each app row.
- The order is `drawerOrder` in the account's own settings (`PUT /settings/me`); the pin order is `pinnedApps`. If the
  Quark cannot save `drawerOrder`, being offline or older than the app, the new order stays on that device.
