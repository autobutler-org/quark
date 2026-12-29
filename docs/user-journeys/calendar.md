<!-- cspell:ignore webcal -->

# Calendar Journeys

Covers the Calendar page (`/calendar`): one household calendar, Personal, that every signed-in account sees and edits
(#1144). Views have their own URLs (`/calendar/list`, `/calendar/day`, `/calendar/week`, `/calendar/month`,
`/calendar/upcoming`) and the date on show is the `date` query (`?date=2026-09-29`). A bare `/calendar` opens the
view chosen in Settings; until one is chosen, List on a phone and Week on anything wider (JN-CA-011, JN-CA-016).
Reminders show inside the app, and on iOS and Android the app also schedules the phone's own alert for each reminder
in the next 14 days (#4845) and, when it is turned on, a summary of the day each morning (JN-CA-022), with no cloud
service: they show whether or not the app is open or can reach the Quark. An event added or changed on another
device reaches a phone's alerts only when the app next syncs, which opening it is enough for.

---

### JN-CA-001: Open the calendar

**Preconditions:** Logged in.

**Steps:**

1. Open the drawer.
2. Tap **Calendar**.

**Expected result:**

- The app navigates to `/calendar/week`, or to the view chosen in Settings, and **Calendar** is marked in the
  drawer.
- This week shows, today's date filled in the accent color, the timeline opened at 8 AM.
- On today, a line in the accent color marks the current time, with the time in the hour column.

**Notes:** Week is the default view on a tablet or computer (#2519); a phone opens on List (JN-CA-016). JN-CA-011
chooses another.

---

### JN-CA-002: Move between views and dates

**Preconditions:** On the Calendar page.

**Steps:**

1. Tap **Month** in the view switch (on a phone, the chip naming the view, then **Month**).
2. Tap the next arrow twice.
3. Tap a date in the grid.
4. Tap **Today**.
5. Tap the date title in the bar ("September 2026"), choose a date in the picker, and tap **OK**.

**Expected result:**

- Switching view keeps the date: Week of Sep 29 becomes September's month.
- The arrows step by the view: a month here, a week in Week, a day in Day.
- Tapping a date opens it in Day view.
- **Today** returns to today in the view on show.
- The title's tooltip reads "Go to a date". Choosing a date goes there in the view on show; **Cancel** changes
  nothing. Upcoming always starts today, so its title is not a button.
- The address bar follows every step, so reloading or sharing the link shows the same view and date.

**Phone variant (#4862):** Month is the grid with the selected date's events listed under it, each as in List:
time, a bar in the event's color, the title on one line, and the place. Today is selected on opening. Tapping
another date selects it and changes the list without leaving the month; tapping the selected date again, or the
heading over its list, opens it in Day view. Tapping a listed event opens it. A date with nothing on it says
"Nothing on this day" with **Add an event** for that date. The selected date is the address bar's date.

**Notes:** On a phone a horizontal swipe on List, Day, Week or Month steps the same way as the arrows. Stepping a
month keeps the same day of the month, or the month's last day where it is shorter.

---

### JN-CA-003: Create a timed event

**Preconditions:** On the Calendar page, in Day or Week view.

**Steps:**

1. Tap an empty hour (on desktop, hovering shows "New event at …").
2. Type a title.
3. Tap **Save**.

**Expected result:**

- A form opens: a bottom sheet on a phone, a dialog on a wider screen, with the start set to that hour and the end an
  hour later.
- **Remind me** is already set to the reminder chosen in Settings (JN-CA-007), **1 hour** until one is chosen. It can
  be changed or turned off before saving.
- After saving, the form closes and the event shows at that hour, in every signed-in account's calendar.
- The view does not move (#320): saving an event in another month leaves that month on screen.

**Notes:** **New event** in the top bar opens the same form at the next whole hour today, or 9 AM on the date on show.
**Save** stays off until the event has a title and ends after it starts.

---

### JN-CA-004: Create an all-day event

**Preconditions:** On the Calendar page, in Month view.

**Steps:**

1. Long-press a date (on desktop, hover it and press the **+** in its corner).
2. Type a title and tap **Save**.

**Expected result:**

- The form opens with **All day** on and that date as start and end.
- **Remind me** is set to the all-day reminder chosen in Settings (JN-CA-007), off until one is chosen.
- The event shows on its date as a filled bar, and in Week and Day in the all-day row above the timeline.
- An all-day event spanning several dates shows on each of them.

**Notes:** On a phone a long press still creates the all-day event; a tap only selects the date and lists its
events under the month (JN-CA-002). An empty date's **Add an event** opens the same all-day form for it.

---

### JN-CA-005: Repeat an event

**Preconditions:** Creating or editing an event.

**Steps:**

1. Under **Repeat**, choose **Does not repeat**, **Every day**, **Every week**, **Every 2 weeks**, **Every month**, **Every year**, or **Custom**.
2. With **Custom**, pick **Every [N] [days / weeks / months / years]**; for weeks, toggle the weekdays to repeat on; for months, choose **on day …**, **on the [first–fifth] [weekday]**, or **on the last [weekday]** when the start date is the last one in its month.
3. Save.

**Expected result:**

- Beneath the choice the form says when it repeats as a plain sentence, such as "Every week on Thursday.", "Every 2 weeks on Tuesday and Thursday.", "Every month on the first Monday." or "Every year on March 4."
- The event shows on those dates in every view and on the photo frame, at the same time of day on both sides of a daylight saving change.
- Upcoming and List rows show the same plain-English repeat words.
- **Every month** by date skips months without that day; **Every month** on a fifth weekday skips months without one; **Every year** on February 29 falls on February 28 in non-leap years.
- The choices wrap cleanly on a phone's bottom sheet without horizontal scrolling, including at twice the text size.

**Notes:** Opening an occurrence shows that occurrence's date and times, while the repeat row still describes the
series. Saving a change to a repeating event asks which occurrences it applies to: **This event**, **This and
following**, or **All events** (only **This and following** and **All events** when the repeat rule itself changed)
(JN-CA-006). An event that repeats in a way an older build does not know still shows on its first date and cannot be
saved over in a way that drops its schedule (#4815).

---

### JN-CA-006: Edit and delete an event

**Preconditions:** An event exists.

**Steps:**

1. Tap the event to open its details (JN-CA-025), then tap **Edit**.
2. Change its title and tap **Save**.
3. Tap the event again, tap **Delete**, and confirm.

**Expected result:**

- Tapping **Edit** opens the form as **Edit event** with the event's fields. Opening an occurrence of a repeating event
  shows that occurrence's date and times, while the repeat row still describes the series.
- For a one-off event, saving updates it at once and **Delete** (from the event's details or inside the edit form) asks
  to confirm before removing it.
- For a repeating event, saving a change or tapping **Delete** (from the event's details or inside the edit form) asks
  whether it applies to **This event**, **This and following**, or **All events**, with **Cancel**. If only that day's
  date or times changed, **This event** is the choice the keyboard starts on; otherwise **This and following** is. If
  the repeat rule itself changed, only **This and following** and **All events** are offered.
- The calendar updates at once; if the save or delete fails, an error message says so and the change goes back.

**Notes:** On a phone or tablet the calendar's targets are sized for a finger, 48dp (#2939), so two places open the
day first, where the event has room to be tapped: an event's line in Month on a tablet (a phone's Month shows dots, and
already does), and events in Week that overlap into lanes too narrow for a finger. With a mouse each opens its event
directly.

---

### JN-CA-007: Set a reminder and see it come due

**Preconditions:** Creating or editing a timed event starting within the week.

**Steps:**

1. Under **Remind me**, choose **15 min**. A timed event offers None, At start, 15 min, 1 hour, 1 day and 1 week; a value saved earlier (30 min, 2 days) still shows as a selected chip.
2. Save, then wait until 15 minutes before the event.

**Expected result:**

- On a phone or a Mac with alerts on, the form notes "You'll get an alert on this device." In a browser,
  or on a Linux or Windows computer, it notes "Shows in Upcoming, and as an alert on phones and Macs with the Quark app."
- The first time a reminder is saved on one, the app asks **Get alerts on this device?**; **Allow alerts** brings
  up the phone's own question. It never asks at sign-in.
- In Upcoming the event shows a bell with "15 min before"; once due, "Starts in 15 min" in the warning color.
- Day, Week and Month show a reminder bar above the view, with **Open** and **Dismiss**.
- On every page, the bell in the top bar counts the due reminder and lists it as "Dentist · starts in 15 min"
  (JN-NT-008).
- On a phone, at the reminder's time the phone shows an alert, "Piano lesson · 4:00 PM", even with the app closed.
  An all-day event's says the day, "Ada's recital · tomorrow". Tapping it opens the calendar's Day view on the
  event's date.
- A photo frame showing your photos, calendar or music shows it across the bottom of the screen as "Dentist · in 15
  minutes" (JN-PH-086).
- The reminder goes to the people the event is for (JN-CA-024), not to whoever entered it. When that is someone else,
  the form says so under the choices: "Sam will be reminded.", "Sam and you will be reminded.", or "Everyone will be
  reminded." for the whole household's.

**Notes:** An all-day event's reminder is on the day or the day before, at 9 AM until you choose another time: once
one is set, the time button under the choices opens a time picker, and the time is kept per event (#2522).

A new event starts with a reminder already set (#4850). Settings > General > **Remind me before new events**, under
**Calendar opens on**, chooses it: for events with a time **None**, **At start**, **15 min before**, **1 hour before**
or **1 day before**, and for all-day events **None** or **On the day, 9 AM**. Until a choice is made a timed event
starts with 1 hour and an all-day event with none. The choice belongs to the account, so a phone and a browser
agree. It fills in the form only for a new event: editing an event, copying one from a followed calendar, and
importing an .ics file keep the reminder the event already has.

Who is reminded (#4857): an account is reminded of an event that names it, of an event for the whole household, and
of an event that names nobody which it added; an event that names nobody and that nobody added, such as a followed
calendar's, reminds everyone. The person who enters an event for someone else, a daughter adding her father's
appointment, is not reminded of it unless she is named too or turns on Settings > General > **Also remind me about
everyone else's events**, under **Remind me before new events**. That switch is off until turned on, belongs to the
account, and a new account does not get it from the one it was started from. The bell, the reminder bar, phone alerts
and the morning summary all follow this one rule, with one reminder time shared by everyone the event is for. A photo
frame shows only the events that are for the person showing, even with the switch on, since the screen is shared.

Phone alerts (#4845) cover the reminders the reminder bar would show this account, due in the next 14 days, the 50
soonest (iOS keeps 64 waiting per app, and the morning summary, JN-CA-022, takes up to 14). They go through the same
phone alerts as the morning summary. The app hands them to the phone when it starts, comes back to the
foreground, loads or refreshes the calendar, and hears `calendar_changed`; an event moved, deleted or without its
reminder loses its alert then. Android may show one a few minutes late when the phone does not allow exact alarms, and
sets them again after a restart. **Not now** on the question, or **Settings → General → Calendar alerts** off, turns them off for that phone,
and the form then notes "Alerts are off for this phone" and how to turn them on; when the phone does not allow
notifications, the note says to allow them in the phone's settings. Signing out cancels every one. An event someone
else adds reaches this phone's alerts only when the app next syncs; keeping them fresh without opening the app is
#1150.

---

### JN-CA-008: See what is next

**Preconditions:** On the Calendar page.

**Steps:**

1. Choose **Upcoming** in the view switch.
2. Scroll to the bottom and tap **Show more**.

**Expected result:**

- The bar reads "Coming up". The next 20 events from now are listed, however far ahead, looking up to a year.
  Dates with nothing on them are left out.
- A date within the coming week is headed **Today**, **Tomorrow** or its weekday; a later one by its date and how
  far off it is: "Tue, Jan 12 · in 3 weeks".
- A repeating event is listed once per occurrence, except a daily one, which is listed once, at its next
  occurrence, and reads "Every day".
- Timed events already over today are left out.
- **Show more** adds the next 20.
- With nothing in the whole year ahead: "Nothing coming up" and an **Add an event** button.

**Notes:** The reminder bar on the other views looks a week ahead on its own, whatever Upcoming has loaded (#4860).

---

### JN-CA-009: See only my events, or one person's

**Preconditions:** On the Calendar page. The Quark has more than one account, and events are for different
people.

**Steps:**

1. Tap **My events** in the row above the calendar (on a phone, in the view menu).
2. Switch view, and step forward a span.
3. Tap **Person** and choose another account.
4. Tap **Everyone**.

**Expected result:**

- **My events** shows the events that are for this account: those that name it, those for everyone, and those it
  added that name nobody, in every view, in Upcoming and in the reminder bar. An event this account added for
  someone else is not among them. The address bar gains `mine=true`, which survives the step, the view switch, and
  a reload.
- Every account gets the person chip (#4835). It lists the household's active accounts; choosing one shows the
  events for that person in the same way and names them on the chip (`person=<name>` in the address bar, which
  also survives a view switch and a reload).
- **Everyone** shows every event again.
- Rows in List and Upcoming, and Day and Week blocks with room, show whose each event is: up to three avatars,
  then "+2". An event for everyone shows none.
- With one account on the Quark the filter is not shown, and events show no avatars: there is nobody to choose
  between.

**Notes:** This is a filter, not privacy: every account still sees and edits every shared event (#2544; private events
are JN-CA-029). Events created before owners were recorded belong to nobody and show only under **Everyone**.

---

### JN-CA-010: End a repeating event on a date

**Preconditions:** Creating or editing a repeating event.

**Steps:**

1. Under **Repeat ends**, choose **On a date**.
2. Tap the date and pick the last date it should repeat on.
3. Save.

**Expected result:**

- **Repeat ends** shows only while the event repeats, and starts on **Never**.
- **On a date** fills in the date a month after the first occurrence; the line beneath **Repeat** reads "Every week
  on Thursday until Oct 31, 2026." (or the chosen repeat sentence followed by "until …").
- The event repeats up to and including that date and not after it, in every view and on the photo frame; Upcoming and
  List rows read the same words, such as "Every week on Thursday until Oct 31, 2026."
- A date before the event's first date says "The repeat can't end before the event starts." and Save waits.
- Choosing **Never** again makes it repeat forever.

**Notes:** The end date is a calendar date, the same wherever the calendar is read (#2524). The Quark leaves a series
that ended before the dates on screen out of what it sends (#2535). An event saved by an app from before end dates
repeats forever.

---

### JN-CA-011: Choose the view Calendar opens on

**Preconditions:** Logged in, on Settings' General tab.

**Steps:**

1. Under **Calendar opens on**, choose **Month**.
2. Open the drawer and tap **Calendar**.

**Expected result:**

- The dropdown lists **Automatic (List on a phone)**, **List**, **Day**, **Week**, **Month** and **Upcoming**, and
  starts on **Automatic**.
- The app navigates to `/calendar/month`, and opens there every time after, across restarts.
- A link that names a view still wins: `/calendar/day` opens Day.
- Switching views on the Calendar page does not change the choice.

**Notes:** The choice is kept on this device, not on the Quark: another phone or browser has its own (#2521).
Choosing **Automatic** again goes back to List on a phone and Week elsewhere (#4231).

---

### JN-CA-012: Drag an event to a new time or length

**Preconditions:** A timed event exists, and Day or Week is on show.

**Steps:**

1. With a mouse, drag the event up or down, or in Week across to another day, and let go.
2. Drag its bottom edge down and let go.
3. On a phone or tablet, hold the event first, then drag; hold its bottom edge to drag its end.
4. With a keyboard, focus the event and press **Alt** with an arrow; hold **Shift** too to move its end.

**Expected result:**

- The event moves in 15-minute steps, and a preview shows the times it would land on until it is let go.
- Dragging the event keeps its length; dragging its bottom edge moves its end alone, and never past its start.
- **Alt+Up** and **Alt+Down** move it 15 minutes, **Alt+Left** and **Alt+Right** a day in Week, and
  **Alt+Shift+Up** and **Alt+Shift+Down** move its end. The focus stays on the event.
- The event shows at its new time at once and stays there once saved. If the save fails, a message says so and the
  event goes back.
- A repeating event asks which occurrences move first (JN-CA-013).

**Notes:** A move stays on the dates on show and keeps the start on its own day; the form reaches anywhere else
(#2526). On a phone a swipe over an event still scrolls the timeline, which is why a drag starts with a hold. The
timeline does not scroll under a drag. All-day events, and events in Week that overlap into lanes too narrow for a
finger, are not dragged: the form moves the first, and the Day view has room for the second.

---

### JN-CA-013: Move one occurrence of a repeating event

**Preconditions:** A repeating timed event exists, and Day or Week is on show.

**Steps:**

1. Drag one occurrence to another time, or focus it and press **Alt** with an arrow.
2. Choose **This event**, **This and following**, or **All events**. Cancel is the other choice.
3. Press **Ctrl+Z** (**Cmd+Z** on a Mac), or tap **Undo** on the message that says where it went.

**Expected result:**

- The question names the event. **This and following** is the choice the keyboard starts on.
- **This event** leaves a gap in the series and puts that one occurrence at the new time. The series' other
  times stay.
- **This and following** ends the series the day before that occurrence and starts a new series at the new
  time. The ones before it stay. Doing this to the first occurrence moves the whole series.
- **All events** shifts every time the event repeats by as much as that occurrence moved.
- A one-off event does not ask: it just moves.
- The occurrence shows at its new time at once. **Undo** and **Ctrl+Z** put that one move back. The next move
  replaces what Undo can put back.
- If the save fails, a message says so and the event goes back.

**Notes:** Keyboard resize still changes only the end time (JN-CA-012). Editing or deleting a repeating event in the
form asks the same question (JN-CA-006). All-day events are not dragged.

---

### JN-CA-014: Subscribe to the calendar from another app

**Preconditions:** Signed in, on the Calendar page.

**Steps:**

1. Tap **Sync** in the top bar (on a phone, **More**, then **Sync**).
2. Under **Calendar link**, tap **Get the link**, then copy the link it shows.
3. Paste it into Apple Calendar (File › New Calendar Subscription) or Thunderbird on a device that can reach
   the Quark, or into Google Calendar (Other calendars › From URL) when remote access is on.
4. Later, tap **Make a new link** to replace it, or **Turn off the link** to stop it. Each asks first.
5. Or tap **Download calendar file** under **Download** and import the saved file into any calendar app.

**Expected result:**

- The link is shown once, right after it is made, with a copy button beside it and a line saying it is shown
  only this once. Copying confirms with a message.
- Opening Sync again says the link is on and when a calendar app last read it ("Last read 2 hours ago", or
  "Never used"), without showing the link.
- The subscribing app shows the household calendar's events and picks up changes the next time it polls. It
  keeps working after the person signs out, after a password change, and after the Quark restarts.
- **Make a new link** stops the old link at once; the question says to paste the new one into the other app.
  **Turn off the link** stops it, and Sync offers **Get the link** again.
- An account that had a link before calendar links got their own key sees "Your calendar link changed. Copy the
  new one." with its new link the first time it opens Sync, because the old link stopped working.
- The download saves `quark.ics` through the browser on the web and the platform's save dialog elsewhere, and
  confirms with a message. An app that imports it shows the same events, but never later changes.
- If the link's state cannot load, the dialog says so in its place; the download still works.

**Notes:** The subscribing app polls the Quark itself, so it has to reach it: Apple Calendar and Thunderbird
from the device they run on, Google Calendar from Google's servers, which needs remote access. The link carries
a key made only for it (#4872): it reads the calendar file and nothing else, is stored only as a hash, and works
until it is replaced or turned off, while the account is active. Anyone holding it can read the calendar, so
**Make a new link** is the answer to a link that leaked. Both directions are read-only; changes made in the
other app do not come back (#1151). An event's reminder comes along as an alert at the same time (#4875), an
all-day event's at the same time of day; whether the other app shows alerts from a subscribed calendar is that
app's choice. Colors do not come along. The same dialog lists the calendars the household follows (JN-CA-018,
JN-CA-019).

---

### JN-CA-015: Import a calendar file

**Preconditions:** Signed in, on the Calendar page, with an `.ics` file exported from another calendar app.

**Steps:**

1. Tap **Sync** in the top bar (on a phone, **More**, then **Sync**).
2. Tap **Import calendar file** and pick the file.

**Expected result:**

- The button shows a loader while the import runs.
- The dialog stays open on a summary of what the import did, titled **Import finished**:
  - the counts, like "12 added, 3 updated, 40 already here.", adding how many were removed when any were;
  - one sentence for each reason events were left out, when any were: "9 repeat in a way Quark can't show
    yet.", "2 were cancelled in the file.", "1 couldn't be read." (no start, no title, or ending before it
    starts);
  - under "Repeats Quark can't show yet" and "Couldn't be read", the title and date of up to 20 of each, so the
    important ones can be added by hand, and "…and N more" past that;
  - **Done**, which closes the dialog.
- Nothing of a left-out event is kept on the Quark.
- An imported event whose first on-screen alarm rings a set time from its start gets that as its reminder, if a
  reminder can be that far out: up to a week before, or for an all-day event from a week before to the end of
  its day. Other alarms are ignored.
- The imported events show on the calendar at once.
- Importing the same file again adds nothing and counts every event as already here.
- Importing a newer export of the same calendar updates the events that changed in place, rather than adding
  them a second time, and removes the ones the file marks cancelled. A reminder or color set in Quark stays.
- Downloading the calendar writes each imported event under the id it came in with.
- A file that is not an iCalendar, or one over 8 MiB, leaves the dialog open with a message saying so.

**Notes:** Events whose repeat the calendar cannot represent are skipped (#1151); the summary says why each
was left out, and the Quark sends the reasons as codes for the app to word (#4880). Each event is known by the
id its file gives it, so a second import updates it, and the file's copy wins (#4878).

---

### JN-CA-033: Add a calendar file from Files

**Preconditions:** Signed in with access to Files and Calendar, with a calendar file (`.ics`) in Files.

**Steps:**

1. In Files, open the file's three-dot menu, or long-press its row.
2. Tap **Add to calendar**.

**Expected result:**

- The file's events are imported exactly as JN-CA-015 imports them: a second run updates rather than duplicates.
- A dialog titled **Added to calendar** shows the file's name and the same summary as JN-CA-015: the counts,
  one sentence for each reason events were left out, and the named left-out events.
- **Open calendar** closes the dialog and goes to the Calendar page; **Done** closes it and stays in Files.
- A file over 8 MiB is refused with "That calendar file is too large to add." before any of it is read.
- A file that is not a calendar, whatever its name, is refused with a message, and nothing is added.
- **Add to calendar** is not offered on a folder, on a file inside an archive, on any other kind of file, or to
  an account that cannot open Calendar.

**Notes:** The app reads the file from the Quark and sends it to the same import as the Sync dialog, so there is
one import to keep right (#5451). The file itself is left where it is.

---

### JN-CA-016: Read the week on a phone

**Preconditions:** Signed in on a phone (narrower than 600 dp), with no view chosen in Settings.

**Steps:**

1. Open the drawer and tap **Calendar**.
2. Tap a later date in the strip of dates.
3. Swipe sideways, or tap the next arrow.
4. Pull the list down.

**Expected result:**

- The app navigates to `/calendar/list`: the month in the bar, a strip of this week's dates (weekday initial and
  number, a dot under a date with events, today filled), and below it every date under a heading such as
  "Today · Tue Nov 17", its events with their times, a bar in their color, the title on one line and the location.
- The list opens at today. Tapping a date in the strip scrolls the list to it.
- A swipe or the arrows step a week; the address bar follows.
- A week with no events says "Nothing this week" and, when there is a later event within a year, a link such as
  "Next: Dentist, Tue Jan 12" that goes to that event's week (#4860).
- Pulling down reloads the calendar.
- New event is the round **+** button at the bottom. **Sync** is under **More** in the top bar. The view chip's menu
  offers **Today**, **List**, **Week** and **Month**, then **Everyone**, **My events** and, for an admin, each person.

**Notes:** On a tablet or computer, List is in the view switch too, and New event, Sync and the Everyone / My
events row stay where they were (#4231).

---

### JN-CA-017: Print the month or the week

**Preconditions:** Signed in, with events on the calendar.

**Steps:**

1. Open **Calendar** on the Month view, narrowed to one person if wanted.
2. Tap **Print** in the top bar (on a phone, under **More**).
3. Leave **Month** chosen, or pick **List**, and turn on **Large print** if wanted.
4. Tap **Print**.

**Expected result:**

- The dialog names what will print, such as "Sam's calendar, February 2026".
- **Month** makes a landscape page: the month and year as the heading, whose calendar it is beneath, a box for every
  day with each event's time and title, and weeks starting on the same weekday as on screen.
- **List** makes a portrait list by day, in large type, with each event's times, title and place. From the Week, List,
  Day or Upcoming view it is the only layout and prints the days on show.
- **Large print** raises the type. A day with more events than its box holds says how many more and lists them
  beneath the grid, rather than shrinking them.
- The page is black on white, each event marked by a thin bar in its color, and times follow the device's 12 or 24
  hour setting.
- The platform's print dialog opens (the browser's on the web, the system's on a computer or phone), where the page
  can also be saved as a PDF. The Print dialog closes when it is done.

**Notes:** The page is built on the device from the events already on show, with the person filter applied, so
nothing is sent to the Quark. Notes never print (#4867).

---

### JN-CA-018: Follow a calendar from its link

**Preconditions:** Signed in, on the Calendar page, with the link a school, club or other calendar gives out
(a Google Calendar private address or an iCloud public calendar link works too).

**Steps:**

1. Tap **Sync** in the top bar (on a phone, **More**, then **Sync**).
2. Under **Follow a calendar**, paste the link, and give it a name or leave the name empty.
3. Tap **Follow calendar**.

**Expected result:**

- The help line under the link reads "Paste the link the school, club or other calendar gives you." Nothing in
  the dialog says iCal, ICS, feed or webcal.
- The button shows a loader while the Quark checks the link.
- Once followed, the calendar is a row under **Calendars you follow** with its color, its name and "Updated just
  now", and the form is empty again. Its events show in every view in the calendar's color.
- A refusal is said in plain words under the form: the link is not a calendar; the Quark could not reach it; it
  points inside the home network, which Quark does not follow; it is already followed; or the account follows as
  many calendars as it may.
- A calendar the Quark has not been able to read since its last good read says so in the warning color, for
  example "Couldn't be reached since Tuesday".

**Notes:** The Quark keeps a followed calendar current on its own (#4882). "Follow" is the word throughout; Quark
does not say "subscribe" for anything free (#4885).

---

### JN-CA-019: Show, hide, rename, recolor or stop following a calendar

**Preconditions:** Signed in, following at least one calendar (JN-CA-018).

**Steps:**

1. Tap **Sync**.
2. Turn a followed calendar's switch off, then on.
3. Open its menu (⋮) and pick **Rename**, type a name and confirm.
4. Open its menu and pick **Change color**, then a color.
5. Open its menu and pick **Stop following**, then confirm.

**Expected result:**

- Turning the switch off takes its events out of every view at once; turning it on brings them back. The
  choice is the signed-in account's own and holds on every device it signs in on; other accounts are not
  affected.
- Rename changes the row's name and the "From" line on its events.
- Change color repaints the calendar's events.
- Stop following asks first, saying its events are removed for everyone; confirming removes the row and the
  events.
- The filter row under the bar offers nothing new: showing and hiding lives in Sync.

**Notes:** Hidden calendars are `hiddenCalendars` in the account's own settings (`PUT /settings/me`) (#4885).

---

### JN-CA-020: Open an event from a followed calendar

**Preconditions:** Signed in, following a calendar with an event on show.

**Steps:**

1. Tap the event.
2. Tap **Copy to my calendar**.
3. On a computer, try to drag the event, or focus it and press Alt and an arrow.

**Expected result:**

- The event opens to read, in a sheet on a phone and a dialog on a wider screen: its title in the calendar's
  color, when it is, how it repeats, where, its notes, and "From [calendar name]". There is no Edit or Delete.
- **Copy to my calendar** opens the new-event form filled in from it. Saving makes a household event that can
  be edited like any other.
- The event does not drag or resize, and the keyboard moves do nothing on it.
- Reminders a followed calendar carries do not ring.

**Notes:** This read view stands in for the event read view (#4823) until that lands (#4885).

### JN-CA-021: See the photos taken during a past event

**Preconditions:** Signed in, with an event that has already started and photos in Photos whose capture date falls
within it.

**Steps:**

1. Open **Calendar** and tap the event.
2. Tap a thumbnail.
3. Go back and tap **See all**.

**Expected result:**

- The event opens at once. A moment later a row titled "Photos from this event" appears under the title with up to
  eight thumbnails of the photos and videos taken between the event's start and end (for an all-day event, its
  dates). For a repeating event they are the photos of the occurrence tapped.
- A thumbnail opens the photo in the viewer, or a video in the player.
- **See all** (with the count when there are more than eight) closes the event and opens `/photos/taken`, every
  photo from that span, oldest first.
- Only photos the account already sees in Photos appear: not another account's private folders, and not the
  account's own archived or private photos.
- An event with no photos shows no row at all. An event still to come never asks.

**Notes:** Quark matches the capture dates it has already read, so asking never reads every photo. A photo it has
not dated yet joins the row on a later visit, once the photo index pass or the Taken sort has read it (#4830).

---

### JN-CA-022: Get a morning summary of today on the phone

**Preconditions:** Signed in on an iPhone or Android phone, with events that have a reminder.

**Steps:**

1. Open **Settings**, and on the General tab turn on **Tell me each morning what's on today** under **Morning
   summary**.
2. Allow notifications when the phone asks.
3. Tap **Time** to pick another time than 7:30 AM.
4. Wait for the time, then tap the alert.

**Expected result:**

- It is off until turned on. The phone asks for permission the first time it is turned on, not at sign-in.
- At the time, the phone shows "Today: Dentist at 3:00 PM and Ada's recital at 6:30 PM." with up to three events,
  all-day ones first and without a time ("Ada's birthday"), or "Today: 5 things, starting with Dentist at 9:00 AM."
  with more.
- It lists the events with a reminder, the ones the reminder bar would show: those this account is reminded of
  (JN-CA-007), less a followed calendar the account hides. A day with none of them shows nothing.
- Tapping the alert opens the calendar's Day view on today.
- If the phone refuses, the switch stays off and the section says alerts are off for Quark on this phone and how to
  allow them in the phone's Settings.
- Signing out cancels every summary still to come.

**Notes:** The summary is the phone's own alert, with no cloud service, so it knows what the app knew when it last
synced: on opening, on coming back to the screen, when the Quark says the calendar changed, and when the setting
changes. An event someone adds on another device after this phone last opened the app is not in it. The app plans
two weeks of mornings at a time, so a phone that does not open the app for two weeks gets no summary after that. On
Android, a phone that does not allow the app exact alarms may show it a few minutes late (#4852).

---

### JN-CA-023: Give each person a calendar color

**Preconditions:** Signed in, on a Quark with more than one account.

**Steps:**

1. On Settings' General tab, under **Calendar color**, pick a swatch on your own row.
2. Open **Calendar** and create an event, leaving **Color** on **Automatic**.
3. Edit another event and pick a swatch under **Color**.
4. As an admin, go back to **Calendar color** and pick another account's swatch.

**Expected result:**

- **Calendar color** shows your name, "(you)", and six swatches with yours ringed and checked. An admin sees every
  active account, theirs first, each named in words.
- Until someone picks, accounts get different colors in the order they were made; a household of more than six
  shares them, and the names tell them apart.
- A new event's **Color** row starts on **Automatic**. An Automatic event for one person, or for nobody in
  particular (then its creator), is drawn in that person's color, and follows it when they change it. An Automatic
  event for several people or for everyone is a neutral stone gray of its own.
- An event given a swatch keeps it whoever it is for, and so do events colored before this, which keep the color
  they had.
- On the Calendar page, **My events** wears your color and each name in the **Person** menu wears that person's,
  so the row doubles as the legend.
- Every open window repaints when a color changes.

**Notes:** The color is kept with the account on the Quark (`calendarColor` in its settings), so every device
agrees, and an account made by an admin does not inherit the admin's. Colors are never the only cue: every chip
and row says the name in words (#4838).

---

### JN-CA-024: Choose who an event is for

**Preconditions:** The Quark has more than one account. Creating or editing an event.

**Steps:**

1. Look at the **Who** row near the top of the form.
2. Tap another person's chip, then tap **Everyone**.
3. Tap one person's chip, and save.

**Expected result:**

- A new event starts out for the person making it: their chip is chosen.
- More than one person can be chosen. **Everyone** makes it the whole household's, people who join later included,
  and clears the names; tapping a person after that makes it theirs alone. The last chosen person cannot be taken
  off, so an event always says whose it is.
- The chips wrap onto more lines on a phone rather than scroll sideways, and still fit at twice the text size.
- With one account on the Quark the row is not shown.
- After saving, the event shows under that person's **Person** filter and their **My events** (JN-CA-009).

**Notes:** It names who an event is for; it does not ask them anything (#4835). Moving an event by dragging keeps who
it is for.

---

### JN-CA-025: Read an event before editing it

**Preconditions:** A household event exists with a place, notes containing a link and a phone number, a repeat, and a
reminder.

**Steps:**

1. Tap the event in any view (or focus it with the keyboard and press **Enter**).
2. Tap the place.
3. Tap the link or phone number in the notes.
4. Tap **Copy**.
5. Close the form, open the event again, and press **Escape** or tap **Close**.

**Expected result:**

- The event opens to read first — a bottom sheet on a phone and a dialog on a wider screen — showing in large type:
  its title and color, when it is in words (for example "Tomorrow, Tue Dec 16 · 3:00 – 4:00 PM", "All day", or
  "Dec 20 – 23 · All day"), who it is for (when the Quark has more than one account), how it repeats, its reminder,
  its place, its notes, and who added it ("Added by …"), with **Edit**, **Copy**, **Delete**, and **Close** buttons.
- Tapping the place opens the device's maps app searching for that text.
- Tapping a link in the notes opens it in the browser; tapping a phone number hands it to the device's phone app.
- **Copy** opens the new-event form pre-filled with the event's fields on the same date.
- **Escape** or **Close** dismisses the view without changing the event.
- Creating a new event still opens the form directly, and dragging or **Alt**+arrow moves (JN-CA-012) work as before.

**Notes:** Read-first prevents stray taps or keystrokes on a shared household calendar from changing an event by
accident (#4823). Events from a followed calendar still open read-only with **Copy to my calendar** (JN-CA-020).

---

### JN-CA-026: Add a birthday or anniversary

**Preconditions:** Signed in, on the Calendar page.

**Steps:**

1. Tap **New event** (on a phone, the **+** button).
2. Tap **Birthday** (or **Anniversary**) beside **Event**.
3. Type the name ("Ada", or "Sam and Lee"), pick the month and day, and optionally enter a four-digit year under **Year (optional)**.
4. Leave **Remind me** on **On the day, 9 AM** or choose another reminder, then tap **Save**.
5. Tap the saved birthday or anniversary on the calendar, then tap **Edit**.

**Expected result:**

- Picking **Birthday** or **Anniversary** opens the short form with three fields — **Whose**, **Date**, and **Year (optional)** — plus **Remind me** starting at **On the day, 9 AM**, and no times, place, repeat, color or notes rows.
- Saving stores an all-day yearly event titled "Ada's birthday" (or "Sam and Lee's anniversary"), starting in the given year when one was entered.
- When a year was given, each later occurrence shows the age or year count across every calendar view, reminders, the notifications bell and the photo frame: "Ada turns 8", "Sam and Lee, 40 years" ("1 year" on the first anniversary). When no year was given (or on the starting year itself), it shows the title.
- A birthday on February 29 shows on February 28 in non-leap years; entering a non-leap year with February 29 says "February 29 is only in leap years." and holds Save off.
- Opening a saved birthday or anniversary to edit reopens the short form, not the full event form, with the name and year (when known) filled in and Delete available.

**Notes:** A birthday or anniversary name is plain text, with no contacts list or link to accounts (#4820). Yearly all-day events imported from an `.ics` file (JN-CA-015) stay ordinary events; Quark does not guess birthdays from imported titles.

---

### JN-CA-027: Undo deleting an event

**Preconditions:** Signed in, on the Calendar page, with an event on the household calendar.

**Steps:**

1. Tap the event, tap **Delete**, and confirm.
2. Tap **Undo** on the "Deleted" message, or press **Ctrl+Z** (**Cmd+Z** on a Mac).

**Expected result:**

- After confirming, the view closes, the event disappears from the calendar, and a message says "Deleted" with **Undo**.
- Tapping **Undo** or pressing **Ctrl+Z** (**Cmd+Z** on a Mac) brings the event back as it was, including its repeats,
  reminder, people, notes and location, and updates every open client.
- A later move or delete replaces what **Undo** puts back; earlier deleted events can still be restored from
  **Recently deleted** (JN-CA-028).

**Notes:** Deleting an event keeps it in **Recently deleted** for 30 days instead of removing it immediately (#4828).
While deleted, it is excluded from every calendar view, reminders, the iCalendar link and download, and photo frames.

---

### JN-CA-028: Restore an event from Recently deleted

**Preconditions:** Signed in, on the Calendar page.

**Steps:**

1. Open **More** in the Calendar bar and tap **Recently deleted**.
2. Find a deleted event and tap **Restore**.

**Expected result:**

- **Recently deleted** opens as a bottom sheet on a phone and a dialog on a wider screen, noting that deleted events
  are kept for 30 days.
- When nothing was deleted in the last 30 days, it shows "Nothing deleted in the last 30 days."
- Deleted events are listed newest-deleted first; each row shows the event's title, when the event was, who deleted it
  and when, and a **Restore** button (there is no permanent delete button; deleted events age out automatically after
  30 days).
- Anyone who can see the calendar can see and restore any deleted event.
- Tapping **Restore** removes the row from **Recently deleted** and puts the event back on the calendar for everyone.

**Notes:** Re-importing an `.ics` file treats a soft-deleted event as absent and adds it as a new event (#4828).

---

### JN-CA-029: Keep a calendar event private

**Preconditions:** Logged in on a Quark with more than one account.

**Steps:**

1. Open **Calendar** and tap **New event**.
2. Type a title, leave yourself selected under **Who**, and turn on **Only I can see this** under **Privacy**.
3. Tap **Save**.
4. Switch between List, Day, Week, Month and Upcoming, then open the event.
5. Sign in as another account (an admin included) and look at the same dates, the calendar link/download, reminders
   and a shared photo frame showing that other account.
6. Back in your account, open the event, tap **Edit**, turn off **Only I can see this**, and tap **Save**.

**Expected result:**

- While **Only I can see this** is on, the **Who** chips for Everyone and other accounts are disabled with a note
  saying to turn the switch off to include other people. Conversely, selecting another person or **Everyone** disables
  **Only I can see this** with a note saying to remove other people first.
- In every calendar view (Month, Week, Day, List and Upcoming, and in the reminder bar when due) the owner sees a lock
  icon on the event.
- Opening the saved private event shows a lock icon with **Only you can see this** under the title.
- For every other account, admins included, the private event does not exist: it is absent from every view, from their
  calendar subscription link and `.ics` download, from their reminders (even with **Also remind me about everyone
  else's events** on), and from a shared photo frame unless the owner is the person showing. Direct API reads, updates,
  moves and deletes answer `404`.
- Only the event's owner can change **Only I can see this**; events with no owner show the switch disabled with a note
  explaining why.
- Turning **Only I can see this** off and saving makes the event visible to the household from then on.

**Notes:** Privacy is per event (#4840). Moving an occurrence of a repeating private event keeps the split occurrence
or series private. Database backups hold private calendar events in the database like everything else.

---

### JN-CA-030: Search the calendar

**Preconditions:** Logged in, on the Calendar page, with past and upcoming events (including a repeating event).

**Steps:**

1. Tap the **Search** button in the top bar.
2. Type a word from an event's title, place or notes (at least two characters).
3. Wait briefly for the search to run.
4. Reload the page with the query still in the address bar.
5. Tap a matching result.

**Expected result:**

- The search bar opens focused under the top bar and replaces the calendar view with the search results.
- Typing waits briefly before querying the Quark, shows a loader while searching, and displays **No events match** when
  nothing matches.
- Matching events are grouped under **Coming up** (soonest first) and **Earlier** (most recent first). A repeating
  event shows its next occurrence in **Coming up** and its most recent past occurrence in **Earlier**.
- Each row shows the event's title, date in words, time and place.
- The search text stays in the URL (`?q=...`), so reloading keeps the search open with the same query and results.
- Tapping a result closes search and opens that occurrence's day on the calendar.

**Notes:** Search matches titles, places and notes across the household calendar and followed calendars, ignoring case,
and returns at most 50 events (#4825). A photo frame's display session cannot call the search endpoint.

---

### JN-CA-031: See public holidays on the calendar

**Preconditions:** Logged in on a Quark. An admin configures household countries; any signed-in account can hide or
show holidays for themselves.

**Steps:**

1. As an admin, open **Settings** › **Apps and notifications** › **Public holidays**.
2. Tap **Turn on public holidays for \<Country\>** (pre-selected from the device's region), or tap **Choose another
   country** to search and pick one.
3. Optionally pick a **State, province, or region** (defaults to **Whole country only**), or tap **Add another
   country** (up to five countries for cross-border households).
4. Open **Calendar** and look across Month, Week, Day, List, and Upcoming.
5. Tap a holiday to read it, then tap **Add an event on this day**.
6. Tap **Search** in the Calendar bar and type a holiday name such as `"Thanksgiving"`.
7. Open **Sync** (or return to **Settings** › **Apps and notifications** › **Public holidays**) and turn **Show
   holidays** off, then back on.

**Expected result:**

- Public holidays start off until an admin turns them on; everything runs offline from the dataset bundled inside
  Quark with no internet connection or outside account.
- Holidays appear in a quiet outlined style distinct from household event colors across Month, Week, Day (in the
  all-day row), and List (under each day heading). On a phone's Month view, holiday dates carry a subtle outline
  without adding event dots, and tapping the date shows the holiday banner above that day's list.
- Holidays are read-only reference context and are never counted as household events:
  - A month, day, or week with only holidays still shows its empty notice (**Nothing planned this month**,
    **Free day**, **No events**, or **Nothing this week** with its **Next:** jump link and a compact holiday note).
  - **Upcoming** never creates cards for empty holiday days and only appends the holiday name quietly to headings of
    days that already have a household event.
  - Holidays cannot be edited, dragged, or deleted, never appear in **Recently deleted**, never trigger reminders or
    morning summaries, and are never exported in `quark.ics`.
  - Holidays stay visible under every person filter (**Everyone**, **My events**, or a single person).
- Tapping a holiday opens a calm read-only sheet naming the holiday, date, and country or region, with **Close** and
  **Add an event on this day** (opening the new-event form for that date).
- Searching for a holiday lists matching holidays under a quiet **Holidays** section below **Coming up** and above
  **Earlier**; tapping one opens that date in Day view.
- Turning **Show holidays** off hides holidays across every calendar view and search for that person alone across all
  their devices, without affecting anyone else in the household.
- Household members who are not admins see the active countries and regions read-only in Settings alongside their own
  **Show holidays** switch.

**Notes:** Bundled public holiday dates cover a rolling 10-year window (`2024–2034`); within 12 months of the last
bundled year, Settings shows a calm note to update Quark for later years (#4887).

---

### JN-CA-032: Turn on observances and hide holidays in the agenda or print

**Preconditions:** Logged in on a Quark. An admin manages household countries, optional observances, and standalone
religious or cultural calendars; any signed-in account can hide or show holidays for themselves or omit them when
printing.

**Steps:**

1. As an admin, open **Settings** › **Apps and notifications** › **Public holidays**.
2. For an enabled country that carries non-public observances (such as the United States), turn on **Include
   non-public observances**.
3. Under **Religious and cultural calendars**, turn on one or more standalone calendars (for example, **Christian
   (Western)**, **Christian (Orthodox)**, **Jewish**, **Islamic**, **Hindu**, or **Lunar / Chinese**).
4. Open **Calendar**, tap **Search**, and type a holiday or observance name such as `"Easter"`, `"Diwali"`, or
   `"Ramadan"`.
5. Switch to **List** (the agenda) and turn **Show holidays** off, then back on.
6. Tap **Print**, notice **Include holidays** starts on, turn it off, and tap **Print**.

**Expected result:**

- Non-public observances and religious or cultural calendars are household-wide choices set by an admin and shown
  read-only to non-admin members; all data stays bundled offline on the Quark.
- Lunar calendars such as **Islamic** show a quiet one-line moon-sighting note in Settings and inside the holiday
  detail sheet when tapped.
- Turning on a country and a religious calendar that share a day (such as Christmas Day) shows one combined entry
  rather than duplicates.
- Searching by name finds enabled observances and religious or cultural holidays under the quiet **Holidays** section
  below **Coming up** and above **Earlier**, and skips them when the signed-in person has **Show holidays** turned off.
- In **List** (the agenda), when the household has holidays enabled, a compact **Show holidays** switch sits right
  beneath the week strip; flipping it hides or shows holidays immediately across every view for that person alone and
  syncs across their devices.
- In **Print**, **Include holidays** appears only when holidays are enabled and visible on screen and defaults to on.
  With it on, holidays print quietly in italic muted type with a thin hairline rule and no solid color bar (and never
  prevent `"Nothing planned."` from showing when no household events exist); turning it off strips holidays completely
  from the PDF.

**Notes:** Observances and religious or cultural calendars stay read-only, never appear in `quark.ics`, never fire
reminders or morning summaries, and never count toward empty states or event dots (#4887).

---

### JN-CA-034: Sync two-way with this phone's calendar app

**Preconditions:** Signed in on an iPhone or Android phone, on the Calendar page (`/calendar`).

**Steps:**

1. Tap **Sync** in the top bar (on a phone, **More**, then **Sync**).
2. Under **Phone calendar**, turn on **Sync with this phone's calendar** and allow Calendar access when the phone asks (on an iPhone that stores every calendar in iCloud, confirm **Use iCloud calendar** if asked).
3. Open the phone's own Calendar app, add a new event inside the **Quark** calendar, and edit an existing synced event's time or place.
4. Return to Quark (or tap **Sync now** in **Sync**) and check the household calendar.
5. Toggle **Include everyone else's events** and **Include my private events** (on an iCloud-backed phone calendar, confirm **Include private events** or choose **Keep off**).
6. Edit an event's title or time in both Quark and the phone's Calendar app before syncing, then tap **Sync now**.
7. Remove more than five (and at least half) of the synced events from the phone's **Quark** calendar at once, open **Sync**, and choose **Restore to phone** (or **Delete from Quark**).
8. Turn off **Sync with this phone's calendar** (or sign out).

**Expected result:**

- **Phone calendar** appears inside **Sync** on iPhone and Android and is omitted on web and desktop, using plain household words throughout (never technical protocol or format acronyms).
- Turning sync on creates one dedicated **Quark** calendar in the phone's Calendar app and keeps it in step in both directions over home Wi-Fi or Remote Access; Quark never reads or modifies any of the person's other phone calendars.
- Events added, edited, or deleted inside the phone's **Quark** calendar sync back to Quark while preserving Quark-only details (who the event is for, color, birthday or anniversary kind, omitted `1604` birth years, and privacy). Deleting an event on the phone soft-deletes it into Quark's 30-day **Recently deleted** (JN-CA-028).
- While phone calendar sync is on and healthy, Quark pauses firing duplicate per-event local alerts on that phone so the phone's Calendar app delivers reminders once, while keeping Quark's **Morning summary** (JN-CA-022); if sync turns off or Calendar access is revoked, Quark's local alerts resume automatically.
- Turning **Include everyone else's events** off removes other household members' events from the phone's **Quark** calendar without deleting them on the Quark.
- On a phone whose **Quark** calendar syncs through iCloud, **Include my private events** starts off and prompts before turning on, explaining that private events in that calendar will be stored in iCloud too (**Include private events** / **Keep off**). Turning it off removes private events from the phone without deleting them on the Quark.
- If one side edited an event while the other deleted it, the edited version is kept in both places. If both sides changed an event's title, time, all-day setting, or repeat schedule differently before syncing, Quark keeps its edit on the original event and saves the phone's edit as `"<Title> (Conflict copy)"` so neither appointment is lost.
- If more than five and at least half of the synced events disappear from the phone's **Quark** calendar in one pass while the calendar itself still exists, sync pauses deletions and shows `"N events were removed from this phone's calendar"` with **Restore to phone** and **Delete from Quark**. If the **Quark** calendar container itself was missing while sync remained enabled, Quark recreates it and re-hydrates events from Quark without deleting anything.
- Turning sync off or signing out deletes the **Quark** calendar and its local sync ledger from the phone while leaving all events safe on the Quark.

**Notes:** Events with repeat schedules Quark cannot represent yet are left untouched on the phone and noted quietly in **Sync** (#4890, #5484, #5485).
