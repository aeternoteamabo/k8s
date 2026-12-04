import { readFile } from 'node:fs/promises';
import pg from 'pg';

let cachedCredentials;
let issuingCredentials;

async function vault(path, options = {}) {
  const response = await fetch(new URL(`/v1/${path}`, process.env.VAULT_ADDR), {
    ...options,
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) throw new Error(`Vault ${path}: HTTP ${response.status}`);
  if (response.status !== 204) return response.json();
}

async function issueCredentials() {
  const requestedAt = Date.now();
  const tokenFile = process.env.VAULT_TOKEN_FILE ?? '/var/run/secrets/vault/token';
  const jwt = (await readFile(tokenFile, 'utf8')).trim();
  const { auth } = await vault('auth/kubernetes/login', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ role: 'paste-api', jwt }),
  });

  const headers = { 'X-Vault-Token': auth.client_token };
  try {
    const { data, lease_duration } = await vault('database/creds/paste-api', { headers });
    return {
      user: data.username,
      password: data.password,
      refreshAt: requestedAt + 800 * Math.min(auth.lease_duration, lease_duration),
    };
  } catch (error) {
    await vault('auth/token/revoke-self', { method: 'POST', headers }).catch(() => {});
    throw error;
  }
}

async function getCredentials() {
  if (cachedCredentials && Date.now() < cachedCredentials.refreshAt) {
    return cachedCredentials;
  }

  issuingCredentials ??= issueCredentials()
    .then(credentials => {
      cachedCredentials = credentials;
      return credentials;
    })
    .finally(() => { issuingCredentials = undefined; });

  return issuingCredentials;
}

export async function query(text, values) {
  const credentials = await getCredentials();
  const client = new pg.Client({
    host: process.env.PGHOST ?? 'postgres.db-lab.svc.cluster.local',
    database: process.env.PGDATABASE ?? 'paste',
    user: credentials.user,
    password: credentials.password,
    connectionTimeoutMillis: 3000,
    statement_timeout: 5000,
    query_timeout: 6000,
  });

  try {
    await client.connect();
    return await client.query(text, values);
  } catch (error) {
    if (error.code?.startsWith('28') && cachedCredentials === credentials) {
      cachedCredentials = undefined;
    }
    throw error;
  } finally {
    await client.end();
  }
}
