import 'dotenv/config';
import express from 'express';
import { spawn } from 'node:child_process';
import fs from 'node:fs/promises';
import path from 'node:path';

const app = express();
const PORT = Number(process.env.PORT || 3000);
const CLIENT_ID = process.env.SOUNDCLOUD_CLIENT_ID;
const CLIENT_SECRET = process.env.SOUNDCLOUD_CLIENT_SECRET;
const TOKEN_CACHE_FILE = path.resolve(process.env.TOKEN_CACHE_FILE || '.soundcloud-token.json');
const API_BASE = 'https://api.soundcloud.com';
const FFMPEG_PATH = process.env.FFMPEG_PATH || 'ffmpeg';
const AUTH_BASE = 'https://secure.soundcloud.com';
const REDIRECT_URI = process.env.SOUNDCLOUD_REDIRECT_URI || 'pulseeq://soundcloud/callback';
const ALLOWED_STREAM_HOSTS = new Set(['playback.media-streaming.soundcloud.cloud']);

app.disable('x-powered-by');
app.set('trust proxy', process.env.TRUST_PROXY === 'true' ? 1 : false);
app.use(express.json({ limit: '32kb' }));

// A modest per-IP guardrail for a personal deployment. Add your own access
// control before exposing this service as a public multi-user API.
const rateBuckets = new Map();
app.use((req, res, next) => {
  if (req.path === '/health') return next();
  const key = req.ip || req.socket.remoteAddress || 'unknown';
  const now = Date.now();
  const bucket = rateBuckets.get(key) || { start: now, count: 0 };
  if (now - bucket.start > 60_000) {
    bucket.start = now;
    bucket.count = 0;
  }
  bucket.count += 1;
  rateBuckets.set(key, bucket);
  if (bucket.count > 90) {
    return res.status(429).json({ error: 'Too many requests. Try again in a minute.' });
  }
  next();
});

let tokenState = null;

function credentialsReady() {
  return Boolean(CLIENT_ID && CLIENT_SECRET);
}

async function readSavedToken() {
  if (tokenState) return tokenState;
  try {
    tokenState = JSON.parse(await fs.readFile(TOKEN_CACHE_FILE, 'utf8'));
    return tokenState;
  } catch {
    return null;
  }
}

async function saveToken(nextToken) {
  tokenState = {
    access_token: nextToken.access_token,
    refresh_token: nextToken.refresh_token,
    expires_at: Date.now() + Math.max(60, Number(nextToken.expires_in || 3600)) * 1000
  };
  await fs.writeFile(TOKEN_CACHE_FILE, JSON.stringify(tokenState), { mode: 0o600 });
  try { await fs.chmod(TOKEN_CACHE_FILE, 0o600); } catch { /* Some hosts do not support chmod. */ }
  return tokenState;
}

async function postTokenForm(fields, useBasicAuth = false) {
  const headers = { 'content-type': 'application/x-www-form-urlencoded', accept: 'application/json' };
  if (useBasicAuth) {
    const basic = Buffer.from(`${CLIENT_ID}:${CLIENT_SECRET}`).toString('base64');
    headers.authorization = `Basic ${basic}`;
  }
  const response = await fetch(`${AUTH_BASE}/oauth/token`, {
    method: 'POST',
    headers,
    body: new URLSearchParams(fields)
  });
  const data = await response.json().catch(() => ({}));
  if (!response.ok || !data.access_token) {
    const message = data.error_description || data.message || `SoundCloud token request failed (${response.status}).`;
    throw new Error(message);
  }
  return data;
}

async function getAccessToken() {
  if (!credentialsReady()) {
    const error = new Error('SoundCloud API credentials are missing. Add SOUNDCLOUD_CLIENT_ID and SOUNDCLOUD_CLIENT_SECRET to the backend .env file.');
    error.status = 503;
    throw error;
  }

  const saved = await readSavedToken();
  if (saved?.access_token && saved.expires_at > Date.now() + 90_000) {
    return saved.access_token;
  }

  // SoundCloud refresh tokens are single-use; always persist the replacement
  // token returned by the refresh response.
  if (saved?.refresh_token) {
    try {
      const refreshed = await postTokenForm({
        grant_type: 'refresh_token',
        client_id: CLIENT_ID,
        client_secret: CLIENT_SECRET,
        refresh_token: saved.refresh_token
      });
      const updated = await saveToken(refreshed);
      return updated.access_token;
    } catch (error) {
      console.warn('SoundCloud refresh failed; requesting a new app token:', error.message);
    }
  }

  const fresh = await postTokenForm({ grant_type: 'client_credentials' }, true);
  const updated = await saveToken(fresh);
  return updated.access_token;
}

async function soundCloudRequest(url) {
  const accessToken = await getAccessToken();
  const response = await fetch(url, {
    headers: {
      authorization: `OAuth ${accessToken}`,
      accept: 'application/json; charset=utf-8'
    },
    redirect: 'follow'
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    const message = body.message || body.error || `SoundCloud API error (${response.status}).`;
    const error = new Error(message);
    error.status = response.status;
    throw error;
  }
  return response;
}

app.get('/health', (_req, res) => {
  res.json({ ok: true, credentialsConfigured: credentialsReady() });
});

// OAuth user-account endpoints. The client secret stays on this backend;
// the iOS app stores only the user's short-lived/refresh tokens in Keychain.
app.get('/api/auth/config', (_req, res) => {
  res.json({
    configured: credentialsReady(),
    client_id: credentialsReady() ? CLIENT_ID : null,
    redirect_uri: REDIRECT_URI
  });
});

app.post('/api/auth/exchange', async (req, res, next) => {
  try {
    if (!credentialsReady()) {
      return res.status(503).json({ error: 'SoundCloud OAuth is not configured on this backend.' });
    }
    const code = String(req.body?.code || '');
    const codeVerifier = String(req.body?.code_verifier || '');
    const redirectURI = String(req.body?.redirect_uri || '');
    if (!code || code.length > 4096 || !codeVerifier || codeVerifier.length < 43 || codeVerifier.length > 128) {
      return res.status(400).json({ error: 'Invalid SoundCloud authorization response.' });
    }
    if (redirectURI !== REDIRECT_URI) {
      return res.status(400).json({ error: 'The SoundCloud redirect URI does not match the backend configuration.' });
    }
    const token = await postTokenForm({
      grant_type: 'authorization_code',
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
      redirect_uri: REDIRECT_URI,
      code_verifier: codeVerifier,
      code
    });
    res.set('Cache-Control', 'no-store');
    res.json({
      access_token: token.access_token,
      refresh_token: token.refresh_token,
      expires_in: Number(token.expires_in || 3600),
      token_type: token.token_type || 'Bearer'
    });
  } catch (error) {
    next(error);
  }
});

app.post('/api/auth/refresh', async (req, res, next) => {
  try {
    if (!credentialsReady()) {
      return res.status(503).json({ error: 'SoundCloud OAuth is not configured on this backend.' });
    }
    const refreshToken = String(req.body?.refresh_token || '');
    if (!refreshToken || refreshToken.length > 8192) {
      return res.status(400).json({ error: 'A valid SoundCloud refresh token is required.' });
    }
    const token = await postTokenForm({
      grant_type: 'refresh_token',
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
      refresh_token: refreshToken
    });
    res.set('Cache-Control', 'no-store');
    res.json({
      access_token: token.access_token,
      refresh_token: token.refresh_token,
      expires_in: Number(token.expires_in || 3600),
      token_type: token.token_type || 'Bearer'
    });
  } catch (error) {
    next(error);
  }
});

function userTokenFromRequest(req) {
  const authorization = String(req.get('authorization') || '');
  if (!authorization.startsWith('Bearer ')) {
    const error = new Error('Connect your SoundCloud account first.');
    error.status = 401;
    throw error;
  }
  const token = authorization.slice(7).trim();
  if (!token || token.length > 8192) {
    const error = new Error('The SoundCloud sign-in token is invalid.');
    error.status = 401;
    throw error;
  }
  return token;
}

async function soundCloudUserRequest(pathname, accessToken, options = {}) {
  const response = await fetch(`${API_BASE}${pathname}`, {
    method: options.method || 'GET',
    headers: {
      authorization: `OAuth ${accessToken}`,
      accept: 'application/json; charset=utf-8'
    },
    redirect: 'follow'
  });
  if (!response.ok) {
    const body = await response.json().catch(() => ({}));
    const error = new Error(body.message || body.error || `SoundCloud account request failed (${response.status}).`);
    error.status = response.status;
    throw error;
  }
  return response;
}

app.get('/api/me', async (req, res, next) => {
  try {
    const token = userTokenFromRequest(req);
    const response = await soundCloudUserRequest('/me', token);
    res.set('Cache-Control', 'no-store');
    res.json(await response.json());
  } catch (error) {
    next(error);
  }
});

app.get('/api/me/recently-played', async (req, res, next) => {
  try {
    const token = userTokenFromRequest(req);
    const response = await soundCloudUserRequest('/me/recently-played/tracks', token);
    res.set('Cache-Control', 'no-store');
    res.json(await response.json());
  } catch (error) {
    next(error);
  }
});

app.post('/api/auth/disconnect', async (req, res, next) => {
  try {
    const token = userTokenFromRequest(req);
    await soundCloudUserRequest('/disconnect', token, { method: 'POST' });
    res.status(204).end();
  } catch (error) {
    next(error);
  }
});

app.get('/api/search', async (req, res, next) => {
  try {
    const query = String(req.query.q || '').trim();
    if (!query || query.length > 100) {
      return res.status(400).json({ error: 'Enter a search term between 1 and 100 characters.' });
    }
    const url = new URL(`${API_BASE}/tracks`);
    url.searchParams.set('q', query);
    url.searchParams.set('access', 'playable');
    url.searchParams.set('limit', '25');
    url.searchParams.set('linked_partitioning', 'true');

    const upstream = await soundCloudRequest(url);
    const payload = await upstream.json();
    const collection = Array.isArray(payload.collection) ? payload.collection : [];
    const normalized = collection
      .filter(track => track && track.access === 'playable' && track.streamable !== false)
      .map(track => {
        const urn = track.urn || (track.id ? `soundcloud:tracks:${track.id}` : null);
        const id = Number(track.id ?? String(urn || '').split(':').pop());
        if (!urn || !Number.isSafeInteger(id) || id <= 0) return null;
        return {
          id,
          urn,
          title: track.title || 'Untitled track',
          user: { username: track.user?.username || 'SoundCloud creator' },
          artwork_url: track.artwork_url || null,
          duration: track.duration || null,
          permalink_url: track.permalink_url || null,
          access: track.access,
          streamable: track.streamable
        };
      })
      .filter(Boolean);
    res.json({ collection: normalized });
  } catch (error) {
    next(error);
  }
});

app.get('/api/tracks/:urn/audio', async (req, res, next) => {
  let transcoder;
  try {
    if (!/^soundcloud:tracks:\d+$/.test(req.params.urn)) {
      return res.status(400).json({ error: 'Invalid SoundCloud track URN.' });
    }

    // Fetch SoundCloud's authenticated stream metadata server-side, then
    // transcode the returned signed AAC HLS URL for the in-app EQ audio chain.
    const trackURN = encodeURIComponent(req.params.urn);
    const streamsResponse = await soundCloudRequest(`${API_BASE}/tracks/${trackURN}/streams`);
    const streams = await streamsResponse.json();

    // SoundCloud retired the legacy MP3 HLS fields after 2025-12-31.
    // Use the current AAC streams and fall back only to the lower AAC bitrate.
    const hlsURL = streams.hls_aac_160_url || streams.hls_aac_96_url;
    if (!hlsURL) {
      return res.status(404).json({ error: 'SoundCloud did not provide an AAC stream for this track. It may be restricted or unavailable in your region.' });
    }

    const parsedStreamURL = new URL(hlsURL);
    if (parsedStreamURL.protocol !== 'https:' || !ALLOWED_STREAM_HOSTS.has(parsedStreamURL.hostname)) {
      return res.status(502).json({ error: 'SoundCloud returned an unexpected AAC stream host.' });
    }

    // The returned HLS URL is signed. Do not forward the private OAuth token to
    // the media CDN; the API token is needed only for the authenticated API call.
    transcoder = spawn(FFMPEG_PATH, [
      '-nostdin', '-hide_banner', '-loglevel', 'error',
      '-protocol_whitelist', 'file,http,https,tcp,tls,crypto,data',
      '-i', hlsURL,
      '-map', '0:a:0', '-vn', '-sn', '-dn',
      '-c:a', 'libmp3lame', '-b:a', '160k',
      '-f', 'mp3', 'pipe:1'
    ], { stdio: ['ignore', 'pipe', 'pipe'] });

    await new Promise((resolve, reject) => {
      transcoder.once('spawn', resolve);
      transcoder.once('error', reject);
    });

    res.status(200);
    res.setHeader('content-type', 'audio/mpeg');
    res.setHeader('cache-control', 'no-store');
    res.setHeader('x-content-type-options', 'nosniff');
    transcoder.stderr.on('data', chunk => console.error(`ffmpeg: ${chunk.toString().trim()}`));
    transcoder.stdout.pipe(res);

    transcoder.once('close', code => {
      if (code !== 0 && !res.writableEnded) {
        console.error(`ffmpeg exited with code ${code}`);
        res.destroy(new Error('Audio transcoding failed.'));
      } else if (!res.writableEnded) {
        res.end();
      }
    });
    res.once('close', () => {
      if (!res.writableEnded && transcoder && !transcoder.killed) transcoder.kill('SIGTERM');
    });
  } catch (error) {
    if (transcoder && !transcoder.killed) transcoder.kill('SIGTERM');
    next(error);
  }
});

app.use((error, _req, res, _next) => {
  console.error(error);
  if (res.headersSent) return res.end();
  const status = Number(error.status) >= 400 && Number(error.status) < 600 ? Number(error.status) : 502;
  res.status(status).json({ error: error.message || 'The SoundCloud request failed.' });
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`PulseEQ SoundCloud backend listening on port ${PORT}`);
  if (!credentialsReady()) {
    console.warn('Missing SOUNDCLOUD_CLIENT_ID / SOUNDCLOUD_CLIENT_SECRET. Set them in .env to enable SoundCloud search and playback.');
  }
});
