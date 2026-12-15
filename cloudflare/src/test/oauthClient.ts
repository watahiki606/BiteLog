// OAuth の認可コードの流れを、Worker の入口に対して端から端まで通す道具。
// 同意画面の POST に入れるセッションは、手元の秘密鍵で作った JWT。本番に開発用の抜け道は無い
import { createExecutionContext, env } from 'cloudflare:test';
import { issueSessionJwt } from '../middleware/auth';
import worker from '../worker';

export const SECRET = 'dev-and-test-secret';
export const ORIGIN: string = env.PUBLIC_ORIGIN;
export const REDIRECT_URI = 'https://client.example/callback';

/** 同意画面にログインボタンを出すため、サインインの設定を足す */
export const testEnv = { ...env, GOOGLE_WEB_CLIENT_ID: 'google-web-client', APPLE_WEB_SERVICE_ID: 'apple.web.service' };

export function call(path: string, init?: RequestInit): Promise<Response> {
  return worker.fetch!(new Request(`${ORIGIN}${path}`, init), testEnv, createExecutionContext());
}

export const jwtFor = (userId: string) => issueSessionJwt(userId, SECRET);

export async function register(clientName = 'Test Client'): Promise<string> {
  const res = await call('/oauth/register', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      client_name: clientName,
      redirect_uris: [REDIRECT_URI],
      token_endpoint_auth_method: 'none',
      grant_types: ['authorization_code', 'refresh_token'],
      response_types: ['code'],
    }),
  });
  if (res.status !== 201) throw new Error(`register failed: ${res.status} ${await res.text()}`);
  return ((await res.json()) as { client_id: string }).client_id;
}

const base64Url = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

export async function pkce() {
  const verifier = base64Url(crypto.getRandomValues(new Uint8Array(32)));
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)));
  return { verifier, challenge: base64Url(digest) };
}

export type ConsentPage = { res: Response; html: string; handle: string; cookie: string };

export async function openConsent(clientId: string, challenge: string, scope = 'bitelog:read bitelog:write'): Promise<ConsentPage> {
  const params = new URLSearchParams({
    response_type: 'code',
    client_id: clientId,
    redirect_uri: REDIRECT_URI,
    code_challenge: challenge,
    code_challenge_method: 'S256',
    state: 'state-1',
    resource: `${ORIGIN}/mcp`,
    scope,
  });
  const res = await call(`/authorize?${params}`);
  const html = await res.text();
  const handle = /name="handle" value="([^"]+)"/.exec(html)?.[1] ?? '';
  // 型定義に getSetCookie が無い。同意画面は束縛用の Cookie を1つだけ返す
  const cookie = (res.headers as Headers & { getSetCookie(): string[] }).getSetCookie().map((c: string) => c.split(';')[0]).join('; ');
  return { res, html, handle, cookie };
}

export function submitConsent(page: ConsentPage, fields: Record<string, string>): Promise<Response> {
  return call('/authorize', {
    method: 'POST',
    headers: { Cookie: page.cookie, 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ handle: page.handle, ...fields }),
  });
}

export async function exchangeCode(clientId: string, location: string, verifier: string): Promise<Response> {
  const code = new URL(location).searchParams.get('code') ?? '';
  return call('/oauth/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code,
      redirect_uri: REDIRECT_URI,
      client_id: clientId,
      code_verifier: verifier,
      resource: `${ORIGIN}/mcp`,
    }),
  });
}

/** 利用者が「見るだけ」か「記録もする」を選んで許可した AI のアクセストークンを得る */
export async function connect(userId: string, access: 'read' | 'write'): Promise<string> {
  const clientId = await register();
  const { verifier, challenge } = await pkce();
  const page = await openConsent(clientId, challenge);
  const approved = await submitConsent(page, { session: await jwtFor(userId), access });
  if (approved.status !== 302) throw new Error(`approve failed: ${approved.status} ${await approved.text()}`);
  const token = await exchangeCode(clientId, approved.headers.get('Location')!, verifier);
  if (!token.ok) throw new Error(`token failed: ${token.status} ${await token.text()}`);
  return ((await token.json()) as { access_token: string }).access_token;
}
