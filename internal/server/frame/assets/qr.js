/* cspell:ignore Nayuki */
/*
 * A QR code encoder for the frame's phone sign-in (#3435), in plain ES5 like frame.js and small enough for the page's
 * weight budget. Text in byte mode at error correction level M, versions 1 to 10 (up to 213 bytes), which covers a
 * sign-in address. It follows ISO/IEC 18004 and the structure of Project Nayuki's reference encoder.
 *
 * QuarkQr.encode(text[, mask]) returns { size, dark(x, y) }, or null when the text does not fit. QuarkQr.svg(text)
 * draws it, black on white, inside the four-module quiet zone the standard asks for.
 */
(function (root) {
  'use strict';

  // Level M, by version: error correction codewords per block, and blocks.
  var ECC = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26];
  var BLOCKS = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5];
  var MASKS = [
    function (x, y) { return (x + y) % 2 === 0; },
    function (x, y) { return y % 2 === 0; },
    function (x) { return x % 3 === 0; },
    function (x, y) { return (x + y) % 3 === 0; },
    function (x, y) { return (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0; },
    function (x, y) { return x * y % 2 + x * y % 3 === 0; },
    function (x, y) { return (x * y % 2 + x * y % 3) % 2 === 0; },
    function (x, y) { return ((x + y) % 2 + x * y % 3) % 2 === 0; }
  ];

  function bit(v, i) { return ((v >>> i) & 1) !== 0; }

  function rawModules(ver) {
    var n = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
      var a = Math.floor(ver / 7) + 2;
      n -= (25 * a - 10) * a - 55 + (ver >= 7 ? 36 : 0);
    }
    return n;
  }

  function dataCodewords(ver) { return Math.floor(rawModules(ver) / 8) - ECC[ver] * BLOCKS[ver]; }

  // Reed-Solomon over GF(2^8) with the polynomial 0x11D.
  function mul(x, y) {
    var z = 0;
    for (var i = 7; i >= 0; i -= 1) {
      z = ((z << 1) ^ ((z >>> 7) * 0x11d)) ^ (((y >>> i) & 1) * x);
    }
    return z & 0xff;
  }

  function eccFor(data, degree) {
    var div = [];
    var i;
    var j;
    for (i = 0; i < degree; i += 1) { div.push(i === degree - 1 ? 1 : 0); }
    for (i = 0, j = 1; i < degree; i += 1, j = mul(j, 2)) {
      for (var k = 0; k < degree; k += 1) {
        div[k] = mul(div[k], j) ^ (k + 1 < degree ? div[k + 1] : 0);
      }
    }
    var rem = div.map(function () { return 0; });
    data.forEach(function (b) {
      var f = b ^ rem.shift();
      rem.push(0);
      for (var n = 0; n < degree; n += 1) { rem[n] ^= mul(div[n], f); }
    });
    return rem;
  }

  // The data codewords, then each block's error correction, interleaved.
  function codewords(bytes, ver) {
    var bits = [];
    function put(v, len) { for (var i = len - 1; i >= 0; i -= 1) { bits.push((v >>> i) & 1); } }
    put(4, 4);
    put(bytes.length, ver <= 9 ? 8 : 16);
    bytes.forEach(function (b) { put(b, 8); });
    var count = dataCodewords(ver);
    put(0, Math.min(4, count * 8 - bits.length));
    put(0, (8 - bits.length % 8) % 8);
    var data = [];
    for (var i = 0; i < bits.length; i += 8) {
      data.push(parseInt(bits.slice(i, i + 8).join(''), 2));
    }
    for (var pad = 0xec; data.length < count; pad ^= 0xfd) { data.push(pad); }

    var raw = Math.floor(rawModules(ver) / 8);
    var shortBlocks = BLOCKS[ver] - raw % BLOCKS[ver];
    var shortLen = Math.floor(raw / BLOCKS[ver]);
    var blocks = [];
    for (var b = 0, k = 0; b < BLOCKS[ver]; b += 1) {
      var block = data.slice(k, k + shortLen - ECC[ver] + (b < shortBlocks ? 0 : 1));
      k += block.length;
      var ecc = eccFor(block, ECC[ver]);
      if (b < shortBlocks) { block.push(0); }
      blocks.push(block.concat(ecc));
    }
    var out = [];
    for (var n = 0; n < blocks[0].length; n += 1) {
      for (b = 0; b < blocks.length; b += 1) {
        // A short block's padding byte is not part of the code.
        if (n !== shortLen - ECC[ver] || b >= shortBlocks) { out.push(blocks[b][n]); }
      }
    }
    return out;
  }

  function encode(text, forcedMask) {
    var bytes = [];
    var utf = unescape(encodeURIComponent(text));
    for (var c = 0; c < utf.length; c += 1) { bytes.push(utf.charCodeAt(c)); }
    var ver = 1;
    while (ver <= 10 && 4 + (ver <= 9 ? 8 : 16) + bytes.length * 8 > dataCodewords(ver) * 8) { ver += 1; }
    if (ver > 10) { return null; }

    var size = ver * 4 + 17;
    var dark = [];
    var fixed = [];
    for (var r = 0; r < size; r += 1) { dark.push([]); fixed.push([]); }
    function set(x, y, d) { dark[y][x] = d; fixed[y][x] = true; }
    function square(cx, cy, radius, lit) {
      for (var dy = -radius; dy <= radius; dy += 1) {
        for (var dx = -radius; dx <= radius; dx += 1) {
          var x = cx + dx;
          var y = cy + dy;
          if (x >= 0 && x < size && y >= 0 && y < size) { set(x, y, lit(Math.max(Math.abs(dx), Math.abs(dy)))); }
        }
      }
    }
    function format(mask) {
      var rem = mask;
      for (var i = 0; i < 10; i += 1) { rem = (rem << 1) ^ ((rem >>> 9) * 0x537); }
      var f = ((mask << 10) | rem) ^ 0x5412;
      for (i = 0; i < 15; i += 1) {
        set(8, i < 6 ? i : i < 8 ? i + 1 : size - 15 + i, bit(f, i));
        set(i < 8 ? size - 1 - i : i < 9 ? 7 : 14 - i, 8, bit(f, i));
      }
      set(8, size - 8, true);
    }

    var i;
    for (i = 0; i < size; i += 1) { set(6, i, i % 2 === 0); set(i, 6, i % 2 === 0); }
    function finder(d) { return d !== 2 && d !== 4; }
    square(3, 3, 4, finder);
    square(size - 4, 3, 4, finder);
    square(3, size - 4, 4, finder);
    if (ver > 1) {
      var count = Math.floor(ver / 7) + 2;
      var step = Math.floor((ver * 8 + count * 3 + 5) / (count * 4 - 4)) * 2;
      var pos = [6];
      for (var p = size - 7; pos.length < count; p -= step) { pos.splice(1, 0, p); }
      var last = count - 1;
      for (var a = 0; a <= last; a += 1) {
        for (var b = 0; b <= last; b += 1) {
          // No alignment pattern where a finder pattern is.
          if (!(a === 0 && (b === 0 || b === last)) && !(a === last && b === 0)) {
            square(pos[a], pos[b], 2, function (d) { return d !== 1; });
          }
        }
      }
    }
    format(0);
    if (ver >= 7) {
      var rem = ver;
      for (i = 0; i < 12; i += 1) { rem = (rem << 1) ^ ((rem >>> 11) * 0x1f25); }
      var v = (ver << 12) | rem;
      for (i = 0; i < 18; i += 1) {
        set(size - 11 + i % 3, Math.floor(i / 3), bit(v, i));
        set(Math.floor(i / 3), size - 11 + i % 3, bit(v, i));
      }
    }

    // The codewords zigzag up and down two columns at a time from the right, around the fixed patterns.
    var words = codewords(bytes, ver);
    var n = 0;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right === 6) { right = 5; }
      for (var vert = 0; vert < size; vert += 1) {
        for (var j = 0; j < 2; j += 1) {
          var x = right - j;
          var y = ((right + 1) & 2) === 0 ? size - 1 - vert : vert;
          if (!fixed[y][x]) {
            dark[y][x] = n < words.length * 8 && bit(words[n >>> 3], 7 - (n & 7));
            n += 1;
          }
        }
      }
    }

    function applyMask(mask) {
      for (var y = 0; y < size; y += 1) {
        for (var x = 0; x < size; x += 1) {
          if (!fixed[y][x] && MASKS[mask](x, y)) { dark[y][x] = !dark[y][x]; }
        }
      }
      format(mask);
    }

    // The standard's penalty: runs of one color, 2x2 blocks, patterns that look like a finder, and dark against light. The
    // lowest scores easiest to read.
    function penalty() {
      var score = 0;
      var lit = 0;
      function line(get) {
        var s = '';
        for (var i = 0; i < size; i += 1) { s += get(i) ? '1' : '0'; }
        (s.match(/0{5,}|1{5,}/g) || []).forEach(function (run) { score += run.length - 2; });
        s = '0000' + s + '0000';
        for (var at = s.indexOf('1011101'); at >= 0; at = s.indexOf('1011101', at + 1)) {
          if (s.substr(at - 4, 4) === '0000' || s.substr(at + 7, 4) === '0000') { score += 40; }
        }
      }
      for (var y = 0; y < size; y += 1) {
        line(function (x) { return dark[y][x]; });
        line(function (x) { return dark[x][y]; });
        for (var x = 0; x < size; x += 1) {
          lit += dark[y][x] ? 1 : 0;
          if (x + 1 < size && y + 1 < size && dark[y][x] === dark[y][x + 1] && dark[y][x] === dark[y + 1][x] &&
            dark[y][x] === dark[y + 1][x + 1]) {
            score += 3;
          }
        }
      }
      return score + (Math.ceil(Math.abs(lit * 20 - size * size * 10) / (size * size)) - 1) * 10;
    }

    var best = typeof forcedMask === 'number' ? forcedMask : 0;
    if (typeof forcedMask !== 'number') {
      for (var m = 0, lowest = Infinity; m < 8; m += 1) {
        applyMask(m);
        var score = penalty();
        if (score < lowest) {
          lowest = score;
          best = m;
        }
        applyMask(m);
      }
    }
    applyMask(best);
    return { size: size, dark: function (x, y) { return dark[y][x]; } };
  }

  function svg(text) {
    var code = encode(text);
    if (!code) {
      return '';
    }
    var size = code.size + 8;
    var path = '';
    for (var y = 0; y < code.size; y += 1) {
      for (var x = 0; x < code.size; x += 1) {
        if (code.dark(x, y)) { path += 'M' + (x + 4) + ' ' + (y + 4) + 'h1v1h-1z'; }
      }
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + size + ' ' + size + '" shape-rendering="crispEdges">' +
      '<rect width="' + size + '" height="' + size + '" fill="#fff"/><path d="' + path + '"/></svg>';
  }

  var exported = { encode: encode, svg: svg };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = exported;
  } else {
    root.QuarkQr = exported;
  }
})(typeof window !== 'undefined' ? window : this);
