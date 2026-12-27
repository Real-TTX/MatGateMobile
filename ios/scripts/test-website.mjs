// A throwaway website for the live tests of the own websites (docs/MATGATE.md › 17): pages with everything a browser needs, over http and https with a
// certificate of its own, and the ways to sign in. Never a real server. User "demo", password from WEB_PASSWORD; key.pem and cert.pem beside this file.
//   openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout key.pem -out cert.pem -subj "/CN=matgate-website-test"
//   docker run -d --name matgate-lane-websites --memory 128m --read-only -e WEB_PASSWORD=… -v $PWD:/srv:ro -p 14880-14885:14880-14885 node:22-alpine node /srv/test-website.mjs
//   14880 http · 14881 https · 14882 http with Basic · 14883 https with Basic · 14884 https with Digest · 14885 https, a Proxmox VE's sign-in
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import http from 'node:http';
import https from 'node:https';

const user = 'demo';
const password = process.env.WEB_PASSWORD ?? 'demo-web-pw';
const md5 = (text) => createHash('md5').update(text).digest('hex');
const tls = { key: readFileSync(new URL('key.pem', import.meta.url)), cert: readFileSync(new URL('cert.pem', import.meta.url)) };
/** What came with a password, per port: the tests look here whether one went where it must not. */
const seen = {};

const escape = (text) => String(text).replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);
const page = (title, body) => `<!doctype html><html lang="de"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>${title}</title><style>:root{color-scheme:light dark}body{font:17px -apple-system,sans-serif;margin:20px;line-height:1.5}a,button,input{font:inherit;margin:6px 12px 6px 0;display:inline-block}</style>
<h1>${title}</h1>${body}</html>`;

const home = (port, cookies) => page('Testseite', `<p>Port ${port}</p><p id="signed">${/sitzung=ja/.test(cookies) ? 'Angemeldet geblieben' : 'Nicht angemeldet'}</p>
<p><a href="/login">Anmelden</a><a href="/zwei">Seite zwei</a><a href="/neu" target="_blank">Neues Fenster</a><a href="/datei">Herunterladen</a><a href="/gross.zip">Archiv</a></p>
<p><button onclick="alert('Eine Meldung')">Meldung</button><button onclick="out(confirm('Wirklich?'))">Frage</button><button onclick="out(prompt('Wie heißt du?','Anna'))">Eingabe</button>
<button onclick="window.open('/neu')">Skriptfenster</button></p><p id="out">–</p>
<form action="/hochladen" method="post" enctype="multipart/form-data"><input type="file" name="datei" aria-label="Datei wählen"><button>Hochladen</button></form>
<script>function out(x){document.getElementById('out').textContent='Antwort: '+x}</script>`);

function signedIn(port, request) {
  const given = request.headers.authorization ?? '';
  if (given) seen[port] = (seen[port] ?? 0) + 1;
  if (port === 14882 || port === 14883) return given === 'Basic ' + Buffer.from(`${user}:${password}`).toString('base64');
  if (port === 14884) {
    const field = (name) => given.match(new RegExp(`\\b${name}="?([^",]+)`))?.[1] ?? '';
    const [ha1, ha2] = [md5(`${user}:Digest-Test:${password}`), md5(`${request.method}:${field('uri')}`)];
    return given.startsWith('Digest ') && field('response') === md5([ha1, field('nonce'), field('nc'), field('cnonce'), field('qop'), ha2].join(':'));
  }
  return true;
}

function answer(port, request, response) {
  const url = new URL(request.url, 'http://x');
  const send = (status, body, headers = {}) => response.writeHead(status, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store', ...headers }).end(body);
  if (url.pathname === '/gesehen') return send(200, JSON.stringify(seen), { 'Content-Type': 'application/json' });
  if (!signedIn(port, request)) {
    const way = port === 14884 ? `Digest realm="Digest-Test", qop="auth", algorithm=MD5, nonce="${md5('nonce')}"` : 'Basic realm="Basic-Test"';
    return send(401, page('Kein Zutritt', '<p>401</p>'), { 'WWW-Authenticate': way });
  }
  if (port === 14885 && url.pathname === '/api2/json/access/ticket') {
    let body = '';
    request.on('data', (part) => { body += part; });
    request.on('end', () => {
      const form = new URLSearchParams(body);
      const ok = request.method === 'POST' && form.get('username') === `${user}@pve` && form.get('password') === password;
      send(ok ? 200 : 401, ok ? JSON.stringify({ data: { username: form.get('username'), ticket: 'PVE:demo@pve:6950::abc+/=', CSRFPreventionToken: 'x' } }) : '{"data":null}',
        { 'Content-Type': 'application/json' });
    });
    return;
  }
  if (port === 14885) return send(200, page('Proxmox', `<p>${/PVEAuthCookie=/.test(request.headers.cookie ?? '') ? 'Mit Ticket' : 'Ohne Ticket'}</p>`));
  switch (url.pathname) {
    case '/': return send(200, home(port, request.headers.cookie ?? ''));
    case '/login': return send(302, '', { Location: '/', 'Set-Cookie': 'sitzung=ja; Path=/; Max-Age=86400' });
    case '/zwei': return send(200, page('Seite zwei', '<p>Die zweite Seite</p><a href="/">Zurück zur ersten</a>'));
    case '/neu': return send(200, page('Neues Fenster', '<p>In derselben Ansicht</p>'));
    case '/datei': return send(200, 'Inhalt der Datei\n', { 'Content-Type': 'text/plain; charset=utf-8', 'Content-Disposition': 'attachment; filename="Bericht 2026.txt"' });
    case '/gross.zip': return send(200, Buffer.alloc(2_000_000), { 'Content-Type': 'application/zip' });
    // to another port or host: the saved login must not go along
    case '/weiter': return send(302, '', { Location: url.searchParams.get('nach') });
    case '/hochladen': {
      let size = 0, head = '';
      request.on('data', (part) => { size += part.length; if (head.length < 400) head += part.toString('latin1'); });
      request.on('end', () => send(200, page('Angekommen', `<p>${escape(head.match(/filename="([^"]*)"/)?.[1] ?? '-')} (${size} Bytes)</p>`)));
      return;
    }
    default: return send(404, page('Nicht gefunden', ''));
  }
}

for (const port of [14880, 14882]) http.createServer((q, s) => answer(port, q, s)).listen(port);
for (const port of [14881, 14883, 14884, 14885]) https.createServer(tls, (q, s) => answer(port, q, s)).listen(port);
console.log('ready');
