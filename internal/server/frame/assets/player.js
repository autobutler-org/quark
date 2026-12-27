/*
 * Quark Frame's own music player (#5675): plays the music of the person showing on this screen, over the slideshow.
 *
 * frame.js loads this only when someone taps Play music, so a screen that only shows photos never downloads it.
 * Plain ES5 like frame.js. It is not Now playing (now-playing.js), which shows and controls the person's phone: this
 * never reads or changes what the phone reports. It only calls the read-only music routes and the file download.
 *
 * frame.js calls clear() when the person showing changes or signs out, which stops the sound at once and forgets
 * every track (#3438). Every answer from Quark is checked against run or view, so a late one changes nothing.
 */
(function (root) {
  'use strict';

  var API = '/api/v1';
  var RETRY_MS = 30 * 1000;
  var PAGE = 50;
  var ICONS = {
    previous: 'M6 6h2v12H6zM20 6v12l-10-6z',
    play: 'M8 5v14l11-7z',
    pause: 'M6 5h4v14H6zM14 5h4v14h-4z',
    next: 'M16 6h2v12h-2zM4 6l10 6-10 6z'
  };

  var app = null; // what frame.js lends: api, current, read, write, say, signedOut, shuffled, thumbnailUrl
  var ui = null;
  var audio = null;
  var queue = [];
  var at = 0;
  var playing = false; // what the person asked for, so the button answers a tap at once
  var heard = false; // whether any track of the queue has played
  var told = false; // whether the status line says Quark can't be reached
  var scale = 1;
  var resume = 0;
  var retry = null;
  var run = 0; // counts opened tracks
  var sourced = 0; // the run whose file the audio element holds
  var view = 0; // counts lists asked for

  // How much to turn a track down so it is as loud as the rest: its ReplayGain, never above full volume.
  function gainScale(gain) {
    var db = gain ? gain.trackGainDb : null;
    return typeof db === 'number' && db < 0 ? Math.pow(10, db / 20) : 1;
  }

  // A volume one step up (1) or down (-1) in tenths, from silent to full.
  function stepped(volume, step) {
    return Math.min(10, Math.max(0, Math.round(volume * 10) + step)) / 10;
  }

  function query(track) {
    return encodeURIComponent(track.relPath) + (track.serial ? '&serial=' + encodeURIComponent(track.serial) : '');
  }

  // An <audio> or <img> cannot send a header, so the sign-in rides in the address, as it does for photos.
  function signed(url) {
    var token = (app.current() || {}).token;
    return token ? url + '&token=' + encodeURIComponent(token) : url;
  }

  function volume() {
    var saved = app.read().volume;
    return typeof saved === 'number' ? saved : 0.7;
  }

  function setVolume() {
    audio.volume = volume() * scale;
    ui.level.textContent = Math.round(volume() * 100) + '%';
  }

  // ---- Playback ----

  function open(index, position) {
    root.clearTimeout(retry);
    retry = null;
    run += 1;
    var mine = run;
    at = index;
    resume = position || 0;
    audio.pause();
    draw();
    // The track's loudness comes first, so it never starts too loud. The answer also tells a Quark that is away, or a
    // sign-in that ended, from a file this browser cannot play: the audio element reports them all alike.
    app.api('GET', '/music/gain?relPath=' + query(queue[at])).then(function (result) {
      if (mine !== run) {
        return;
      }
      if (result.status === 401) {
        app.signedOut('Please sign in again.');
      } else if (result.status > 500) {
        waitForQuark();
      } else if (result.status !== 200) {
        skip();
      } else {
        if (told) {
          told = false;
          app.say('');
        }
        scale = gainScale(result.data && result.data.gain);
        setVolume();
        sourced = run;
        audio.src = signed(API + '/files/download?filePath=' + query(queue[at]));
        if (playing) {
          start();
        }
      }
    }, function () {
      if (mine === run) {
        waitForQuark();
      }
    });
  }

  function start() {
    var mine = run;
    var started = audio.play();
    if (started && started.then) {
      started.then(null, function (error) {
        // The browser wants a tap first. Anything else is reported by the error event, or is a newer track.
        if (mine === run && error && error.name === 'NotAllowedError') {
          playing = false;
          draw();
        }
      });
    }
  }

  function waitForQuark() {
    sourced = 0;
    told = true;
    app.say("Can't reach Quark. Trying again soon.", true);
    retry = root.setTimeout(function () { open(at, resume); }, RETRY_MS);
  }

  // Moves past a track that ended or cannot play. The queue plays once, so one with nothing to play stops too.
  function skip() {
    if (at + 1 < queue.length) {
      open(at + 1);
      return;
    }
    var silent = !heard;
    stop();
    if (silent) {
      app.say('None of these tracks can play on this screen.', true);
    }
  }

  function toggle() {
    playing = !playing;
    if (sourced === run) {
      if (playing) {
        start();
      } else {
        audio.pause();
      }
    } else if (playing && retry) {
      open(at, resume);
    }
    draw();
  }

  function next() {
    playing = true;
    open((at + 1) % queue.length);
  }

  // Starts the track over, or goes to the one before when it has only just begun.
  function previous() {
    playing = true;
    open(sourced === run && audio.currentTime > 3 ? at : Math.max(0, at - 1));
  }

  function louder(step) {
    app.write({ volume: stepped(volume(), step) });
    setVolume();
  }

  // Ends the music and forgets the queue.
  function stop() {
    root.clearTimeout(retry);
    retry = null;
    run += 1;
    queue = [];
    at = 0;
    playing = false;
    heard = false;
    if (audio) {
      audio.pause();
      audio.removeAttribute('src');
      audio.load();
      draw();
    }
  }

  // Stops, and forgets everything read as the person showing.
  function clear() {
    stop();
    view += 1;
    if (ui) {
      ui.panel.hidden = true;
      ui.list.innerHTML = '';
      ui.note.textContent = '';
    }
  }

  function makeAudio() {
    audio = document.createElement('audio');
    audio.preload = 'auto';
    // The browser or the device can pause by itself, when the speaker goes away for one.
    audio.onplay = audio.onpause = function () {
      if (sourced === run && !audio.ended) {
        playing = !audio.paused;
        draw();
      }
    };
    audio.onplaying = function () { heard = true; };
    audio.onloadedmetadata = function () {
      if (resume) {
        audio.currentTime = resume;
        resume = 0;
      }
    };
    audio.onended = function () {
      if (sourced === run) {
        skip();
      }
    };
    audio.onerror = function () {
      if (sourced !== run) {
        return;
      }
      if (audio.error && audio.error.code === 2) { // the network went away mid-song
        resume = audio.currentTime || resume;
        waitForQuark();
      } else {
        skip();
      }
    };
  }

  // ---- What shows ----

  function make(tag, id, parent, text) {
    var node = document.createElement(tag);
    if (id) {
      node.id = id;
    }
    if (text) {
      node.textContent = text;
    }
    parent.appendChild(node);
    return node;
  }

  // A tap on the player never reaches the picture, which would open the frame's menu.
  function button(id, parent, text, action) {
    var node = make('button', id, parent, text);
    node.type = 'button';
    node.onclick = function (event) {
      event.stopPropagation();
      action();
    };
    return node;
  }

  function icon(node, name, label) {
    node.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="' + ICONS[name] + '"/></svg>';
    node.setAttribute('aria-label', label);
  }

  // Previous, play/pause and next; returns the middle one, whose picture changes.
  function keys(parent) {
    icon(button('', parent, '', previous), 'previous', 'Previous');
    var middle = button('', parent, '', toggle);
    icon(button('', parent, '', next), 'next', 'Next');
    return middle;
  }

  function trackText(parent) {
    var box = make('span', '', parent);
    box.className = 'track';
    return { title: make('b', '', box), artist: make('span', '', box) };
  }

  function build() {
    var show = document.getElementById('show');
    var link = document.createElement('link');
    link.rel = 'stylesheet';
    link.href = '/frame/player.css';
    document.head.appendChild(link);

    ui = { strip: document.createElement('div'), panel: document.createElement('div') };
    ui.strip.id = 'player-strip';
    ui.strip.onclick = ui.panel.onclick = function (event) { event.stopPropagation(); };
    var opener = button('player-open', ui.strip, '', function () { ui.panel.hidden = false; browse(ui.tab); });
    ui.smallCover = make('img', '', opener);
    ui.small = trackText(opener);
    ui.smallKey = keys(ui.strip);
    // Under the menu, which opens over it.
    show.insertBefore(ui.strip, document.getElementById('menu'));

    ui.panel.id = 'player';
    ui.panel.hidden = true;
    ui.now = make('div', 'player-now', ui.panel);
    ui.cover = make('img', '', ui.now);
    ui.large = trackText(ui.now);
    var row = make('div', '', ui.now);
    row.className = 'keys';
    ui.key = keys(row);
    button('', row, '\u2212', function () { louder(-1); }).setAttribute('aria-label', 'Volume down');
    ui.level = make('span', 'player-level', row);
    button('', row, '+', function () { louder(1); }).setAttribute('aria-label', 'Volume up');
    button('player-stop', row, 'Stop music', clear);
    ui.hint = make('p', 'player-hint', ui.panel, "To hear music on a Bluetooth speaker, pair it in this screen's own settings.");

    var tabs = make('div', 'player-tabs', ui.panel);
    ui.tabs = {
      albums: button('player-albums', tabs, 'Albums', function () { browse('albums'); }),
      artists: button('player-artists', tabs, 'Artists', function () { browse('artists'); }),
      playlists: button('player-playlists', tabs, 'Playlists', function () { browse('playlists'); })
    };
    ui.shuffle = button('player-shuffle', tabs, '', function () {
      app.write({ shuffle: !app.read().shuffle });
      drawShuffle();
    });
    button('player-close', tabs, 'Close', function () { ui.panel.hidden = true; });
    ui.list = make('ul', 'player-list', ui.panel);
    ui.list.className = 'choices';
    ui.note = make('p', 'player-note', ui.panel);
    ui.note.setAttribute('role', 'status');
    show.appendChild(ui.panel);
  }

  function drawShuffle() {
    var on = !!app.read().shuffle;
    ui.shuffle.textContent = on ? 'Shuffle: on' : 'Shuffle: off';
    ui.shuffle.setAttribute('aria-pressed', on ? 'true' : 'false');
  }

  function picture(img, src) {
    if (img.shown !== src) {
      img.shown = src;
      img.alt = '';
      img.hidden = !src;
      img.onerror = function () { img.hidden = true; };
      if (src) {
        img.src = src;
      } else {
        img.removeAttribute('src');
      }
    }
  }

  function draw() {
    var track = queue[at];
    // player.css moves the clock, reminders and status line up out of the strip's way.
    document.body.className = track ? 'playing' : '';
    ui.strip.hidden = ui.now.hidden = !track;
    ui.hint.hidden = !!track;
    var cover = track && track.hasCover ?
      signed(app.thumbnailUrl({ relPath: track.relPath, deviceSerial: track.serial }, 'lg')) : '';
    picture(ui.cover, cover);
    picture(ui.smallCover, cover);
    ui.small.title.textContent = ui.large.title.textContent = track ? track.title : '';
    ui.small.artist.textContent = ui.large.artist.textContent = track ? track.artist || '' : '';
    [ui.key, ui.smallKey].forEach(function (key) {
      icon(key, playing ? 'pause' : 'play', playing ? 'Pause' : 'Play');
    });
  }

  // ---- Browsing ----

  function count(n) {
    return n === 1 ? '1 track' : n + ' tracks';
  }

  function row(label, detail, action) {
    var node = button('', make('li', '', ui.list), label, action);
    if (detail) {
      make('div', '', node, detail).className = 'count';
    }
  }

  // What Quark answers at path, for the list numbered mine. Fails unless that is a plain 200.
  function ask(path, mine) {
    return app.api('GET', path).then(function (result) {
      if (mine === view && result.status === 401) {
        app.signedOut('Please sign in again.');
      }
      if (mine !== view || result.status !== 200 || !result.data) {
        throw new Error('not loaded');
      }
      return result.data;
    });
  }

  // Runs ask's promise for the newest list, saying so while it loads and when it cannot.
  function loading(work) {
    view += 1;
    var mine = view;
    ui.note.textContent = 'Loading...';
    work(mine).then(null, function () {
      if (mine === view) {
        ui.note.textContent = "Can't load your music. Try again soon.";
      }
    });
  }

  // Lists the items under key at path, a page at a time, each drawn by draw1. path ends in ? or &.
  function list(path, key, draw1, offset) {
    loading(function (mine) {
      return ask(path + 'offset=' + offset + '&limit=' + PAGE, mine).then(function (data) {
        var items = data[key] || [];
        items.forEach(draw1);
        var end = offset + items.length;
        ui.note.textContent = end ? '' : 'Nothing here yet. Add music in Quark and it shows here.';
        if (items.length && end < (data.total || 0)) {
          row('Show more', '', function () {
            ui.list.removeChild(ui.list.lastChild);
            list(path, key, draw1, end);
          });
        }
      });
    });
  }

  function albumRow(album) {
    row(album.title || 'Unknown album', (album.albumArtist || 'Unknown artist') + ' \u00b7 ' + count(album.trackCount), function () {
      choose('/music/tracks?albumKey=' + encodeURIComponent(album.albumKey) + '&');
    });
  }

  // An artist opens their albums, after a row that plays everything.
  function artistRow(artist) {
    var name = artist.name || 'Unknown artist';
    var by = 'artist=' + encodeURIComponent(artist.name) + '&';
    row(name, count(artist.trackCount), function () {
      ui.list.innerHTML = '';
      row('Play everything by ' + name, count(artist.trackCount), function () { choose('/music/tracks?' + by); });
      list('/music/albums?' + by, 'albums', albumRow, 0);
    });
  }

  function playlistRow(playlist) {
    row(playlist.name, count(playlist.trackCount), function () {
      choose('/music/playlists/' + encodeURIComponent(playlist.name) + '?');
    });
  }

  function browse(tab) {
    ui.tab = tab;
    ui.list.innerHTML = '';
    for (var name in ui.tabs) {
      if (Object.prototype.hasOwnProperty.call(ui.tabs, name)) {
        ui.tabs[name].className = name === tab ? 'chosen' : '';
        ui.tabs[name].setAttribute('aria-pressed', name === tab ? 'true' : 'false');
      }
    }
    list('/music/' + tab + '?', tab, { albums: albumRow, artists: artistRow, playlists: playlistRow }[tab], 0);
  }

  // Every track at path, after the ones already got. A playlist comes whole and has no total.
  function gather(path, got, mine) {
    return ask(path + 'offset=' + got.length + '&limit=200', mine).then(function (data) {
      var tracks = data.tracks || [];
      got = got.concat(tracks);
      return tracks.length && got.length < (data.total || 0) ? gather(path, got, mine) : got;
    });
  }

  // Plays what is at path and goes back to the photos.
  function choose(path) {
    loading(function (mine) {
      return gather(path, [], mine).then(function (tracks) {
        tracks = tracks.filter(function (t) { return !t.missing; });
        if (mine !== view) {
          return;
        }
        if (!tracks.length) {
          ui.note.textContent = 'There is nothing to play here.';
          return;
        }
        ui.note.textContent = '';
        ui.panel.hidden = true;
        queue = app.read().shuffle ? app.shuffled(tracks) : tracks;
        heard = false;
        playing = true;
        open(0);
      });
    });
  }

  // Opens the player over the slideshow, for the person showing.
  function show(lent) {
    app = lent;
    if (!ui) {
      build();
      makeAudio();
      ui.tab = 'albums';
    }
    setVolume();
    draw();
    drawShuffle();
    ui.panel.hidden = false;
    browse(ui.tab);
  }

  var exported = { gainScale: gainScale, stepped: stepped, show: show, clear: clear };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = exported;
  } else {
    root.QuarkPlayer = exported;
  }
})(typeof window !== 'undefined' ? window : this);
