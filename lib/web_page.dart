/// The page the PC serves to phones that use a browser, such as an iPhone.
library;

String webPage(int maxLength) =>
    '''
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LinkDrop</title>
<style>
  body { margin: 0; background: #F6F7F9; color: #14181F; font: 16px/1.5 system-ui, sans-serif; }
  main { max-width: 480px; margin: 0 auto; padding: 16px; min-height: 100dvh; box-sizing: border-box; display: flex; flex-direction: column; gap: 12px; }
  h1 { margin: 0; font-size: 24px; }
  p { margin: 0; }
  #list { flex: 1; display: flex; flex-direction: column; justify-content: flex-end; gap: 10px; }
  .item { align-self: flex-start; max-width: 85%; }
  .item.mine { align-self: flex-end; text-align: right; }
  .bubble { background: #fff; border-radius: 16px; padding: 10px 14px; white-space: pre-wrap; overflow-wrap: anywhere; text-align: left; }
  .mine .bubble { background: #2457D6; color: #fff; }
  .meta { color: #566072; font-size: 12px; }
  progress { width: 100%; }
  #pick { min-width: 48px; padding: 0; background: #fff; color: #2457D6; border: 1px solid #C9CFDA; }
  textarea { flex: 1; min-width: 0; font: inherit; padding: 12px; border: 1px solid #C9CFDA; border-radius: 14px; background: #fff; color: inherit; }
  button { font: inherit; font-weight: 600; min-height: 48px; padding: 0 18px; border: 0; border-radius: 14px; background: #2457D6; color: #fff; }
  .meta button { min-height: 32px; padding: 0 8px; margin-left: 6px; background: none; color: #2457D6; }
  #form { gap: 8px; align-items: flex-end; position: sticky; bottom: 0; background: #F6F7F9; padding: 8px 0; }
</style>
</head>
<body>
<main>
  <h1>LinkDrop</h1>
  <p id="status" role="status"></p>
  <div id="list"></div>
  <form id="form" style="display: none">
    <input id="files" type="file" multiple hidden>
    <button type="button" id="pick" aria-label="Send files">+</button>
    <textarea id="message" rows="2" maxlength="$maxLength" aria-label="Message" placeholder="Type a message"></textarea>
    <button type="submit">Send</button>
  </form>
</main>
<script>
  var form = document.getElementById('form');
  var message = document.getElementById('message');
  var list = document.getElementById('list');
  var note = document.getElementById('status');
  var token = localStorage.getItem('token');
  var history_ = JSON.parse(localStorage.getItem('history') || '[]');
  var session = 0;
  var picker = document.getElementById('files');
  var sources = {};   // Files chosen in this visit, by message id.
  var running = {};   // Uploads under way.

  function save() {
    localStorage.setItem('history', JSON.stringify(history_.slice(-500)));
  }

  function render() {
    list.textContent = '';
    history_.forEach(function (item) {
      var row = document.createElement('div');
      row.className = item.mine ? 'item mine' : 'item';
      var bubble = document.createElement('div');
      bubble.className = 'bubble';
      bubble.textContent = item.size === undefined
        ? item.text
        : '📄 ' + item.text + ' (' + readable(item.size) + ')';
      if (item.progress !== undefined && item.status === 'Sending…') {
        var bar = document.createElement('progress');
        bar.max = 1;
        bar.value = item.progress;
        bubble.appendChild(bar);
      }
      var meta = document.createElement('div');
      meta.className = 'meta';
      var time = new Date(item.time).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
      meta.textContent = (item.status ? item.status + ' · ' : '') + time;
      function action(label, run) {
        var button = document.createElement('button');
        button.type = 'button';
        button.textContent = label;
        button.onclick = run;
        meta.appendChild(button);
      }
      if (item.size === undefined) {
        if (item.status === 'Not sent') action('Retry', function () { deliver(item); });
      } else if (!item.mine) {
        action('Download', function () { download(item); });
      } else if (running[item.id]) {
        action('Cancel', function () { running[item.id].abort(); });
      } else if (item.status === 'Not sent' && sources[item.id]) {
        action('Retry', function () { upload(item); });
      }
      row.appendChild(bubble);
      row.appendChild(meta);
      list.appendChild(row);
    });
    window.scrollTo(0, document.body.scrollHeight);
  }

  function readable(bytes) {
    var units = ['B', 'KB', 'MB', 'GB'], unit = 0;
    while (bytes >= 1024 && unit < 3) { bytes /= 1024; unit++; }
    return bytes.toFixed(unit ? 1 : 0) + ' ' + units[unit];
  }

  function newId() {
    var bytes = crypto.getRandomValues(new Uint8Array(16));
    return Array.from(bytes, function (b) { return b.toString(16).padStart(2, '0'); }).join('');
  }

  // fetch cannot report upload progress, so use XMLHttpRequest.
  function put(item, file, offset) {
    return new Promise(function (done, failed) {
      var xhr = new XMLHttpRequest();
      running[item.id] = xhr;
      xhr.open('PUT', '/files/' + item.id + '?offset=' + offset);
      xhr.setRequestHeader('Authorization', 'Bearer ' + token);
      xhr.setRequestHeader('X-Name', encodeURIComponent(item.text));
      xhr.setRequestHeader('X-Size', String(file.size));
      var shown = -1;
      xhr.upload.onprogress = function (event) {
        item.progress = file.size ? (offset + event.loaded) / file.size : 1;
        var step = Math.floor(item.progress * 100);
        if (step !== shown) { shown = step; render(); }
      };
      xhr.onload = function () { done(xhr.status); };
      xhr.onerror = xhr.onabort = failed;
      xhr.send(file.slice(offset));
    });
  }

  async function upload(item) {
    if (running[item.id]) return;
    var file = sources[item.id];
    item.status = 'Sending…';
    running[item.id] = { abort: function () {} };
    render();
    try {
      var reply = await request('GET', '/files/' + item.id + '/offset');
      if (reply.status === 401) unpair('The PC no longer trusts this phone. Pair again.');
      var offset = (await reply.json()).offset;
      var status = await put(item, file, offset);
      item.status = status === 200 ? 'Delivered' : 'Not sent';
    } catch (error) {
      item.status = 'Not sent';
    }
    delete running[item.id];
    delete item.progress;
    save();
    render();
  }

  // A plain link cannot carry the token, so ask for a short-lived ticket.
  async function download(item) {
    try {
      var reply = await request('POST', '/files/' + item.id + '/ticket');
      var ticket = (await reply.json()).ticket;
      location.href = '/files/' + item.id + '?ticket=' + ticket;
      item.status = '';
      await request('POST', '/ack', { ids: [item.id] });
    } catch (error) {
      note.textContent = 'Could not download. Is LinkDrop open on the PC?';
    }
    save();
    render();
  }

  function request(method, path, body) {
    var options = { method: method, headers: {} };
    if (token) options.headers.Authorization = 'Bearer ' + token;
    if (body) {
      options.headers['Content-Type'] = 'application/json';
      options.body = JSON.stringify(body);
    }
    return fetch(path, options);
  }

  function unpair(text) {
    session++;
    token = null;
    localStorage.removeItem('token');
    form.style.display = 'none';
    note.textContent = text;
  }

  function pause(ms) {
    return new Promise(function (done) { setTimeout(done, ms); });
  }

  async function receive(mine) {
    var first = true;
    while (mine === session) {
      try {
        // Files not downloaded yet are already listed here.
        var skip = history_.filter(function (h) { return !h.mine && h.status === 'Ready'; })
          .map(function (h) { return h.id; }).slice(-50).join(',');
        var reply = await request('GET', '/inbox?skip=' + skip + (first ? '&wait=0' : ''));
        if (mine !== session) return;
        if (reply.status === 401) return unpair('The PC no longer trusts this phone. Pair again.');
        var messages = (await reply.json()).messages;
        first = false;
        note.textContent = 'Connected';
        if (messages.length) {
          var texts = [];
          messages.forEach(function (m) {
            var item = history_.find(function (h) { return !h.mine && h.id === m.id; });
            if (!item) {
              item = { id: m.id, text: m.text, time: m.time, mine: false, size: m.size };
              history_.push(item);
            }
            // A file counts as delivered once it is downloaded.
            if (m.size === undefined) texts.push(m.id);
            else item.status = 'Ready';
          });
          save();
          render();
          if (texts.length) await request('POST', '/ack', { ids: texts });
        }
        await pause(300);
      } catch (error) {
        first = true;
        note.textContent = 'Not connected';
        await pause(3000);
      }
    }
  }

  function open() {
    form.style.display = 'flex';
    receive(++session);
  }

  async function deliver(item) {
    item.status = 'Sending…';
    render();
    try {
      var reply = await request('POST', '/send', { id: item.id, text: item.text });
      if (reply.status === 401) unpair('The PC no longer trusts this phone. Pair again.');
      item.status = reply.ok ? 'Delivered' : 'Not sent';
    } catch (error) {
      item.status = 'Not sent';
    }
    save();
    render();
  }

  form.addEventListener('submit', function (event) {
    event.preventDefault();
    var text = message.value.trim();
    if (!text) return;
    message.value = '';
    var item = { id: newId(), text: text, time: Date.now(), mine: true };
    history_.push(item);
    deliver(item);
  });

  document.getElementById('pick').onclick = function () { picker.click(); };
  picker.onchange = function () {
    Array.from(picker.files).forEach(function (file) {
      var item = { id: newId(), text: file.name, size: file.size, time: Date.now(), mine: true };
      sources[item.id] = file;
      history_.push(item);
      upload(item);
    });
    picker.value = '';
  };

  async function start() {
    var code = new URLSearchParams(location.hash.slice(1)).get('code');
    if (code) {
      history.replaceState(null, '', '/');
      note.textContent = 'Pairing…';
      try {
        var name = /iPhone/.test(navigator.userAgent) ? 'iPhone' : 'Phone browser';
        var reply = await fetch('/pair', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ code: code, name: name })
        });
        if (reply.ok) {
          token = (await reply.json()).token;
          localStorage.setItem('token', token);
          // History belongs to one pairing, so start it afresh.
          history_ = [];
          save();
          render();
          return open();
        }
        note.textContent = 'That code has expired. Make a new one on your PC.';
      } catch (error) {
        note.textContent = 'Could not reach the PC.';
      }
    }
    if (token) {
      open();
    } else if (!code) {
      note.textContent = 'To pair, scan the QR code shown on your PC.';
    }
  }

  // Messages cut off by closing the page can be retried.
  history_.forEach(function (item) {
    if (item.status === 'Sending…') item.status = 'Not sent';
  });
  render();
  // Scanning again while the page is open only changes the part after the #.
  window.addEventListener('hashchange', start);
  start();
</script>
</body>
</html>
''';
