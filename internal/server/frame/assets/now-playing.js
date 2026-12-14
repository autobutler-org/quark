/*
 * Quark Frame's Now playing view (#4720): the cover, title, artist and progress of what the person showing is
 * playing in Quark on their phone, in large type.
 *
 * frame.js loads this only when someone picks Now playing from the frame menu, so a screen that only shows photos
 * never downloads it. Plain ES5 like frame.js. frame.js asks the Quark, as the person showing, every few seconds; this
 * only draws. Display only: play/pause and next follow once the music player has a queue (#2983).
 */
(function (root) {
  'use strict';

  var cover = null;

  // m:ss for a time in milliseconds.
  function clockText(ms) {
    var s = Math.max(0, Math.floor(ms / 1000));
    return Math.floor(s / 60) + ':' + (s % 60 < 10 ? '0' : '') + s % 60;
  }

  // Where a track read elapsedMs ago is now, as a percentage of its length and as words.
  function progress(track, elapsedMs) {
    var length = track.durationMs || 0;
    var at = track.positionMs + (track.paused ? 0 : Math.max(0, elapsedMs));
    at = length > 0 ? Math.min(at, length) : at;
    return {
      pct: length > 0 ? Math.round(at * 1000 / length) / 10 : 0,
      label: clockText(at) + (length > 0 ? ' / ' + clockText(length) : '') + (track.paused ? ' · Paused' : '')
    };
  }

  // Fills the view. track is what the Quark answered: null when nothing plays, undefined before it has answered.
  // elapsedMs is the time since it answered, and src the address of the track's cover, or '' for none.
  function show(doc, track, elapsedMs, src) {
    function el(id) {
      return doc.getElementById(id);
    }
    el('music-idle').hidden = track !== null;
    el('music-now').hidden = !track;
    if (!track) {
      return;
    }
    var p = progress(track, elapsedMs);
    el('music-title').textContent = track.title;
    el('music-artist').textContent = [track.artist, track.album].filter(Boolean).join(' · ');
    el('music-fill').style.width = p.pct + '%';
    el('music-time').textContent = p.label;
    var img = el('music-cover');
    if (cover !== src) {
      cover = src;
      img.hidden = !src;
      img.onerror = function () { img.hidden = true; };
      if (src) {
        img.src = src;
      } else {
        img.removeAttribute('src');
      }
    }
  }

  var exported = { progress: progress, show: show };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = exported;
  } else {
    root.QuarkNowPlaying = exported;
  }
})(typeof window !== 'undefined' ? window : this);
