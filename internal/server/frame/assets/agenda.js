/*
 * Quark Frame's calendar dashboard (#4719): today's and tomorrow's events of the person showing, in large type.
 * It also works out which of their reminders are due, for the banner every mode shows (#4855).
 *
 * frame.js loads this only when someone picks Calendar from the frame menu, or when one of the person's events has a
 * reminder, so a screen that only shows photos never downloads it. Plain ES5 like frame.js.
 *
 * The frame shows the person's own events only, never a housemate's from the shared household calendar (#3438); the
 * Quark sends a display session nothing else, and a typed sign-in is filtered the same way here.
 */
(function (root) {
  'use strict';

  var DAY = 864e5;
  var MAX = 1000;

  function date(d) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate());
  }

  // n dates later at the same wall-clock time, across a daylight saving change too.
  function addDays(d, n) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n, d.getHours(), d.getMinutes());
  }

  // Whole dates from a's date to b's.
  function days(a, b) {
    return Math.round((Date.UTC(b.getFullYear(), b.getMonth(), b.getDate()) - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) / DAY);
  }

  // An all-day time is midnight UTC standing for a calendar date; a timed one is an instant.
  function local(iso, allDay) {
    var t = new Date(iso);
    return allDay ? new Date(t.getUTCFullYear(), t.getUTCMonth(), t.getUTCDate()) : t;
  }

  // The occurrences of events that touch [from, to), in local time, by start. The same rules as the app's
  // lib/utils/calendar_recurrence.dart: every occurrence keeps the first one's wall-clock time, weekly keeps the
  // weekday, monthly keeps the day of the month and skips months without it, a last date stops the series after
  // that date, and a skipped start is left out.
  function occurrences(events, from, to) {
    var out = [];
    events.forEach(function (e) {
      var first = local(e.start, e.allDay);
      var last = local(e.end, e.allDay);
      var repeats = e.repeat === 'daily' || e.repeat === 'weekly' || e.repeat === 'monthly';
      var until = repeats && e.repeatUntil ? addDays(local(e.repeatUntil, true), 1) : to;
      var stop = until < to ? until : to;
      var step = e.repeat === 'daily' ? 1 : e.repeat === 'weekly' ? 7 : 31;
      var behind = days(first, from) - days(first, last) - 1;
      var skipped = (e.excludedStarts || []).map(function (s) {
        return e.allDay ? local(s, true).getTime() : Math.floor(Date.parse(s) / 1000);
      });
      var k = repeats && behind > 0 ? Math.floor(behind / step) : 0;
      for (var n = 0; n < MAX; n += 1, k += 1) {
        var start = e.repeat === 'monthly' ?
          new Date(first.getFullYear(), first.getMonth() + k, first.getDate(), first.getHours(), first.getMinutes()) :
          addDays(first, k * step);
        if (e.repeat === 'monthly' && start.getDate() !== first.getDate()) {
          // No February 30th: that month has no occurrence, but a later one might.
          if (new Date(first.getFullYear(), first.getMonth() + k, 1) > stop) {
            break;
          }
          continue;
        }
        if (repeats && start >= stop) {
          break;
        }
        var end = e.allDay ? addDays(start, days(first, last)) : new Date(start.getTime() + (last - first));
        var key = e.allDay ? start.getTime() : Math.floor(start.getTime() / 1000);
        if (skipped.indexOf(key) < 0 && end > from && start < to) {
          out.push({ title: e.title, location: e.location, start: start, end: end, allDay: e.allDay, id: e.id,
            remind: e.reminderMinutes });
        }
        if (!repeats) {
          break;
        }
      }
    });
    return out.sort(function (a, b) {
      return a.start - b.start || a.id - b.id;
    });
  }

  function clock(d) {
    return d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  }

  // What the time column says for an occurrence on the day starting at day.
  function when(o, day) {
    if (o.allDay) {
      return 'All day';
    }
    return o.start < day ? 'Until ' + clock(o.end) : clock(o.start);
  }

  function line(doc, className, text) {
    var span = doc.createElement('span');
    span.className = className;
    span.textContent = text;
    return span;
  }

  function fill(doc, id, list, day) {
    var ul = doc.getElementById(id);
    ul.innerHTML = '';
    if (!list.length) {
      var none = doc.createElement('li');
      none.className = 'none';
      none.textContent = 'Nothing planned';
      ul.appendChild(none);
    }
    list.forEach(function (o) {
      var li = doc.createElement('li');
      li.appendChild(line(doc, 'when', when(o, day)));
      li.appendChild(line(doc, 'what', o.title || 'Untitled event'));
      if (o.location) {
        li.appendChild(line(doc, 'where', o.location));
      }
      ul.appendChild(li);
    });
  }

  // The range to ask the Quark for: from the start of today to the end of tomorrow.
  function range(now) {
    var today = date(now);
    return { from: today, to: addDays(today, 2) };
  }

  // Fills the today and tomorrow lists from the events the Quark sent. Today leaves out what has already ended.
  function show(doc, events, now) {
    var today = date(now);
    var tomorrow = addDays(today, 1);
    var mine = events.filter(function (e) { return e.mine; });
    fill(doc, 'today', occurrences(mine, today, tomorrow).filter(function (o) { return o.end > now; }), today);
    fill(doc, 'tomorrow', occurrences(mine, tomorrow, addDays(today, 2)), tomorrow);
  }

  // ---- Reminders (#4855) ----

  // The occurrences whose reminder is due at now, by start, by the app's rule (CalendarReminders.isDue in
  // packages/quark_widgets): from the reminder's time, which counts back from the start, until a timed occurrence
  // starts or an all-day one's last date ends. A reminder is at most a week ahead, so a week and a day covers it.
  // Only the events that are for the person showing remind them, forMe as the Quark works it out (Event.Reminds in
  // internal/calendar, #4857): not one they added for someone else, and never a housemate's, even when they asked to
  // be reminded of everyone's events, since the screen is shared (#3438).
  function due(events, now) {
    var theirs = events.filter(reminds);
    return occurrences(theirs, now, new Date(now.getTime() + 8 * DAY)).filter(function (o) {
      return o.start - o.remind * 6e4 <= now && now < (o.allDay ? o.end : o.start);
    });
  }

  // Whether event's reminder is for the person showing (#4857).
  function reminds(event) {
    return event.forMe && event.reminderMinutes != null;
  }

  // When a due occurrence is, after its title: "in 15 minutes" within the hour, else "today at 6:30 PM",
  // "tomorrow at 9:00 AM" or "Tuesday, Dec 22 at ...". An all-day one is "today", "tomorrow" or the date.
  function dueWhen(o, now) {
    var d = days(now, o.start);
    var minutes = Math.ceil((o.start - now) / 6e4);
    var day = d < 1 ? 'today' : d < 2 ? 'tomorrow' : o.start.toLocaleDateString([], { weekday: 'long', month: 'short', day: 'numeric' });
    if (o.allDay) {
      return day;
    }
    return minutes <= 60 ? 'in ' + minutes + (minutes === 1 ? ' minute' : ' minutes') : day + ' at ' + clock(o.start);
  }

  // Fills the banner with what is due at now and is not in dismissed, one line each, and says how many. Touching a line
  // hands its key, which names that one occurrence, to onDismiss.
  function remind(doc, events, now, dismissed, onDismiss) {
    var ul = doc.getElementById('reminders');
    ul.innerHTML = '';
    var list = due(events, now).filter(function (o) {
      o.key = o.id + '@' + o.start.getTime();
      return dismissed.indexOf(o.key) < 0;
    });
    list.forEach(function (o) {
      var li = doc.createElement('li');
      li.textContent = (o.title || 'Untitled event') + ' \u00b7 ' + dueWhen(o, now);
      li.onclick = function (event) {
        event.stopPropagation();
        onDismiss(o.key);
      };
      ul.appendChild(li);
    });
    return list.length;
  }

  var exported = { occurrences: occurrences, range: range, show: show, due: due, remind: remind, reminds: reminds };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = exported;
  } else {
    root.QuarkAgenda = exported;
  }
})(typeof window !== 'undefined' ? window : this);
