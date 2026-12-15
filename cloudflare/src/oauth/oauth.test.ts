/// <reference types="@cloudflare/vitest-pool-workers" />
import { describe, it, expect } from 'vitest';
import {
  ORIGIN, REDIRECT_URI, call, connect, exchangeCode, jwtFor, openConsent, pkce, register, submitConsent,
} from '../test/oauthClient';

describe('OAuth の認可コードの流れ', () => {
  it('登録、同意、コード交換を通ってアクセストークンを得て、MCP を呼べる', async () => {
    const clientId = await register();
    const { verifier, challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    expect(page.res.status).toBe(200);
    expect(page.handle).not.toBe('');

    const approved = await submitConsent(page, { session: await jwtFor('google:user-a'), access: 'write' });
    expect(approved.status).toBe(302);
    const location = new URL(approved.headers.get('Location')!);
    expect(`${location.origin}${location.pathname}`).toBe(REDIRECT_URI);
    expect(location.searchParams.get('state')).toBe('state-1');

    const token = await exchangeCode(clientId, location.href, verifier);
    expect(token.status).toBe(200);
    const body = (await token.json()) as { access_token: string; scope: string };
    expect(body.scope.split(' ').sort()).toEqual(['bitelog:read', 'bitelog:write', 'offline_access']);

    const mcp = await call('/mcp', {
      method: 'POST',
      headers: { Authorization: `Bearer ${body.access_token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'ping' }),
    });
    expect(mcp.status).toBe(200);
    expect(await mcp.json()).toEqual({ jsonrpc: '2.0', id: 1, result: {} });
  });

  it('「見るだけ」を選ぶと書き込みのスコープは付かない', async () => {
    const clientId = await register();
    const { verifier, challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    const approved = await submitConsent(page, { session: await jwtFor('google:user-a'), access: 'read' });
    const token = await exchangeCode(clientId, approved.headers.get('Location')!, verifier);
    expect(((await token.json()) as { scope: string }).scope.split(' ').sort()).toEqual(['bitelog:read', 'offline_access']);
  });

  it('権限の値が読めなければ、広い権限ではなく見るだけにする', async () => {
    const clientId = await register();
    const { verifier, challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    const approved = await submitConsent(page, { session: await jwtFor('google:user-a'), access: 'admin' });
    const token = await exchangeCode(clientId, approved.headers.get('Location')!, verifier);
    expect(((await token.json()) as { scope: string }).scope).not.toContain('bitelog:write');
  });

  it('同意画面は、名前をエスケープし、行き先とログインボタンを出し、CSP と枠の禁止を付ける', async () => {
    const clientId = await register('<img src=x onerror=alert(1)>');
    const { challenge } = await pkce();
    const { res, html } = await openConsent(clientId, challenge);
    expect(html).not.toContain('<img src=x');
    expect(html).toContain('&#60;img src=x onerror=alert(1)&#62;');
    expect(html).toContain('client.example');
    expect(html).toContain('id="google-signin"');
    expect(html).toContain('id="appleid-signin"');

    const csp = res.headers.get('Content-Security-Policy')!;
    expect(csp).toContain("frame-ancestors 'none'");
    const nonce = /nonce-([^']+)'/.exec(csp)![1];
    expect(html).toContain(`<script nonce="${nonce}">`);
    expect(csp).not.toContain('form-action');
    expect(res.headers.get('X-Frame-Options')).toBe('DENY');
  });

  it('client が書き込みを求めていなければ「見るだけ」が初期値になる', async () => {
    const clientId = await register();
    const { challenge } = await pkce();
    const readOnly = await openConsent(clientId, challenge, 'bitelog:read');
    expect(readOnly.html).toMatch(/value="read" checked/);
    const unspecified = await openConsent(clientId, challenge, '');
    expect(unspecified.html).toMatch(/value="write" checked/);
  });

  it('ログインを確かめられなければ許可せず、同意の handle は使えるまま残る', async () => {
    const clientId = await register();
    const { challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    const rejected = await submitConsent(page, { session: 'not-a-jwt', access: 'write' });
    expect(rejected.status).toBe(401);
    const retry = await submitConsent(page, { session: await jwtFor('google:user-a'), access: 'write' });
    expect(retry.status).toBe(302);
  });

  it('「許可しない」は access_denied で client に戻す', async () => {
    const clientId = await register();
    const { challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    const denied = await submitConsent(page, { decision: 'deny' });
    expect(denied.status).toBe(302);
    const location = new URL(denied.headers.get('Location')!);
    expect(location.searchParams.get('error')).toBe('access_denied');
    expect(location.searchParams.get('state')).toBe('state-1');
  });

  it('同意画面を開いたのと別のブラウザからの POST は断る', async () => {
    const clientId = await register();
    const { challenge } = await pkce();
    const page = await openConsent(clientId, challenge);
    const res = await submitConsent({ ...page, cookie: '' }, { session: await jwtFor('google:user-a'), access: 'write' });
    expect(res.status).toBe(400);
  });

  it('登録されていない redirect_uri へは戻さず、画面にエラーを出す', async () => {
    const clientId = await register();
    const { challenge } = await pkce();
    const params = new URLSearchParams({
      response_type: 'code', client_id: clientId, redirect_uri: 'https://evil.example/cb',
      code_challenge: challenge, code_challenge_method: 'S256', state: 's', resource: `${ORIGIN}/mcp`,
    });
    const res = await call(`/authorize?${params}`);
    expect(res.status).toBe(400);
    expect(res.headers.get('Location')).toBeNull();
  });
});

describe('MCP の入口の探索', () => {
  it('トークン無しの /mcp は 401 で、保護リソースのメタデータの場所を示す', async () => {
    const res = await call('/mcp', { method: 'POST', body: '{}' });
    expect(res.status).toBe(401);
    expect(res.headers.get('WWW-Authenticate')).toContain(
      `resource_metadata="${ORIGIN}/.well-known/oauth-protected-resource/mcp"`,
    );
    const metadata = await call('/.well-known/oauth-protected-resource/mcp');
    expect(((await metadata.json()) as { resource: string }).resource).toBe(`${ORIGIN}/mcp`);
  });

  it('認可サーバーのメタデータが、画面と各エンドポイントと CIMD への対応を示す', async () => {
    const res = await call('/.well-known/oauth-authorization-server');
    const meta = (await res.json()) as Record<string, unknown>;
    expect(meta).toMatchObject({
      issuer: ORIGIN,
      authorization_endpoint: `${ORIGIN}/authorize`,
      token_endpoint: `${ORIGIN}/oauth/token`,
      registration_endpoint: `${ORIGIN}/oauth/register`,
      client_id_metadata_document_supported: true,
    });
    expect(meta.scopes_supported).toEqual(['bitelog:read', 'bitelog:write', 'offline_access']);
  });
});

describe('つないでいる AI の管理', () => {
  it('一覧に出て、取り消すとそのトークンは使えなくなる', async () => {
    const token = await connect('google:manager', 'write');
    const auth = { Authorization: `Bearer ${await jwtFor('google:manager')}` };

    const list = await call('/api/ai-connections', { headers: auth });
    expect(list.status).toBe(200);
    const { items } = (await list.json()) as { items: { id: string; clientName: string; scope: string[]; createdAt: string }[] };
    expect(items).toHaveLength(1);
    expect(items[0].clientName).toBe('Test Client');
    expect(items[0].scope).toContain('bitelog:write');
    expect(Number.isNaN(Date.parse(items[0].createdAt))).toBe(false);

    const other = await call('/api/ai-connections', { headers: { Authorization: `Bearer ${await jwtFor('google:stranger')}` } });
    expect(((await other.json()) as { items: unknown[] }).items).toEqual([]);

    const ping = () =>
      call('/mcp', {
        method: 'POST',
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'ping' }),
      });
    expect((await ping()).status).toBe(200);
    const revoked = await call(`/api/ai-connections/${items[0].id}`, { method: 'DELETE', headers: auth });
    expect(revoked.status).toBe(200);
    expect((await ping()).status).toBe(401);
  });

  it('他人の許可は取り消せない', async () => {
    const token = await connect('google:manager', 'read');
    const list = await call('/api/ai-connections', { headers: { Authorization: `Bearer ${await jwtFor('google:manager')}` } });
    const { items } = (await list.json()) as { items: { id: string }[] };
    const attempt = await call(`/api/ai-connections/${items[0].id}`, {
      method: 'DELETE',
      headers: { Authorization: `Bearer ${await jwtFor('google:stranger')}` },
    });
    expect(attempt.status).toBe(404);
    const ping = await call('/mcp', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'ping' }),
    });
    expect(ping.status).toBe(200);
  });
});
