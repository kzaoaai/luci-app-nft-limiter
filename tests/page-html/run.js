/* No name, comment or address from the network or the config may reach the page
   as HTML:
     node tests/page-html/run.js [folder with nftctl.js and nftlimiter/app.js]
   LuCI's E() and dom.content() put a bare string in as HTML and an array's
   strings in as text. E and dom are stubs that do the same and keep every bare
   string. The Stats and Usage tables and the status box are drawn from data
   whose every name is markup. Not covered: the rules grid and the Settings
   form, which need LuCI's own form.js. Exit status 1 on any FAIL. */
const fs = require('fs'), path = require('path');
const DIR = process.argv[2] || path.join(__dirname, '../../htdocs/luci-static/resources');
const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&#34;').replace(/'/g, '&#39;');
/* LuCI's format, as far as the page uses it: %h escapes, %s does not */
String.prototype.format = function() { const a = [...arguments]; let i = 0;
  return this.replace(/%%|%(?:\.(\d+))?([hsdf])/g, (m, p, t) => m === '%%' ? '%' : t === 'h' ? esc(a[i++]) : t === 'd' ? String(parseInt(a[i++])) : t === 'f' ? Number(a[i++]).toFixed(p || 0) : String(a[i++])); };
let html = [], texts = [];
const isEl = x => x && typeof x === 'object' && x.isEl;
const add = (n, c) => {
  if (Array.isArray(c)) c.forEach(x => { if (isEl(x)) n.kids.push(x); else if (x !== null && x !== undefined) texts.push(String(x)); });
  else if (isEl(c)) n.kids.push(c);
  else if (c !== null && c !== undefined) html.push(String(c));
};
const E = (tag, attrs, kids) => { if (Array.isArray(attrs) || typeof attrs === 'string' || isEl(attrs)) { kids = attrs; attrs = {}; }
  const n = { isEl: true, tag, attrs: attrs || {}, kids: [], style: {}, appendChild(k) { this.kids.push(k); }, set innerHTML(v) { html.push(v); } };
  add(n, kids); return n; };
const dom = { content: (n, c) => { n.kids = []; add(n, c); } };
let devs = [];
const uci = { sections: () => devs, get: () => null };
const ui = { createHandlerFn: () => null, addNotification: (t, c) => add(E('div', {}), c) };
const h = {};
const src = f => fs.readFileSync(path.join(DIR, f), 'utf8').replace(/^'require [^']*';$/mg, '');
const run = (file, hook) => new Function('view', 'baseclass', 'dom', 'ui', 'uci', 'E', '_', 'L', 'nftctl', 'fs', 'poll', 'form', 'network', '__h',
  src(file).replace(/^return (view|baseclass)\.extend\(\{/m, m => hook + '\n' + m))(
  { extend: o => o }, { extend: o => o }, dom, ui, uci, E, s => s, { resolveDefault: p => p }, { pkgVersion: '1' }, {}, {}, {}, {}, h);
run('nftlimiter/app.js', '__h.stats = createStats; __h.usage = createUsage;');
const ctl = run('nftctl.js', '');

let fail = 0;
const X = n => '<img src=x onerror=' + n + '>';
const ck = (name, draw, want) => {
  html = []; texts = []; let err = null;
  try { draw(); } catch (e) { err = e; }
  const bad = html.filter(s => /<img/.test(s));
  const lost = want.filter(w => !texts.concat(html).some(s => s.indexOf(X(w)) >= 0 || s.indexOf(esc(X(w))) >= 0));
  bad.push(...texts.filter(s => /&lt;img/.test(s)));  // escaped, then put in as text
  const good = !err && !bad.length && !lost.length;
  console.log((good ? 'ok   ' : 'FAIL ') + name + (good ? '' : ' ' + (err ? err.stack.split('\n').slice(0, 3).join(' ') : JSON.stringify({ bad, lost }))));
  if (!good) fail = 1;
};
const find = (n, cls, out) => { out = out || []; if (n.attrs['class'] === cls && n.attrs.click) out.push(n); n.kids.forEach(k => find(k, cls, out)); return out; };

devs = [ { target: [ '192.0.2.0/24' ], comment: X('comment'), quota: '1', quota_action: 'throttle', quota_rate: '2' },
  { target: [ X('target') ], comment: '', quota: '1', quota_each: '1' }, { target: [ X('off') ], enable: '0', comment: X('offc') } ];
const hints = { getHostnameByIPAddr: a => a === '192.0.2.9' ? X('host') : '', getHostnameByIP6Addr: () => '' };
const rule = (c, b) => ({ rule: { comment: c, expr: [ { counter: { bytes: b, packets: 1 } } ] } });
const quota = (i, u) => ({ quota: { name: 'nftlim_q_' + i, bytes: 1e9, used: u } });
const stats = JSON.stringify({ nftables: [ rule('dev_0_dl_pass', 5), rule('dev_0_dl', 5), rule('dev_1_dl_pass', 5), rule('dev_2_dl_pass', 5), quota(0, 1e9), quota(1, 5),
  { set: { name: 'nftlim_acct_0_dl', elem: [ { elem: { val: '192.0.2.9', counter: { bytes: 5, packets: 1 } } }, { elem: { val: X('addr'), counter: { bytes: 5, packets: 1 } } } ] } } ] });
ck('Stats table, a row opened', () => { const s = h.stats(hints); s.update(stats); find(s.node, 'nftl-expand')[0].attrs.click(); },
  [ 'comment', 'target', 'off', 'offc', 'host', 'addr' ]);
const usage = [ { from: 1, to: 2, now: 3, series: {}, totals: { 'R|192.0.2.0/24|d': 5, 'R|192.0.2.0/24|u': 5, 'A|192.0.2.0/24|192.0.2.9|d': 5, ['A|192.0.2.0/24|' + X('addr') + '|d']: 5,
  ['R|' + X('target') + '|d']: 5, ['I|' + X('iface') + '|rx']: 5 } }, { nftables: [ quota(0, 5) ] }, { qe: { 1: { [X('qaddr')]: [ 5, 10 ] } } } ].map(x => JSON.stringify(x)).join('\n');
ck('Usage table, a row opened', () => { const u = h.usage(hints); u.render(usage); find(u.node, 'nftl-expand')[0].attrs.click(); },
  [ 'comment', 'target', 'host', 'addr', 'iface', 'qaddr' ]);
ck('status box, a rule left out', () => ctl.fill(E('div', {}), true, '"chain":', { refused: null, skipped: [ [ X('num'), X('value') ] ] }), [ 'num', 'value' ]);
ck('status box, a rebuild refused', () => ctl.fill(E('div', {}), true, null, { refused: X('why'), skipped: [] }), [ 'why' ]);

console.log(fail ? 'FAILED' : 'ALL PASS'); process.exit(fail);
