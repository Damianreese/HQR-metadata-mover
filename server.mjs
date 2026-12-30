#!/usr/bin/env node
/*
  HQR Metadata Mover - local server (macOS, Linux and Windows). House of Quintanilla-Reese LLC - MIT License
  Same API as server.ps1, written for Node.js 18 or newer with no dependencies.
  Wraps the Salesforce CLI (sf) and serves the UI at http://127.0.0.1:<port>/ (this computer only).
    node server.mjs [--port 8770] [--no-browser] [--data-dir <folder>] [--idle-minutes 10] [--demo]
  It opens in its own Chrome or Edge app window when one is installed, and stops by itself once no
  window has been open for --idle-minutes. --demo always opens the page's demo mode: sample orgs and data,
  and nothing is sent to Salesforce.
*/
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const AppName = 'HQR Metadata Mover';
const Version = '1.1.0';
const IS_WIN = process.platform === 'win32';
const IS_MAC = process.platform === 'darwin';
const Root = path.dirname(fileURLToPath(import.meta.url));

// ---------- arguments ----------
const argv = process.argv.slice(2);
function argVal(name, dflt) {
  const i = argv.indexOf(name);
  return i >= 0 && argv[i + 1] !== undefined ? argv[i + 1] : dflt;
}
let Port = parseInt(argVal('--port', '8770'), 10) || 8770;
const NoBrowser = argv.includes('--no-browser');
const Demo = argv.includes('--demo');
const IdleMinutes = parseInt(argVal('--idle-minutes', '10'), 10) || 10;
let DataDir = argVal('--data-dir', '');
// A different folder picked under Settings is remembered in ConfigFile and used, unless --data-dir says otherwise.
// A copy that keeps its packages in its own folder remembers it there, so it and an installed copy don't redirect each other.
let ConfigFile = path.join(IS_WIN ? process.env.LOCALAPPDATA || os.homedir()
  : IS_MAC ? path.join(os.homedir(), 'Library', 'Application Support')
  : process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), AppName, 'settings.json');
const DataDirFixed = !!DataDir;
const OwnConfig = path.join(Root, 'data-folder.json');
let MissingDataDir = '';   // the picked folder, when it can't be used (an unplugged drive, say) and the usual one stands in
let MissingWhy = '';
let Stray = null;          // packages saved in the usual folder while the picked one was missing
function canWrite(dir) {
  const probe = path.join(dir, '.write-test-' + crypto.randomBytes(8).toString('hex'));
  try { fs.writeFileSync(probe, 'x'); fs.unlinkSync(probe); return true; } catch { return false; }
}
function saveConfig(config) {
  fs.mkdirSync(path.dirname(ConfigFile), { recursive: true });
  fs.writeFileSync(ConfigFile, JSON.stringify(config), 'utf8');
}
if (!DataDir) {
  DataDir = path.join(os.homedir(), 'Documents', AppName);
  if (fs.existsSync(path.join(Root, 'packages')) || fs.existsSync(OwnConfig)) { DataDir = Root; ConfigFile = OwnConfig; }
  const usual = DataDir;
  let config = {};
  try { config = JSON.parse(fs.readFileSync(ConfigFile, 'utf8')) || {}; } catch {}
  const picked = String(config.dataDir || '');
  if (picked) {
    let found = false;
    try { found = fs.statSync(picked).isDirectory(); } catch {}
    if (!found) { MissingDataDir = picked; MissingWhy = 'missing'; }
    else if (!canWrite(picked)) { MissingDataDir = picked; MissingWhy = 'readonly'; }
    else DataDir = picked;
    if (MissingDataDir && !config.awaySince) {
      // Remembered, so packages saved in the usual folder from now on aren't forgotten when the picked one is back.
      try { saveConfig({ dataDir: picked, awaySince: Date.now() }); } catch {}
    } else if (!MissingDataDir && config.awaySince && picked !== usual) {
      let n = 0;
      try { n = fs.readdirSync(path.join(usual, 'packages'), { withFileTypes: true }).filter((e) => e.isDirectory() && fs.statSync(path.join(usual, 'packages', e.name)).mtimeMs >= config.awaySince).length; } catch {}
      if (n) Stray = { dir: usual, packages: n }; else { try { saveConfig({ dataDir: picked }); } catch {} }
    }
  }
}
let PkgRoot, WorkDir, LogFile, RunFile;
function setDataPaths(dir) {
  DataDir = dir;
  PkgRoot = path.join(dir, 'packages');
  WorkDir = path.join(dir, '.sf-workspace');
  LogFile = path.join(dir, 'server.log');
  RunFile = path.join(dir, 'running.json');
}
setDataPaths(DataDir);
let sfActive = 0;   // sf commands running right now
// Random per-run token: the page gets it embedded, so other websites can't call this API.
const Token = crypto.randomBytes(16).toString('hex');
const Sessions = new Map();
const StartedAt = Date.now();
let SfPath = null;
let SfVersion = '';

process.env.SF_AUTOUPDATE_DISABLE = 'true';
process.env.SF_USE_PROGRESS_BAR = 'false';
process.env.FORCE_COLOR = '0';

// ---------- logging ----------
function log(msg) {
  const d = new Date();
  const p = (n) => String(n).padStart(2, '0');
  const line = `[${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}] ${msg}`;
  console.log(line);
  try { fs.appendFileSync(LogFile, line + '\n'); } catch {}
}

// ---------- small helpers ----------
const exists = (p) => fs.existsSync(p);
const mkdirp = (p) => fs.mkdirSync(p, { recursive: true });
const rmrf = (p) => fs.rmSync(p, { recursive: true, force: true });
const readText = (p) => fs.readFileSync(p, 'utf8');
const writeText = (p, t) => fs.writeFileSync(p, t, 'utf8');
function walk(dir, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p, out); else out.push(p);
  }
  return out;
}
function listDirs(dir) {
  try { return fs.readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => e.name); } catch { return []; }
}
function xmlEscape(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}
function stamp() {
  const d = new Date();
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

// Extracts a zip: unzip where it exists (macOS, Linux), otherwise tar (Windows 10+ and macOS can read zips).
function unzip(zip, dest) {
  mkdirp(dest);
  const tries = IS_WIN
    ? [['tar', ['-xf', zip, '-C', dest]], ['unzip', ['-o', '-q', zip, '-d', dest]]]
    : [['unzip', ['-o', '-q', zip, '-d', dest]], ['tar', ['-xf', zip, '-C', dest]]];
  for (const [cmd, args] of tries) {
    const r = spawnSync(cmd, args, { stdio: 'ignore' });
    if (!r.error && r.status === 0) return;
  }
  throw new Error('Could not unzip ' + zip + '. On macOS this needs the built-in unzip or tar command.');
}

// ---------- Salesforce CLI ----------
function findSf() {
  const names = IS_WIN ? ['sf.cmd', 'sf.exe'] : ['sf'];
  const dirs = (process.env.PATH || '').split(path.delimiter).filter(Boolean);
  if (IS_WIN) {
    dirs.push(path.join(process.env.ProgramFiles || 'C:\\Program Files', 'sf', 'bin'),
      path.join(process.env.LOCALAPPDATA || '', 'sf', 'bin'), path.join(process.env.APPDATA || '', 'npm'));
  } else {
    dirs.push('/opt/homebrew/bin', '/usr/local/bin', '/usr/local/sf/bin', path.join(os.homedir(), '.local', 'bin'), path.join(os.homedir(), 'sf', 'bin'));
  }
  for (const d of dirs) {
    for (const n of names) {
      const p = path.join(d, n);
      try { if (fs.statSync(p).isFile()) return p; } catch {}
    }
  }
  return null;
}

function quoteArg(a) {
  if (a === '') return '""';
  if (/[\s"&|<>^()%!,;=]/.test(a)) return '"' + a.replace(/"/g, '\\"') + '"';
  return a;
}

function invokeSf(sfArgs, timeoutSec = 1800) {
  if (!SfPath) return Promise.reject(new Error('Salesforce CLI (sf) was not found. Install it, then restart Metadata Mover.'));
  log('sf ' + sfArgs.map(quoteArg).join(' '));
  return new Promise((resolve, reject) => {
    let child;
    const opts = { cwd: WorkDir, windowsHide: true };
    if (IS_WIN) {
      // cmd /s /c "..." keeps the quoting of a .cmd path with spaces intact.
      child = spawn(process.env.ComSpec || 'cmd.exe',
        ['/d', '/s', '/c', '"' + '"' + SfPath + '" ' + sfArgs.map(quoteArg).join(' ') + '"'],
        { ...opts, windowsVerbatimArguments: true });
    } else {
      child = spawn(SfPath, sfArgs, opts);
    }
    sfActive++;
    child.once('close', () => { sfActive--; });
    child.once('error', () => { if (child.pid === undefined) sfActive--; });
    let out = '', err = '', done = false;
    const timer = setTimeout(() => {
      if (done) return;
      done = true;
      try { child.kill(); } catch {}
      reject(new Error(`sf did not finish within ${timeoutSec} seconds.`));
    }, timeoutSec * 1000);
    child.stdout.setEncoding('utf8').on('data', (d) => { out += d; });
    child.stderr.setEncoding('utf8').on('data', (d) => { err += d; });
    child.on('error', (e) => { if (done) return; done = true; clearTimeout(timer); reject(e); });
    child.on('close', (code) => { if (done) return; done = true; clearTimeout(timer); resolve({ exitCode: code, out, err }); });
  });
}

function parseSfJson(text) {
  const i = text.indexOf('{');
  if (i < 0) throw new Error('Unexpected output from sf: ' + text);
  const s = text.slice(i);
  try { return JSON.parse(s); } catch {}
  return JSON.parse(s.slice(0, s.lastIndexOf('}') + 1));
}

async function httpRequest(method, url, headers, body, contentType) {
  const h = { Accept: '*/*', ...(headers || {}) };
  if (body) h['Content-Type'] = contentType;
  const res = await fetch(url, { method, headers: h, body: body || undefined, signal: AbortSignal.timeout(300000) });
  return { status: res.status, body: await res.text() };
}

async function getOrgSession(org, refresh = false) {
  if (!refresh && Sessions.has(org)) return Sessions.get(org);
  const r = await invokeSf(['org', 'display', '--target-org', org, '--json'], 120);
  const j = parseSfJson(r.out);
  if (!j.result || !j.result.instanceUrl) {
    throw new Error(`Could not open a session for ${org}: ${j.message}. Try reconnecting the org.`);
  }
  // Newer CLI versions redact the token in 'org display'; 'org auth show-access-token' returns it (and refreshes it first).
  let token = String(j.result.accessToken || '');
  const t = await invokeSf(['org', 'auth', 'show-access-token', '--target-org', org, '--json'], 120);
  try { const tj = parseSfJson(t.out); if (tj.result && tj.result.accessToken) token = String(tj.result.accessToken); } catch {}
  if (!token || !token.includes('!')) {
    throw new Error(`Could not get an access token for ${org}. Disconnect the org and connect it again, or update the Salesforce CLI (sf update).`);
  }
  const s = { Token: token, Url: String(j.result.instanceUrl).replace(/\/+$/, ''), Username: j.result.username };
  Sessions.set(org, s);
  return s;
}

// Calls the org's REST or SOAP API, refreshing the session once if it has expired.
async function invokeOrgApi(org, method, apiPath, body, contentType, soap = false) {
  let r = null;
  for (let i = 0; i < 2; i++) {
    const s = await getOrgSession(org, i > 0);
    let b, h;
    if (soap) {
      b = String(body).split('{{SESSION}}').join(xmlEscape(s.Token));
      h = { SOAPAction: '""' };
    } else {
      b = body;
      h = { Authorization: 'Bearer ' + s.Token };
    }
    r = await httpRequest(method, s.Url + apiPath, h, b, contentType);
    if (r.status === 401 || /INVALID_SESSION_ID/.test(r.body)) continue;
    return r;
  }
  return r;
}

// REST GET that returns parsed JSON, or throws Salesforce's own error message.
async function getOrgJson(org, apiPath) {
  const r = await invokeOrgApi(org, 'GET', apiPath);
  let j = null;
  try { j = JSON.parse(r.body); } catch {}
  if (r.status >= 400 || j === null) {
    let msg = r.body;
    if (j) msg = [].concat(j).map((e) => `${e.errorCode}: ${e.message}`).join('; ');
    throw new Error(`Salesforce returned HTTP ${r.status} for ${org}. ${msg}`);
  }
  return j;
}

// ---------- input validation ----------
function assertMatch(value, pattern, what) {
  const s = String(value === undefined || value === null ? '' : value);
  if (!pattern.test(s)) throw new Error('Invalid ' + what);
  return s;
}
const assertOrg = (v) => assertMatch(v, /^[\w.@+\-]{1,150}$/, 'org');
const assertPkgName = (v) => assertMatch(v, /^[\w\-]{1,80}$/, 'package name');
const assertJobId = (v) => assertMatch(v, /^0Af[A-Za-z0-9]{12,15}$/, 'deployment id');
const assertVersion = (v) => assertMatch(v, /^\d{2,3}\.0$/, 'API version');
const assertBackupId = (v) => assertMatch(v, /^[\w\-]{1,160}$/, 'backup id');

function getPackageZip(name) {
  const dir = path.join(PkgRoot, name, 'retrieved');
  if (!exists(dir)) return null;
  return walk(dir).find((f) => f.toLowerCase().endsWith('.zip')) || null;
}

// A CustomSite's serverIsDown names a static resource (for Experience sites, a generated ..._sf_default_cdn_... copy).
// When the retrieved package doesn't carry it, the deploy fails on the CustomSite and on everything that depends on
// it (Network, branding, menus, site config). Returns the resources a site needs that the package lacks.
function findMissingSiteResources(contentsDir) {
  const files = walk(contentsDir);
  const have = new Set(files.filter((f) => path.basename(path.dirname(f)) === 'staticresources')
    .map((f) => path.basename(f).replace(/\.resource(-meta\.xml)?$/i, '').toLowerCase()));
  const missing = [];
  for (const f of files.filter((x) => x.endsWith('.site') && path.basename(path.dirname(x)) === 'sites')) {
    const m = /<serverIsDown>([^<]+)<\/serverIsDown>/.exec(readText(f));
    const res = m ? m[1].trim() : '';
    if (res && !have.has(res.toLowerCase())) missing.push({ site: path.basename(f, '.site'), resource: res });
  }
  return missing;
}

// For the Choose Tests picker. A class is a test class when it has testMethod or two or more @isTest (the class and at
// least one method). A lone @isTest marks a test helper, such as a data factory, which has no tests to run.
function isTestClass(body) {
  const b = String(body || '');
  return /\btestmethod\b/i.test(b) || (b.match(/@istest\b/gi) || []).length >= 2;
}
// Which of the package's other Apex classes and triggers a test's code mentions (Apex names ignore case).
function testMentions(body, names, self) {
  const b = String(body || '');
  return names.filter((n) => n.toLowerCase() !== self.toLowerCase() && new RegExp('\\b' + n + '\\b', 'i').test(b));
}

// Returns what to deploy for a package: its zip, or a fixed-up copy when it has a CustomSite whose site admin or
// guest record owner is a username that doesn't exist in the target (sandbox usernames differ per org). Those are
// mapped to the same user in the target where one exists, otherwise to the target's connected user.
async function getDeploySource(name, org) {
  const zip = getPackageZip(name);
  if (!zip) return null;
  const out = { Path: zip, Fixes: [] };
  const dir = path.join(PkgRoot, name, 'deploy');
  rmrf(dir);
  const tmp = dir + '-tmp';
  rmrf(tmp);
  unzip(zip, tmp);
  const sites = walk(tmp).filter((f) => f.endsWith('.site') && path.basename(path.dirname(f)) === 'sites');
  const rx = /<(siteAdmin|siteGuestRecordDefaultOwner)>([^<]+)<\/\1>/g;
  const users = [...new Set(sites.flatMap((f) => [...readText(f).matchAll(rx)].map((m) => m[2])))].sort();
  if (!users.length) { rmrf(tmp); return out; }

  let ver = '60.0';
  try { const m = JSON.parse(readText(path.join(PkgRoot, name, 'meta.json'))); if (m.apiVersion) ver = m.apiVersion; } catch {}
  const me = (await getOrgSession(org)).Username;
  const oq = encodeURIComponent('SELECT IsSandbox FROM Organization');
  const isSandbox = !!(await getOrgJson(org, `/services/data/v${ver}/query?q=${oq}`)).records[0].IsSandbox;
  let tgtSuffix = '';
  if (isSandbox) { const m = /\.([^.@]+)$/.exec(me); if (m) tgtSuffix = m[1]; }

  // The same person in the target, best first: the username itself, then with the target's sandbox suffix
  // (sandbox usernames are the production username + .<sandbox name>), or without a suffix in production.
  const cands = {};
  for (const u of users) {
    let base = u;
    const m = /^(.+@.+\..+)\.[^.@]+$/.exec(u);
    if (m) base = m[1];
    const c = [u];
    if (tgtSuffix) c.push(`${base}.${tgtSuffix}`, `${u}.${tgtSuffix}`); else c.push(base);
    cands[u] = [...new Set(c)];
  }
  const all = [...new Set(Object.values(cands).flat())].sort();
  const inList = all.map((x) => "'" + x.replace(/'/g, "\\'") + "'").join(',');
  const q = encodeURIComponent(`SELECT Username FROM User WHERE IsActive = true AND Username IN (${inList})`);
  const found = (await getOrgJson(org, `/services/data/v${ver}/query?q=${q}`)).records.map((r) => r.Username.toLowerCase());
  const map = {};
  for (const u of users) {
    const hit = cands[u].find((c) => found.includes(c.toLowerCase()));
    if (!hit) map[u] = { To: me, Fallback: true };
    else if (hit !== u) map[u] = { To: hit, Fallback: false };
  }
  if (!Object.keys(map).length) { rmrf(tmp); return out; }

  for (const f of sites) {
    const text = readText(f);
    const base = path.basename(f, '.site');
    const next = text.replace(rx, (all2, field, u) => {
      if (!map[u]) return all2;
      const to = map[u].To;
      out.Fixes.push(`CustomSite ${base} ${field}: ${u} -> ${to}` +
        (map[u].Fallback ? " (no matching user in the target, so your connected user is used; change it in the site's Administration > Preferences if needed)" : ''));
      return `<${field}>${to}</${field}>`;
    });
    if (next !== text) writeText(f, next);
  }
  const pk = walk(tmp).filter((f) => path.basename(f) === 'package.xml').sort((a, b) => a.length - b.length)[0];
  fs.renameSync(path.dirname(pk), dir);
  rmrf(tmp);
  out.Path = dir;
  return out;
}

// Builds the rollback folder from a backup: the target's previous versions, with package.xml limited to what existed,
// plus destructiveChangesPost.xml for components the deploy added. sf zips the folder itself when deploying it.
function newRollbackDir(backupDir, packageXml, destructiveXml) {
  const rb = path.join(backupDir, 'rollback');
  const tmp = path.join(backupDir, 'rollback-tmp');
  rmrf(rb); rmrf(tmp);
  const retrieved = path.join(backupDir, 'retrieved');
  const src = exists(retrieved) ? walk(retrieved).find((f) => f.toLowerCase().endsWith('.zip')) : null;
  if (src) {
    unzip(src, tmp);
    const pk = walk(tmp).filter((f) => path.basename(f) === 'package.xml').sort((a, b) => a.length - b.length)[0];
    if (pk) fs.renameSync(path.dirname(pk), rb); else fs.renameSync(tmp, rb);
    rmrf(tmp);
  } else {
    mkdirp(rb);
  }
  writeText(path.join(rb, 'package.xml'), packageXml);
  if (destructiveXml) writeText(path.join(rb, 'destructiveChangesPost.xml'), destructiveXml);
  return rb;
}

// When was this sandbox last refreshed? The org a sandbox is copied from (production) keeps a SandboxProcess record
// for every copy, read here through the Tooling API. The copy this login belongs to is matched by the sandbox's org
// id, or by the sandbox's name when the id finds nothing. Returns { found: false, reason } when it can't be read, so
// the page can ask for the date instead.
function sandboxNameOf(session) {
  // https://acme--uat.sandbox.my.salesforce.com, or a username ending in .uat
  const m = /^https:\/\/[^./]+--([a-z0-9]+)\./i.exec(session.Url) || /\.([a-z0-9]+)$/i.exec(String(session.Username || ''));
  return m ? m[1] : '';
}
async function getSandboxRefresh(sandbox, parent, ver) {
  const s = await getOrgSession(sandbox);
  const oq = encodeURIComponent('SELECT Id, IsSandbox FROM Organization');
  const o = (await getOrgJson(sandbox, `/services/data/v${ver}/query?q=${oq}`)).records[0];
  const name = sandboxNameOf(s);
  if (!o.IsSandbox) return { found: false, sandboxName: name, reason: 'The source org is not a sandbox.' };
  const wheres = [`SandboxOrganization = '${String(o.Id).slice(0, 15)}'`];
  if (name) wheres.push(`SandboxName = '${name}'`);
  // ActivatedDate and StartDate are asked for first; an org that doesn't have them gets the shorter list.
  const fieldSets = ['SandboxName, Status, StartDate, EndDate, ActivatedDate, CreatedDate', 'SandboxName, Status, EndDate, CreatedDate'];
  let reason = '';
  for (const fields of fieldSets) {
    try {
      for (let i = 0; i < wheres.length; i++) {
        const q = encodeURIComponent(`SELECT ${fields} FROM SandboxProcess WHERE ${wheres[i]} ORDER BY CreatedDate DESC`);
        const recs = ((await getOrgJson(parent, `/services/data/v${ver}/tooling/query?q=${q}`)).records || [])
          .filter((r) => !/^(Del|Discard)/i.test(String(r.Status || '')));
        // By name, only a finished copy counts: a newer one still being made isn't the sandbox that's connected.
        const r = i === 0 ? recs[0] : recs.find((x) => /^Completed$/i.test(String(x.Status || '')));
        if (!r) continue;
        const refreshedAt = r.ActivatedDate || r.EndDate || r.StartDate || r.CreatedDate || '';
        if (!refreshedAt) continue;
        return {
          found: true, by: i === 0 ? 'id' : 'name', sandboxName: r.SandboxName || name, status: r.Status || '',
          startDate: r.StartDate || r.CreatedDate || '', endDate: r.EndDate || '', activatedDate: r.ActivatedDate || '', refreshedAt
        };
      }
      return { found: false, sandboxName: name, reason: `No copy of this sandbox is recorded in ${parent}. It may have been copied from a different org.` };
    } catch (e) { reason = e.message; }
  }
  return { found: false, sandboxName: name, reason };
}

function addDeployLog(name, line) {
  fs.appendFileSync(path.join(PkgRoot, name, 'deploys.jsonl'), String(line).replace(/[\r\n]/g, ' ') + '\n', 'utf8');
}

// ---------- where packages are saved ----------
function initDataDir() {
  mkdirp(PkgRoot);
  mkdirp(path.join(WorkDir, 'force-app'));
  if (exists(LogFile)) { try { fs.renameSync(LogFile, path.join(DataDir, 'server-previous.log')); } catch {} }
  const projFile = path.join(WorkDir, 'sfdx-project.json');
  if (!exists(projFile)) writeText(projFile, '{"packageDirectories":[{"path":"force-app","default":true}],"sourceApiVersion":"60.0"}');
}
const MovingName = '.packages-moving';   // what a copy is called until all of it has arrived
const packageCount = (dir) => listDirs(path.join(dir, 'packages')).length;
const samePath = (p) => (IS_WIN || IS_MAC ? p.toLowerCase() : p);
// The folder to really use for a picked one. A folder that's new, empty, or already this app's is used as it is;
// anything else (Documents, a whole drive) gets an "HQR Metadata Mover" folder inside it, so files don't get mixed up.
function resolveNewDataDir(picked) {
  let p = String(picked || '').trim().replace(/^"|"$/g, '').trim();
  if (/^~(?=\/|$)/.test(p)) p = os.homedir() + p.slice(1);
  if (!path.isAbsolute(p) || (IS_WIN && !/^([a-z]:\\|\\\\[^\\]+\\[^\\]+)/i.test(p))) throw new Error('Enter the full path of a folder, such as ' + (IS_WIN ? 'D:\\Salesforce.' : '/Users/you/Salesforce.'));
  p = path.resolve(p);
  if (exists(p)) {
    if (!fs.statSync(p).isDirectory()) throw new Error("That's a file, not a folder.");
    const ours = path.basename(p) === AppName || (exists(path.join(p, 'packages')) && exists(path.join(p, '.sf-workspace'))) || exists(path.join(p, MovingName));
    if (!ours && fs.readdirSync(p).some((n) => n !== '.DS_Store')) p = path.join(p, AppName);
  }
  const old = path.resolve(DataDir);
  if (samePath(p) === samePath(old) && MissingDataDir) return p;   // keep the stand-in folder for good
  if (samePath(p) === samePath(old)) throw new Error('Your packages are already saved in that folder.');
  if (samePath(p).startsWith(samePath(old) + path.sep)) throw new Error('That folder is inside the current one. Pick a folder somewhere else.');
  return p;
}
function copyTree(from, to) {
  fs.cpSync(from, to, { recursive: true, preserveTimestamps: true });
  const list = (d) => walk(d).map((f) => path.relative(d, f) + '|' + fs.statSync(f).size).sort().join('\n');
  if (list(from) !== list(to)) throw new Error("The copy didn't match the original.");
}
// Switches to another data folder, optionally moving the packages, rollback points and templates there first. Nothing
// in the old folder is removed until all of it is in the new one and the new location is saved. If anything fails
// before that, what was put in the new folder is taken out again and the old folder stays in use.
// Returns true when some of the old files couldn't be removed afterwards.
function moveDataDir(next, move) {
  const old = DataDir, oldPk = PkgRoot, oldRun = RunFile, oldWork = WorkDir;
  const nextPk = path.join(next, 'packages'), moving = path.join(next, MovingName);
  const files = ['templates.json', 'templates.json.bak'];
  if (move && (packageCount(next) || exists(path.join(next, 'templates.json')))) {
    throw new Error(`${next} already has packages or templates in it. Pick a different folder, or choose to use what's there.`);
  }
  const made = !exists(next);
  let renamed = false, copied = false;
  try {
    try { mkdirp(next); } catch {}
    if (!canWrite(next)) throw new Error(`HQR Metadata Mover can't save files in ${next}. Pick a different folder.`);
    if (move) {
      if (exists(nextPk)) { rmrf(path.join(nextPk, '.DS_Store')); fs.rmdirSync(nextPk); }   // empty: checked above
      // On the same drive the whole folder can simply be renamed.
      try { fs.renameSync(oldPk, nextPk); renamed = true; } catch {
        // Copied under another name first, so a copy cut short by a shutdown never looks like the real thing.
        copied = true;
        rmrf(moving);
        copyTree(oldPk, moving);
        fs.renameSync(moving, nextPk);
      }
      for (const f of files) if (exists(path.join(old, f))) fs.copyFileSync(path.join(old, f), path.join(next, f));
    }
    saveConfig({ dataDir: next });
  } catch (e) {
    if (renamed) { try { fs.renameSync(nextPk, oldPk); } catch { throw new Error(`${e.message} Your packages are now in ${nextPk}; move that folder back to ${old}.`); } }
    if (copied) for (const p of [nextPk, moving]) { try { rmrf(p); } catch {} }
    if (renamed || copied) for (const f of files) { try { rmrf(path.join(next, f)); } catch {} }
    if (made) { try { fs.rmdirSync(next); } catch {} }
    throw new Error(`Your packages are still in ${old}. ${e.message}`);
  }
  // From here the new folder is the one in use, whatever happens to the leftovers.
  log('Packages are now saved in ' + next);
  setDataPaths(next);
  MissingDataDir = '';
  Stray = null;
  try {
    initDataDir();
    writeText(RunFile, JSON.stringify({ pid: process.pid, port: Port }));
  } catch (e) { log(`Setting up ${next}: ${e.message}`); }
  try { rmrf(oldRun); } catch {}
  let left = false;
  if (move) {
    for (const p of [oldPk, oldWork, ...[...files, 'server.log', 'server-previous.log'].map((f) => path.join(old, f))]) {
      try { rmrf(p); } catch (e) { left = true; log(`Could not remove ${p}: ${e.message}`); }
    }
    try { fs.rmdirSync(old); } catch {}   // only when it's empty
  }
  return left;
}
// The Mac's own folder picker. Resolves to '' when it's cancelled.
function pickFolder() {
  if (!IS_MAC) return Promise.reject(new Error("The folder picker isn't available. Type the folder's path instead."));
  return new Promise((resolve) => {
    const c = spawn('osascript', ['-e', 'POSIX path of (choose folder with prompt "Where should HQR Metadata Mover save your packages?")']);
    let out = '';
    c.stdout.setEncoding('utf8').on('data', (d) => { out += d; });
    c.on('error', () => resolve(''));
    c.on('close', () => resolve(out.trim()));
  });
}

// ---------- opening windows and links ----------
function detached(cmd, args) {
  try {
    const c = spawn(cmd, args, { detached: true, stdio: 'ignore', windowsHide: true });
    c.on('error', () => {});
    c.unref();
    return true;
  } catch { return false; }
}
function openDefault(target) {
  if (IS_MAC) return detached('open', [target]);
  if (IS_WIN) return detached('rundll32', ['url.dll,FileProtocolHandler', target]);
  return detached('xdg-open', [target]);
}
function openFolder(dir) {
  if (IS_MAC) return detached('open', [dir]);
  if (IS_WIN) return detached('explorer.exe', [dir]);
  return detached('xdg-open', [dir]);
}
// Chrome or Edge can show a page as its own app window (no tabs, no address bar).
function findAppBrowser() {
  if (IS_MAC) {
    for (const app of ['Google Chrome', 'Microsoft Edge', 'Brave Browser', 'Chromium']) {
      if (exists(`/Applications/${app}.app`) || exists(path.join(os.homedir(), 'Applications', `${app}.app`))) return { mac: app };
    }
    return null;
  }
  const cands = IS_WIN
    ? [path.join(process.env.ProgramFiles || '', 'Google/Chrome/Application/chrome.exe'),
       path.join(process.env['ProgramFiles(x86)'] || '', 'Google/Chrome/Application/chrome.exe'),
       path.join(process.env.LOCALAPPDATA || '', 'Google/Chrome/Application/chrome.exe'),
       path.join(process.env['ProgramFiles(x86)'] || '', 'Microsoft/Edge/Application/msedge.exe'),
       path.join(process.env.ProgramFiles || '', 'Microsoft/Edge/Application/msedge.exe')]
    : ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser', '/usr/bin/microsoft-edge'];
  const p = cands.find((c) => c && exists(c));
  return p ? { exe: p } : null;
}
function openAppWindow(url) {
  if (NoBrowser) return;
  const b = findAppBrowser();
  if (!b) { openDefault(url); return; }
  // A private browser profile just for this window keeps it out of the person's tabs and sign-ins.
  let profileDir = path.join(Root, 'browser-profile');
  try { mkdirp(profileDir); } catch { profileDir = path.join(os.tmpdir(), AppName.replace(/ /g, '-') + '-profile'); mkdirp(profileDir); }
  const flags = [`--app=${url}`, '--window-size=1400,940', `--user-data-dir=${profileDir}`,
    '--no-first-run', '--no-default-browser-check', '--disable-sync'];
  if (b.mac) detached('open', ['-na', b.mac, '--args', ...flags]);
  else detached(b.exe, flags);
}

// ---------- responses ----------
function sendResponse(res, code, type, text) {
  const bytes = Buffer.from(text, 'utf8');
  res.writeHead(code, { 'Content-Type': `${type}; charset=utf-8`, 'Cache-Control': 'no-store', 'Content-Length': bytes.length });
  res.end(bytes);
}
const sendJson = (res, obj, code = 200) => sendResponse(res, code, 'application/json', JSON.stringify(obj));

function readBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

// ---------- routes ----------
let running = true;
let lastSeen = Date.now();
// How long since any open window was last used, in milliseconds (leaving one out, if asked). Windows check in every
// 30 seconds, or every minute in the background; one not heard from for 3 minutes is closed.
const Windows = new Map();
function idleMs(except) {
  const now = Date.now();
  let least = 1e12;
  for (const [k, w] of Windows) {
    if (now - w.seen > 180000) { Windows.delete(k); continue; }
    if (k !== except) least = Math.min(least, now - w.used);
  }
  return Math.max(0, least);
}

async function handleRequest(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const p = url.pathname;
  const host = String(req.headers.host || '');
  if (host !== `localhost:${Port}` && host !== `127.0.0.1:${Port}`) { sendResponse(res, 403, 'text/plain', 'Forbidden'); return; }
  if (p === '/' || p === '/index.html') {
    // --demo: send the page to its demo mode, where it answers every API call itself.
    if (Demo && !url.searchParams.has('demo')) { res.writeHead(302, { Location: '/?demo', 'Cache-Control': 'no-store' }); res.end(); return; }
    sendResponse(res, 200, 'text/html', readText(path.join(Root, 'index.html')).split('{{TOKEN}}').join(Token));
    return;
  }
  if (!p.startsWith('/api/')) { sendResponse(res, 404, 'text/plain', 'Not found'); return; }
  if (req.headers['x-token'] !== Token) { sendJson(res, { error: 'Forbidden' }, 403); return; }

  let b = {};
  const text = await readBody(req);
  if (text) b = JSON.parse(text);

  switch (p) {
    case '/api/health': {
      const stale = fs.statSync(fileURLToPath(import.meta.url)).mtimeMs > StartedAt;
      // Not there at the start? Look again, so installing the Salesforce CLI doesn't need a restart.
      if (!SfPath) await connectSf();
      sendJson(res, { sf: !!SfPath, sfPath: SfPath, sfVersion: SfVersion, packagesDir: PkgRoot, dataDir: DataDir, version: Version, stale,
        dataDirFixed: DataDirFixed, missingDataDir: MissingDataDir, missingWhy: MissingWhy, stray: Stray, pickFolder: IS_MAC });
      return;
    }
    case '/api/orgs': {
      const r = await invokeSf(['org', 'list', '--json'], 120);
      sendJson(res, { raw: r.out, err: r.err });
      return;
    }
    case '/api/login': {
      const alias = assertMatch(b.alias, /^[\w.\-]{1,60}$/, 'alias');
      const instanceUrl = assertMatch(b.instanceUrl, /^https:\/\/[\w.\-]+(:\d+)?\/?$/, 'login URL');
      const r = await invokeSf(['org', 'login', 'web', '--alias', alias, '--instance-url', instanceUrl, '--json'], 600);
      sendJson(res, { raw: r.out, err: r.err });
      return;
    }
    case '/api/alias': {
      // Renames a connected org's alias in the Salesforce CLI (an empty alias just removes the old one).
      const org = assertOrg(b.org);
      let alias = String(b.alias || '');
      if (alias) alias = assertMatch(alias, /^[\w.\-]{1,60}$/, 'alias');
      let old = String(b.old || '');
      if (old) old = assertMatch(old, /^[\w.\-]{1,60}$/, 'alias');
      let r = null;
      if (alias) r = await invokeSf(['alias', 'set', `${alias}=${org}`, '--json'], 120);
      if (old && old !== alias) { const u = await invokeSf(['alias', 'unset', old, '--json'], 120); if (!r) r = u; }
      sendJson(res, { raw: r ? r.out : '', err: r ? r.err : '' });
      return;
    }
    case '/api/logout': {
      const org = assertOrg(b.org);
      const r = await invokeSf(['org', 'logout', '--target-org', org, '--no-prompt', '--json'], 120);
      Sessions.delete(org);
      sendJson(res, { raw: r.out, err: r.err });
      return;
    }
    case '/api/orginfo': {
      const org = assertOrg(b.org);
      const s = await getOrgSession(org, true);
      const versions = await getOrgJson(org, '/services/data/');
      const ver = Math.max(...versions.map((v) => parseFloat(v.version))).toFixed(1);
      const q = encodeURIComponent('SELECT Name, IsSandbox, OrganizationType FROM Organization');
      const o = (await getOrgJson(org, `/services/data/v${ver}/query?q=${q}`)).records[0];
      const uq = encodeURIComponent("SELECT Name FROM User WHERE Username = '" + String(s.Username).replace(/'/g, "\\'") + "'");
      const u = (await getOrgJson(org, `/services/data/v${ver}/query?q=${uq}`)).records;
      sendJson(res, {
        org, apiVersion: ver, instanceUrl: s.Url, username: s.Username,
        name: o.Name, isSandbox: !!o.IsSandbox, orgType: o.OrganizationType,
        userFullName: u.length ? u[0].Name : ''
      });
      return;
    }
    case '/api/sandboxinfo': {
      const sandbox = assertOrg(b.sandbox);
      const parent = assertOrg(b.parent);
      const ver = assertVersion(b.apiVersion);
      sendJson(res, await getSandboxRefresh(sandbox, parent, ver));
      return;
    }
    case '/api/listmetadata': {
      const org = assertOrg(b.org);
      const ver = assertVersion(b.apiVersion);
      const qs = (b.queries || []).map((q) => {
        const t = assertMatch(q.type, /^[A-Za-z][A-Za-z0-9]{1,79}$/, 'metadata type');
        const folder = q.folder ? '<met:folder>' + xmlEscape(String(q.folder)) + '</met:folder>' : '';
        return `<met:queries>${folder}<met:type>${t}</met:type></met:queries>`;
      });
      const envelope = '<?xml version="1.0" encoding="UTF-8"?>' +
        '<soapenv:Envelope xmlns:soapenv="http://schemas.xmlsoap.org/soap/envelope/" xmlns:met="http://soap.sforce.com/2006/04/metadata">' +
        '<soapenv:Header><met:SessionHeader><met:sessionId>{{SESSION}}</met:sessionId></met:SessionHeader></soapenv:Header>' +
        '<soapenv:Body><met:listMetadata>' + qs.join('') + `<met:asOfVersion>${ver}</met:asOfVersion></met:listMetadata></soapenv:Body></soapenv:Envelope>`;
      const r = await invokeOrgApi(org, 'POST', `/services/Soap/m/${ver}`, envelope, 'text/xml; charset=utf-8', true);
      sendResponse(res, 200, 'text/xml', r.body);
      return;
    }
    case '/api/retrieve': {
      const org = assertOrg(b.org);
      const name = assertPkgName(b.name);
      const dir = path.join(PkgRoot, name);
      for (const sub of ['retrieved', 'contents']) rmrf(path.join(dir, sub));
      mkdirp(dir);
      const manifest = path.join(dir, 'package.xml');
      writeText(manifest, String(b.packageXml));
      const meta = {
        name, sourceOrg: org, sourceLabel: String(b.sourceLabel || ''), apiVersion: String(b.apiVersion || ''),
        components: Number(b.count) || 0, note: String(b.note || ''), created: new Date().toISOString()
      };
      writeText(path.join(dir, 'meta.json'), JSON.stringify(meta));
      const r = await invokeSf(['project', 'retrieve', 'start', '--manifest', manifest, '--target-metadata-dir', path.join(dir, 'retrieved'),
        '--zip-file-name', 'unpackaged.zip', '--target-org', org, '--wait', '60', '--json'], 3900);
      const zip = getPackageZip(name);
      let missingResources = [];
      if (zip) {
        try { unzip(zip, path.join(dir, 'contents')); } catch (e) { log('Could not unzip for browsing: ' + e.message); }
        try { missingResources = findMissingSiteResources(path.join(dir, 'contents')); } catch (e) { log("Could not check the site's static resources: " + e.message); }
      }
      sendJson(res, { ok: !!zip, zip, dir, raw: r.out, err: r.err, missingResources });
      return;
    }
    case '/api/tests': {
      // The org's own test classes (managed-package tests can't be picked for RunSpecifiedTests), plus the package's
      // test classes, which may not be in the org yet. Only names and mentions go back to the page, not the code.
      const org = assertOrg(b.org);
      const ver = assertVersion(b.apiVersion);
      const names = (b.names || []).slice(0, 500).map((n) => assertMatch(n, /^\w{1,80}$/, 'class name'));
      const tests = new Map();
      let scanned = 0;
      let next = `/services/data/v${ver}/query?q=` +
        encodeURIComponent("SELECT Name, Body FROM ApexClass WHERE NamespacePrefix = null AND Status = 'Active' ORDER BY Name");
      while (next) {
        const j = await getOrgJson(org, next);
        for (const c of j.records || []) {
          scanned++;
          if (isTestClass(c.Body)) tests.set(c.Name.toLowerCase(), { name: c.Name, inOrg: true, inPackage: false, mentions: testMentions(c.Body, names, c.Name) });
        }
        next = j.done ? null : j.nextRecordsUrl;
      }
      if (b.pkg) {
        const dir = path.join(PkgRoot, assertPkgName(b.pkg), 'contents');
        const files = exists(dir) ? walk(dir).filter((f) => f.endsWith('.cls') && path.basename(path.dirname(f)) === 'classes') : [];
        for (const f of files) {
          const body = readText(f);
          if (!isTestClass(body)) continue;
          const n = path.basename(f, '.cls');
          tests.set(n.toLowerCase(), { name: n, inOrg: tests.has(n.toLowerCase()), inPackage: true, mentions: testMentions(body, names, n) });
        }
      }
      sendJson(res, { tests: [...tests.values()].sort((x, y) => x.name.localeCompare(y.name)), scanned });
      return;
    }
    case '/api/deploy': {
      const org = assertOrg(b.target);
      const name = assertPkgName(b.pkg);
      const mode = assertMatch(b.mode, /^(validate|deploy|quick|rollback)$/, 'mode');
      const level = assertMatch(b.testLevel, /^(NoTestRun|RunSpecifiedTests|RunLocalTests|RunAllTestsInOrg)$/, 'test level');
      let testArgs = ['--test-level', level];
      if (level === 'RunSpecifiedTests') {
        const tests = (b.tests || []).filter(Boolean);
        if (!tests.length) throw new Error('List at least one test class for RunSpecifiedTests.');
        for (const t of tests) testArgs = testArgs.concat(['--tests', assertMatch(t, /^[\w.]{1,255}$/, 'test name')]);
      }
      let backupId = '';
      if (b.backupId) backupId = assertBackupId(b.backupId);
      let fixes = [];
      let a;
      if (mode === 'quick') {
        a = ['project', 'deploy', 'quick', '--job-id', assertJobId(b.jobId)];
      } else if (mode === 'rollback') {
        const rb = path.join(PkgRoot, name, 'backups', backupId, 'rollback');
        if (!backupId || !exists(path.join(rb, 'package.xml'))) throw new Error('That rollback point has no rollback package.');
        a = ['project', 'deploy', 'start', '--metadata-dir', rb, ...testArgs];
      } else {
        const src = await getDeploySource(name, org);
        if (!src) throw new Error(`Package '${name}' has no retrieved zip. Build it first.`);
        fixes = src.Fixes;
        for (const f of fixes) log(f);
        if (mode === 'deploy') a = ['project', 'deploy', 'start', '--metadata-dir', src.Path, ...testArgs];
        else if (level === 'NoTestRun') a = ['project', 'deploy', 'start', '--dry-run', '--metadata-dir', src.Path, ...testArgs];
        else a = ['project', 'deploy', 'validate', '--metadata-dir', src.Path, ...testArgs];
      }
      const r = await invokeSf([...a, '--target-org', org, '--async', '--json'], 600);
      let id = '';
      try { id = parseSfJson(r.out).result.id; } catch {}
      addDeployLog(name, JSON.stringify({ time: new Date().toISOString(), event: 'start', mode, target: org, testLevel: level, jobId: id, backupId }));
      sendJson(res, { raw: r.out, err: r.err, fixes });
      return;
    }
    case '/api/backup': {
      // Retrieves the package's components from the target as they are now, before a deploy changes them.
      const org = assertOrg(b.target);
      const name = assertPkgName(b.pkg);
      const manifest = path.join(PkgRoot, name, 'package.xml');
      if (!exists(manifest)) throw new Error(`Package '${name}' has no package.xml.`);
      const id = org.replace(/[^\w\-]/g, '_') + '-' + stamp();
      const bdir = path.join(PkgRoot, name, 'backups', id);
      mkdirp(bdir);
      const r = await invokeSf(['project', 'retrieve', 'start', '--manifest', manifest, '--target-metadata-dir', path.join(bdir, 'retrieved'),
        '--zip-file-name', 'backup.zip', '--target-org', org, '--wait', '60', '--json'], 3900);
      sendJson(res, { id, raw: r.out, err: r.err });
      return;
    }
    case '/api/rollback/prepare': {
      const name = assertPkgName(b.pkg);
      const id = assertBackupId(b.id);
      const bdir = path.join(PkgRoot, name, 'backups', id);
      if (!exists(bdir)) throw new Error(`Backup ${id} not found.`);
      JSON.parse(String(b.meta));
      const rb = newRollbackDir(bdir, String(b.packageXml), String(b.destructiveXml || ''));
      writeText(path.join(bdir, 'backup.json'), String(b.meta));
      sendJson(res, { ok: true, dir: rb });
      return;
    }
    case '/api/report': {
      const org = assertOrg(b.target);
      const id = assertJobId(b.jobId);
      const r = await invokeSf(['project', 'deploy', 'report', '--job-id', id, '--target-org', org, '--json'], 300);
      sendJson(res, { raw: r.out, err: r.err });
      return;
    }
    case '/api/cancel': {
      const org = assertOrg(b.target);
      const id = assertJobId(b.jobId);
      const r = await invokeSf(['project', 'deploy', 'cancel', '--job-id', id, '--target-org', org, '--async', '--json'], 300);
      sendJson(res, { raw: r.out, err: r.err });
      return;
    }
    case '/api/logdeploy': {
      const name = assertPkgName(b.pkg);
      if (exists(path.join(PkgRoot, name))) addDeployLog(name, String(b.line));
      sendJson(res, { ok: true });
      return;
    }
    case '/api/packages': {
      const read = (d, f) => { const f2 = path.join(d, f); return exists(f2) ? readText(f2) : ''; };
      const dirs = listDirs(PkgRoot)
        .map((n) => ({ n, t: fs.statSync(path.join(PkgRoot, n)).birthtimeMs }))
        .sort((x, y) => y.t - x.t);
      const list = dirs.map(({ n }) => {
        const d = path.join(PkgRoot, n);
        const backups = listDirs(path.join(d, 'backups'))
          .filter((bn) => exists(path.join(d, 'backups', bn, 'backup.json')) && exists(path.join(d, 'backups', bn, 'rollback', 'package.xml')))
          .map((bn) => readText(path.join(d, 'backups', bn, 'backup.json')));
        return {
          name: n, meta: read(d, 'meta.json'), packageXml: read(d, 'package.xml'), deploys: read(d, 'deploys.jsonl'),
          hasZip: !!getPackageZip(n), backups, archived: exists(path.join(d, 'archived.flag'))
        };
      });
      sendJson(res, { packages: list });
      return;
    }
    case '/api/templates': {
      const f = path.join(DataDir, 'templates.json');
      if (b && b.json !== undefined && b.json !== null) {
        const t = String(b.json);
        JSON.parse(t); // refuse to save anything that isn't valid JSON
        if (exists(f)) fs.copyFileSync(f, f + '.bak');
        writeText(f, t);
      }
      sendJson(res, { raw: exists(f) ? readText(f) : '[]' });
      return;
    }
    case '/api/package/archive': {
      const name = assertPkgName(b.pkg);
      const dir = path.join(PkgRoot, name);
      if (!exists(dir)) throw new Error(`Package '${name}' not found.`);
      const flag = path.join(dir, 'archived.flag');
      if (b.archived) writeText(flag, new Date().toISOString()); else rmrf(flag);
      sendJson(res, { ok: true });
      return;
    }
    case '/api/package/delete': {
      const name = assertPkgName(b.pkg);
      const dir = path.join(PkgRoot, name);
      if (!exists(dir)) throw new Error(`Package '${name}' not found.`);
      rmrf(dir);
      log('Deleted package ' + name);
      sendJson(res, { ok: true });
      return;
    }
    case '/api/open': {
      let dir = DataDir;
      if (b.pkg) dir = path.join(PkgRoot, assertPkgName(b.pkg));
      if (b.stray && Stray) dir = path.join(Stray.dir, 'packages');
      if (!exists(dir)) dir = PkgRoot;
      openFolder(dir);
      sendJson(res, { ok: true });
      return;
    }
    case '/api/pickfolder':
      sendJson(res, { path: await pickFolder() });
      return;
    case '/api/datadir': {
      // check: what would happen, for the page to confirm. Otherwise switches to the folder, moving the packages if asked.
      if (DataDirFixed) throw new Error("This copy was started with a set folder (--data-dir), so it can't be changed here.");
      if (b.strayDone) {
        if (Stray) { saveConfig({ dataDir: DataDir }); Stray = null; }
        sendJson(res, { ok: true });
        return;
      }
      const next = resolveNewDataDir(b.path);
      if (samePath(next) === samePath(path.resolve(DataDir))) {
        if (!b.check) { saveConfig({ dataDir: DataDir }); MissingDataDir = ''; }
        sendJson(res, { ok: true, same: true, dir: DataDir });
        return;
      }
      if (b.check) {
        const there = packageCount(next);
        sendJson(res, { dir: next, current: DataDir, packages: packageCount(DataDir), there, taken: !!there || exists(path.join(next, 'templates.json')) });
        return;
      }
      if (sfActive) throw new Error('The Salesforce CLI is busy. Try again when it finishes.');
      const leftovers = moveDataDir(next, !!b.move);
      sendJson(res, { ok: true, dir: DataDir, leftovers });
      return;
    }
    case '/api/ping':
      // Each open window says how long it's been unused, and hears how long the app has been, counting all of them.
      if (b.gone) Windows.delete(String(b.id));
      else if (b.id) Windows.set(String(b.id), { seen: Date.now(), used: Date.now() - (Number(b.idle) || 0) });
      sendJson(res, { ok: true, idle: idleMs('') });
      return;
    case '/api/openurl': {
      // Links open in the person's normal browser, where they're signed in to Salesforce, not in the app window.
      const u = assertMatch(b.url, /^(https?:\/\/|mailto:)[^\s"]{1,4000}$/, 'link');
      openDefault(u);
      sendJson(res, { ok: true });
      return;
    }
    case '/api/shutdown':
      // idleLimit: a window that hasn't been used for that long asks to stop. Not if another one has been.
      if (b.idleLimit && idleMs(String(b.id)) < b.idleLimit) { sendJson(res, { ok: false, idle: idleMs(String(b.id)) }); return; }
      sendJson(res, { ok: true });
      running = false;
      return;
    default:
      sendJson(res, { error: `Unknown endpoint ${p}` }, 404);
  }
}

// ---------- start ----------
async function connectSf() {
  SfPath = findSf();
  if (!SfPath) return;
  try { SfVersion = (await invokeSf(['--version'], 120)).out.trim(); } catch {}
  log('Salesforce CLI: ' + SfVersion);
}
async function main() {
  initDataDir();

  // Already running (e.g. the shortcut was clicked again)? Open that copy instead of starting a second one.
  if (exists(RunFile)) {
    try {
      const run = JSON.parse(readText(RunFile));
      const r = await fetch(`http://127.0.0.1:${run.port}/`, { signal: AbortSignal.timeout(3000) });
      if (r.status === 200 && (await r.text()).includes(AppName)) { openAppWindow(`http://127.0.0.1:${run.port}/`); process.exit(0); }
    } catch {}
  }

  await connectSf();
  if (!SfPath) {
    log('Salesforce CLI (sf) not found. Install it from https://developer.salesforce.com/tools/salesforcecli');
  }

  const server = http.createServer((req, res) => {
    handleRequest(req, res).catch((e) => {
      log('Error: ' + e.message);
      try { sendJson(res, { error: e.message }, 500); } catch {}
    }).finally(() => { lastSeen = Date.now(); });
  });

  let listening = false;
  for (let p = Port; p < Port + 10 && !listening; p++) {
    listening = await new Promise((resolve) => {
      const onErr = () => resolve(false);
      server.once('error', onErr);
      server.listen(p, '127.0.0.1', () => { server.off('error', onErr); Port = p; resolve(true); });
    });
  }
  if (!listening) { log(`Could not open a local port between ${Port} and ${Port + 9}.`); process.exit(1); }

  const url = `http://127.0.0.1:${Port}/`;
  writeText(RunFile, JSON.stringify({ pid: process.pid, port: Port }));
  log(`${AppName} ${Version} is running at ${url}  (Ctrl+C or the Stop Server button to quit)`);
  log('Packages are saved in ' + PkgRoot);
  if (MissingDataDir) log("The folder picked under Settings can't be found: " + MissingDataDir);
  openAppWindow(url);

  // The page checks in every minute. When nothing has called for this long (its window was closed), the server
  // stops on its own instead of lingering in the background. Deployments already started carry on in Salesforce.
  const idleLimit = IdleMinutes * 60 * 1000;
  let tick = Date.now();
  const finish = () => { try { rmrf(RunFile); } catch {} log('Stopped.'); process.exit(0); };
  process.on('SIGINT', finish);
  process.on('SIGTERM', finish);
  setInterval(() => {
    const now = Date.now();
    // A long gap between ticks means the computer was asleep: give the window time to check in again after waking.
    if (now - tick > 60000) lastSeen = now;
    tick = now;
    if (!running) { server.close(); finish(); }
    if (now - lastSeen > idleLimit) { log(`No window open for ${IdleMinutes} min; stopping.`); finish(); }
  }, 500);
}

main().catch((e) => { log('Fatal: ' + e.message); process.exit(1); });
