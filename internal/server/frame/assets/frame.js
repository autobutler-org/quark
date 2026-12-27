/*
 * Quark Frame (#3021): a light slideshow for a dedicated screen.
 *
 * Plain ES5 plus Promise and fetch, no framework, so it runs in a browser that is a few years old on a slow
 * chip. It signs in as the person using the screen, lists that account's albums, and loops one of them. It only
 * calls the existing /api/v1 routes. Several albums can play together (#4721), each photo once.
 *
 * Signing in starts with a QR code (#3435): a signed-in phone scans it and approves, and the screen gets a
 * view-only session of the phone's account that can show photos and its own events and nothing else. A username
 * and password, with the same key derivation as the app, is the other way in.
 *
 * If an admin allows it, several people share the screen (#3438): each signs in by phone, and it asks who's looking.
 *
 * Albums, Calendar, Now playing and Sign out take the screen off its slideshow, so a phone has to agree first (#4722): the screen shows a
 * code that only the phone of the account on it, or an admin's, can approve. Leaving full screen always works.
 *
 * A clock can sit over the photos. At night the photos go dark and a dim clock is all that shows, until a tap wakes
 * the screen for a few minutes.
 * Calendar shows the clock and the person's events instead (#4719), from agenda.js, loaded only then.
 * Now playing shows what the person showing is playing in Quark on their phone instead (#4720), from now-playing.js,
 * with play/pause and next that their phone acts on (#4730).
 * Play music (#5675) plays the person's music on this screen, from player.js, while the photos go on.
 * In every mode, a due reminder of the person showing runs across the bottom until the event starts (#4855).
 *
 * Address options: /frame?album=<id>[,<id>...]&interval=<seconds>&order=shuffle|newest|oldest&night=<from>-<to>|off
 *
 * cspell:ignore onrelease
 */
(function (root) {
  'use strict';

  var API = '/api/v1';
  var STORE = 'quarkFrame';
  var DEFAULT_INTERVAL = 15;
  var REFRESH_MS = 10 * 60 * 1000;
  var RETRY_MS = 30 * 1000;
  var MENU_MS = 10 * 1000;
  var FADE_MS = 1500;
  var PHONE_POLL_MS = 3000;
  var WAKE_MS = 5 * 60 * 1000;
  var AGENDA_MS = 5 * 60 * 1000;
  var NIGHT = { from: 22, to: 7 };
  var MUSIC_POLL_MS = 5000;
  var REMIND_MS = 15 * 60 * 1000;

  // Shown as a screen-sized preview, or as they are when the Quark has none. RAW and JPEG XL are asked for as a JPEG.
  // A HEIC is never asked for as it is: few browsers show one, and where the Quark cannot make its preview (#4202) the
  // frame shows its stored thumbnail. A GIF is always shown as it is, because a preview is a still. Anything else
  // (video, documents) is skipped.
  var SHOWN = /\.(jpe?g|png|gif|webp|bmp|avif)$/i;
  var CONVERTED = /\.(dng|cr2|cr3|nef|arw|orf|rw2|raf|jxl)$/i;
  var HEIC = /\.hei[cf]$/i;
  var MOVING = /\.gif$/i;

  var state = {
    albums: null,
    choosing: false,
    items: [],
    index: 0,
    front: null,
    pending: null,
    waiting: false,
    failures: 0,
    timer: null,
    refresh: null,
    menu: null,
    phone: null,
    pollToken: null,
    typing: false,
    shared: false,
    clock: null,
    dark: false,
    awakeUntil: 0,
    lock: null,
    agenda: false,
    music: false,
    musicTimer: null,
    track: null,
    polled: 0,
    unlock: null,
    unlocked: false,
    reminders: null,
    remindWho: null,
    dismissed: []
  };

  // ---- Key derivation. Must stay byte-identical to lib/services/chat_crypto.dart and the server. ----

  // authKey = HKDF-SHA256(Argon2id13(password, salt, 3 passes, 64 MiB), no salt, info "auth"), standard base64.
  // HKDF with an empty salt keys the extract step with 32 zero bytes; one expand block gives the 32 output bytes.
  function deriveAuthKey(sodium, password, saltBase64) {
    var salt = sodium.from_base64(saltBase64, sodium.base64_variants.ORIGINAL);
    var master = sodium.crypto_pwhash(32, password, salt, 3, 64 * 1024 * 1024, sodium.crypto_pwhash_ALG_ARGON2ID13);
    var prk = sodium.crypto_auth_hmacsha256(master, new Uint8Array(32));
    var info = new Uint8Array([97, 117, 116, 104, 1]); // "auth" then the block counter 1
    return sodium.to_base64(sodium.crypto_auth_hmacsha256(info, prk), sodium.base64_variants.ORIGINAL);
  }

  // ---- Photos ----

  function playable(item) {
    return !!item && typeof item.relPath === 'string' && (SHOWN.test(item.relPath) || CONVERTED.test(item.relPath) || HEIC.test(item.relPath));
  }

  function thumbnailUrl(item, size) {
    var path = item.relPath.replace(/^\/+/, '').split('/').map(encodeURIComponent).join('/');
    var serial = item.deviceSerial ? '&serial=' + encodeURIComponent(item.deviceSerial) : '';
    return API + '/thumbnails/' + path + '?size=' + size + serial;
  }

  // The addresses to try for a photo, best first. A photo is asked for as its preview (#3440): the whole photo,
  // long edge at most 2048, a few hundred KB where the original runs to megabytes a small chip is slow to decode.
  // The file itself comes second, for a photo the Quark cannot make a preview of.
  // token: an <img> can only send a sign-in in its address.
  function photoUrls(item, token) {
    var serial = item.deviceSerial ? '&serial=' + encodeURIComponent(item.deviceSerial) : '';
    var file = API + '/files/download?filePath=' + encodeURIComponent(item.relPath) + serial;
    if (CONVERTED.test(item.relPath)) {
      file += '&format=jpeg';
    }
    var urls = HEIC.test(item.relPath) ? [thumbnailUrl(item, 'preview'), thumbnailUrl(item, 'lg')] :
      MOVING.test(item.relPath) ? [file] : [thumbnailUrl(item, 'preview'), file];
    return token ? urls.map(function (url) { return url + '&token=' + encodeURIComponent(token); }) : urls;
  }

  // One list of several albums' photos, each photo once. Each list comes sorted by date, and so does the result.
  function together(lists, oldest) {
    var seen = {};
    var out = [];
    lists.forEach(function (list) {
      list.forEach(function (item) {
        var key = (item.deviceSerial || '') + '/' + item.relPath;
        if (playable(item) && !seen[key]) {
          seen[key] = true;
          out.push(item);
        }
      });
    });
    if (lists.length > 1) {
      out.sort(function (a, b) {
        var x = a.takenAt || '';
        var y = b.takenAt || '';
        return x === y ? 0 : (x < y) === oldest ? -1 : 1;
      });
    }
    return out;
  }

  function shuffled(list) {
    var out = list.slice();
    for (var i = out.length - 1; i > 0; i -= 1) {
      var j = Math.floor(Math.random() * (i + 1));
      var swap = out[i];
      out[i] = out[j];
      out[j] = swap;
    }
    return out;
  }

  // ---- Page helpers ----

  function el(id) {
    return document.getElementById(id);
  }

  function option(name) {
    var pairs = (root.location.search || '').replace(/^\?/, '').split('&');
    for (var i = 0; i < pairs.length; i += 1) {
      var pair = pairs[i].split('=');
      if (decodeURIComponent(pair[0]) === name) {
        return decodeURIComponent(pair.slice(1).join('=') || '');
      }
    }
    return '';
  }

  function read() {
    try {
      return JSON.parse(root.localStorage.getItem(STORE)) || {};
    } catch (e) {
      return {};
    }
  }

  function write(patch) {
    var saved = read();
    for (var key in patch) {
      if (Object.prototype.hasOwnProperty.call(patch, key)) {
        saved[key] = patch[key];
      }
    }
    try {
      root.localStorage.setItem(STORE, JSON.stringify(saved));
    } catch (e) {
      /* a private window or full storage: the page still works, it just forgets */
    }
  }

  function showOnly(id) {
    var ids = ['signin', 'picker', 'chooser', 'show', 'help'];
    for (var i = 0; i < ids.length; i += 1) {
      el(ids[i]).hidden = ids[i] !== id;
    }
    return id === 'show' ? loadReminders() : minute();
  }

  function say(text, isError) {
    var status = el('status');
    status.textContent = text || '';
    status.className = isError ? 'error' : '';
  }

  function stop() {
    stopPhone();
    root.clearTimeout(state.timer);
    root.clearTimeout(state.refresh);
    root.clearTimeout(state.menu);
    state.pending = null;
    state.waiting = false;
    state.agenda = false;
    state.music = false;
    root.clearTimeout(state.musicTimer);
    state.unlock = null;
  }

  // As person (default: the one showing), without cookies; a typed sign-in uses its cookie.
  function api(method, path, body, person) {
    person = person || current();
    var init = { method: method, credentials: person ? 'omit' : 'same-origin', headers: {} };
    if (person) {
      init.headers.Authorization = 'Bearer ' + person.token;
    }
    if (body !== undefined) {
      init.headers['Content-Type'] = 'application/json';
      init.body = JSON.stringify(body);
    }
    return root.fetch(API + path, init).then(function (response) {
      return response.text().then(function (text) {
        var data = null;
        try {
          data = text ? JSON.parse(text) : null;
        } catch (e) {
          data = null;
        }
        return { status: response.status, data: data, retryAfter: response.headers.get('Retry-After') };
      });
    });
  }

  function reason(result) {
    return result && result.data && result.data.error ? result.data.error : '';
  }

  // ---- People (#3438) ----

  // Everyone signed in from a phone, {id, name, token}; one unless an admin lets screens be shared.
  function people() {
    return read().people || [];
  }

  function current() {
    var who = read().who;
    return people().filter(function (p) { return p.id === who; })[0] || null;
  }

  function others(list, id) {
    return list.filter(function (p) { return p.id !== id; });
  }

  // person replaces their earlier sign-in, and everyone else's unless the screen is shared.
  function joined(list, person, shared) {
    return (shared ? others(list, person.id) : []).concat([person]);
  }

  // Each person keeps their own album and mode.
  function mine(name) {
    return name + (read().who || '');
  }

  function remember(name, value) {
    var patch = {};
    patch[mine(name)] = value;
    write(patch);
  }

  // The album ids asked for: album=1,2 in the address, else the saved list, else an older save's one {id, name}.
  function wantedIds(text, saved) {
    var ids = text ? text.split(',').map(function (n) { return parseInt(n, 10); }) : saved && saved.id ? [saved.id] : saved || [];
    return ids.filter(function (id) { return id > 0; });
  }

  function names(albums) {
    return albums.map(function (a) { return a.name; }).join(', ');
  }

  // Forgets the person showing and goes on with whoever is left.
  function signedOut(message) {
    hush();
    write({ people: others(people(), read().who), who: null });
    return people().length ? begin() : showSignin(message);
  }

  function showPeople() {
    stop();
    hush();
    var list = el('people');
    list.innerHTML = '';
    people().forEach(function (p) {
      list.appendChild(choice(p.name, '', function () {
        write({ who: p.id });
        begin();
      }));
    });
    showOnly('picker');
    say('');
  }

  // ---- Sign-in ----

  // The script at src, once, resolving to the global it defines.
  function loadScript(src, name) {
    if (!state[name]) {
      state[name] = new Promise(function (resolve, reject) {
        if (root[name]) {
          resolve(root[name]);
          return;
        }
        var script = document.createElement('script');
        script.src = src;
        script.onload = function () { resolve(root[name]); };
        script.onerror = function () {
          state[name] = null;
          reject(new Error(name));
        };
        document.head.appendChild(script);
      });
    }
    return state[name];
  }

  function loadSodium() {
    return loadScript('/sodium.js', 'sodium').then(function (sodium) {
      return sodium.ready.then(function () { return sodium; });
    });
  }

  function showSignin(message) {
    stop();
    showOnly('signin');
    el('signin-button').disabled = false;
    el('password').value = '';
    el('username').value = el('username').value || read().username || '';
    say(message || '', !!message);
    phoneText('Sign in this screen', 'Point your phone\u2019s camera at this square and open the link it shows. Your phone needs to be signed in to Quark.');
    // Joining is by phone, so no typed sign-in's cookie mixes in.
    var adding = people().length > 0;
    el('use-password').hidden = adding;
    el('signin-back').hidden = !adding;
    if ((state.typing && !adding) || !root.QuarkQr) {
      showPasswordForm();
    } else {
      showPhone();
    }
  }

  function showPasswordForm() {
    state.typing = true;
    stopPhone();
    el('phone').hidden = true;
    el('signin-form').hidden = false;
    (el('username').value ? el('password') : el('username')).focus();
  }

  // ---- Sign-in with a phone (#3435) ----

  function phoneText(title, lead) {
    el('signin-title').textContent = title;
    el('phone-lead').textContent = lead;
  }

  // Runs action at once if a phone has agreed since the slideshow last played, or asks one first (#4722).
  function guard(action) {
    if (state.unlocked) {
      return action();
    }
    stop();
    state.unlock = action;
    showOnly('signin');
    phoneText('Ask a phone first', 'To change the album or sign out, scan this square with the phone of the person whose photos these are, or an admin\u2019s phone.');
    el('use-password').hidden = true;
    el('signin-back').hidden = false;
    el('signin-form').hidden = true;
    el('phone').hidden = false;
    say('');
    startPhone();
  }

  function showPhone() {
    state.typing = false;
    el('signin-form').hidden = true;
    el('phone').hidden = false;
    startPhone();
  }

  function stopPhone() {
    root.clearTimeout(state.phone);
    state.pollToken = null;
  }

  // Asks Quark for a code and shows it. The poll token that collects the session stays here; the QR code only
  // carries the code, so a photo of the screen cannot sign anything else in.
  function startPhone(message) {
    stopPhone();
    var unlock = !!state.unlock;
    return api('POST', '/auth/display-sign-in', unlock ? { unlock: true } : undefined).then(function (result) {
      if (result.status !== 201 || !result.data || el('phone').hidden) {
        throw new Error('not started');
      }
      state.pollToken = result.data.pollToken;
      var address = root.location.protocol + '//' + root.location.host + '/display-sign-in?displayCode=' +
        encodeURIComponent(result.data.code) + (unlock ? '&unlock=1' : '');
      el('qr').innerHTML = root.QuarkQr.svg(address);
      say(message || '', !!message);
      state.phone = root.setTimeout(checkPhone, PHONE_POLL_MS);
    }).catch(function () {
      if (el('phone').hidden) {
        return;
      }
      el('qr').innerHTML = '';
      say("Can't reach Quark. Trying again soon.", true);
      state.phone = root.setTimeout(startPhone, RETRY_MS);
    });
  }

  // Asks whether a phone has approved yet. A sign-in code that ran out is quietly replaced with a new one; an unlock
  // nobody approved goes back to the photos.
  function checkPhone() {
    var pollToken = state.pollToken;
    if (!pollToken) {
      return;
    }
    var keep = people().map(function (p) { return p.token; });
    api('POST', '/auth/display-sign-in/claim', { pollToken: pollToken, keep: keep }).then(function (result) {
      if (state.pollToken !== pollToken) {
        return;
      }
      var then = state.unlock;
      if (result.status === 200) {
        stopPhone();
        state.unlocked = true;
        if (then) {
          state.unlock = null;
          return then();
        }
        var d = result.data;
        var person = { id: d.userId, name: d.name, token: d.token };
        write({ people: joined(people(), person, d.shared), who: person.id });
        begin();
      } else if (result.status === 403) {
        startPhone("That phone can't unlock this screen. Use the phone that signed it in, or an admin's.");
      } else if (result.status === 404) {
        if (then) {
          state.unlock = null;
          return begin();
        }
        startPhone();
      } else {
        state.phone = root.setTimeout(checkPhone, PHONE_POLL_MS);
      }
    }, function () {
      if (state.pollToken === pollToken) {
        state.phone = root.setTimeout(checkPhone, PHONE_POLL_MS);
      }
    });
  }

  function signIn(username, password) {
    var button = el('signin-button');
    button.disabled = true;
    say('Getting ready...');
    return api('GET', '/auth/salt?username=' + encodeURIComponent(username))
      .then(function (salt) {
        if (salt.status !== 200 || !salt.data) {
          throw new Error(salt.status === 429 ? 'Too many tries. Wait a minute and try again.' : "Can't reach Quark.");
        }
        if (salt.data.legacy) {
          throw new Error('This account has to sign in once from the Quark app first.');
        }
        return loadSodium().then(function (sodium) {
          say('Signing in. This takes about ten seconds on a small screen...');
          return new Promise(function (resolve) {
            // Let the message paint before the CPU is busy.
            root.setTimeout(function () { resolve(deriveAuthKey(sodium, password, salt.data.salt)); }, 80);
          });
        });
      })
      .then(function (authKey) {
        return api('POST', '/auth/login', { username: username, authKey: authKey });
      })
      .then(function (login) {
        if (login.status === 200) {
          write({ username: username });
          state.unlocked = true;
          return begin();
        }
        if (login.status === 401) {
          throw new Error("That username or password isn't right.");
        }
        if (login.status === 429) {
          throw new Error('Too many tries. Try again in ' + (login.retryAfter || 'a few') + ' seconds.');
        }
        throw new Error(reason(login) || "Couldn't sign in.");
      })
      .catch(function (error) {
        button.disabled = false;
        el('password').value = '';
        say(error && error.message ? error.message : "Couldn't sign in.", true);
      });
  }

  // Signs out the person showing. Anyone else on a shared screen stays.
  function signOut() {
    stop();
    hush();
    function done() {
      remember('album', null);
      remember('mode', null);
      signedOut('');
    }
    return api('POST', '/auth/logout').then(done, done);
  }

  // ---- Albums ----

  function isFull() {
    var d = document;
    return !!(d.fullscreenElement || d.webkitFullscreenElement || d.mozFullScreenElement);
  }

  // Enters full screen, or leaves it.
  function fullscreen(leave) {
    var d = document;
    var page = leave ? d : d.documentElement;
    var go = leave ? d.exitFullscreen || d.webkitExitFullscreen || d.mozCancelFullScreen :
      page.requestFullscreen || page.webkitRequestFullscreen || page.mozRequestFullScreen;
    if (go) {
      try {
        go.call(page);
      } catch (e) {
        /* the browser refused; the page works without it */
      }
    }
  }

  // An album, or a person.
  function choice(label, detail, onclick) {
    var item = document.createElement('li');
    var button = document.createElement('button');
    button.type = 'button';
    button.appendChild(document.createTextNode(label));
    if (detail) {
      var count = document.createElement('div');
      count.className = 'count';
      count.textContent = detail;
      button.appendChild(count);
    }
    button.onclick = onclick;
    item.appendChild(button);
    return item;
  }

  // A tap ticks an album, or clears its tick; Play shows the ticked ones, starting from the last choice.
  function showChooser(albums, ids) {
    stop();
    var list = el('albums');
    var go = el('chooser-play');
    list.innerHTML = '';
    function chosen() {
      return albums.filter(function (a) { return ids.indexOf(a.id) >= 0; });
    }
    albums.forEach(function (album) {
      var item = choice(album.name, album.itemCount === 1 ? '1 photo' : album.itemCount + ' photos', function () {
        var at = ids.indexOf(album.id);
        ids = at >= 0 ? ids.slice(0, at).concat(ids.slice(at + 1)) : ids.concat([album.id]);
        mark(this, at < 0);
        go.disabled = !chosen().length;
      });
      mark(item.children[0], ids.indexOf(album.id) >= 0);
      list.appendChild(item);
    });
    ids = chosen().map(function (a) { return a.id; });
    go.disabled = !ids.length;
    go.hidden = !albums.length;
    go.onclick = function () {
      fullscreen();
      remember('album', ids);
      play(chosen());
    };
    el('chooser-people').hidden = !(state.shared && current());
    showOnly('chooser');
    say(albums.length ? '' : 'There are no albums yet. Make one in Quark, then come back.');
  }

  function mark(button, on) {
    button.className = on ? 'chosen' : '';
    button.setAttribute('aria-pressed', on ? 'true' : 'false');
  }

  // Sharing turned off keeps the person showing (or the last to join) and signs out the rest.
  function settle(settings) {
    var list = people();
    var me = current() || (list.length === 1 ? list[0] : null);
    var known = settings.status === 200;
    state.shared = known && !!(settings.data || {}).sharedScreens;
    if (known && !state.shared && list.length > 1) {
      me = me || list[list.length - 1];
      others(list, me.id).forEach(function (p) {
        api('POST', '/auth/logout', undefined, p);
      });
      list = [me];
    }
    write({ people: list, who: me ? me.id : null });
    return me || !list.length;
  }

  function begin() {
    say('Loading...');
    var asked = people().length ? api('GET', '/settings/public') : Promise.resolve({});
    return asked.then(function (settings) {
      if (!settle(settings)) {
        return showPeople();
      }
      var mode = read()[mine('mode')];
      return mode === 'calendar' ? showCalendar() : mode === 'music' ? showMusic() : api('GET', '/albums');
    }).then(function (albums) {
      if (!albums) {
        return null;
      }
      if (albums.status === 401) {
        return signedOut('');
      }
      if (albums.status !== 200 || !albums.data) {
        say("Can't reach Quark. Trying again soon.", true);
        state.timer = root.setTimeout(begin, RETRY_MS);
        return null;
      }
      // Only albums the person showing can see are listed, so only those play.
      var ids = wantedIds(option('album'), read()[mine('album')]);
      var match = albums.data.filter(function (album) { return ids.indexOf(album.id) >= 0; });
      var choosing = state.choosing;
      state.choosing = false;
      return match.length && !choosing ? play(match) : showChooser(albums.data, ids);
    }, function () {
      say("Can't reach Quark. Trying again soon.", true);
      state.timer = root.setTimeout(begin, RETRY_MS);
    });
  }

  // ---- Slideshow ----

  function interval() {
    var seconds = parseInt(option('interval'), 10);
    return (seconds > 0 ? seconds : DEFAULT_INTERVAL) * 1000;
  }

  function load(albums) {
    var order = option('order') || 'shuffle';
    var query = order === 'oldest' ? '?sort=taken&order=asc' : '?sort=taken&order=desc';
    return Promise.all(albums.map(function (album) {
      return api('GET', '/albums/' + album.id + '/items' + query);
    })).then(function (results) {
      if (results.some(function (r) { return r.status === 401; })) {
        signedOut('Please sign in again.');
        return false;
      }
      var lists = results.map(function (result, i) {
        if (result.status !== 200 || !result.data) {
          throw new Error(reason(result) || "Couldn't load " + albums[i].name + '.');
        }
        return result.data;
      });
      var photos = together(lists, order === 'oldest');
      state.items = order === 'shuffle' ? shuffled(photos) : photos;
      return true;
    });
  }

  function play(albums) {
    stop();
    state.albums = albums;
    state.unlocked = false;
    state.index = 0;
    state.failures = 0;
    state.front = null;
    el('layer-a').className = '';
    el('layer-b').className = '';
    showOnly('show');
    say('');
    return load(albums).then(function (ok) {
      if (!ok) {
        return;
      }
      if (!state.items.length) {
        say(names(albums) + (albums.length > 1 ? ' have' : ' has') + ' no photos to show yet.');
        state.timer = root.setTimeout(function () { play(albums); }, RETRY_MS);
        return;
      }
      state.waiting = true;
      prepare();
      state.refresh = root.setTimeout(refreshItems, REFRESH_MS);
    }, function (error) {
      say(error.message, true);
      state.timer = root.setTimeout(function () { play(albums); }, RETRY_MS);
    });
  }

  function refreshItems() {
    var albums = state.albums;
    if (!albums) {
      return;
    }
    load(albums).then(function () {
      state.index = 0;
    }, function () {
      /* keep what is showing; try again at the next refresh */
    }).then(function () {
      if (state.albums === albums) {
        state.refresh = root.setTimeout(refreshItems, REFRESH_MS);
      }
    });
  }

  function back() {
    return state.front === 'layer-a' ? el('layer-b') : el('layer-a');
  }

  // Fills the hidden layer with the next photo, so it is ready when the timer fires.
  function prepare() {
    if (!state.items.length) {
      return;
    }
    var item = state.items[state.index % state.items.length];
    state.index += 1;
    var layer = back();
    var urls = photoUrls(item, (current() || {}).token);
    var pending = { ready: false, tried: 0 };
    state.pending = pending;
    layer.onload = function () {
      if (state.pending !== pending) {
        return;
      }
      pending.ready = true;
      state.failures = 0;
      if (state.waiting) {
        reveal();
      }
    };
    layer.onerror = function () {
      if (state.pending !== pending) {
        return;
      }
      pending.tried += 1;
      if (pending.tried < urls.length) {
        layer.src = urls[pending.tried];
        return;
      }
      state.failures += 1;
      if (state.failures >= state.items.length) {
        say("Can't load any of these photos. Trying again soon.", true);
        state.timer = root.setTimeout(function () { play(state.albums); }, RETRY_MS);
        return;
      }
      prepare();
    };
    layer.src = urls[0];
  }

  function reveal() {
    state.waiting = false;
    state.pending = null;
    var next = back();
    var old = state.front ? el(state.front) : null;
    next.className = 'visible';
    if (old) {
      old.className = '';
      root.setTimeout(function () {
        // Let go of the old picture once it has faded out, so a small device is not holding two.
        if (old.className === '') {
          old.removeAttribute('src');
        }
      }, FADE_MS);
    }
    state.front = next.id;
    say('');
    root.clearTimeout(state.timer);
    state.timer = root.setTimeout(tick, interval());
    root.setTimeout(function () {
      if (state.front === next.id) {
        prepare();
      }
    }, FADE_MS);
  }

  function tick() {
    if (state.dark) {
      // Nothing new at night: the photos are dark, so a small device does no work for them.
      state.timer = root.setTimeout(tick, interval());
    } else if (state.pending && state.pending.ready) {
      reveal();
    } else {
      state.waiting = true;
    }
  }

  // ---- Calendar (#4719) ----

  function showCalendar() {
    stop();
    state.album = null;
    state.front = null;
    el('layer-a').removeAttribute('src');
    el('layer-b').removeAttribute('src');
    state.agenda = true;
    state.unlocked = false;
    showOnly('show');
    say('Loading...');
    loadAgenda();
  }

  // Shows today's and tomorrow's events, again every few minutes, but not at night.
  function loadAgenda() {
    function again(ms) {
      root.clearTimeout(state.refresh);
      state.refresh = root.setTimeout(loadAgenda, ms);
    }
    if (!state.agenda) {
      return null;
    }
    if (state.dark) {
      return again(AGENDA_MS);
    }
    return loadScript('/frame/agenda.js', 'QuarkAgenda').then(function (agenda) {
      var r = agenda.range(new Date());
      return api('GET', '/calendar/events?from=' + encodeURIComponent(r.from.toISOString()) + '&to=' +
        encodeURIComponent(r.to.toISOString())).then(function (result) {
        if (!state.agenda) {
          return;
        }
        if (result.status === 401) {
          signedOut('Please sign in again.');
          return;
        }
        if (result.status !== 200 || !result.data) {
          throw new Error();
        }
        agenda.show(document, result.data.events || [], new Date());
        say('');
        again(AGENDA_MS);
      });
    }).catch(function () {
      if (state.agenda) {
        say("Can't load the calendar. Trying again soon.", true);
        again(RETRY_MS);
      }
    });
  }

  function pickCalendar() {
    fullscreen();
    remember('mode', 'calendar');
    showCalendar();
  }

  // ---- Now playing (#4720) ----

  function showMusic() {
    stop();
    state.albums = null;
    state.front = null;
    el('layer-a').removeAttribute('src');
    el('layer-b').removeAttribute('src');
    state.music = true;
    state.unlocked = false;
    state.track = null;
    state.polled = 0;
    showOnly('show');
    say('Loading...');
    loadScript('/frame/now-playing.js', 'QuarkNowPlaying').then(function (view) {
      if (state.music) {
        say('');
        // Play/pause and next (#4730) ask the person's phone, as the person showing; the next question shows the result.
        view.keys(document, function (body) {
          api('POST', '/music/now-playing/command', body).then(function () { state.polled = 0; }, function () {});
        });
        music(view);
      }
    }, function () {
      if (state.music) {
        say("Can't load Now playing. Trying again soon.", true);
        state.musicTimer = root.setTimeout(showMusic, RETRY_MS);
      }
    });
  }

  // Every second: asks Quark what the person showing is playing every few seconds (their own account and nobody
  // else's), and moves the bar on in between. Not at night, when nothing shows.
  function music(view) {
    var now = new Date().getTime();
    var who = read().who;
    if (!state.dark && now - state.polled >= MUSIC_POLL_MS) {
      state.polled = now;
      api('GET', '/music/now-playing').then(function (result) {
        if (read().who !== who || !state.music) {
          return;
        }
        if (result.status === 401) {
          signedOut('Please sign in again.');
        } else if (result.status === 200 && result.data) {
          state.track = { data: result.data.playing, at: new Date().getTime() };
          drawMusic(view);
        }
      }, function () { /* keep what shows; ask again soon */ });
    }
    drawMusic(view);
    state.musicTimer = root.setTimeout(function () { music(view); }, 1000);
  }

  function drawMusic(view) {
    var t = state.track;
    var d = t ? t.data : undefined;
    var token = (current() || {}).token;
    view.show(document, d, t ? new Date().getTime() - t.at : 0, d && d.hasCover ?
      thumbnailUrl({ relPath: d.relPath, deviceSerial: d.serial }, 'lg') + (token ? '&token=' + encodeURIComponent(token) : '') : '');
  }

  function pickMusic() {
    fullscreen();
    remember('mode', 'music');
    showMusic();
  }

  // ---- Music on this screen (#5675) ----

  function openPlayer() {
    var who = read().who;
    loadScript('/frame/player.js', 'QuarkPlayer').then(function (player) {
      if (read().who === who && !el('show').hidden) {
        player.show({ api: api, current: current, read: read, write: write, say: say, signedOut: signedOut,
          shuffled: shuffled, thumbnailUrl: thumbnailUrl });
      }
    }, function () {
      say("Can't load the music player. Try again soon.", true);
    });
  }

  // The music is the person's who was showing, so it stops with them (#3438).
  function hush() {
    if (root.QuarkPlayer) {
      root.QuarkPlayer.clear();
    }
  }

  // ---- Reminders (#4855) ----

  // Asks for the next week of the person's events now and every 15 minutes. agenda.js, which works out what is
  // due, loads only when one of them has a reminder. No sound: the screen may be in a bedroom.
  function loadReminders() {
    root.clearTimeout(state.remindTimer);
    state.remindTimer = root.setTimeout(loadReminders, REMIND_MS);
    var who = read().who;
    var now = new Date();
    if (state.remindWho !== who || read().noRemind) {
      state.reminders = null;
    }
    state.remindWho = who;
    if (!read().noRemind && !el('show').hidden) {
      api('GET', '/calendar/events?from=' + encodeURIComponent(now.toISOString()) + '&to=' +
        encodeURIComponent(new Date(now.getTime() + 8 * 864e5).toISOString())).then(function (result) {
        if (result.status !== 200 || !result.data) {
          throw new Error();
        }
        var events = result.data.events || [];
        var any = events.some(function (e) { return e.forMe && e.reminderMinutes != null; });
        return (any ? loadScript('/frame/agenda.js', 'QuarkAgenda') : Promise.resolve()).then(function () {
          if (state.remindWho === who) {
            state.reminders = any ? events : null;
            minute();
          }
        });
      }).catch(function () { /* keep what shows; ask again at the next */ });
    }
    minute();
  }

  // ---- Clock, night and wake ----

  // The hours the screen goes dark, from the night=<from>-<to> option: 22-7 unless it names others, none for "off".
  function nightHours(text) {
    var m = /^(\d{1,2})-(\d{1,2})$/.exec(text || '');
    var from = m ? +m[1] : 24;
    var to = m ? +m[2] : 24;
    return text === 'off' ? null : from < 24 && to < 24 && from !== to ? { from: from, to: to } : NIGHT;
  }

  // Whether hour (0-23) falls in the night, which may run past midnight.
  function isNight(night, hour) {
    if (!night) {
      return false;
    }
    var after = hour >= night.from;
    var before = hour < night.to;
    return night.from < night.to ? after && before : after || before;
  }

  // Asks the browser to keep the screen on while photos show, and lets go at night so a device set to turn its
  // screen off can. Browsers offer this only over HTTPS; elsewhere the device's own setting decides.
  function holdScreen(want) {
    var wakeLock = root.navigator && root.navigator.wakeLock;
    if (!wakeLock || want === !!state.lock) {
      return;
    }
    if (!want) {
      state.lock.then(function (lock) { return lock && lock.release(); }).catch(function () {});
      state.lock = null;
      return;
    }
    var mine = wakeLock.request('screen').then(function (lock) {
      // The browser lets go by itself when the page is hidden; showing it again asks anew.
      lock.onrelease = function () {
        if (state.lock === mine) {
          state.lock = null;
        }
      };
      return lock;
    }, function () {
      if (state.lock === mine) {
        state.lock = null;
      }
    });
    state.lock = mine;
  }

  // Forgets a reminder for the occurrence key names, so it does not come back.
  function dismiss(key) {
    state.dismissed.push(key);
    minute();
  }

  // Runs once a minute: sets the clock and the due reminders, and darkens or lightens the screen for the night.
  function minute() {
    root.clearTimeout(state.clock);
    var now = new Date();
    var wasDark = state.dark;
    state.dark = now.getTime() >= state.awakeUntil && isNight(nightHours(option('night')), now.getHours());
    if (wasDark && !state.dark) {
      // What the agenda showed is from before the night.
      loadAgenda();
    }
    var show = el('show');
    var due = state.reminders && root.QuarkAgenda ? root.QuarkAgenda.remind(document, state.reminders, now, state.dismissed, dismiss) : 0;
    el('reminders').hidden = !due;
    show.className = ((state.dark ? 'night ' : '') + (state.agenda ? 'agenda ' : '') + (due ? 'remind' : '')).trim();
    el('agenda').hidden = !state.agenda || state.dark;
    el('music').hidden = !state.music || state.dark;
    el('menu-music').hidden = state.music;
    el('clock').hidden = !(state.dark || state.agenda || read().clock);
    el('menu-clock').hidden = state.agenda;
    el('menu-calendar').hidden = state.agenda;
    el('time').textContent = now.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
    el('date').textContent = now.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' });
    el('menu-clock').textContent = read().clock ? 'Hide clock' : 'Show clock';
    el('menu-remind').textContent = read().noRemind ? 'Turn on reminders' : 'Turn off reminders';
    holdScreen(!show.hidden && !state.dark);
    state.clock = root.setTimeout(minute, 60000 - now.getSeconds() * 1000);
  }

  // ---- Menu: a tap on the picture opens it, and it closes itself. ----

  function menu(open) {
    el('menu').hidden = !open;
    el('menu-people').hidden = !(state.shared && current());
    el('menu-fullscreen').textContent = isFull() ? 'Leave full screen' : 'Full screen';
    root.clearTimeout(state.menu);
    if (open) {
      state.menu = root.setTimeout(function () { menu(false); }, MENU_MS);
    }
  }

  function wire() {
    el('signin-form').onsubmit = function (event) {
      event.preventDefault();
      signIn(el('username').value.trim(), el('password').value);
      return false;
    };
    el('chooser-signout').onclick = function () { guard(signOut); };
    el('chooser-people').onclick = showPeople;
    el('chooser-calendar').onclick = pickCalendar;
    el('chooser-music').onclick = pickMusic;
    el('add-person').onclick = function () { showSignin(''); };
    el('signin-back').onclick = begin;
    el('use-password').onclick = showPasswordForm;
    el('use-phone').onclick = function () {
      say('');
      showPhone();
    };
    el('show').onclick = function () {
      if (state.dark) {
        state.awakeUntil = new Date().getTime() + WAKE_MS;
        minute();
      } else {
        menu(el('menu').hidden);
      }
    };
    function onMenu(id, action) {
      el(id).onclick = function (event) {
        event.stopPropagation();
        action();
      };
    }
    onMenu('menu-close', function () { menu(false); });
    onMenu('menu-fullscreen', function () { fullscreen(isFull()); menu(false); });
    onMenu('menu-signout', function () { menu(false); guard(signOut); });
    onMenu('menu-player', function () { menu(false); openPlayer(); });
    onMenu('menu-help', function () {
      menu(false);
      stop();
      showOnly('help');
      say('');
    });
    el('help-close').onclick = begin;
    onMenu('menu-people', function () { menu(false); showPeople(); });
    onMenu('menu-clock', function () {
      write({ clock: !read().clock });
      minute();
    });
    onMenu('menu-remind', function () {
      write({ noRemind: !read().noRemind });
      loadReminders();
    });
    if (document.addEventListener) {
      document.addEventListener('visibilitychange', function () {
        if (!document.hidden) {
          minute();
        }
      });
    }
    onMenu('menu-albums', function () {
      menu(false);
      guard(function () {
        state.choosing = true;
        remember('mode', null);
        begin();
      });
    });
    onMenu('menu-calendar', function () {
      menu(false);
      guard(pickCalendar);
    });
    onMenu('menu-music', function () {
      menu(false);
      guard(pickMusic);
    });
  }

  function init() {
    wire();
    minute();
    begin();
  }

  var exported = { deriveAuthKey: deriveAuthKey, playable: playable, photoUrls: photoUrls, shuffled: shuffled, joined: joined,
    together: together, wantedIds: wantedIds, nightHours: nightHours, isNight: isNight };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = exported;
  } else {
    root.QuarkFrame = exported;
  }
  if (root.document && root.document.getElementById && root.document.getElementById('app')) {
    init();
  }
})(typeof window !== 'undefined' ? window : this);
