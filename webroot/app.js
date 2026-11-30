'use strict';

const MODDIR = '/data/adb/modules/pixelfont';
const CLI = `sh ${MODDIR}/pixelfont.sh`;
const $ = (id) => document.getElementById(id);

/* ------------------------------------------------------------ Dafont themes */
// Verified against dafont.com (theme.php?cat=N).
const THEMES = [
  ['Popular', [['top', 'Top'], ['new', 'New fonts'], ['bitmap', 'Pixel, bitmap']]],
  ['Fancy', [[101, 'Cartoon'], [102, 'Comic'], [103, 'Groovy'], [104, 'Old School'], [105, 'Curly'], [106, 'Western'], [107, 'Eroded'], [108, 'Distorted'], [109, 'Destroy'], [110, 'Horror'], [111, 'Fire, Ice'], [112, 'Decorative'], [113, 'Typewriter'], [114, 'Stencil, Army'], [115, 'Retro'], [116, 'Initials'], [117, 'Grid'], [118, 'Various']]],
  ['Foreign look', [[201, 'Chinese, Jpn'], [202, 'Arabic'], [203, 'Mexican'], [204, 'Roman, Greek'], [205, 'Russian'], [206, 'Various']]],
  ['Techno', [[301, 'Square'], [302, 'LCD'], [303, 'Sci-fi'], [304, 'Various']]],
  ['Gothic', [[401, 'Medieval'], [402, 'Modern'], [403, 'Celtic'], [404, 'Initials'], [405, 'Various']]],
  ['Basic', [[501, 'Sans serif'], [502, 'Serif'], [503, 'Fixed width'], [504, 'Various']]],
  ['Script', [[601, 'Calligraphy'], [602, 'School'], [603, 'Handwritten'], [604, 'Brush'], [605, 'Trash'], [606, 'Graffiti'], [607, 'Old School'], [608, 'Various']]],
  ['Dingbats (symbols, not for text)', [[701, 'Alien'], [702, 'Animals'], [703, 'Asian'], [704, 'Ancient'], [705, 'Runes, Elvish'], [706, 'Esoteric'], [707, 'Fantastic'], [708, 'Horror'], [709, 'Games'], [710, 'Shapes'], [711, 'Bar Code'], [712, 'Nature'], [713, 'Sport'], [714, 'Heads'], [715, 'Kids'], [716, 'TV, Movie'], [717, 'Logos'], [718, 'Sexy'], [719, 'Army'], [720, 'Music'], [721, 'Various']]],
  ['Holiday', [[801, 'Valentine'], [802, 'Easter'], [803, 'Halloween'], [804, 'Christmas'], [805, 'Various']]],
];

/* ------------------------------------------------------------ shell bridge */

let cbSeq = 0;
function exec(cmd) {
  return new Promise((resolve) => {
    if (typeof ksu === 'undefined' || !ksu.exec) {
      resolve({ errno: -1, stdout: '', stderr: 'No root WebUI bridge found. Open this page from KernelSU, APatch, WebUI X or KSUWebUIStandalone.' });
      return;
    }
    const name = `__pf_cb_${Date.now()}_${cbSeq++}`;
    window[name] = (errno, stdout, stderr) => {
      delete window[name];
      resolve({ errno, stdout, stderr });
    };
    try {
      ksu.exec(cmd, '{}', name);
    } catch (e) {
      delete window[name];
      resolve({ errno: -1, stdout: '', stderr: String(e) });
    }
  });
}

const shq = (s) => `'${String(s).replace(/'/g, `'\\''`)}'`;

async function pf(...args) {
  const r = await exec(`${CLI} ${args.map(shq).join(' ')}`);
  let data;
  try {
    data = JSON.parse(r.stdout.trim());
  } catch (_) {
    throw new Error((r.stderr || r.stdout || 'No response from the module').trim().slice(0, 300));
  }
  if (data && data.ok === false) throw new Error(data.error || 'Unknown error');
  return data;
}

/* ------------------------------------------------------------------- ui bits */

let toastTimer;
function toast(msg) {
  const t = $('toast');
  t.textContent = msg;
  t.classList.remove('hidden');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.add('hidden'), 3500);
}

// Long-running user actions (download/apply). Temp cleanup waits until they finish.
let activeOps = 0;
async function busy(text, fn) {
  $('busyText').textContent = text;
  $('busy').classList.remove('hidden');
  activeOps++;
  try {
    return await fn();
  } catch (e) {
    toast(e.message || String(e));
    return null;
  } finally {
    activeOps--;
    $('busy').classList.add('hidden');
    if (cleanupWanted && activeOps === 0) cleanupTemp();
  }
}

function el(tag, attrs = {}, ...children) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k === 'class') n.className = v;
    else if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v);
  }
  for (const c of children) if (c != null && c !== false) n.append(c);
  return n;
}

function decodeEntities(s) {
  const t = document.createElement('textarea');
  t.innerHTML = s;
  return t.value;
}

const fmtSize = (b) => (b > 1048576 ? `${(b / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`);
const fmtKB = (kb) => (kb >= 1024 ? `${(kb / 1024).toFixed(1)} MB` : `${kb} KB`);

/* ----------------------------------------------------------------- settings */

const settings = { theme: 'system', sample: 'The quick brown fox', size: 28, live: true };
try { settings.theme = localStorage.getItem('pf_theme') || 'system'; } catch (_) { /* no storage */ }
const sample = () => settings.sample.trim() || 'The quick brown fox';

function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (_) {} }

function applyTheme(theme) {
  settings.theme = theme;
  if (theme === 'system') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = theme;
  document.querySelectorAll('.theme-opt').forEach((b) => b.classList.toggle('selected', b.dataset.theme === theme));
  lsSet('pf_theme', theme);
}

function applyPreviewSettings() {
  document.documentElement.style.setProperty('--preview-size', `${settings.size}px`);
  $('sizeValue').textContent = settings.size;
  document.querySelectorAll('.live-sample').forEach((n) => { n.textContent = sample(); });
}

function saveSetting(key, value) {
  pf('config-set', key, String(value)).catch(() => {});
}

async function loadSettings() {
  try {
    const c = await pf('config');
    if (c.theme) applyTheme(c.theme);
    if (c.sample) settings.sample = c.sample;
    if (c.size && +c.size >= 18 && +c.size <= 44) settings.size = +c.size;
    if (c.live) settings.live = c.live !== 'off';
    if (c.notice_umount === 'dismissed') $('umountNotice').classList.add('hidden');
  } catch (_) { /* defaults */ }
  if (!document.querySelector('.theme-opt.selected')) applyTheme(settings.theme);
  $('sampleInput').value = settings.sample;
  $('sizeInput').value = settings.size;
  $('liveToggle').checked = settings.live;
  applyPreviewSettings();
}

/* ----------------------------------------------------------- temp cleanup */
// Preview downloads and extracted fonts are deleted whenever the app is left
// (switched away from, closed or reloaded) and once on start, in case the app
// was killed. Font previews already rendered stay in memory, not on disk.

let cleanupWanted = false;
function cleanupTemp() {
  if (activeOps > 0) { cleanupWanted = true; return Promise.resolve(); }
  cleanupWanted = false;
  return exec(`${CLI} cleanup`);
}

/* ------------------------------------------------------------------- status */

let status = null;

const roleById = (id) => (status && status.roles ? status.roles.find((r) => r.id === id) : null);

async function refreshStatus() {
  try {
    status = await pf('status');
  } catch (e) {
    $('currentFont').textContent = 'Unavailable';
    $('statusHint').textContent = e.message;
    $('device').textContent = 'Root bridge not available';
    return;
  }
  $('device').textContent = `${status.model || status.device} · Android ${status.android} · ${status.root}`;
  const all = roleById('all');
  const custom = status.roles.filter((r) => r.id !== 'all' && r.font);
  $('currentFont').textContent = all.fontName || (custom.length ? 'Custom fonts' : 'Default system font');
  $('statusHint').textContent = custom.length
    ? `Plus a different font for ${custom.map((r) => r.label).join(', ')}`
    : (all.font ? 'Used everywhere' : 'Pick a font below, then choose where to use it');
  $('pendingBox').classList.toggle('hidden', !status.pending);
  $('resetBtn').disabled = !status.roles.some((r) => r.font || r.booted);
  renderAreas();
  $('aboutVersion').textContent = status.version || '?';
  $('aboutRoot').textContent = status.root;
  $('aboutDevice').textContent = `${status.model} (${status.device}), Android ${status.android}`;
}

// One row per area of the system that can have its own font.
function renderAreas() {
  const all = roleById('all');
  const rows = status.roles.filter((r) => r.id === 'all' || r.targets > 0).map((r) => {
    let value;
    if (r.font) value = el('span', {}, r.fontName);
    else if (r.id === 'all') value = el('span', { class: 'inherit' }, 'Default');
    else value = el('span', { class: 'inherit' }, all.font ? 'Same as Everywhere' : 'Default');
    const changed = r.font !== r.booted;
    return el('div', { class: 'area-row' },
      el('div', { class: 'area-label' }, r.label, el('small', {}, `${r.targets} font file${r.targets === 1 ? '' : 's'}`)),
      el('div', { class: 'area-value' },
        el('div', {}, value, changed ? el('span', { class: 'soon' }, 'after reboot') : null),
        r.font ? el('button', {
          class: 'x-btn',
          title: r.id === 'all' ? 'Back to the default font' : 'Use the Everywhere font here',
          'aria-label': `Clear the ${r.label} font`,
          onclick: async () => {
            const res = await busy('Updating…', () => pf('unset', r.id));
            if (res) { await refreshStatus(); loadLibrary(); }
          },
        }, '✕') : null,
      ),
    );
  });
  $('areas').replaceChildren(...rows);
}

// Asks where a font should be used. Resolves to a role id, or null if cancelled.
function pickArea(fontName) {
  return new Promise((resolve) => {
    const close = (role) => {
      $('areaDialog').classList.add('hidden');
      $('areaBackdrop').classList.add('hidden');
      resolve(role);
    };
    $('areaTitle').textContent = `Use “${fontName}” for…`;
    const roles = status && status.roles ? status.roles.filter((r) => r.id === 'all' || r.targets > 0) : [{ id: 'all', label: 'Everywhere', desc: '' }];
    $('areaList').replaceChildren(...roles.map((r) => el('button', { class: `area-opt${r.id === 'all' ? ' main' : ''}`, onclick: () => close(r.id) },
      el('b', {}, r.label),
      r.desc ? el('small', {}, r.desc) : null,
      r.fontName ? el('span', { class: 'now' }, `Now: ${r.fontName}`) : null,
    )));
    $('areaCancel').onclick = () => close(null);
    $('areaBackdrop').onclick = () => close(null);
    $('areaDialog').classList.remove('hidden');
    $('areaBackdrop').classList.remove('hidden');
  });
}

async function applyFont(id, role) {
  const r = await busy('Setting font…', () => pf('apply', id, role));
  if (!r) return;
  await refreshStatus();
  loadLibrary();
  const area = roleById(role);
  toast(`Font set for ${area ? area.label : role} (${r.targets} files). Reboot to see it.`);
}

/* ------------------------------------------------------- live font previews */

const WEIGHT_NAMES = { 100: 'Thin', 200: 'ExtraLight', 300: 'Light', 400: 'Regular', 500: 'Medium', 600: 'SemiBold', 700: 'Bold', 800: 'ExtraBold', 900: 'Black' };
const weightName = (w) => WEIGHT_NAMES[Math.min(900, Math.max(100, Math.round(w / 100) * 100))];
let faceSeq = 0;

function weightSummary(files) {
  if (files.some((f) => f.variable)) return { multi: true, text: 'Variable: all weights' };
  const weights = [...new Set(files.map((f) => f.weight))];
  const italic = files.some((f) => f.italic);
  if (weights.length > 1) return { multi: true, text: `${weights.length} weights${italic ? ' + italic' : ''}` };
  return { multi: false, text: `Single weight${italic ? ' + italic' : ''}` };
}

// Fonts are loaded by URL from the WebUI folder (the WebView fetches them off the
// UI thread). Older/other WebUI hosts that can't serve them get base64 instead.
async function loadFace(f) {
  let src;
  if (f.url) src = `url("${f.url}")`;
  else if (f.data) src = `url(data:${f.mime};base64,${f.data})`;
  else return null;
  const family = `pfw_${faceSeq++}`;
  const face = new FontFace(family, src, {
    weight: f.variable ? '1 1000' : String(f.weight),
    style: f.italic ? 'italic' : 'normal',
  });
  try {
    await face.load();
    document.fonts.add(face);
    return family;
  } catch (_) {
    return null;
  }
}

const faceStyle = (family, weight, italic) => `font-family:'${family}',sans-serif;font-weight:${weight};font-style:${italic ? 'italic' : 'normal'}`;

// Loaded fonts per card source (e.g. ["dafont","moduley"]), so cards re-rendered
// after a tab switch or a new page show instantly without asking the shell again.
const faceCache = new Map();
const forgetLibraryFaces = () => { for (const k of faceCache.keys()) if (k.startsWith('["lib"')) faceCache.delete(k); };

async function loadFaces(key, files) {
  const faces = [];
  for (const f of files) {
    const family = await loadFace(f);
    if (family) faces.push({ file: f.file, weight: f.weight, italic: f.italic, variable: f.variable, family });
  }
  if (!faces.length) throw new Error(files.some((f) => f.url) ? 'URLFAIL' : 'Font could not be rendered');
  faceCache.set(key, faces);
  return faces;
}

// Renders the font itself in the card: a big sample line in the regular face and
// one chip per weight, each drawn in that weight.
function drawFaces(card, faces) {
  const regular = faces.reduce((best, f) => {
    const score = (x) => Math.abs(x.weight - 400) + (x.italic ? 1000 : 0) - (x.variable ? 1 : 0);
    return score(f) < score(best) ? f : best;
  });
  const sum = weightSummary(faces);
  // Fonts that ship width variants (Condensed, Wide…) have several files with the same
  // weight; label those by the part of the filename that differs.
  const stems = faces.map((f) => f.file.replace(/\.[a-z]+$/i, ''));
  let prefix = stems.length > 1 ? stems[0] : '';
  for (const st of stems) while (prefix && !st.startsWith(prefix)) prefix = prefix.slice(0, -1);
  const key = (f) => `${f.weight}|${f.italic}`;
  const dupes = new Map();
  faces.forEach((f) => dupes.set(key(f), (dupes.get(key(f)) || 0) + 1));
  const chips = [];
  faces.forEach((f, i) => {
    if (f.variable) {
      for (const w of [300, 400, 700, 900]) {
        chips.push(el('span', { class: 'wchip', style: faceStyle(f.family, w, f.italic) }, `${weightName(w)}${f.italic ? ' Italic' : ''}`));
      }
      return;
    }
    let label = `${weightName(f.weight)}${f.italic ? ' Italic' : ''}`;
    if (dupes.get(key(f)) > 1) label = stems[i].slice(prefix.length).replace(/[_-]+/g, ' ').trim() || stems[i];
    chips.push(el('span', { class: 'wchip', style: faceStyle(f.family, f.weight, f.italic), title: f.file }, label));
  });
  card.querySelector('.fpreview').replaceChildren(
    el('div', { class: 'live-sample', style: faceStyle(regular.family, regular.variable ? 400 : regular.weight, regular.italic) }, sample()),
  );
  card.querySelector('.weights').replaceChildren(
    el('span', { class: `wsum ${sum.multi ? 'multi' : 'single'}`, title: sum.multi ? '' : 'Bold text in the system will look the same as regular text' }, sum.text),
    ...chips,
  );
  card.dataset.state = 'done';
}

function failCard(card, e) {
  card.dataset.state = 'failed';
  card.querySelectorAll('.shimmer').forEach((n) => n.remove());
  const w = card.querySelector('.weights');
  if (!w.childElementCount) w.replaceChildren(el('span', { class: 'fnote' }, `Preview unavailable: ${e.message}`));
}

async function handleResult(card, res) {
  const key = card.dataset.inspect;
  try {
    if (!res || !res.ok) throw new Error((res && res.error) || 'No result');
    let faces;
    try {
      faces = await loadFaces(key, res.files);
    } catch (e) {
      if (e.message !== 'URLFAIL') throw e;
      const r2 = await pf('inspect', ...JSON.parse(key), 'b64');
      faces = await loadFaces(key, r2.files);
    }
    drawFaces(card, faces);
  } catch (e) {
    failCard(card, e);
  }
}

// Lazy loader: cards that scroll into view are previewed in batches, one root
// shell call per batch (each call is expensive on Android).
const queue = [];
let batches = 0;
const BATCH_SIZE = 4;
const MAX_BATCHES = 2;

function pump() {
  while (batches < MAX_BATCHES && queue.length) {
    const todo = [];
    while (todo.length < BATCH_SIZE && queue.length) {
      const card = queue.shift();
      if (!card.isConnected || card.dataset.state !== 'queued') continue;
      const cached = faceCache.get(card.dataset.inspect);
      if (cached) drawFaces(card, cached);
      else todo.push(card);
    }
    if (!todo.length) continue;
    batches++;
    todo.forEach((card) => {
      card.dataset.state = 'loading';
      card.querySelector('.fpreview').append(el('div', { class: 'shimmer' }));
    });
    const args = todo.flatMap((card) => JSON.parse(card.dataset.inspect));
    pf('inspect-many', ...args)
      .then((r) => Promise.all(todo.map((card, i) => handleResult(card, r.results[i]))))
      .catch((e) => todo.forEach((card) => failCard(card, e)))
      .finally(() => { batches--; pump(); });
  }
}

const observer = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    const card = e.target;
    observer.unobserve(card);
    const needsDownload = card.dataset.inspect.startsWith('["dafont"');
    if (card.dataset.state === 'idle' && (settings.live || !needsDownload)) {
      card.dataset.state = 'queued';
      queue.push(card);
    }
  }
  pump();
}, { rootMargin: '400px 0px' });

function watchCard(card) {
  const cached = faceCache.get(card.dataset.inspect);
  if (cached) { drawFaces(card, cached); return; }
  card.dataset.state = 'idle';
  observer.observe(card);
}

// After a cleanup (leaving the app) half-finished previews lost their files: retry them.
function rewatchUnfinished() {
  document.querySelectorAll('.fcard[data-inspect]').forEach((card) => {
    if (card.dataset.state === 'failed' || card.dataset.state === 'idle') {
      card.querySelector('.weights').replaceChildren();
      watchCard(card);
    }
  });
}

/* ------------------------------------------------------------------- browse */

const browse = { kind: 'top', arg: '', page: 0, pages: 0, loading: false, seq: 0, label: 'Top', seen: new Set() };

function fillThemeSelect() {
  const sel = $('themeSelect');
  for (const [group, items] of THEMES) {
    const og = el('optgroup', { label: group });
    for (const [v, label] of items) og.append(el('option', { value: typeof v === 'number' ? `theme:${v}` : v }, label));
    sel.append(og);
  }
  sel.value = 'top';
}

function startListing(kind, arg, label) {
  Object.assign(browse, { kind, arg, label, page: 0, pages: 0, loading: false });
  goToPage(1, false);
}

function updateListInfo() {
  const info = $('listInfo');
  const parts = [];
  if (browse.kind === 'search') {
    parts.push(el('span', {}, `Results for “${browse.label}”`));
    parts.push(el('button', { class: 'chip-clear', onclick: clearSearch }, 'Clear ✕'));
  }
  if (browse.page) parts.push(el('span', {}, `Page ${browse.page} of ${browse.pages}`));
  info.replaceChildren(...parts);
  renderPager();
}

// ‹ › page arrows under the list (plus first / last page)
function renderPager() {
  const pager = $('pager');
  if (!browse.page || browse.pages <= 1) { pager.classList.add('hidden'); return; }
  const btn = (label, page, title) => el('button', {
    class: 'pg-btn', title, 'aria-label': title,
    disabled: browse.loading || page < 1 || page > browse.pages || page === browse.page ? 'disabled' : null,
    onclick: () => goToPage(page, true),
  }, label);
  pager.replaceChildren(
    btn('«', 1, 'First page'),
    btn('‹', browse.page - 1, 'Previous page'),
    el('span', { class: 'pg-label' }, `${browse.page} / ${browse.pages}`),
    btn('›', browse.page + 1, 'Next page'),
    btn('»', browse.pages, 'Last page'),
  );
  pager.classList.remove('hidden');
}

function clearSearch() {
  $('searchInput').value = '';
  onThemeChange();
}

async function goToPage(page, scroll) {
  const seq = ++browse.seq;
  browse.loading = true;
  queue.length = 0;
  const box = $('results');
  box.replaceChildren();
  $('listLoading').classList.remove('hidden');
  renderPager();
  if (scroll) $('tab-browse').scrollIntoView({ block: 'start' });
  const args = browse.kind === 'theme' ? ['theme', browse.arg, String(page)]
    : browse.kind === 'search' ? ['search', browse.arg, String(page)]
      : [browse.kind, String(page)];
  let res = null;
  let err = null;
  try {
    res = await pf('browse', ...args);
  } catch (e) {
    err = e;
  }
  if (seq !== browse.seq) return; // a newer request replaced this one
  browse.loading = false;
  $('listLoading').classList.add('hidden');
  if (err) {
    box.replaceChildren(el('div', { class: 'empty' }, `Couldn't load fonts from Dafont. ${err.message}`));
    renderPager();
    return;
  }
  browse.page = res.page;
  browse.pages = Math.max(res.page, res.pages);
  if (!res.fonts.length) box.replaceChildren(el('div', { class: 'empty' }, 'No fonts found.'));
  res.fonts.forEach((f) => {
    const card = dafontCard(f);
    box.append(card);
    watchCard(card);
  });
  updateListInfo();
}

function dafontCard(f) {
  const name = decodeEntities(f.name);
  const author = decodeEntities(f.author || '');
  const license = decodeEntities(f.license || '');
  const free = /100% free|public domain|ofl|gpl/i.test(license);
  const preview = el('div', { class: 'fpreview' });
  if (f.preview) {
    const img = el('img', { alt: name, loading: 'lazy', src: f.preview, referrerpolicy: 'no-referrer' });
    img.addEventListener('error', () => img.remove());
    preview.append(img);
  }
  const card = el('div', { class: 'fcard', 'data-inspect': JSON.stringify(['dafont', f.slug]) },
    el('div', { class: 'fhead' },
      el('div', {},
        el('div', { class: 'ftitle' }, name),
        author ? el('div', { class: 'fmeta' }, `by ${author}`) : null,
      ),
      license ? el('span', { class: `lic${free ? ' free' : ''}` }, license) : null,
    ),
    preview,
    el('div', { class: 'weights' }),
    el('div', { class: 'factions' },
      el('button', { class: 'btn primary small', onclick: () => downloadAndApply(f.slug, name) }, 'Use font…'),
      el('button', { class: 'btn tonal small', onclick: () => downloadOnly(f.slug, name) }, 'Save'),
      el('span', { class: 'fstats' }, [f.size, f.downloads && `${f.downloads} downloads`].filter(Boolean).join(' · ')),
    ),
  );
  return card;
}

function openUrl(url) {
  return pf('open', url).catch((e) => toast(e.message));
}

let returnToDownloads = false;
async function fallbackToBrowser(slug) {
  returnToDownloads = true;
  toast('Opening the download in your browser. Come back here afterwards and pick it from Downloads.');
  await openUrl(`https://dl.dafont.com/dl/?f=${slug}`);
}

async function downloadFont(slug, name) {
  return busy(`Downloading ${name}…`, async () => {
    try {
      const r = await pf('download', slug, name);
      forgetLibraryFaces();
      return r;
    } catch (e) {
      await fallbackToBrowser(slug);
      return null;
    }
  });
}

async function downloadAndApply(slug, name) {
  const role = await pickArea(name);
  if (!role) return;
  const r = await downloadFont(slug, name);
  if (r) await applyFont(r.id, role);
}

async function downloadOnly(slug, name) {
  const r = await downloadFont(slug, name);
  if (r) {
    toast(`${r.name} added to My fonts`);
    loadLibrary();
  }
}

function onThemeChange() {
  const v = $('themeSelect').value;
  const label = $('themeSelect').selectedOptions[0]?.textContent || v;
  if (v.startsWith('theme:')) startListing('theme', v.slice(6), label);
  else startListing(v, '', label);
}

/* ---------------------------------------------------------------- downloads */

async function loadDownloads() {
  const box = $('downloads');
  let list;
  try {
    list = await pf('downloads');
  } catch (e) {
    box.replaceChildren(el('div', { class: 'empty' }, e.message));
    return;
  }
  if (!list.length) {
    box.replaceChildren(el('div', { class: 'empty' }, 'No .zip, .ttf or .otf files in your Download folder yet.'));
    return;
  }
  box.replaceChildren(...list.map((f) => {
    const display = f.name.replace(/\.(zip|ttf|otf)$/i, '');
    const importIt = () => busy('Importing…', () => pf('import', f.path, display)).then((r) => { forgetLibraryFaces(); return r; });
    const card = el('div', { class: 'fcard', 'data-inspect': JSON.stringify(['file', f.path]) },
      el('div', { class: 'fhead' },
        el('div', {},
          el('div', { class: 'ftitle' }, f.name),
          el('div', { class: 'fmeta' }, `${fmtSize(f.size)} · ${new Date(f.mtime * 1000).toLocaleString()}`),
        ),
      ),
      el('div', { class: 'fpreview' }),
      el('div', { class: 'weights' }),
      el('div', { class: 'factions' },
        el('button', {
          class: 'btn primary small',
          onclick: async () => {
            const role = await pickArea(display);
            if (!role) return;
            const r = await importIt();
            if (r) await applyFont(r.id, role);
          },
        }, 'Use font…'),
        el('button', { class: 'btn tonal small', onclick: async () => { const r = await importIt(); if (r) { toast(`${r.name} added to My fonts`); loadLibrary(); } } }, 'Save'),
      ),
    );
    watchCard(card);
    return card;
  }));
}

/* ------------------------------------------------------------------ library */

async function loadLibrary() {
  const box = $('library');
  let list;
  try {
    list = await pf('library');
  } catch (e) {
    box.replaceChildren(el('div', { class: 'empty' }, e.message));
    return;
  }
  if (!list.length) {
    box.replaceChildren(el('div', { class: 'empty' }, 'No fonts yet. Find one on the Browse tab.'));
    return;
  }
  box.replaceChildren(...list.map((f) => {
    const name = decodeEntities(f.name);
    const used = f.roles || [];
    const labels = used.map((r) => (roleById(r) ? roleById(r).label : r));
    const card = el('div', { class: `fcard${used.length ? ' active' : ''}`, 'data-inspect': JSON.stringify(['lib', f.id]) },
      el('div', { class: 'fhead' },
        el('div', {},
          el('div', { class: 'ftitle' }, name),
          el('div', { class: 'fmeta' }, `${f.files.length} file${f.files.length === 1 ? '' : 's'}`),
        ),
        used.length ? el('span', { class: 'badge' }, labels.join(', ')) : null,
      ),
      el('div', { class: 'fpreview' }),
      el('div', { class: 'weights' }),
      el('div', { class: 'factions' },
        el('button', {
          class: 'btn primary small',
          onclick: async () => {
            const role = await pickArea(name);
            if (role) await applyFont(f.id, role);
          },
        }, 'Use font…'),
        used.length ? null : el('button', {
          class: 'btn danger small',
          onclick: async () => {
            const r = await busy('Deleting…', () => pf('delete', f.id));
            if (r) { forgetLibraryFaces(); loadLibrary(); }
          },
        }, 'Delete'),
      ),
    );
    watchCard(card); // library fonts are local, so they always get a live preview
    return card;
  }));
}

/* --------------------------------------------------------------- settings ui */

async function refreshStorage() {
  try {
    const s = await pf('storage');
    $('tempSize').textContent = fmtKB(s.tempKB);
    $('libSize').textContent = fmtKB(s.libraryKB);
  } catch (_) { /* ignore */ }
}

function loadAdvanced() {
  pf('log').then((r) => { $('log').textContent = r.log || '(empty)'; }).catch(() => {});
}

const CHECK_LABELS = {
  replaced: ['✓', 'Your font is in use'],
  not_replaced: ['✗', 'Should use your font but does not (another module may be overriding it, or a reboot is needed)'],
  stock: ['○', 'Targeted, but this area is set to the default font'],
  untouched: ['·', 'Not changed by PixelFont (emoji, symbols, other scripts…)'],
};
let lastCheck = null;

const APP_NAMES = {
  'com.android.systemui': 'System UI (status bar, clock, quick settings)',
  'com.google.android.apps.nexuslauncher': 'Pixel Launcher (app names)',
  'com.android.launcher3': 'Launcher (app names)',
  'com.android.settings': 'Settings',
};

// Root managers can hide module files from normal apps. System UI and the launcher
// are normal apps, so they may keep the stock font even though the files are replaced.
function hiddenFromAppsHelp(root) {
  const steps = {
    KernelSU: [
      'KernelSU removes module files from apps that don\'t have root ("Umount modules"). To let these apps see your font:',
      'Open KernelSU → Superuser → ⋮ → Show system apps.',
      'Tap System UI → App Profile → Custom → turn off "Umount modules". Do the same for Pixel Launcher (and Settings).',
      'Or turn off "Umount modules by default" in KernelSU\'s settings.',
      'Reboot.',
    ],
    APatch: [
      'APatch hides module files from apps you excluded. To let these apps see your font:',
      'Open APatch → Superuser → show system apps.',
      'For System UI and Pixel Launcher, turn off "Exclude modifications" (or the umount option).',
      'Reboot.',
    ],
    Magisk: [
      'Magisk\'s DenyList hides module files from the apps on it. To let these apps see your font:',
      'Open Magisk → Settings → Configure DenyList (show system apps).',
      'Make sure System UI and Pixel Launcher are not checked.',
      'Reboot.',
    ],
  }[root] || ['Your root manager seems to hide module files from these apps. Turn that off for System UI and your launcher, then reboot.'];
  return el('div', { class: 'warn-box' },
    el('b', {}, 'Some apps can\'t see your font'),
    el('p', {}, steps[0]),
    steps.length > 1 ? el('ol', {}, ...steps.slice(1).map((t) => el('li', {}, t))) : null,
  );
}

async function runCheck() {
  const out = $('checkOut');
  out.classList.remove('hidden');
  out.replaceChildren(el('div', { class: 'loading' }, el('div', { class: 'spinner small' }), 'Checking font files…'));
  let r;
  try {
    r = await pf('check');
  } catch (e) {
    out.replaceChildren(el('div', { class: 'check-msg' }, e.message));
    return;
  }
  lastCheck = r;
  const count = (st) => r.files.filter((f) => f.status === st).length;
  const bad = count('not_replaced');
  const msg = bad
    ? `${bad} file${bad === 1 ? '' : 's'} should use your font but don't. If you changed fonts since the last boot, reboot first. Otherwise copy this report and share it.`
    : count('replaced') ? ((r.procs || []).some((pr) => pr.stock > 0) ? 'The font files are replaced, but some apps still see the stock files (see above).' : 'Every targeted file is using your font, and the apps checked see it too.')
      : (status && status.pending ? 'Reboot to apply your font, then check again.' : 'No font is applied right now.');
  const show = (f) => f.status !== 'untouched' || $('checkAll')?.checked;
  const list = el('div', { class: 'check-list' });
  const fill = () => list.replaceChildren(...r.files.filter(show).map((f) => {
    const [mark] = CHECK_LABELS[f.status];
    return el('div', { class: f.status === 'not_replaced' ? 'bad' : '', title: CHECK_LABELS[f.status][1] },
      el('span', { class: 'st' }, mark),
      el('span', {}, `${f.path}${f.role ? `  [${f.role}]` : ''}${f.source ? `  ← ${f.source}` : ''}`));
  }));
  const allToggle = el('label', { class: 'switch-row' }, el('span', {}, 'Show all font files'), el('input', { type: 'checkbox', id: 'checkAll' }));
  const procs = r.procs || [];
  const blocked = procs.filter((pr) => pr.stock > 0);
  const procBox = procs.length ? el('div', { class: 'proc-list' },
    el('div', { class: 'proc-title' }, 'What the apps themselves see'),
    ...procs.map((pr) => el('div', { class: `proc ${pr.stock ? 'bad' : 'ok'}` },
      el('span', {}, APP_NAMES[pr.pkg] || pr.pkg),
      el('b', {}, pr.stock ? `${pr.stock} stock` : 'your font ✓'),
    )),
  ) : null;
  out.replaceChildren(
    blocked.length && !bad ? hiddenFromAppsHelp(r.root) : null,
    procBox,
    el('div', { class: 'check-sum' },
      el('span', { class: 'pill ok' }, `✓ ${count('replaced')} in use`),
      el('span', { class: `pill${bad ? ' bad' : ''}` }, `✗ ${bad} not applied`),
      el('span', { class: 'pill' }, `○ ${count('stock')} default`),
      el('span', { class: 'pill' }, `· ${count('untouched')} other`),
    ),
    el('p', { class: 'check-msg' }, msg),
    allToggle,
    list,
    el('div', { class: 'row-btns' }, el('button', { class: 'btn tonal small', onclick: copyReport }, 'Copy report')),
  );
  allToggle.querySelector('input').addEventListener('change', fill);
  fill();
}

function reportText() {
  const lines = [`PixelFont ${status?.version || ''} on ${status?.model || '?'} (${status?.device || '?'}), Android ${status?.android || '?'} (API ${status?.sdk || '?'}), ${status?.root || '?'}`];
  if (status) lines.push(`Areas: ${status.roles.map((r) => `${r.id}=${r.font || '-'} (boot: ${r.booted || '-'}, ${r.targets} files)`).join('; ')}`);
  if (lastCheck) {
    lines.push(`Check ran in ${lastCheck.namespace} namespace, ${lastCheck.mounts} font mounts`);
    (lastCheck.procs || []).forEach((pr) => lines.push(`App ${pr.pkg}: ${pr.yours} your font, ${pr.stock} stock, ${pr.mounts} font mounts`));
    lastCheck.files.forEach((f) => lines.push(`${CHECK_LABELS[f.status][0]} ${f.path}${f.role ? ` [${f.role}]` : ''}${f.source ? ` <- ${f.source}` : ''}`));
    if (lastCheck.diag) lines.push('', '--- details ---', lastCheck.diag.trim());
  }
  return lines.join('\n');
}

async function copyReport() {
  const text = reportText();
  try {
    await navigator.clipboard.writeText(text);
    toast('Report copied');
    return;
  } catch (_) { /* fall back below */ }
  const ta = el('textarea', { readonly: 'readonly', style: 'position:fixed;opacity:0' });
  ta.value = text;
  document.body.append(ta);
  ta.select();
  const ok = document.execCommand && document.execCommand('copy');
  ta.remove();
  toast(ok ? 'Report copied' : 'Could not copy. Long-press the list to select it instead.');
}

function openSettings() {
  $('settings').classList.remove('hidden');
  $('settingsBackdrop').classList.remove('hidden');
  refreshStorage();
  loadAdvanced();
}

function closeSettings() {
  $('settings').classList.add('hidden');
  $('settingsBackdrop').classList.add('hidden');
}

function slugFromLink(link) {
  let m = link.match(/[?&]f=([a-z0-9_]+)/i);
  if (m) return m[1].toLowerCase();
  m = link.match(/dafont\.com\/(?:[a-z]{2}\/)?([a-z0-9-]+)\.font/i);
  if (m) return m[1].toLowerCase().replace(/-/g, '_');
  return null;
}

/* --------------------------------------------------------------------- tabs */

const isTabVisible = (name) => !$(`tab-${name}`).classList.contains('hidden');

function showTab(name) {
  document.querySelectorAll('.tab').forEach((t) => t.classList.toggle('active', t.dataset.tab === name));
  document.querySelectorAll('.panel').forEach((p) => p.classList.toggle('hidden', p.id !== `tab-${name}`));
  if (name === 'downloads') loadDownloads();
  if (name === 'library') loadLibrary();
}

/* --------------------------------------------------------------------- init */

document.querySelectorAll('.tab').forEach((t) => t.addEventListener('click', () => showTab(t.dataset.tab)));

$('themeSelect').addEventListener('change', () => { $('searchInput').value = ''; onThemeChange(); });

$('searchForm').addEventListener('submit', (e) => {
  e.preventDefault();
  const q = $('searchInput').value.trim();
  if (!q) { onThemeChange(); return; }
  $('searchInput').blur();
  const enc = encodeURIComponent(q).replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  startListing('search', enc, q);
});


$('resetBtn').addEventListener('click', async () => {
  const r = await busy('Restoring default font…', () => pf('reset'));
  if (!r) return;
  await refreshStatus();
  loadLibrary();
  toast('Default font restored everywhere. Reboot to finish.');
});
$('rebootBtn').addEventListener('click', () => busy('Rebooting…', () => pf('reboot')));

// Settings
$('settingsBtn').addEventListener('click', openSettings);
$('settingsClose').addEventListener('click', closeSettings);
$('settingsBackdrop').addEventListener('click', closeSettings);
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') { closeSettings(); $('areaCancel').click(); } });
document.querySelectorAll('.theme-opt').forEach((b) => b.addEventListener('click', () => {
  applyTheme(b.dataset.theme);
  saveSetting('theme', b.dataset.theme);
}));
$('sampleInput').addEventListener('input', () => { settings.sample = $('sampleInput').value; applyPreviewSettings(); });
$('sampleInput').addEventListener('change', () => saveSetting('sample', settings.sample));
$('sizeInput').addEventListener('input', () => { settings.size = +$('sizeInput').value; applyPreviewSettings(); });
$('sizeInput').addEventListener('change', () => saveSetting('size', settings.size));
$('liveToggle').addEventListener('change', () => {
  settings.live = $('liveToggle').checked;
  saveSetting('live', settings.live ? 'on' : 'off');
  if (settings.live) rewatchUnfinished();
});
$('runCheck').addEventListener('click', runCheck);
$('umountNoticeClose').addEventListener('click', () => {
  $('umountNotice').classList.add('hidden');
  lsSet('pf_notice_umount', 'dismissed');
  saveSetting('notice_umount', 'dismissed');
});
$('clearTemp').addEventListener('click', async () => {
  await cleanupTemp();
  refreshStorage();
  toast('Temporary files deleted');
});
$('linkForm').addEventListener('submit', (e) => {
  e.preventDefault();
  const slug = slugFromLink($('linkInput').value.trim());
  if (!slug) { toast('That does not look like a Dafont font link'); return; }
  const pretty = slug.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ');
  closeSettings();
  downloadAndApply(slug, pretty);
});
$('openDafont').addEventListener('click', () => openUrl('https://www.dafont.com/'));
$('openGithub').addEventListener('click', () => openUrl('https://github.com/strumzino/PixelFont'));

// Leaving the app deletes temporary files; coming back resumes previews.
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'hidden') {
    cleanupTemp();
    return;
  }
  rewatchUnfinished();
  if (returnToDownloads) {
    returnToDownloads = false;
    showTab('downloads');
  } else if (isTabVisible('downloads')) {
    loadDownloads();
  }
});
window.addEventListener('pagehide', () => { cleanupTemp(); });

(async () => {
  fillThemeSelect();
  await cleanupTemp(); // leftovers from a previous session that was killed
  const ready = Promise.all([loadSettings(), refreshStatus()]);
  startListing('top', '', 'Top'); // open on Dafont's Top fonts
  await ready;
})();
