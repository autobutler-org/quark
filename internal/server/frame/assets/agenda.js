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
  var NO_YEAR = 1604;
  var WEEKDAYS = { mon: 0, tue: 1, wed: 2, thu: 3, fri: 4, sat: 5, sun: 6 };

  function date(d) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate());
  }

  // n dates later at the same wall-clock time, across a daylight saving change too.
  function addDays(d, n) {
    return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n, d.getHours(), d.getMinutes(), d.getSeconds());
  }

  // Whole dates from a's date to b's.
  function days(a, b) {
    return Math.round((Date.UTC(b.getFullYear(), b.getMonth(), b.getDate()) - Date.UTC(a.getFullYear(), a.getMonth(), a.getDate())) / DAY);
  }

  function daysInMonth(y, m) {
    return new Date(y, m + 1, 0).getDate();
  }

  // Monday = 0 .. Sunday = 6, matching RFC 5545 WKST=MO.
  function isoWeekday(d) {
    return (d.getDay() + 6) % 7;
  }

  // An all-day time is midnight UTC standing for a calendar date; a timed one is an instant.
  function local(iso, allDay) {
    var t = new Date(iso);
    return allDay ? new Date(t.getUTCFullYear(), t.getUTCMonth(), t.getUTCDate()) : t;
  }

  // Parses repeatWeekdays into deduplicated Monday..Sunday offsets (0..6), or null when unrecognized.
  function parseWeekdays(raw, repeat) {
    if (!raw || !raw.length) {
      return [];
    }
    if (repeat !== 'weekly') {
      return null;
    }
    var seen = {};
    var out = [];
    for (var i = 0; i < raw.length; i += 1) {
      var off = WEEKDAYS[raw[i]];
      if (off == null) {
        return null;
      }
      if (!seen[off]) {
        seen[off] = true;
        out.push(off);
      }
    }
    return out.sort(function (a, b) { return a - b; });
  }

  // Day of month (1..31) for a monthly series starting at first in (y, m), or 0 when that month has none.
  function monthlyDay(first, y, m, by) {
    var dim = daysInMonth(y, m);
    if (by === 'weekday') {
      var nth = Math.floor((first.getDate() - 1) / 7) + 1;
      var firstWD = new Date(y, m, 1).getDay();
      var td = 1 + (first.getDay() - firstWD + 7) % 7 + (nth - 1) * 7;
      return td > dim ? 0 : td;
    }
    if (by === 'last_weekday') {
      var lastWD = new Date(y, m, dim).getDay();
      return dim - (lastWD - first.getDay() + 7) % 7;
    }
    return first.getDate() > dim ? 0 : first.getDate();
  }

  // Extracts the person or couple name from "[Name]'s birthday" / "[Name]'s anniversary".
  function occasionName(kind, title) {
    var trimmed = (title || '').trim();
    var noun = kind === 'birthday' ? 'birthday' : kind === 'anniversary' ? 'anniversary' : '';
    if (!noun) {
      return trimmed;
    }
    var lower = trimmed.toLowerCase();
    var suffixes = ["'s " + noun, '\u2019s ' + noun, "' " + noun, '\u2019 ' + noun];
    for (var i = 0; i < suffixes.length; i += 1) {
      var s = suffixes[i];
      if (lower.length >= s.length && lower.slice(lower.length - s.length) === s) {
        return trimmed.slice(0, trimmed.length - s.length).trim();
      }
    }
    return trimmed;
  }

  // Formats a birthday or anniversary occurrence with its age or year count when a starting year was given (#4820).
  function occurrenceTitle(e, first, start) {
    if (e.kind !== 'birthday' && e.kind !== 'anniversary') {
      return e.title;
    }
    var startYear = first.getFullYear();
    if (startYear === NO_YEAR) {
      return e.title;
    }
    var count = start.getFullYear() - startYear;
    if (count <= 0) {
      return e.title;
    }
    var name = occasionName(e.kind, e.title);
    if (!name) {
      return e.title;
    }
    if (e.kind === 'birthday') {
      return name + ' turns ' + count;
    }
    return name + ', ' + count + (count === 1 ? ' year' : ' years');
  }

  // The occurrences of events that touch [from, to), in local time, by start. The same rules as the app's
  // lib/utils/calendar_recurrence.dart: every occurrence keeps the first one's wall-clock time; daily, weekly,
  // monthly and yearly step by repeatInterval; weekly uses repeatWeekdays (Monday-based weeks) or the start's
  // weekday; monthly keeps the day of the month (skipping months without it) or a weekday position; yearly
  // maps Feb 29 to Feb 28 in non-leap years; a last date stops the series after that date; a skipped start is
  // left out; and an unknown repeat rule still shows at its first date alone.
  function occurrences(events, from, to) {
    var out = [];
    events.forEach(function (e) {
      var first = local(e.start, e.allDay);
      var last = local(e.end, e.allDay);
      var r = e.repeat || 'none';
      var interval = e.repeatInterval == null || e.repeatInterval === 0 ? 1 : e.repeatInterval;
      var validInterval = typeof interval === 'number' && interval >= 1 && interval <= 99 && Math.floor(interval) === interval;
      var weekdays = parseWeekdays(e.repeatWeekdays, r);
      var monthlyBy = e.repeatMonthlyBy === 'date' ? '' : (e.repeatMonthlyBy || '');
      var validMonthly = monthlyBy === '' || (r === 'monthly' && (monthlyBy === 'weekday' || monthlyBy === 'last_weekday'));
      var repeats = (r === 'daily' || r === 'weekly' || r === 'monthly' || r === 'yearly') &&
        validInterval && weekdays !== null && validMonthly;
      var until = repeats && e.repeatUntil ? addDays(local(e.repeatUntil, true), 1) : to;
      var stop = until < to ? until : to;
      var spanDays = days(first, last) + 1;
      var behind = days(first, from) - spanDays;
      var skipped = (e.excludedStarts || []).map(function (s) {
        return e.allDay ? local(s, true).getTime() : Math.floor(Date.parse(s) / 1000);
      });
      function emit(start) {
        var end = e.allDay ? addDays(start, days(first, last)) : new Date(start.getTime() + (last - first));
        var key = e.allDay ? start.getTime() : Math.floor(start.getTime() / 1000);
        if (skipped.indexOf(key) < 0 && end > from && start < to) {
          out.push({ title: occurrenceTitle(e, first, start), location: e.location, start: start, end: end,
            allDay: e.allDay, id: e.id, remind: e.reminderMinutes });
        }
      }
      if (!repeats) {
        emit(first);
        return;
      }
      var k, n, start, earliest;
      if (r === 'daily') {
        k = behind > 0 ? Math.floor(behind / interval) : 0;
        for (n = 0; n < MAX; n += 1, k += 1) {
          start = addDays(first, k * interval);
          if (start >= stop) {
            break;
          }
          emit(start);
        }
      } else if (r === 'weekly') {
        var firstOff = isoWeekday(first);
        var active = weekdays.length ? weekdays : [firstOff];
        var weekBehind = behind + firstOff;
        var w = weekBehind > 0 ? Math.floor(weekBehind / (interval * 7)) : 0;
        var emitted = 0;
        var done = false;
        for (; emitted < MAX && !done; w += 1) {
          for (var i = 0; i < active.length; i += 1) {
            var delta = w * interval * 7 + (active[i] - firstOff);
            if (delta < 0) {
              continue;
            }
            start = addDays(first, delta);
            if (start >= stop) {
              done = true;
              break;
            }
            emit(start);
            emitted += 1;
            if (emitted >= MAX) {
              break;
            }
          }
        }
      } else if (r === 'monthly') {
        earliest = addDays(from, -spanDays);
        var months = (earliest.getFullYear() - first.getFullYear()) * 12 + (earliest.getMonth() - first.getMonth());
        k = months > 1 ? Math.floor((months - 1) / interval) : 0;
        for (n = 0; n < MAX; n += 1, k += 1) {
          var targetMonth = new Date(first.getFullYear(), first.getMonth() + k * interval, 1);
          var td = monthlyDay(first, targetMonth.getFullYear(), targetMonth.getMonth(), monthlyBy);
          if (!td) {
            if (targetMonth >= stop) {
              break;
            }
            continue;
          }
          start = new Date(targetMonth.getFullYear(), targetMonth.getMonth(), td,
            first.getHours(), first.getMinutes(), first.getSeconds());
          if (start >= stop) {
            break;
          }
          emit(start);
        }
      } else if (r === 'yearly') {
        earliest = addDays(from, -spanDays);
        var years = earliest.getFullYear() - first.getFullYear();
        k = years > 1 ? Math.floor((years - 1) / interval) : 0;
        for (n = 0; n < MAX; n += 1, k += 1) {
          var ty = first.getFullYear() + k * interval;
          var tm = first.getMonth();
          var dim = daysInMonth(ty, tm);
          var yd = first.getDate() < dim ? first.getDate() : dim;
          start = new Date(ty, tm, yd, first.getHours(), first.getMinutes(), first.getSeconds());
          if (start >= stop) {
            break;
          }
          emit(start);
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
