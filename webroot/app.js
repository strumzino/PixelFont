'use strict';

const MODDIR = '/data/adb/modules/pixelfont';
const CLI = `sh ${MODDIR}/pixelfont.sh`;
const $ = (id) => document.getElementById(id);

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

async function busy(text, fn) {
  $('busyText').textContent = text;
  $('busy').classList.remove('hidden');
  try {
    return await fn();
  } catch (e) {
    toast(e.message || String(e));
    return null;
  } finally {
    $('busy').classList.add('hidden');
  }
}

function el(tag, attrs = {}, ...children) {
  const n = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') n.className = v;
    else if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
    else n.setAttribute(k, v);
  }
  for (const c of children) if (c != null) n.append(c);
  return n;
}

function decodeEntities(s) {
  const t = document.createElement('textarea');
  t.innerHTML = s;
  return t.value;
}

const fmtSize = (b) => (b > 1048576 ? `${(b / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(b / 1024))} KB`);
const sample = () => $('sampleInput').value.trim() || 'The quick brown fox';

/* ------------------------------------------------------------------- status */

let status = null;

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
  $('currentFont').textContent = status.bootedName || 'Default system font';
  const hints = [];
  if (status.pending) hints.push(status.activeName ? `Next boot: ${status.activeName}` : 'Next boot: default system font');
  hints.push(`${status.targets} system font files will be replaced`);
  $('statusHint').textContent = hints.join(' · ');
  $('pendingBox').classList.toggle('hidden', !status.pending);
  $('resetBtn').disabled = !status.active && !status.booted;
  $('netNote').textContent = status.http === 'none'
    ? 'No HTTPS client found on this device, so search/download inside the app may not work. Use "Browse dafont.com" and then the Downloads tab.'
    : '';
}

async function applyFont(id) {
  const r = await busy('Setting font…', () => pf('apply', id));
  if (!r) return;
  await refreshStatus();
  loadLibrary();
  toast(`Font set (${r.targets} files). Reboot to see it everywhere.`);
}

/* ------------------------------------------------------------------- dafont */

let lastQuery = '';
let page = 1;

function dafontPreviewUrl(slug) {
  return `https://img.dafont.com/preview.php?text=${encodeURIComponent(sample())}&ttf=${encodeURIComponent(slug)}0&ext=1&size=48&psize=m&y=58`;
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

async function downloadAndApply(slug, name) {
  const r = await busy(`Downloading ${name}…`, async () => {
    try {
      return await pf('download', slug, name);
    } catch (e) {
      await fallbackToBrowser(slug);
      return null;
    }
  });
  if (r) await applyFont(r.id);
}

async function downloadOnly(slug, name) {
  const r = await busy(`Downloading ${name}…`, async () => {
    try {
      return await pf('download', slug, name);
    } catch (e) {
      await fallbackToBrowser(slug);
      return null;
    }
  });
  if (r) {
    toast(`${r.name} added to My fonts`);
    loadLibrary();
  }
}

function renderResult(f) {
  const name = decodeEntities(f.name);
  const img = el('img', { class: 'preview-img', alt: name, loading: 'lazy', src: dafontPreviewUrl(f.slug) });
  img.addEventListener('error', () => img.remove());
  const panel = weightsPanel();
  return el('div', { class: 'item' },
    el('div', { class: 'item-head' },
      el('div', {}, el('div', { class: 'item-title' }, name), el('div', { class: 'item-meta' }, f.slug)),
    ),
    img,
    panel,
    el('div', { class: 'item-actions' },
      el('button', { class: 'btn primary small', onclick: () => downloadAndApply(f.slug, name) }, 'Use as system font'),
      weightsButton(panel, ['dafont', f.slug], `Checking ${name}…`),
      el('button', { class: 'btn small', onclick: () => downloadOnly(f.slug, name) }, 'Save'),
      el('button', { class: 'btn small', onclick: () => openUrl(`https://www.dafont.com/${f.slug.replace(/_/g, '-')}.font`) }, 'View on Dafont'),
    ),
  );
}

async function search(q, append) {
  const box = $('results');
  if (!append) { page = 1; box.replaceChildren(); }
  lastQuery = q;
  const enc = encodeURIComponent(q).replace(/[!'()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  const res = await busy('Searching Dafont…', () => pf('search', enc, String(page)));
  if (!res) {
    if (!append) box.replaceChildren(el('div', { class: 'empty' }, 'Search failed. Try "Browse dafont.com" instead.'));
    return;
  }
  if (!res.length && !append) box.replaceChildren(el('div', { class: 'empty' }, 'No fonts found.'));
  res.forEach((f) => box.append(renderResult(f)));
  $('moreBtn').classList.toggle('hidden', res.length === 0);
}

function slugFromLink(link) {
  let m = link.match(/[?&]f=([a-z0-9_]+)/i);
  if (m) return m[1].toLowerCase();
  m = link.match(/dafont\.com\/(?:[a-z]{2}\/)?([a-z0-9-]+)\.font/i);
  if (m) return m[1].toLowerCase().replace(/-/g, '_');
  return null;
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
    const panel = weightsPanel();
    return el('div', { class: 'item' },
      el('div', {},
        el('div', { class: 'item-title' }, f.name),
        el('div', { class: 'item-meta' }, `${fmtSize(f.size)} · ${new Date(f.mtime * 1000).toLocaleString()}`),
      ),
      panel,
      el('div', { class: 'item-actions' },
        el('button', {
          class: 'btn primary small',
          onclick: async () => {
            const r = await busy('Importing…', () => pf('import', f.path, display));
            if (r) await applyFont(r.id);
          },
        }, 'Use as system font'),
        weightsButton(panel, ['file', f.path], 'Reading font…'),
        el('button', {
          class: 'btn small',
          onclick: async () => {
            const r = await busy('Importing…', () => pf('import', f.path, display));
            if (r) { toast(`${r.name} added to My fonts`); loadLibrary(); }
          },
        }, 'Save'),
      ),
    );
  }));
}

/* ------------------------------------------------------------------ library */

const WEIGHT_NAMES = { 100: 'Thin', 200: 'ExtraLight', 300: 'Light', 400: 'Regular', 500: 'Medium', 600: 'SemiBold', 700: 'Bold', 800: 'ExtraBold', 900: 'Black' };
const weightName = (w) => WEIGHT_NAMES[Math.min(900, Math.max(100, Math.round(w / 100) * 100))];
let faceSeq = 0;

function weightSummary(files) {
  const variable = files.some((f) => f.variable);
  const upright = new Set(files.filter((f) => !f.italic).map((f) => f.weight));
  const hasItalic = files.some((f) => f.italic);
  if (variable) return { multi: true, text: 'Variable font: covers every weight from Thin to Black' };
  const n = Math.max(upright.size, new Set(files.map((f) => f.weight)).size);
  if (n > 1) {
    const names = [...new Set(files.map((f) => f.weight))].sort((a, b) => a - b).map(weightName);
    return { multi: true, text: `${n} weights: ${names.join(', ')}${hasItalic ? ' + italics' : ''}` };
  }
  return { multi: false, text: `Single weight${hasItalic ? ' (with italic)' : ''}. Bold text in the system will look the same as regular text.` };
}

function sampleRow(label, family, weight, italic) {
  return el('div', { class: 'w-row' },
    el('div', { class: 'w-label' }, label),
    el('div', { class: 'w-sample', style: `font-family:'${family}',sans-serif;font-weight:${weight};font-style:${italic ? 'italic' : 'normal'}` }, sample()),
  );
}

async function renderWeights(panel, files) {
  const sum = weightSummary(files);
  const rows = [];
  for (const f of files) {
    const style = f.italic ? 'italic' : 'normal';
    if (!f.data) {
      rows.push(el('div', { class: 'w-row' }, el('div', { class: 'w-label' }, `${f.file}: too large to preview`)));
      continue;
    }
    const family = `pfw_${faceSeq++}`;
    const face = new FontFace(family, `url(data:${f.mime};base64,${f.data})`, { weight: f.variable ? '1 1000' : String(f.weight), style });
    try {
      await face.load();
      document.fonts.add(face);
    } catch (_) {
      rows.push(el('div', { class: 'w-row' }, el('div', { class: 'w-label' }, `${f.file}: could not be rendered`)));
      continue;
    }
    if (f.variable) {
      for (const w of [100, 300, 400, 500, 700, 900]) {
        rows.push(sampleRow(`${weightName(w)} ${w}${f.italic ? ' Italic' : ''} · variable`, family, w, f.italic));
      }
    } else {
      rows.push(sampleRow(`${weightName(f.weight)} ${f.weight}${f.italic ? ' Italic' : ''} · ${f.file}`, family, f.weight, f.italic));
    }
  }
  panel.replaceChildren(
    el('div', { class: `w-summary ${sum.multi ? 'multi' : 'single'}` }, sum.text),
    ...rows,
  );
}

function weightsButton(panel, args, busyText) {
  const btn = el('button', { class: 'btn tonal small' }, 'Preview weights');
  btn.addEventListener('click', async () => {
    if (!panel.classList.contains('hidden')) {
      panel.classList.add('hidden');
      btn.textContent = 'Preview weights';
      return;
    }
    if (!panel.dataset.loaded) {
      const r = await busy(busyText, () => pf('inspect', ...args));
      if (!r) return;
      await renderWeights(panel, r.files);
      panel.dataset.loaded = '1';
    }
    panel.querySelectorAll('.w-sample').forEach((n) => { n.textContent = sample(); });
    panel.classList.remove('hidden');
    btn.textContent = 'Hide weights';
  });
  return btn;
}

const weightsPanel = () => el('div', { class: 'weights hidden' });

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
    box.replaceChildren(el('div', { class: 'empty' }, 'No fonts yet. Find one on the Dafont tab.'));
    return;
  }
  box.replaceChildren(...list.map((f) => {
    const panel = weightsPanel();
    const node = el('div', { class: `item${f.active ? ' active' : ''}` },
      el('div', { class: 'item-head' },
        el('div', {},
          el('div', { class: 'item-title' }, decodeEntities(f.name)),
          el('div', { class: 'item-meta' }, `${f.files.length} file${f.files.length === 1 ? '' : 's'}: ${f.files.join(', ')}`),
        ),
        f.active ? el('span', { class: 'badge' }, 'Selected') : null,
      ),
      panel,
      el('div', { class: 'item-actions' },
        f.active ? null : el('button', { class: 'btn primary small', onclick: () => applyFont(f.id) }, 'Use as system font'),
        weightsButton(panel, ['lib', f.id], 'Reading font…'),
        f.active ? null : el('button', {
          class: 'btn danger small',
          onclick: async () => {
            const r = await busy('Deleting…', () => pf('delete', f.id));
            if (r) loadLibrary();
          },
        }, 'Delete'),
      ),
    );
    return node;
  }));
}

async function loadDetails() {
  pf('plan').then((list) => {
    $('targets').textContent = list.length
      ? list.map((p) => `${p.target}  ←  ${p.source}`).join('\n')
      : (status && status.targets ? 'No font selected. These files would be replaced:\n' : '');
    if (!list.length) pf('targets').then((t) => { $('targets').textContent += t.join('\n'); });
  }).catch((e) => { $('targets').textContent = e.message; });
  pf('log').then((r) => { $('log').textContent = r.log || '(empty)'; }).catch(() => {});
}

/* --------------------------------------------------------------------- tabs */

function showTab(name) {
  document.querySelectorAll('.tab').forEach((t) => t.classList.toggle('active', t.dataset.tab === name));
  document.querySelectorAll('.panel').forEach((p) => p.classList.toggle('hidden', p.id !== `tab-${name}`));
  if (name === 'downloads') loadDownloads();
  if (name === 'library') { loadLibrary(); loadDetails(); }
}

/* --------------------------------------------------------------------- init */

document.querySelectorAll('.tab').forEach((t) => t.addEventListener('click', () => showTab(t.dataset.tab)));

$('searchForm').addEventListener('submit', (e) => {
  e.preventDefault();
  const q = $('searchInput').value.trim();
  if (q) search(q, false);
});
$('moreBtn').addEventListener('click', () => { page += 1; search(lastQuery, true); });

$('linkForm').addEventListener('submit', (e) => {
  e.preventDefault();
  const slug = slugFromLink($('linkInput').value.trim());
  if (!slug) { toast('That does not look like a Dafont font link'); return; }
  const pretty = slug.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ');
  downloadAndApply(slug, pretty);
});

$('openDafont').addEventListener('click', () => {
  returnToDownloads = true;
  openUrl('https://www.dafont.com/');
});

$('sampleInput').addEventListener('change', () => {
  document.querySelectorAll('#results .preview-img').forEach((img) => {
    const slug = img.closest('.item').querySelector('.item-meta').textContent;
    img.src = dafontPreviewUrl(slug);
  });
  document.querySelectorAll('.w-sample').forEach((p) => { p.textContent = sample(); });
});

$('refreshDl').addEventListener('click', loadDownloads);

$('resetBtn').addEventListener('click', async () => {
  const r = await busy('Restoring default font…', () => pf('reset'));
  if (!r) return;
  await refreshStatus();
  loadLibrary();
  toast('Default font restored. Reboot to finish.');
});

$('rebootBtn').addEventListener('click', () => busy('Rebooting…', () => pf('reboot')));

// Coming back from the browser: jump to Downloads so the new file is right there
document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible') return;
  if (returnToDownloads) {
    returnToDownloads = false;
    showTab('downloads');
  } else if (!$('tab-downloads').classList.contains('hidden')) {
    loadDownloads();
  }
});

refreshStatus();
loadLibrary();
