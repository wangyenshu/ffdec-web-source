/*
 * ffdec-web.js -- runs the JPEXS Free Flash Decompiler desktop GUI (Java Swing) in the
 * browser on the OpenJDK 21 WebAssembly runtime (emscripten-forge openjdk21 + x11.wasm),
 * and connects it to the page: opening local files, downloading results, keeping settings.
 *
 * Layout expected in the page:  #screen (X11 root; Java windows are drawn here),
 * plus the optional controls wired up in index.html.
 *
 * Virtual file system (inside the Java VM):
 *   /app                       FFDec jars (read-only)
 *   /home/web_user/files       files you open from your computer land here
 *   /home/web_user/exports     suggested target for exports; download from the Files panel
 *   /home/web_user/.config     FFDec settings (kept in this browser, IndexedDB)
 */
(function (global) {
  'use strict';

  var HOME = '/home/web_user';
  var FILES_DIR = HOME + '/files';
  var EXPORTS_DIR = HOME + '/exports';
  var CONFIG_DIR = HOME + '/.config';
  var PERSIST_DIRS = [CONFIG_DIR, FILES_DIR];
  var PERSIST_MAX_FILE = 64 * 1024 * 1024;
  var EVENT_PREFIX = '@@ffdecweb ';

  var thisScript = document.currentScript;
  var BASE = (thisScript && thisScript.src.replace(/[^\/]*$/, '')) || './';

  // ---------------------------------------------------------------- small helpers
  function emitter() {
    var map = {};
    return {
      on: function (n, f) { (map[n] = map[n] || []).push(f); },
      emit: function (n, a, b) { (map[n] || []).forEach(function (f) { try { f(a, b); } catch (e) { console.error(e); } }); }
    };
  }

  function fetchWithProgress(url, total, onProgress) {
    return fetch(url).then(function (resp) {
      if (!resp.ok) throw new Error(url + ': HTTP ' + resp.status);
      if (!resp.body) return resp.arrayBuffer().then(function (b) { return new Uint8Array(b); });
      var reader = resp.body.getReader();
      var buf = new Uint8Array(total || (1 << 20));
      var pos = 0;
      function pump() {
        return reader.read().then(function (r) {
          if (r.done) return buf.subarray(0, pos);
          if (pos + r.value.length > buf.length) {
            var nb = new Uint8Array(Math.max(buf.length * 2, pos + r.value.length));
            nb.set(buf.subarray(0, pos)); buf = nb;
          }
          buf.set(r.value, pos); pos += r.value.length;
          if (onProgress) onProgress(pos, Math.max(total || 0, pos));
          return pump();
        });
      }
      return pump();
    });
  }

  // ---------------------------------------------------------------- IndexedDB store
  var DB_NAME = 'ffdec-web', STORE = 'files';
  function openDb() {
    return new Promise(function (resolve, reject) {
      if (!global.indexedDB) return reject(new Error('no IndexedDB'));
      var rq = indexedDB.open(DB_NAME, 1);
      rq.onupgradeneeded = function () { rq.result.createObjectStore(STORE, { keyPath: 'path' }); };
      rq.onsuccess = function () { resolve(rq.result); };
      rq.onerror = function () { reject(rq.error); };
    });
  }
  function idbAll(db) {
    return new Promise(function (resolve, reject) {
      var rq = db.transaction(STORE, 'readonly').objectStore(STORE).getAll();
      rq.onsuccess = function () { resolve(rq.result || []); };
      rq.onerror = function () { reject(rq.error); };
    });
  }
  function idbApply(db, puts, dels) {
    return new Promise(function (resolve, reject) {
      if (!puts.length && !dels.length) return resolve();
      var tx = db.transaction(STORE, 'readwrite'), st = tx.objectStore(STORE);
      puts.forEach(function (r) { st.put(r); });
      dels.forEach(function (p) { st.delete(p); });
      tx.oncomplete = function () { resolve(); };
      tx.onerror = function () { reject(tx.error); };
    });
  }

  // ---------------------------------------------------------------- ZIP (stored) writer
  var CRC_TABLE = (function () {
    var t = new Uint32Array(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
      t[n] = c >>> 0;
    }
    return t;
  })();
  function crc32(u8) {
    var c = 0xFFFFFFFF;
    for (var i = 0; i < u8.length; i++) c = CRC_TABLE[(c ^ u8[i]) & 0xFF] ^ (c >>> 8);
    return (c ^ 0xFFFFFFFF) >>> 0;
  }
  /** entries: [{name, data:Uint8Array, mtime:Date}] -> Blob (ZIP, no compression) */
  function makeZip(entries) {
    var parts = [], central = [], offset = 0, enc = new TextEncoder();
    entries.forEach(function (e) {
      var name = enc.encode(e.name), d = e.mtime || new Date();
      var time = (d.getHours() << 11) | (d.getMinutes() << 5) | (d.getSeconds() >> 1);
      var date = ((Math.max(1980, d.getFullYear()) - 1980) << 9) | ((d.getMonth() + 1) << 5) | d.getDate();
      var crc = crc32(e.data), size = e.data.length;
      var lh = new DataView(new ArrayBuffer(30));
      lh.setUint32(0, 0x04034b50, true); lh.setUint16(4, 20, true); lh.setUint16(6, 0x0800, true);
      lh.setUint16(8, 0, true); lh.setUint16(10, time, true); lh.setUint16(12, date, true);
      lh.setUint32(14, crc, true); lh.setUint32(18, size, true); lh.setUint32(22, size, true);
      lh.setUint16(26, name.length, true); lh.setUint16(28, 0, true);
      parts.push(lh.buffer, name, e.data);
      var ch = new DataView(new ArrayBuffer(46));
      ch.setUint32(0, 0x02014b50, true); ch.setUint16(4, 20, true); ch.setUint16(6, 20, true);
      ch.setUint16(8, 0x0800, true); ch.setUint16(10, 0, true); ch.setUint16(12, time, true);
      ch.setUint16(14, date, true); ch.setUint32(16, crc, true); ch.setUint32(20, size, true);
      ch.setUint32(24, size, true); ch.setUint16(28, name.length, true);
      ch.setUint32(42, offset, true);
      central.push(ch.buffer, name);
      offset += 30 + name.length + size;
    });
    var cdSize = central.reduce(function (s, p) { return s + (p.byteLength !== undefined ? p.byteLength : p.length); }, 0);
    var end = new DataView(new ArrayBuffer(22));
    end.setUint32(0, 0x06054b50, true); end.setUint16(8, entries.length, true);
    end.setUint16(10, entries.length, true); end.setUint32(12, cdSize, true); end.setUint32(16, offset, true);
    return new Blob(parts.concat(central, [end.buffer]), { type: 'application/zip' });
  }

  function saveBlob(blob, name) {
    var a = document.createElement('a');
    a.href = URL.createObjectURL(blob);
    a.download = name;
    document.body.appendChild(a);
    a.click();
    setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 4000);
  }

  // ---------------------------------------------------------------- the app
  function FFDecWeb(options) {
    this.opt = options || {};
    this.ev = emitter();
    this.M = null;
    this.ready = false;
    this.pendingOpen = [];
    this.db = null;
    this.persisted = {};      // path -> {size, mtime} as stored in IndexedDB
    this.persistEnabled = true;
  }

  FFDecWeb.prototype.on = function (n, f) { this.ev.on(n, f); return this; };

  FFDecWeb.prototype.start = function () {
    var self = this, opt = this.opt;
    if (!global.crossOriginIsolated) {
      return Promise.reject(new Error('This page is not cross-origin isolated, so Java threads cannot run. ' +
        'Serve it over https (or localhost) with COOP/COEP headers, or let coi-serviceworker.js add them (reload once).'));
    }
    var runtime = BASE + (opt.runtimeDir || 'runtime/');
    var progress = { jre: [0, 0], app: [0, 0] };
    function report(phase) {
      var done = progress.jre[0] + progress.app[0], total = progress.jre[1] + progress.app[1];
      self.ev.emit('progress', { phase: phase, loaded: done, total: total });
    }

    var appIndexP = fetch(BASE + 'app/ffdec-app.json').then(function (r) {
      if (!r.ok) throw new Error('app/ffdec-app.json: HTTP ' + r.status);
      return r.json();
    });
    var jreIndexP = fetch(runtime + 'openjdk21-jre.json').then(function (r) { return r.json(); });
    var dbP = openDb().then(function (db) { self.db = db; return idbAll(db); })
      .catch(function (e) { console.warn('ffdec-web: no persistent storage:', e); return []; });

    return Promise.all([appIndexP, jreIndexP]).then(function (idx) {
      var appIdx = idx[0], jreIdx = idx[1];
      progress.app[1] = appIdx.csize || appIdx.size;
      progress.jre[1] = jreIdx.csize || jreIdx.size;
      report('download');
      var appDataP = fetchWithProgress(BASE + 'app/' + appIdx.data, appIdx.csize || appIdx.size, function (l, t) {
        progress.app = [l, t]; report('download');
      }).then(function (u8) {
        // compressed unless the server already removed a Content-Encoding: gzip
        if (appIdx.encoding === 'gzip' && u8.length !== appIdx.size && u8[0] === 0x1f && u8[1] === 0x8b) {
          var stream = new Blob([u8]).stream().pipeThrough(new DecompressionStream('gzip'));
          return new Response(stream).arrayBuffer().then(function (b) { return new Uint8Array(b); });
        }
        return u8;
      });
      return new Promise(function (resolve, reject) {
        var s = document.createElement('script');
        s.src = runtime + 'openjdk21.js';
        s.onload = resolve;
        s.onerror = function () { reject(new Error('cannot load ' + s.src)); };
        document.head.appendChild(s);
      }).then(function () {
        var moduleArg;
        moduleArg = {
          thisProgram: '/java/bin/java',
          locateFile: function (p) { return runtime + p; },
          x11WasmRoot: opt.root,
          x11WasmDocumentTitle: false,
          x11WasmWindowManager: false,
          javaEnv: opt.env || {},
          print: function (s) { self._stdout(s); },
          printErr: function (s) { self.ev.emit('log', s, 'err'); },
          onJreProgress: function (l, t) { progress.jre = [l, t]; report('download'); },
          onExit: function (code) { self.ready = false; self.ev.emit('exit', code); },
          onAbort: function (what) { self.ev.emit('abort', String(what)); },
          onRuntimeInitialized: function () {
            moduleArg._jvm_enable_ring_buffer_stdin();   // keep System.in open for commands
          },
          preRun: [function (M) {
            M.addRunDependency('ffdec-app');
            Promise.all([appDataP, dbP]).then(function (r) {
              var data = r[0], stored = r[1];
              if (data.length !== appIdx.size) throw new Error('app data size mismatch');
              appIdx.files.forEach(function (f) {
                var p = '/app/' + f.p, slash = p.lastIndexOf('/');
                M.FS.mkdirTree(p.substring(0, slash));
                M.FS.writeFile(p, data.subarray(f.o, f.o + f.s));
              });
              [FILES_DIR, EXPORTS_DIR, CONFIG_DIR].forEach(function (d) { M.FS.mkdirTree(d); });
              stored.forEach(function (rec) {
                try {
                  var slash = rec.path.lastIndexOf('/');
                  M.FS.mkdirTree(rec.path.substring(0, slash));
                  M.FS.writeFile(rec.path, new Uint8Array(rec.data));
                  if (rec.mtime) M.FS.utime(rec.path, rec.mtime, rec.mtime);
                  self.persisted[rec.path] = { size: rec.data.byteLength, mtime: rec.mtime };
                } catch (e) { console.warn('ffdec-web: cannot restore ' + rec.path, e); }
              });
              self.ev.emit('progress', { phase: 'java', loaded: 1, total: 1 });
              M.removeRunDependency('ffdec-app');
            }).catch(function (e) {
              self.ev.emit('abort', 'Loading FFDec failed: ' + e);
            });
          }],
        };
        return global.createOpenJDK21Module(moduleArg);
      });
    }).then(function (M) {
      self.M = M;
      self._stdinQueue = [];
      var jvmArgs = [
        '-Dswing.bufferPerWindow=false',
        '-Xmx' + (opt.heap || '1024m'),
        '-Xss2m',
        '-Dsun.java2d.uiScale=1',
        // Paint Swing in Java memory and copy finished frames to the X11 canvas. With X11
        // pixmap back buffers, Java2D reads pixels back (XGetImage) for anti-aliased text and
        // composites, and x11.wasm can return them before earlier drawing has landed: text
        // fields stayed empty and labels got black boxes. It also saves round trips.
        '-Dsun.java2d.pmoffscreen=false',
        '-Dswing.volatileImageBufferEnabled=false',
        '-Dawt.useSystemAAFontSettings=on',
        '-Duser.language=' + (opt.language || 'en'),
        // FFDec's own UI language on first start (launcher; FFDec's setting wins afterwards)
        '-Dffdecweb.locale=' + (opt.language || 'en') + (opt.country ? '-' + opt.country : ''),
        '-Djava.net.preferIPv4Stack=true',
      ].concat(opt.jvmArgs || []);
      var args = jvmArgs.concat(['-jar', '/app/ffdec-web.jar']).concat(opt.args || []);
      self.ev.emit('progress', { phase: 'starting', loaded: 1, total: 1 });
      M.callMain(args);
      self._startPersistence();
      return self;
    });
  };

  FFDecWeb.prototype._stdout = function (s) {
    if (s.indexOf(EVENT_PREFIX) === 0) {
      var parts = s.substring(EVENT_PREFIX.length).split('\t');
      var name = parts[0].split(' ')[0];
      if (name === 'ready') {
        this.ready = true;
        var q = this.pendingOpen; this.pendingOpen = [];
        q.forEach(function (p) { this.command('open', p); }, this);
      }
      this.ev.emit('event', name, parts.slice(1));
      if (name === 'ready') this.ev.emit('ready');
      return;
    }
    this.ev.emit('log', s, 'out');
  };

  /** Send a command line to the launcher (ffdecweb.WebMain) through System.in. */
  FFDecWeb.prototype.command = function () {
    if (!this.M) return;
    var M = this.M, q = this._stdinQueue;
    var bytes = new TextEncoder().encode(Array.prototype.slice.call(arguments).join('\t') + '\n');
    q.push(bytes);
    if (q.length > 1) return;
    (function pump() {
      while (q.length) {
        var b = q[0], p = M._malloc(b.length || 1);
        M.HEAPU8.set(b, p);
        var n = M._jvm_stdin_write(p, b.length);
        M._free(p);
        if (n < b.length) { q[0] = b.subarray(n); setTimeout(pump, 20); return; }
        q.shift();
      }
    })();
  };

  FFDecWeb.prototype.fit = function (w, h) {
    if (w > 0 && h > 0) this.command('fit', Math.floor(w), Math.floor(h));
  };

  // ------------------------------------------------------------ files in the VM
  FFDecWeb.prototype.uniquePath = function (dir, name) {
    var FS = this.M.FS;
    name = name.replace(/[\/\\\u0000]/g, '_') || 'file';
    var p = dir + '/' + name, dot = name.lastIndexOf('.'), i = 1;
    var stem = dot > 0 ? name.substring(0, dot) : name, ext = dot > 0 ? name.substring(dot) : '';
    while (FS.analyzePath(p).exists) p = dir + '/' + stem + ' (' + (i++) + ')' + ext;
    return p;
  };

  /** Copy browser File objects into the VM. Returns the VM paths. */
  FFDecWeb.prototype.importFiles = function (files, dir, overwrite) {
    var self = this;
    dir = dir || FILES_DIR;
    return Promise.all(Array.prototype.map.call(files, function (f) {
      return f.arrayBuffer().then(function (buf) {
        self.M.FS.mkdirTree(dir);
        var p = overwrite ? dir + '/' + f.name.replace(/[\/\\]/g, '_') : self.uniquePath(dir, f.name);
        self.M.FS.writeFile(p, new Uint8Array(buf));
        return p;
      });
    })).then(function (paths) { self.ev.emit('fschange'); self.persistSoon(); return paths; });
  };

  /** Open VM paths in the FFDec GUI (queued until the GUI is ready). */
  FFDecWeb.prototype.open = function (paths) {
    paths.forEach(function (p) {
      if (this.ready) this.command('open', p); else this.pendingOpen.push(p);
    }, this);
  };

  FFDecWeb.prototype.openLocalFiles = function (files) {
    var self = this;
    return this.importFiles(files, FILES_DIR).then(function (paths) { self.open(paths); return paths; });
  };

  /** List a directory: [{name, path, dir, size, mtime}] */
  FFDecWeb.prototype.list = function (dir) {
    var FS = this.M.FS, out = [];
    var names;
    try { names = FS.readdir(dir); } catch (e) { return out; }
    names.forEach(function (n) {
      if (n === '.' || n === '..') return;
      var p = dir.replace(/\/$/, '') + '/' + n, st;
      try { st = FS.stat(p); } catch (e) { return; }
      out.push({ name: n, path: p, dir: FS.isDir(st.mode), size: st.size, mtime: new Date(st.mtime) });
    });
    out.sort(function (a, b) { return (b.dir - a.dir) || a.name.localeCompare(b.name); });
    return out;
  };

  FFDecWeb.prototype.walk = function (dir, base, out) {
    out = out || []; base = base || '';
    this.list(dir).forEach(function (e) {
      if (e.dir) this.walk(e.path, base + e.name + '/', out);
      else out.push({ path: e.path, rel: base + e.name, size: e.size, mtime: e.mtime });
    }, this);
    return out;
  };

  FFDecWeb.prototype.download = function (path) {
    var FS = this.M.FS, st = FS.stat(path), name = path.split('/').pop();
    if (FS.isDir(st.mode)) {
      var self = this, entries = this.walk(path).map(function (f) {
        return { name: name + '/' + f.rel, data: self.M.FS.readFile(f.path), mtime: f.mtime };
      });
      saveBlob(makeZip(entries), name + '.zip');
    } else {
      saveBlob(new Blob([FS.readFile(path)]), name);
    }
  };

  FFDecWeb.prototype.remove = function (path) {
    var FS = this.M.FS, self = this;
    (function rm(p) {
      var st = FS.stat(p);
      if (FS.isDir(st.mode)) {
        FS.readdir(p).forEach(function (n) { if (n !== '.' && n !== '..') rm(p + '/' + n); });
        FS.rmdir(p);
      } else FS.unlink(p);
    })(path);
    this.ev.emit('fschange');
    this.persistSoon();
  };

  // ------------------------------------------------------------ persistence
  FFDecWeb.prototype._startPersistence = function () {
    var self = this;
    // FFDec writes its settings on exit, which a closed tab never reaches: ask for a save
    // regularly and when the page is hidden, then copy the files to IndexedDB.
    this._persistTimer = setInterval(function () { self.saveSettings(); }, 30000);
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'hidden') self.saveSettings();
    });
    global.addEventListener('pagehide', function () { self.persistNow(); });
  };

  FFDecWeb.prototype.saveSettings = function () {
    if (!this.ready) return;
    this.command('save');
    this.persistSoon(1500);
  };

  FFDecWeb.prototype.persistSoon = function (delay) {
    var self = this;
    clearTimeout(this._persistSoon);
    this._persistSoon = setTimeout(function () { self.persistNow(); }, delay || 500);
  };

  FFDecWeb.prototype.persistNow = function () {
    if (!this.db || !this.M || !this.persistEnabled) return Promise.resolve();
    var self = this, FS = this.M.FS, seen = {}, puts = [], dels = [];
    PERSIST_DIRS.forEach(function (d) {
      this.walk(d).forEach(function (f) {
        if (f.size > PERSIST_MAX_FILE || /\.lck$/.test(f.path)) return;
        var mt = f.mtime.getTime();
        seen[f.path] = true;
        var old = self.persisted[f.path];
        if (!old || old.size !== f.size || old.mtime !== mt) {
          puts.push({ path: f.path, data: FS.readFile(f.path).slice().buffer, mtime: mt });
          self.persisted[f.path] = { size: f.size, mtime: mt };
        }
      });
    }, this);
    Object.keys(this.persisted).forEach(function (p) {
      if (!seen[p]) { dels.push(p); delete self.persisted[p]; }
    });
    return idbApply(this.db, puts, dels).catch(function (e) { console.warn('ffdec-web: persist failed', e); });
  };

  FFDecWeb.prototype.clearStorage = function () {
    var self = this;
    this.persistEnabled = false;
    if (this.db) this.db.close();
    return new Promise(function (resolve) {
      var rq = indexedDB.deleteDatabase(DB_NAME);
      rq.onsuccess = rq.onerror = rq.onblocked = function () { self.persisted = {}; resolve(); };
    });
  };

  FFDecWeb.HOME = HOME;
  FFDecWeb.FILES_DIR = FILES_DIR;
  FFDecWeb.EXPORTS_DIR = EXPORTS_DIR;
  FFDecWeb.makeZip = makeZip;
  global.FFDecWeb = FFDecWeb;
})(typeof globalThis !== 'undefined' ? globalThis : window);
