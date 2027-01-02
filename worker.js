/**
 * AniPix Stream — Cloudflare Worker
 *   /api/vast     -> VAST ad tag proxy (server side, no CORS)
 *   /api/library  -> GET published library / POST publish to GitHub
 *   everything else -> static assets from ./dist
 */

const DEFAULT_TAG = 'https://youradexchange.com/video/select.php?r=12404346';
const ALLOWED_HOSTS = ['youradexchange.com', 'www.youradexchange.com'];

/* SHA-256 of the publish key. Only the hash lives in the repo, never the key. */
const PUBLISH_KEY_SHA256 = '30c38ee712884292eac60b027d59e55d58214a57f32678ff715473a6967941ef';

const REPO = 'nobelfamily537-dev/anipix-stream';
const BRANCH = 'main';
const RAW_URL = `https://raw.githubusercontent.com/${REPO}/${BRANCH}/library.json`;
const API_URL = `https://api.github.com/repos/${REPO}/contents/library.json`;

const XML_HEADERS = {
  'content-type': 'application/xml; charset=utf-8',
  'cache-control': 'no-store',
  'access-control-allow-origin': '*',
};

const json = (body, status = 200) =>
  new Response(body, {
    status,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'cache-control': 'no-store',
      'access-control-allow-origin': '*',
    },
  });

async function sha256Hex(text) {
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

function toBase64(str) {
  const bytes = new TextEncoder().encode(str);
  let bin = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

/* ---------------- VAST proxy ---------------- */
async function handleVast(request) {
  const url = new URL(request.url);
  const tag = url.searchParams.get('u') || DEFAULT_TAG;
  try {
    const target = new URL(tag);
    if (target.protocol !== 'https:' || !ALLOWED_HOSTS.includes(target.hostname)) {
      return new Response('Tag host not allowed', { status: 403 });
    }
    const res = await fetch(tag, {
      headers: {
        'user-agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
        accept: 'application/xml,text/xml,*/*',
      },
    });
    return new Response(await res.text(), { headers: XML_HEADERS });
  } catch (err) {
    return new Response('<?xml version="1.0" encoding="UTF-8"?><VAST version="3.0"></VAST>', {
      headers: XML_HEADERS,
    });
  }
}

/* ---------------- library ---------------- */
async function handleLibrary(request, env) {
  if (request.method === 'GET' || request.method === 'HEAD') {
    /* the GitHub API is never stale, raw.githubusercontent.com can be for minutes */
    if (env.GITHUB_TOKEN) {
      try {
        const res = await fetch(
          `https://api.github.com/repos/${REPO}/contents/library.json?ref=${BRANCH}&t=${Date.now()}`,
          {
            headers: {
              authorization: `Bearer ${env.GITHUB_TOKEN}`,
              accept: 'application/vnd.github+json',
              'user-agent': 'anipix-library',
              'cache-control': 'no-cache',
            },
            cf: { cacheTtl: 0 },
          },
        );
        if (res.ok) {
          const meta = await res.json();
          if (meta && meta.content) {
            /* atob gives a Latin-1 string; decode the bytes as UTF-8 properly */
            const bin = atob(meta.content.replace(/\s/g, ''));
            const bytes = Uint8Array.from(bin, (c) => c.charCodeAt(0));
            const body = new TextDecoder('utf-8').decode(bytes);
            return new Response(body, {
              headers: {
                'content-type': 'application/json; charset=utf-8',
                'cache-control': 'no-store',
                'access-control-allow-origin': '*',
              },
            });
          }
        }
      } catch (err) {
        /* fall through to raw */
      }
    }
    try {
      const res = await fetch(`${RAW_URL}?t=${Date.now()}`, { cf: { cacheTtl: 0 } });
      if (res.ok) return json(await res.text());
    } catch (err) {
      /* ignore */
    }
    return json(JSON.stringify({ version: 0, playlists: [], episodes: [], seasons: [] }));
  }

  if (request.method === 'POST') {
    const supplied = request.headers.get('x-publish-key') || '';
    const suppliedHash = supplied ? await sha256Hex(supplied) : '';
    const matchesEnv = env.PUBLISH_KEY && supplied === env.PUBLISH_KEY;
    const matchesHash = suppliedHash && suppliedHash === PUBLISH_KEY_SHA256;
    if (!matchesEnv && !matchesHash) {
      return json(JSON.stringify({
        ok: false,
        error: env.PUBLISH_KEY ? 'Wrong publish key.' : 'Wrong publish key (check it in the admin panel).',
      }), 401);
    }
    if (!env.GITHUB_TOKEN) {
      return json(JSON.stringify({ ok: false, error: 'GITHUB_TOKEN is not set in Worker secrets.' }), 500);
    }

    let body;
    try {
      body = await request.text();
      JSON.parse(body);
    } catch (err) {
      return json(JSON.stringify({ ok: false, error: 'Body is not valid JSON.' }), 400);
    }

    const headers = {
      authorization: `Bearer ${env.GITHUB_TOKEN}`,
      accept: 'application/vnd.github+json',
      'user-agent': 'anipix-publish',
      'content-type': 'application/json',
    };

    /* snapshot the library before this publish so we can diff what is new */
    let prevLib = {};
    try {
      const prevRes = await fetch(
        `https://raw.githubusercontent.com/${REPO}/${BRANCH}/library.json?t=${Date.now()}`,
        { headers: { 'user-agent': 'anipix-publish', 'cache-control': 'no-cache' } });
      if (prevRes.ok) prevLib = await prevRes.json();
    } catch (e) { prevLib = {}; }

    try {
      let sha;
      const current = await fetch(API_URL, { headers });
      if (current.ok) {
        const meta = await current.json();
        sha = meta.sha;
      }
      const put = await fetch(API_URL, {
        method: 'PUT',
        headers,
        body: JSON.stringify({
          message: 'Publish library from the admin panel',
          content: toBase64(body),
          branch: BRANCH,
          ...(sha ? { sha } : {}),
        }),
      });
      if (!put.ok) {
        const detail = await put.text();
        return json(JSON.stringify({ ok: false, error: `GitHub ${put.status}: ${detail.slice(0, 180)}` }), 502);
      }
      /* tell the Telegram channel about anything newly added */
      try {
        let next = {};
        try { next = JSON.parse(body); } catch (e) { next = {}; }
        const prevIds = new Set(((prevLib.episodes) || []).map((e) => e.id));
        const fresh = ((next.episodes) || []).filter((e) => e && e.id && !prevIds.has(e.id));
        if (fresh.length) await notifyTelegram(env, next, fresh);
      } catch (e) { /* never block a publish */ }

      /* keep the jsDelivr mirror fresh */
      try {
        fetch(`https://purge.jsdelivr.net/gh/${REPO}@${BRANCH}/library.json`).catch(() => {});
      } catch (e) { /* ignore */ }

      const out = await put.json();
      return json(JSON.stringify({
        ok: true,
        bytes: body.length,
        commit: out.commit && out.commit.sha ? out.commit.sha.slice(0, 7) : null,
      }));
    } catch (err) {
      return json(JSON.stringify({ ok: false, error: 'GitHub request failed: ' + err.message }), 502);
    }
  }

  return json(JSON.stringify({ ok: false, error: 'Method not allowed' }), 405);
}


/* ---------------- direct advertisers ---------------- */
const ADS_PATH = 'ads.json';

async function readAds(env) {
  /* the GitHub API is always fresh — the raw CDN can be minutes behind,
     which made saves, pauses and deletes look like they did nothing */
  try {
    const r = await fetch(`https://api.github.com/repos/${REPO}/contents/${ADS_PATH}`, {
      headers: {
        authorization: `Bearer ${env.GITHUB_TOKEN}`,
        accept: 'application/vnd.github+json',
        'user-agent': 'anipix-ads',
      },
    });
    if (r.ok) {
      const j = await r.json();
      if (j && j.content) {
        const txt = atob(j.content.replace(/\s/g, ''));
        const parsed = JSON.parse(txt);
        if (parsed && typeof parsed === 'object') return parsed;
      }
    }
  } catch (e) { /* fall through to the CDN */ }
  try {
    const r = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/${ADS_PATH}?t=${Date.now()}`);
    if (!r.ok) return { advertisers: [], settings: {} };
    const j = await r.json();
    return (j && typeof j === 'object') ? j : { advertisers: [], settings: {} };
  } catch (e) { return { advertisers: [], settings: {} }; }
}

async function writeAds(env, data) {
  const headers = {
    authorization: `Bearer ${env.GITHUB_TOKEN}`,
    accept: 'application/vnd.github+json',
    'user-agent': 'anipix-ads',
    'content-type': 'application/json',
  };
  const api = `https://api.github.com/repos/${REPO}/contents/${ADS_PATH}`;
  /* a write can lose a race with another one (409) — try again with the new sha */
  for (let attempt = 0; attempt < 4; attempt++) {
    let sha;
    try {
      const cur = await fetch(api, { headers });
      if (cur.ok) sha = (await cur.json()).sha;
    } catch (e) { /* ignore */ }
    const res = await fetch(api, {
      method: 'PUT',
      headers,
      body: JSON.stringify({
        message: 'ads: update',
        content: toBase64(JSON.stringify(data)),
        branch: BRANCH,
        ...(sha ? { sha } : {}),
      }),
    });
    if (res.ok) return true;
    if (res.status !== 409 && res.status !== 422) return false;
    await new Promise((r) => setTimeout(r, 250 * (attempt + 1)));
  }
  return false;
}

/* one read-modify-write at a time, so two views never overwrite each other */
let adLock = Promise.resolve();
function withAdLock(fn) {
  const next = adLock.then(fn, fn);
  adLock = next.then(() => {}, () => {});
  return next;
}

function adLive(a) {
  if (a.status !== 'approved') return false;
  if (a.active === false) return false;
  const served = a.impressionsServed || 0;
  const bought = a.impressionsPurchased || 0;
  if (bought > 0 && served >= bought) return false;
  const now = Date.now();
  if (a.endsAt && now > Date.parse(a.endsAt)) return false;
  return true;
}

async function handleAdView(request, env) {
  let body;
  try { body = await request.json(); } catch (e) { body = null; }
  const ids = [];
  if (body && Array.isArray(body.ids)) ids.push(...body.ids.map(String));
  if (body && body.id) ids.push(String(body.id));
  if (!ids.length) return json(JSON.stringify({ ok: false }), 400);

  return withAdLock(async () => {
    const data = await readAds(env);
    const list = Array.isArray(data.advertisers) ? data.advertisers : [];
    let changed = 0;
    for (const id of ids) {
      const i = list.findIndex((a) => a.id === id);
      if (i < 0) continue;
      list[i].impressionsServed = (list[i].impressionsServed || 0) + 1;
      changed++;
    }
    if (changed) {
      data.advertisers = list;
      try { await writeAds(env, data); } catch (e) { /* counting must never fail a play */ }
    }
    return json(JSON.stringify({ ok: true, counted: changed }));
  });
}

function adWindow(ad) {
  if (ad.days && !ad.endAt) {
    ad.endAt = (ad.startAt || Date.now()) + ad.days * 86400000;
  }
  return ad;
}

async function handleAds(request, env, url) {
  const data = await readAds(env);
  const list = (Array.isArray(data.advertisers) ? data.advertisers : []).map(adWindow);

  if (request.method === 'GET') {
    const key = url.searchParams.get('key') || '';
    const kh = key ? await sha256Hex(key) : '';
    const isAdmin = (env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256;

    if (isAdmin) {
      return json(JSON.stringify({
        ok: true,
        advertisers: list,
        requests: Array.isArray(data.requests) ? data.requests : [],
        settings: data.settings || {},
      }));
    }
    /* public: only live ads, no contact details */
    const live = list.filter(adLive).map((a) => ({
      id: a.id,
      name: a.name,
      type: a.type,
      image: a.image,
      videoUrl: a.videoUrl,
      link: a.link,
      cta: a.cta || 'Visit',
      impressionsPurchased: a.impressionsPurchased || 0,
      impressionsServed: a.impressionsServed || 0,
      slot: a.slot || 'large',
      skipAfter: a.skipAfter || 0,
      startAt: a.startAt || 0,
      endAt: a.endAt || 0,
      active: a.active !== false,
    }));
    return json(JSON.stringify({
      ok: true,
      ads: live,
      settings: { upi: (data.settings || {}).upi || '', minTopup: (data.settings || {}).minTopup || 200 },
    }));
  }

  let body;
  try { body = await request.json(); } catch (e) { body = null; }
  if (!body) return json(JSON.stringify({ ok: false, error: 'bad body' }), 400);

  /* a user asking to advertise — no key needed */
  if (body.action === 'request') {
    const req = {
      id: 'req' + Date.now(),
      name: String(body.name || '').slice(0, 80),
      contact: String(body.contact || '').slice(0, 80),
      link: String(body.link || '').slice(0, 300),
      plan: String(body.plan || '').slice(0, 40),
      amount: Number(body.amount) || 0,
      txnId: String(body.txnId || '').slice(0, 80),
      note: String(body.note || '').slice(0, 300),
      status: 'pending',
      at: new Date().toISOString(),
    };
    data.requests = Array.isArray(data.requests) ? data.requests : [];
    data.requests.push(req);
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true, id: req.id }));
  }

  /* everything below is admin only */
  const key = request.headers.get('x-publish-key') || '';
  const kh = key ? await sha256Hex(key) : '';
  if (!((env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256)) {
    return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
  }

  if (body.action === 'request-status') {
    data.requests = (Array.isArray(data.requests) ? data.requests : [])
      .map((r) => (r.id === body.id ? Object.assign({}, r, { status: body.status }) : r));
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true }));
  }

  if (body.action === 'save') {
    const a = body.advertiser || {};
    const idx = list.findIndex((x) => x.id === a.id);
    const k = body.key || request.headers.get('x-publish-key') || '';
    const kAdmin = (env.PUBLISH_KEY && k === env.PUBLISH_KEY) || (await sha256Hex(k)) === PUBLISH_KEY_SHA256;
    const record = {
      id: a.id || 'adv' + Date.now(),
      name: a.name || 'Advertiser',
      contact: a.contact || '',
      type: ['banner', 'video', 'rewarded'].includes(a.type) ? a.type : 'banner',
      image: a.image || '',
      videoUrl: a.videoUrl || '',
      link: a.link || '',
      cta: a.cta || 'Visit',
      slot: a.slot === 'small' ? 'small' : 'large',
      skipAfter: Number(a.skipAfter) || 0,
      days: Number(a.days) || 0,
      active: a.active !== false,
      /* the admin adding an ad = approved, no second step */
      status: kAdmin ? 'approved' : (a.status || 'pending'),
      impressionsPurchased: Number(a.impressionsPurchased) || 0,
      impressionsServed: idx >= 0 ? (list[idx].impressionsServed || 0) : 0,
      budget: Number(a.budget) || 0,
      startsAt: a.startsAt || new Date().toISOString(),
      endsAt: a.endsAt || '',
      createdAt: idx >= 0 ? list[idx].createdAt : new Date().toISOString(),
    };
    if (idx >= 0) list[idx] = record; else list.push(record);
    data.advertisers = list;
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true, advertiser: record }));
  }

  if (body.action === 'status') {
    const idx = list.findIndex((x) => x.id === body.id);
    if (idx < 0) return json(JSON.stringify({ ok: false, error: 'not found' }), 404);
    list[idx].status = body.status;
    data.advertisers = list;
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true }));
  }

  if (body.action === 'delete') {
    data.advertisers = list.filter((x) => x.id !== body.id);
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true }));
  }

  if (body.action === 'settings') {
    data.settings = Object.assign({}, data.settings || {}, body.settings || {});
    await writeAds(env, data);
    return json(JSON.stringify({ ok: true, settings: data.settings }));
  }

  if (body.action === 'view') {
    const idx = list.findIndex((x) => x.id === body.id);
    if (idx >= 0) {
      list[idx].impressionsServed = (list[idx].impressionsServed || 0) + 1;
      data.advertisers = list;
      await writeAds(env, data);
    }
    return json(JSON.stringify({ ok: true }));
  }

  return json(JSON.stringify({ ok: false, error: 'unknown action' }), 400);
}

/* ---------------- broken link reports ---------------- */
const REPORTS_PATH = 'reports.json';

async function readReports(env) {
  try {
    const r = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/${REPORTS_PATH}?t=${Date.now()}`);
    if (!r.ok) return [];
    const j = await r.json();
    return Array.isArray(j) ? j : [];
  } catch (e) {
    return [];
  }
}

async function writeReports(env, list) {
  const headers = {
    authorization: `Bearer ${env.GITHUB_TOKEN}`,
    accept: 'application/vnd.github+json',
    'user-agent': 'anipix-reports',
    'content-type': 'application/json',
  };
  const api = `https://api.github.com/repos/${REPO}/contents/${REPORTS_PATH}`;
  let sha;
  try {
    const cur = await fetch(api, { headers });
    if (cur.ok) sha = (await cur.json()).sha;
  } catch (e) { /* ignore */ }
  await fetch(api, {
    method: 'PUT',
    headers,
    body: JSON.stringify({
      message: 'report: broken link',
      content: toBase64(JSON.stringify(list)),
      branch: BRANCH,
      ...(sha ? { sha } : {}),
    }),
  });
}

async function handleReport(request, env, url) {
  if (request.method === 'GET') {
    const key = url.searchParams.get('key') || '';
    const kh = key ? await sha256Hex(key) : '';
    if (!((env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256)) {
      return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
    }
    const list = await readReports(env);
    return json(JSON.stringify({ ok: true, reports: list.slice(-100).reverse() }));
  }

  if (request.method !== 'POST') return json(JSON.stringify({ ok: false, error: 'POST only' }), 405);
  if (!env.GITHUB_TOKEN) return json(JSON.stringify({ ok: false, error: 'GITHUB_TOKEN missing' }), 500);

  let body;
  try { body = await request.json(); } catch (e) { body = null; }
  if (!body || !body.episodeId) return json(JSON.stringify({ ok: false, error: 'episodeId required' }), 400);

  const list = await readReports(env);
  const entry = {
    id: 'r' + Date.now(),
    playlistId: String(body.playlistId || ''),
    episodeId: String(body.episodeId || ''),
    note: String(body.note || '').slice(0, 300),
    at: new Date().toISOString(),
  };
  list.push(entry);
  await writeReports(env, list.slice(-200));
  return json(JSON.stringify({ ok: true }));
}

/* ---------------- Telegram channel poster ---------------- */
const SITE = 'https://anipix-stream.animeloverclipedits.workers.dev';
const TG_CHAT_DEFAULT = '@Anipix_stream';
const APP_URL = 'https://anipix.itch.io/anipix-stream';
const GROUP_URL = 'https://t.me/lovelyanime2025';

async function tg(env, method, payload) {
  if (!env.TELEGRAM_TOKEN) return false;
  try {
    const res = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_TOKEN}/${method}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(payload),
    });
    return res.ok;
  } catch (e) {
    return false;
  }
}

function esc(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function isHttp(url) {
  return typeof url === 'string' && /^https?:\/\//i.test(url);
}

async function sendPhotoSmart(env, chat, photoSrc, caption, kb) {
  if (isHttp(photoSrc)) {
    return tg(env, 'sendPhoto', {
      chat_id: chat, photo: photoSrc, caption, parse_mode: 'HTML', reply_markup: kb,
    });
  }
  const m = /^data:image\/[a-zA-Z0-9.+-]+;base64,(.+)$/.exec(String(photoSrc || ''));
  if (!m) return false;
  try {
    const bin = Uint8Array.from(atob(m[1]), (c) => c.charCodeAt(0));
    const fd = new FormData();
    fd.append('chat_id', chat);
    fd.append('caption', caption);
    fd.append('parse_mode', 'HTML');
    fd.append('reply_markup', JSON.stringify(kb));
    fd.append('photo', new Blob([bin], { type: 'image/jpeg' }), 'cover.jpg');
    const res = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_TOKEN}/sendPhoto`, { method: 'POST', body: fd });
    return res.ok;
  } catch (e) {
    return false;
  }
}

function captionFor(playlist, eps) {
  const nums = eps.map((e) => e.n).sort((a, b) => a - b);
  const range = nums.length === 1 ? `EPISODE ${nums[0]}` : `EPISODE ${nums[0]}-${nums[nums.length - 1]}`;
  const season = eps[0].season || 1;
  const audio = (playlist.audio && playlist.audio.length ? playlist.audio : ['Hindi']).join(' • ');
  const genre = (playlist.genres || []).slice(0, 6).join(' • ');
  const title = playlist.title || 'New anime';
  const quality = [...new Set(eps.flatMap((e) => (e.sources || []).map((x) => x.q)).filter(Boolean))].join(' • ');

  const lines = [
    `🔥✨ ${range} ADDED! ✨🔥`,
    '',
    `🎬 <b>Title:</b> ${esc(title)}`,
    season > 1 ? `📺 <b>Season:</b> ${season}` : '',
    genre ? `🎭 <b>Genre:</b> ${esc(genre)}` : '',
    `🔊 <b>Audio:</b> ${esc(audio)}`,
    quality ? `📹 <b>Quality:</b> ${esc(quality)}` : '',
    '',
    `▶️ <b>Watch now on AniPix Stream</b>`,
  ].filter(Boolean);
  return lines.join('\n');
}

async function notifyTelegram(env, lib, newEps) {
  if (!env.TELEGRAM_TOKEN || !newEps.length) return;
  const chat = env.TELEGRAM_CHAT || TG_CHAT_DEFAULT;

  const byPlaylist = {};
  for (const e of newEps) {
    const pid = e.playlistId;
    if (!pid) continue;
    (byPlaylist[pid] = byPlaylist[pid] || []).push(e);
  }

  for (const [pid, eps] of Object.entries(byPlaylist)) {
    const playlist = (lib.playlists || []).find((p) => p.id === pid) || {};
    const url = `${SITE}/#/detail/${pid}`;
    const caption = captionFor(playlist, eps);

    const buttons = {
      inline_keyboard: [
        [{ text: '🍿 Watch & Download', url }],
        [{ text: '▶️ Watch Online', url }],
        [{ text: '📱 Open in AniPix Stream App', url: APP_URL }],
        [{ text: '💬 Join Our Group', url: GROUP_URL }],
      ],
    };

    let sent = false;
    /* banner first, poster only when no banner is set */
    const poster = isHttp(playlist.banner) ? playlist.banner : playlist.thumb;
    if (isHttp(poster)) {
      sent = await tg(env, 'sendPhoto', {
        chat_id: chat,
        photo: poster,
        caption,
        parse_mode: 'HTML',
        reply_markup: buttons,
      });
    }
    if (!sent) {
      await tg(env, 'sendMessage', {
        chat_id: chat,
        text: caption,
        parse_mode: 'HTML',
        reply_markup: buttons,
        disable_web_page_preview: false,
      });
    }
  }
}


/* ---------------- manual Telegram posts ---------------- */
const POSTS_PATH = 'posts.json';

async function readPosts(env) {
  try {
    const r = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/${POSTS_PATH}?t=${Date.now()}`);
    if (!r.ok) return [];
    const j = await r.json();
    return Array.isArray(j) ? j : [];
  } catch (e) { return []; }
}

async function writePosts(env, list) {
  const headers = {
    authorization: `Bearer ${env.GITHUB_TOKEN}`,
    accept: 'application/vnd.github+json',
    'user-agent': 'anipix-posts',
    'content-type': 'application/json',
  };
  const api = `https://api.github.com/repos/${REPO}/contents/${POSTS_PATH}`;
  let sha;
  try {
    const cur = await fetch(api, { headers });
    if (cur.ok) sha = (await cur.json()).sha;
  } catch (e) { /* ignore */ }
  await fetch(api, {
    method: 'PUT',
    headers,
    body: JSON.stringify({
      message: 'posts: update',
      content: toBase64(JSON.stringify(list)),
      branch: BRANCH,
      ...(sha ? { sha } : {}),
    }),
  });
}

async function handlePosts(request, env, url) {
  if (request.method === 'GET') {
    const key = url.searchParams.get('key') || '';
    const kh = key ? await sha256Hex(key) : '';
    if (!((env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256)) {
      return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
    }
    const list = await readPosts(env);
    return json(JSON.stringify({ ok: true, posts: list.slice(-50).reverse() }));
  }

  if (request.method !== 'POST') return json(JSON.stringify({ ok: false, error: 'POST only' }), 405);

  const key = request.headers.get('x-publish-key') || '';
  const kh = key ? await sha256Hex(key) : '';
  if (!((env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256)) {
    return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
  }
  if (!env.TELEGRAM_TOKEN) return json(JSON.stringify({ ok: false, error: 'TELEGRAM_TOKEN missing' }), 500);

  let body;
  try { body = await request.json(); } catch (e) { body = null; }
  if (!body) return json(JSON.stringify({ ok: false, error: 'bad body' }), 400);

  const chat = env.TELEGRAM_CHAT || TG_CHAT_DEFAULT;
  let caption = '';
  let photo = '';
  let kb = null;
  let label = '';

  if (body.type === 'playlist') {
    let lib = {};
    try {
      const r = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/library.json?t=${Date.now()}`);
      if (r.ok) lib = await r.json();
    } catch (e) { lib = {}; }

    const pl = (lib.playlists || []).find((p) => p.id === body.playlistId);
    if (!pl) return json(JSON.stringify({ ok: false, error: 'playlist not found' }), 404);

    const eps = (lib.episodes || []).filter((e) => e.playlistId === pl.id);
    const seasons = [...new Set(eps.map((e) => e.season))].sort();
    const nums = eps.map((e) => String(e.n).padStart(2, '0'));
    const audio = (pl.audio && pl.audio.length ? pl.audio : ['Hindi']).join(' • ');
    const genre = (pl.genres || []).slice(0, 6).join(' • ');
    const quality = [...new Set(eps.flatMap((e) => (e.sources || []).map((x) => x.q)).filter(Boolean))].join(' • ');
    const link = `${SITE}/#/detail/${pl.id}`;

    caption = [
      `🎬 <b>${esc(pl.title)}</b>`,
      '',
      seasons.length ? `📺 <b>Season:</b> ${seasons.join(', ')}` : '',
      eps.length ? `🎞 <b>Episodes:</b> ${nums.join(', ')}  <i>(${eps.length} total)</i>` : '',
      genre ? `🎭 <b>Genre:</b> ${esc(genre)}` : '',
      `🔊 <b>Audio:</b> ${esc(audio)}`,
      quality ? `📹 <b>Quality:</b> ${esc(quality)}` : '',
      '',
      '▶️ <b>Watch now on AniPix Stream</b>',
    ].filter(Boolean).join('\n');

    photo = isHttp(pl.banner) ? pl.banner : (pl.thumb || pl.banner || '');
    kb = { inline_keyboard: [
      [{ text: '🍿 Watch & Download', url: link }],
      [{ text: '▶️ Watch Online', url: link }],
      [{ text: '📱 Open in AniPix Stream App', url: APP_URL }],
      [{ text: '💬 Join Our Group', url: GROUP_URL }],
    ] };
    label = pl.title;
  } else {
    caption = String(body.caption || '').slice(0, 900);
    if (!caption) return json(JSON.stringify({ ok: false, error: 'caption required' }), 400);
    photo = String(body.image || '');
    const link = String(body.url || '').trim();
    if (link) {
      kb = { inline_keyboard: [[{ text: String(body.buttonText || '▶️ Open'), url: link }]] };
    }
    label = caption.split('\n')[0].replace(/<[^>]+>/g, '').slice(0, 60);
  }

  let res;
  let method = 'sendMessage';
  if (photo) {
    const okPhoto = await sendPhotoSmart(env, chat, photo, caption, kb);
    if (okPhoto) {
      method = 'sendPhoto';
      res = { ok: true };
    }
  }
  if (method === 'sendMessage') {
    const r = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_TOKEN}/sendMessage`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        chat_id: chat,
        text: caption,
        parse_mode: 'HTML',
        reply_markup: kb || undefined,
        disable_web_page_preview: false,
      }),
    });
    const t = await r.text();
    res = { ok: r.ok, raw: t.slice(0, 300) };
    if (!r.ok) return json(JSON.stringify({ ok: false, error: 'Telegram: ' + t.slice(0, 200) }), 502);
  }

  /* remember the message id so it can be deleted later */
  let messageId = null;
  try {
    const list = await readPosts(env);
    messageId = 'm' + Date.now();
    list.push({ id: messageId, label, at: new Date().toISOString(), type: body.type || 'custom' });
    await writePosts(env, list.slice(-100));
  } catch (e) { /* ignore */ }

  return json(JSON.stringify({ ok: true, id: messageId }));
}

async function handlePostDelete(request, env) {
  const key = request.headers.get('x-publish-key') || '';
  const kh = key ? await sha256Hex(key) : '';
  if (!((env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256)) {
    return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
  }
  let body;
  try { body = await request.json(); } catch (e) { body = null; }
  const id = body && String(body.id || '');
  if (!id) return json(JSON.stringify({ ok: false, error: 'id required' }), 400);

  const list = await readPosts(env);
  const next = list.filter((p) => p.id !== id);
  await writePosts(env, next);

  /* try to delete it in the channel too */
  if (body.messageId && env.TELEGRAM_TOKEN) {
    const chat = env.TELEGRAM_CHAT || TG_CHAT_DEFAULT;
    await tg(env, 'deleteMessage', { chat_id: chat, message_id: body.messageId });
  }
  return json(JSON.stringify({ ok: true }));
}

/* ---------------- media upload (thumbnails / banners) ---------------- */
async function handleMedia(request, env) {
  if (request.method !== 'POST') return json(JSON.stringify({ ok: false, error: 'POST only' }), 405);

  const supplied = request.headers.get('x-publish-key') || '';
  const suppliedHash = supplied ? await sha256Hex(supplied) : '';
  if (!(env.PUBLISH_KEY && supplied === env.PUBLISH_KEY) && suppliedHash !== PUBLISH_KEY_SHA256) {
    return json(JSON.stringify({ ok: false, error: 'Wrong publish key.' }), 401);
  }
  if (!env.GITHUB_TOKEN) return json(JSON.stringify({ ok: false, error: 'GITHUB_TOKEN missing' }), 500);

  let body;
  try {
    body = await request.json();
  } catch (e) {
    return json(JSON.stringify({ ok: false, error: 'Body must be JSON' }), 400);
  }

  const name = String(body.name || 'image.jpg').replace(/[^a-zA-Z0-9._-]/g, '_');
  const data = String(body.data || '');
  if (!data) return json(JSON.stringify({ ok: false, error: 'data (base64) required' }), 400);

  const path = `media/${Date.now()}-${name}`;
  const headers = {
    authorization: `Bearer ${env.GITHUB_TOKEN}`,
    accept: 'application/vnd.github+json',
    'user-agent': 'anipix-media',
    'content-type': 'application/json',
  };

  const put = await fetch(`https://api.github.com/repos/${REPO}/contents/${path}`, {
    method: 'PUT',
    headers,
    body: JSON.stringify({ message: `media: ${name}`, content: data, branch: BRANCH }),
  });

  if (!put.ok) {
    const detail = await put.text();
    return json(JSON.stringify({ ok: false, error: `GitHub ${put.status}: ${detail.slice(0, 140)}` }), 502);
  }

  return json(JSON.stringify({
    ok: true,
    url: `https://raw.githubusercontent.com/${REPO}/${BRANCH}/${path}`,
  }));
}

/* ---------------- view counter (stored in the repo, no KV needed) ---------------- */
const VIEWS_PATH = 'views.json';
let viewCache = {};          // in-memory counters for this isolate
let viewsFetchedAt = 0;
let lastFlushAt = 0;
const FLUSH_EVERY_MS = 3 * 60 * 1000;

async function readViews(env) {
  if (Date.now() - viewsFetchedAt < 60 * 1000) return viewCache;
  try {
    const res = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/${VIEWS_PATH}?t=${Date.now()}`);
    if (res.ok) {
      const j = await res.json();
      viewCache = (j && typeof j === 'object') ? j : {};
    }
  } catch (e) { /* ignore */ }
  viewsFetchedAt = Date.now();
  return viewCache;
}

async function flushViews(env) {
  if (!env.GITHUB_TOKEN) return;
  const headers = {
    authorization: `Bearer ${env.GITHUB_TOKEN}`,
    accept: 'application/vnd.github+json',
    'user-agent': 'anipix-views',
    'content-type': 'application/json',
  };
  const api = `https://api.github.com/repos/${REPO}/contents/${VIEWS_PATH}`;
  let sha;
  try {
    const cur = await fetch(api, { headers });
    if (cur.ok) {
      const meta = await cur.json();
      sha = meta.sha;
    }
  } catch (e) { /* ignore */ }

  const body = JSON.stringify(viewCache);
  try {
    await fetch(api, {
      method: 'PUT',
      headers,
      body: JSON.stringify({
        message: 'views: update counters',
        content: toBase64(body),
        branch: BRANCH,
        ...(sha ? { sha } : {}),
      }),
    });
    lastFlushAt = Date.now();
  } catch (e) { /* ignore */ }
}

async function handleView(request, env) {
  await readViews(env);

  if (request.method === 'POST') {
    let body;
    try { body = await request.json(); } catch (e) { body = null; }
    const id = body && String(body.id || '');
    if (!id) return json(JSON.stringify({ ok: false, error: 'id required' }), 400);

    viewCache[id] = (parseInt(viewCache[id] || '0', 10) || 0) + 1;

    /* write to the repo at most every few minutes */
    if (Date.now() - lastFlushAt > FLUSH_EVERY_MS) {
      lastFlushAt = Date.now();
      await flushViews(env);
    }
    return json(JSON.stringify({ ok: true, id, views: viewCache[id] }));
  }

  return json(JSON.stringify({ ok: true, views: viewCache }));
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.pathname === '/api/health') {
      return json(JSON.stringify({
        ok: true,
        publishKey: !!(env.PUBLISH_KEY || PUBLISH_KEY_SHA256),
        githubToken: !!env.GITHUB_TOKEN,
        version: 'v2026-11-12-tg7',
      }));
    }
    if (url.pathname === '/api/test-tg') {
      const key = url.searchParams.get('key') || '';
      const kh = key ? await sha256Hex(key) : '';
      const okKey = (env.PUBLISH_KEY && key === env.PUBLISH_KEY) || kh === PUBLISH_KEY_SHA256;
      if (!okKey) return json(JSON.stringify({ ok: false, error: 'wrong key' }), 401);
      if (!env.TELEGRAM_TOKEN) return json(JSON.stringify({ ok: false, error: 'TELEGRAM_TOKEN missing' }));

      const chat = env.TELEGRAM_CHAT || TG_CHAT_DEFAULT;
      const res = await fetch(`https://api.telegram.org/bot${env.TELEGRAM_TOKEN}/sendMessage`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          chat_id: chat,
          text: '✅ <b>AniPix Stream</b>\n\nBot connected. Naya episode publish karte hi post yahan aayega.',
          parse_mode: 'HTML',
          reply_markup: { inline_keyboard: [
            [{ text: '▶️ Open AniPix Stream', url: SITE }],
            [{ text: '📱 Open in AniPix Stream App', url: APP_URL }],
            [{ text: '💬 Join Our Group', url: GROUP_URL }],
          ] },
        }),
      });
      const body = await res.text();
      return json(JSON.stringify({ ok: res.ok, chat, telegram: body.slice(0, 500) }));
    }
    if (url.pathname === '/app-ads.txt') {
      try {
        const r = await fetch(`https://raw.githubusercontent.com/${REPO}/${BRANCH}/app-ads.txt?t=${Date.now()}`);
        if (r.ok) {
          return new Response(await r.text(), {
            headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'public, max-age=600' },
          });
        }
      } catch (e) { /* fall through */ }
      return new Response('', { status: 404 });
    }
    if (url.pathname === '/api/adview' || url.pathname === '/api/adviews') return handleAdView(request, env);
    if (url.pathname === '/api/ads') return handleAds(request, env, url);
    if (url.pathname === '/api/post/delete') return handlePostDelete(request, env);
    if (url.pathname === '/api/post') return handlePosts(request, env, url);
    if (url.pathname === '/api/report') return handleReport(request, env, url);
    if (url.pathname === '/api/media') return handleMedia(request, env);
    if (url.pathname === '/api/view') return handleView(request, env);
    if (url.pathname === '/api/vast') return handleVast(request);
    if (url.pathname === '/api/library') return handleLibrary(request, env);

    if (env.ASSETS) return env.ASSETS.fetch(request);
    return new Response('Not found', { status: 404 });
  },
};
