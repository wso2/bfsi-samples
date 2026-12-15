/**
 * Standalone mock backend for the ipaas frontend — zero dependencies, Node
 * built-ins only. It stands in for the identity platform (OIDC) and the
 * Choreo platform APIs so the real login flow and the authenticated shell run
 * with no real backend.
 *
 * It does NOT touch the app source. The app talks to it purely through runtime
 * config: icp/start.sh puts icp/console-config.json in the console's ipaas/public/config.json.
 *
 *   ./icp/start.sh                     # https on :9446, with the POC engine's admin token
 *
 * The real sign-in flow is preserved end to end:
 *   loginWithOIDC  → GET  /authorize   (HTML redirect back to the app's /signin)
 *   /signin        → POST /token       (fake OIDC tokens; id_token is a real JWT shape)
 *                  → GET  /user-mgt/1.0.0/validate/user  (resolves the org)
 *                  → POST /projects/1.0.0/graphql         (projects list)
 */

import https from 'node:https';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { randomUUID } from 'node:crypto';

const __dirname = dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT) || 9446;

// ── The single fake org / user every mock flow is scoped to ──────────────────
// The local engine the console shows (see /context-engines below). ENGINE_TOKEN is an admin token from the
// engine's static-tokens.json, given at start and never logged: ENGINE_TOKEN=… node local/ui-mock-server/server.mjs
const ENGINE_URL = (process.env.ENGINE_URL || 'http://127.0.0.1:8000').replace(/\/+$/, '');
const ENGINE_TOKEN = process.env.ENGINE_TOKEN || '';
const ENGINE_NAME = process.env.ENGINE_NAME || 'local-engine';
const STARTED = new Date().toISOString();
// The demo's workflow integration (banking-demos/insight_workflows): its workflow management API, which the
// console's Workflows and Human Tasks pages call. Reached through this server's /wf/* (the console is on https).
const WORKFLOW_URL = (process.env.WORKFLOW_URL || 'http://127.0.0.1:8234/workflow').replace(/\/+$/, '');

// Forward /engine/<path> to the engine, with the engine's token in place of the console's.
async function proxyToEngine(req, res, url) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const body = chunks.length ? Buffer.concat(chunks) : undefined;
  const headers = { Authorization: `Bearer ${ENGINE_TOKEN}` };
  for (const h of ['content-type', 'accept', 'idempotency-key']) if (req.headers[h]) headers[h] = req.headers[h];
  const target = `${ENGINE_URL}${url.pathname.slice('/engine'.length) || '/'}${url.search}`;
  try {
    const r = await fetch(target, { method: req.method, headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : body });
    const out = Buffer.from(await r.arrayBuffer());
    log(req.method, url.pathname, `engine ${r.status}`);
    res.writeHead(r.status, { 'Content-Type': r.headers.get('content-type') || 'application/json' });
    res.end(out);
  } catch (err) {
    log(req.method, url.pathname, `engine unreachable: ${err.message}`);
    json(res, { error: 'engine unreachable', detail: String(err.message) }, 502);
  }
}

const ORG = { handle: 'dev-org', numericId: 1, uuid: '00000000-0000-4000-8000-000000000001' };
const USER = { userId: 'dev-user', username: 'dev@example.com', displayName: 'Dev User' };

// A structurally-valid (unsigned) JWT whose claims handleOIDCCallback reads.
function mockIdToken() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const header = b64({ alg: 'none', typ: 'JWT' });
  const payload = b64({
    sub: USER.userId,
    username: USER.username,
    preferred_username: USER.username,
    email: USER.username,
    name: USER.displayName,
  });
  return `${header}.${payload}.mock-signature`;
}

// An unsigned JWT access token with the claims the newer console reads (AuthProvider toSession / isExpired):
// the organisation (ouHandle, ouId, ouName), the user (sub), the granted scopes and an expiry.
function mockAccessToken() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  return `${b64({ alg: 'none', typ: 'JWT' })}.${b64({
    sub: USER.userId, username: USER.username, email: USER.username,
    ouHandle: ORG.handle, ouId: ORG.uuid, ouName: 'Dev Org',
    scope: 'openid profile email groups', iat: now, exp: now + 86400,
  })}.mock-signature`;
}

// Forward /wf/<path> to the workflow management API.
async function proxyToWorkflow(req, res, url) {
  const chunks = [];
  for await (const c of req) chunks.push(c);
  const body = chunks.length ? Buffer.concat(chunks) : undefined;
  const headers = {};
  for (const h of ['content-type', 'accept', 'x-user-roles', 'x-user-id']) if (req.headers[h]) headers[h] = req.headers[h];
  // The console's test key names no caller, and the workflow API serves run details and human tasks only to a
  // caller with roles: sign the console's calls as the demo's card officer (the role its approval tasks name).
  headers['x-user-roles'] ||= process.env.WORKFLOW_ROLES || 'CARD_OFFICER';
  headers['x-user-id'] ||= process.env.WORKFLOW_USER || 'card-officer-1';
  const target = `${WORKFLOW_URL}${url.pathname.slice('/wf'.length) || '/'}${url.search}`;
  try {
    const r = await fetch(target, { method: req.method, headers, body: ['GET', 'HEAD'].includes(req.method) ? undefined : body });
    const out = Buffer.from(await r.arrayBuffer());
    log(req.method, url.pathname, `workflow ${r.status}`);
    res.writeHead(r.status, { 'Content-Type': r.headers.get('content-type') || 'application/json' });
    res.end(out);
  } catch (err) {
    log(req.method, url.pathname, `workflow API unreachable: ${err.message}`);
    json(res, { error: 'workflow API unreachable', detail: String(err.message) }, 502);
  }
}

// ── small helpers ────────────────────────────────────────────────────────────
function cors(req, res) {
  res.setHeader('Access-Control-Allow-Origin', req.headers.origin || '*');
  // The Thunder SDK sends its token request with credentials, which needs this beside a specific origin.
  if (req.headers.origin) res.setHeader('Access-Control-Allow-Credentials', 'true');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, PATCH, DELETE, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', req.headers['access-control-request-headers'] || 'Authorization, Content-Type, Idempotency-Key');
  res.setHeader('Access-Control-Max-Age', '86400');
}
function json(res, body, status = 200) {
  res.writeHead(status, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body));
}
function readBody(req) {
  return new Promise((resolve) => {
    let data = '';
    req.on('data', (c) => (data += c));
    req.on('end', () => resolve(data));
  });
}
function log(method, path, note = '') {
  // eslint-disable-next-line no-console
  console.log(`  ${method.padEnd(6)} ${path}${note ? `  → ${note}` : ''}`);
}

// ── routes ───────────────────────────────────────────────────────────────────
async function handle(req, res, url) {
  // Newer consoles (Thunder SDK) build the OAuth endpoints from the auth base URL instead of reading discovery:
  // ${VITE_AUTH_BASE_URL}/oauth2/{authorize,token,logout,revoke,jwks}. Serve them with the routes below.
  const OAUTH2 = { authorize: '/authorize', token: '/token', logout: '/logout', revoke: '/auth/revoke-token', jwks: '/auth/jwks' };
  const m = /^\/auth\/oauth2\/(\w+)$/.exec(url.pathname);
  const pathname = m && OAUTH2[m[1]] ? OAUTH2[m[1]] : url.pathname;
  const method = req.method || 'GET';

  // OIDC discovery, for consoles that sign in with the Thunder SDK: it reads `${VITE_AUTH_BASE_URL}/.well-known/
  // openid-configuration` and requires the issuer to equal that base URL (https://localhost:9446/auth). The
  // endpoints are this server's own mock routes. ID-token signatures aren't checked by the console.
  if (method === 'GET' && pathname === '/auth/.well-known/openid-configuration') {
    const origin = `https://${req.headers.host}`;
    log(method, pathname, 'discovery');
    return json(res, {
      issuer: `${origin}/auth`,
      authorization_endpoint: `${origin}/authorize`,
      token_endpoint: `${origin}/token`,
      end_session_endpoint: `${origin}/logout`,
      revocation_endpoint: `${origin}/auth/revoke-token`,
      jwks_uri: `${origin}/auth/jwks`,
      response_types_supported: ['code'],
      grant_types_supported: ['authorization_code', 'refresh_token'],
      code_challenge_methods_supported: ['S256'],
      scopes_supported: ['openid', 'profile', 'email', 'groups'],
      subject_types_supported: ['public'],
      id_token_signing_alg_values_supported: ['none', 'RS256'],
      token_endpoint_auth_methods_supported: ['none'],
    });
  }
  if (method === 'GET' && pathname === '/auth/jwks') {
    return json(res, { keys: [] });
  }

  // OIDC authorize — a top-level navigation. Echo the OAuth state back to the
  // app's /signin with a fake code, exactly like a real IdP redirect.
  if (method === 'GET' && pathname === '/authorize') {
    const redirectUri = url.searchParams.get('redirect_uri') || '';
    const state = url.searchParams.get('state') || '';
    const dest = `${redirectUri}?code=mock-auth-code&state=${encodeURIComponent(state)}`;
    log(method, pathname, `redirect → ${dest}`);
    res.writeHead(302, { Location: dest });
    res.end();
    return;
  }

  // OIDC logout — clear and bounce back to the app origin.
  if (method === 'GET' && pathname === '/logout') {
    const post = url.searchParams.get('post_logout_redirect_uri') || '/';
    res.writeHead(302, { Location: post });
    res.end();
    return;
  }

  // OIDC token exchange.
  if (method === 'POST' && pathname === '/token') {
    log(method, pathname, 'issue tokens');
    return json(res, {
      access_token: mockAccessToken(),
      id_token: mockIdToken(),
      refresh_token: 'mock-refresh-token',
      token_type: 'Bearer',
      expires_in: 86400,
    });
  }

  // Org discovery (primary path used by handleOIDCCallback).
  if (method === 'GET' && pathname === '/user-mgt/1.0.0/validate/user') {
    log(method, pathname, ORG.handle);
    return json(res, { organizations: [{ id: String(ORG.numericId), handle: ORG.handle }], isNewUserSignup: false });
  }

  // Org list (fetchOrgs / fetchOrgList).
  if (method === 'GET' && pathname === '/orgs/1.0.0/orgs') {
    log(method, pathname, ORG.handle);
    return json(res, { organizations: [{ handle: ORG.handle, id: ORG.numericId, uuid: ORG.uuid }] });
  }

  // Local session lifecycle.
  if (method === 'POST' && pathname === '/auth/revoke-token') {
    log(method, pathname);
    res.writeHead(200);
    return res.end('OK');
  }
  if (method === 'POST' && pathname === '/auth/refresh-token') {
    log(method, pathname);
    return json(res, { token: 'mock-asgardeo-access-token', expiresIn: 86400, refreshToken: 'mock-refresh-token', refreshTokenExpiresIn: 86400 });
  }

  // Platform GraphQL (projects, etc.).
  if (method === 'POST' && pathname.endsWith('/graphql')) {
    const raw = await readBody(req);
    let query = '';
    try {
      const parsed = JSON.parse(raw);
      query = `${parsed.operationName ?? ''} ${parsed.query ?? ''}`;
    } catch {
      /* ignore */
    }
    if (/createProject/i.test(query)) {
      log(method, pathname, 'createProject');
      return json(res, { data: { createProject: { id: 'dev-default-project', handler: 'default' } } });
    }
    log(method, pathname, 'projects: []');
    // Empty project list → post-login routing lands on the projects/redirect page.
    return json(res, { data: { projects: [] } });
  }

  // NOTE: the Context Engine is intentionally NOT mocked. With CONTEXT_ENGINE_API_URL
  // left unset, the app falls back to the `/context-engine-proxy` Vite proxy, so
  // /v1/* calls reach the real (local) engine — this mock only fakes auth/session.

  // Subscriptions — SubscriptionList is `{ count, list }`, not an array, so the
  // generic fallback would break callers that read `.list`. No paid plan.
  if (method === 'GET' && /\/api\/organizations\/[^/]+\/subscriptions$/.test(pathname)) {
    log(method, pathname, 'free tier');
    return json(res, { count: 0, cloudType: 'devant', list: [] });
  }

  // Component usage vs. free-tier allowance — the client reads `res.data`.
  if (method === 'GET' && /\/component-mgt\/1\.0\.0\/orgs\/[^/]+\/component-limits$/.test(pathname)) {
    log(method, pathname, '0/0');
    return json(res, { data: { componentCount: 0, billableComponentCount: 0 } });
  }

  // ── The local engine, for consoles that list engines through the BFF (/context-engines) ──
  // One engine record for the engine running on this machine. Its console API is this server's
  // /engine/*, which forwards to the engine with the engine's own admin token (ENGINE_TOKEN), since
  // the console sends its platform login token, which the local engine does not accept.
  const engineRecord = () => ({
    name: ENGINE_NAME, environment: 'development', project: 'context-engines', component: ENGINE_NAME,
    displayName: 'Local engine', description: `The engine at ${ENGINE_URL}`, status: 'running',
    createdAt: STARTED, startedAt: STARTED, consoleApiUrl: `https://${req.headers.host}/engine`,
    publicApiUrl: ENGINE_URL, apiEnabled: true, mcpEnabled: true,
  });
  if (method === 'GET' && pathname === '/context-engines') {
    log(method, pathname, ENGINE_TOKEN ? `1 engine (${ENGINE_URL})` : 'no engine: start with ENGINE_TOKEN set');
    return json(res, { items: ENGINE_TOKEN ? [engineRecord()] : [] });
  }
  if (method === 'GET' && pathname === `/context-engines/${ENGINE_NAME}`) {
    return json(res, engineRecord());
  }
  if (method === 'POST' && pathname === `/context-engines/${ENGINE_NAME}/console-access`) {
    return json(res, { consoleApiUrl: `https://${req.headers.host}/engine`, apiKey: 'mock-console-key',
      expiresAt: new Date(Date.now() + 3600_000).toISOString() });
  }
  if (pathname === '/engine' || pathname.startsWith('/engine/')) {
    return proxyToEngine(req, res, url);
  }

  // ── The demo's project and its workflow integration, for the Workflows pages ──
  const PROJECT = { id: 'banking-demos', orgId: ORG.numericId, name: 'Banking demos', handler: 'banking-demos', description: 'Horizon Bank insight demos',
    version: '1.0.0', createdDate: STARTED, updatedAt: STARTED, region: 'local', type: 'project', defaultDeploymentPipelineId: '' };
  const COMPONENT = { projectId: PROJECT.id, id: 'insight-workflows', name: 'insight-workflows', handler: 'insight-workflows', displayName: 'Insight workflows',
    displayType: 'ballerinaWorkflow', componentType: 'ballerinaWorkflow', componentSubType: null, description: 'Promotion campaigns, card upgrades and insight runs (Temporal, task queue BANK_INSIGHT_QUEUE)',
    status: 'active', version: '1.0.0', createdAt: STARTED, lastBuildDate: STARTED, orgHandler: ORG.handle,
    deploymentTracks: [{ id: 'main', branch: 'main', latest: true }] };
  const ENV = { id: 'development', name: 'Development', critical: false, dpId: 'local' };
  const RELEASE = 'local-release';
  if (method === 'GET' && pathname === '/projects') return json(res, { items: [PROJECT] });
  if (method === 'GET' && pathname === `/projects/${PROJECT.id}`) return json(res, PROJECT);
  if (method === 'GET' && pathname === `/projects/${PROJECT.id}/components`) return json(res, { items: [COMPONENT] });
  if (method === 'GET' && pathname === `/projects/${PROJECT.id}/components/${COMPONENT.handler}`) return json(res, COMPONENT);
  if (method === 'GET' && pathname === '/environments') return json(res, { items: [ENV] });
  if (method === 'GET' && pathname === `/components/${COMPONENT.id}/deployments`) {
    return json(res, { releaseId: RELEASE, cron: '', cronTimezone: '', deploymentStatusV2: 'ACTIVE', invokeUrl: `https://${req.headers.host}/wf` });
  }
  if (method === 'GET' && pathname === `/components/${COMPONENT.id}/releases/${RELEASE}/endpoints`) {
    const [host, port] = String(req.headers.host).split(':');
    return json(res, { endpoints: [{ name: 'workflow-management', displayName: 'Workflow Management API', type: 'REST', port: 8234, visibility: ['Public'],
      urls: { external: { scheme: 'https', host, port: Number(port) || 443, path: '/wf' }, internal: { scheme: 'http', host: '127.0.0.1', port: 8234, path: '/workflow' } } }] });
  }
  if (method === 'GET' && pathname === `/components/${COMPONENT.id}/user-portal`) return json(res, { environments: [] });
  if (pathname.startsWith(`/components/${COMPONENT.id}/`) && pathname.endsWith('/security')) {
    return json(res, { mode: 'none', publicUrl: `https://${req.headers.host}/wf`, editable: false });
  }
  if (method === 'POST' && pathname.endsWith('/test-key')) {
    return json(res, { apiKey: 'mock-test-key', name: 'test-key', expiresAt: new Date(Date.now() + 3600_000).toISOString() });
  }
  if (pathname === '/wf' || pathname.startsWith('/wf/')) return proxyToWorkflow(req, res, url);
  // Marketing e-mail consent already answered, so the console shows no "Welcome / Subscribe" prompt.
  if (pathname === '/marketing-consent') return method === 'GET' ? json(res, { consentStatus: 'Unsubscribed', optoutOfEmails: true }) : json(res, {});

  // A component's links (connections, resources): none here. The overview reads `environments` off it.
  if (method === 'GET' && /^\/components\/[^/]+\/links$/.test(pathname)) {
    return json(res, { kind: 'ballerina', resources: [], used: {}, usedByOrphaned: {}, connections: [], fieldLinks: {},
      endpointLinks: {}, orphaned: [], env: {}, environments: [] });
  }

  // Fallback: keep the app from hard-erroring on endpoints we have not mocked
  // yet. GETs get an empty collection, everything else an empty object. Logged
  // so it is obvious which handler to add next.
  log(method, pathname, 'UNMOCKED → empty');
  return json(res, method === 'GET' ? [] : {});
}

// ── server ─────────────────────────────────────────────────────────────────
const options = {
  key: readFileSync(join(__dirname, 'state', 'key.pem')),
  cert: readFileSync(join(__dirname, 'state', 'cert.pem')),
};

https
  .createServer(options, async (req, res) => {
    const url = new URL(req.url || '/', `https://localhost:${PORT}`);
    cors(req, res);
    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }
    try {
      await handle(req, res, url);
    } catch (err) {
      // eslint-disable-next-line no-console
      console.error('mock-server error:', err);
      json(res, { error: String(err) }, 500);
    }
  })
  .listen(PORT, () => {
    // eslint-disable-next-line no-console
    console.log(`\n🧪 ipaas mock backend on https://localhost:${PORT}`);
    // eslint-disable-next-line no-console
    console.log(`   org=${ORG.handle} user=${USER.username}\n   requests:`);
  });
