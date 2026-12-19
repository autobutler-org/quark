# Jobs Journeys

Covers Settings' Jobs section (`/settings/jobs`): long-running work on the Quark, such as video conversions, with
Cancel and Retry.

---

### JN-JOB-001: View jobs

**Preconditions:** User is logged in. Quark is reachable.

**Steps:**

1. Tap the jobs badge in the app bar. Anyone can also open the drawer, tap **Settings**, then **Jobs**.

**Expected result:**

- App navigates to `/settings/jobs`.
- Jobs are listed newest first, each with its status and progress.
- With no jobs, an empty state is shown rather than a blank page.

**Notes:**

- The old `/jobs` address redirects here, with the query kept.
- Open to every account. The other sections under **This Quark** in Settings are admin-only (#4151, #4152), so a
  member sees **Jobs** as the only row there.
- Video conversions, snapshot backups (JN-SD-008) and file restores from a snapshot are listed. A backup also
  shows its progress on the Storage tab.
- A backup the Quark starts on a drive's schedule (JN-SD-019) is a system job: admins see it here, and other accounts
  do not.
- The list reloads when the event stream reconnects (a `resync`), so a conversion that finished while the connection
  was down shows its final state without a refresh.

---

### JN-JOB-002: Cancel a running job

**Preconditions:** User is on `/settings/jobs` with a job queued or running.

**Steps:**

1. Tap **Cancel** on the job.

**Expected result:**

- The job stops, and its row shows **Canceled**.
- If the Quark refuses, a snack bar says why and the job is left as it was.

---

### JN-JOB-003: Retry a failed job

**Preconditions:** User is on `/settings/jobs` with a failed job.

**Steps:**

1. Tap **Retry** on the job.

**Expected result:**

- The job is queued again, and its row shows **Queued** or **Running**.
- If the Quark refuses, a snack bar says why.

**Notes:**

- A job that was running when the Quark restarted is **Queued** again and runs from the start. After a crash that
  can take about a minute. A job that was running through three crashes comes back **Failed** ("interrupted by
  restart") and can be retried.

---

### JN-JOB-004: Open jobs from the badge or a notice

**Preconditions:** User is logged in, on any page with a top bar.

**Steps:**

1. Start a video conversion, so a job is running.
2. Tap the running-jobs badge in the top bar.

**Expected result:**

- App navigates to `/settings/jobs`.

**Notes:**

- The **View** action on the "Conversion started" snack bar, and on the snack bar a failed job raises, opens the same
  tab.
