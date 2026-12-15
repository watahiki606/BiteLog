import { AuthorizationError, CimdFetchError, type ConsentDescription } from '@cloudflare/workers-oauth-provider';
import { Hono } from 'hono';
import { verifySessionJwt } from '../middleware/auth';
import type { Bindings, Variables } from '../types';
import { grantUserId } from './grantUser';
import { READ_SCOPE, WRITE_SCOPE } from './scopes';

/** 同意画面で選ぶ権限。選んだ値からスコープを決める */
const ACCESS_LEVELS = {
  read: [READ_SCOPE, 'offline_access'],
  write: [READ_SCOPE, WRITE_SCOPE, 'offline_access'],
} as const;
type AccessLevel = keyof typeof ACCESS_LEVELS;

const GOOGLE_SCRIPT = 'https://accounts.google.com/gsi/client';
const APPLE_SCRIPT = 'https://appleid.cdn-apple.com/appleauth/static/jsapi/appleid/1/ja_JP/appleid.auth.js';

const escapeHtml = (value: string) => value.replace(/[&<>"']/g, (char) => `&#${char.charCodeAt(0)};`);

const HTML_HEADERS = { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' };

/** client が求めたスコープから、画面の初期値を決める。書き込みを求めていなければ見るだけ、何も求めていなければ記録もする */
function initialLevel(requested: string[]): AccessLevel {
  if (requested.includes(WRITE_SCOPE)) return 'write';
  return requested.includes(READ_SCOPE) ? 'read' : 'write';
}

const STYLE = `
  body { font: 16px/1.6 -apple-system, system-ui, sans-serif; max-width: 30rem; margin: 2rem auto; padding: 0 1rem; color: #1c1c1e; }
  h1 { font-size: 1.25rem; }
  .note { background: #f2f2f7; border-radius: 8px; padding: .75rem 1rem; }
  .warn { background: #fff3cd; border-radius: 8px; padding: .75rem 1rem; }
  fieldset { border: 1px solid #d1d1d6; border-radius: 8px; margin: 1rem 0; }
  label { display: block; margin: .5rem 0; }
  label small { display: block; color: #636366; }
  button { font: inherit; width: 100%; padding: .7rem; margin: .4rem 0; border-radius: 8px; border: 1px solid #1c1c1e; background: #1c1c1e; color: #fff; }
  button.deny { background: #fff; color: #1c1c1e; border-color: #d1d1d6; }
  #appleid-signin { margin: .4rem 0; }
  #status { color: #b00020; }`;

/** サインインの流れ。設定は data 属性で渡し、スクリプトの本文に値を埋め込まない */
const SIGN_IN_SCRIPT = `
(() => {
  const form = document.getElementById('consent');
  const status = document.getElementById('status');
  const fail = (message) => { status.textContent = message; };
  const load = (src) => new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = src;
    script.onload = resolve;
    script.onerror = () => reject(new Error(src));
    document.head.appendChild(script);
  });
  // 同じ origin の /api/auth/signin でセッションを得て、そのままフォームを送る
  async function signin(credential) {
    status.textContent = '';
    const res = await fetch('/api/auth/signin', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(credential),
    });
    if (!res.ok) throw new Error('signin');
    form.elements.session.value = (await res.json()).token;
    form.submit();
  }
  const failed = () => fail('ログインできませんでした。もう一度お試しください。');

  const googleId = form.dataset.googleClientId;
  if (googleId) {
    const button = document.getElementById('google-signin');
    load(${JSON.stringify(GOOGLE_SCRIPT)}).then(() => {
      const client = google.accounts.oauth2.initCodeClient({
        client_id: googleId,
        scope: 'openid',
        ux_mode: 'popup',
        callback: ({ code }) => { if (code) signin({ provider: 'google', authorizationCode: code }).catch(failed); },
        error_callback: ({ type }) => { if (type !== 'popup_closed') failed(); },
      });
      button.onclick = () => client.requestCode();
      button.disabled = false;
    }).catch(failed);
  }

  const appleId = form.dataset.appleServiceId;
  if (appleId) {
    document.addEventListener('AppleIDSignInOnSuccess', (event) => {
      signin({ provider: 'apple', identityToken: event.detail.authorization.id_token }).catch(failed);
    });
    document.addEventListener('AppleIDSignInOnFailure', (event) => {
      if (event.detail.error !== 'popup_closed_by_user') failed();
    });
    load(${JSON.stringify(APPLE_SCRIPT)}).then(() => {
      AppleID.auth.init({ clientId: appleId, scope: '', redirectURI: location.origin, usePopup: true });
      AppleID.auth.renderButton();
    }).catch(failed);
  }
})();`;

function consentPage(details: ConsentDescription, handle: string, nonce: string, env: Bindings): string {
  const name = escapeHtml(details.clientName);
  const level = initialLevel(details.scope);
  const origin = details.clientDomain
    ? `<strong>${escapeHtml(details.clientDomain)}</strong> が公開しているアプリです。`
    : 'このアプリは自分で名前を登録したもので、名前は確認されていません。';
  const loopback = details.redirectIsLoopback
    ? '<p class="warn"><strong>あなたのパソコンで動いているアプリにアクセス権が渡されます。</strong>いま自分でそのアプリからログインを始めたときだけ進めてください。</p>'
    : '';
  const radio = (value: AccessLevel, title: string, detail: string) =>
    `<label><input type="radio" name="access" value="${value}"${value === level ? ' checked' : ''}> ${title}<small>${detail}</small></label>`;
  const google = env.GOOGLE_WEB_CLIENT_ID
    ? '<button type="button" id="google-signin" disabled>Google でログインして許可</button>'
    : '';
  const apple = env.APPLE_WEB_SERVICE_ID
    ? '<div id="appleid-signin" data-mode="center-align" data-type="sign-in" data-color="black" data-border="true" data-border-radius="10" data-width="100%" data-height="44"></div>'
    : '';
  const noSignIn = google || apple ? '' : '<p class="warn">この環境ではログインが設定されていません。</p>';

  return `<!doctype html>
<html lang="ja">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>BiteLog への接続を許可</title>
<style>${STYLE}</style>
<h1>${name} に BiteLog へのアクセスを許可しますか?</h1>
<p class="note">${origin}<br>許可すると <strong>${escapeHtml(details.redirectHost)}</strong> にアクセス権が渡されます。</p>
${loopback}
<form id="consent" method="post" data-google-client-id="${escapeHtml(env.GOOGLE_WEB_CLIENT_ID ?? '')}" data-apple-service-id="${escapeHtml(env.APPLE_WEB_SERVICE_ID ?? '')}">
  <input type="hidden" name="handle" value="${escapeHtml(handle)}">
  <input type="hidden" name="session" value="">
  <fieldset>
    <legend>許可する内容</legend>
    ${radio('read', '見るだけ', '食事の記録、栄養、体組成を読み取ります。')}
    ${radio('write', '記録もする', '読み取りに加えて、食事の記録を追加したり削除したりします。')}
  </fieldset>
  ${google}
  ${apple}
  ${noSignIn}
  <p id="status" role="alert"></p>
  <button type="submit" name="decision" value="deny" class="deny" formnovalidate>許可しない</button>
</form>
<script nonce="${nonce}">${SIGN_IN_SCRIPT}</script>
</html>`;
}

function errorPage(message: string, status: number): Response {
  const body = `<!doctype html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>BiteLog</title><style>${STYLE}</style><h1>接続できませんでした</h1><p>${escapeHtml(message)}</p><p>AI のアプリに戻って、もう一度接続をやり直してください。</p></html>`;
  return new Response(body, { status, headers: HTML_HEADERS });
}

/** ログイン画面を作る前後の、ユーザーの操作では直せない失敗を描き分ける。それ以外は 500 に任せる */
function handleAuthorizationFailure(error: unknown): Response {
  if (error instanceof AuthorizationError && error.redirectTo) return Response.redirect(error.redirectTo, 302);
  if (error instanceof AuthorizationError) return errorPage(error.description, 400);
  if (error instanceof CimdFetchError) return errorPage('このアプリを確認できませんでした。', 400);
  throw error;
}

function scriptNonce(): string {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(16))));
}

const authorize = new Hono<{ Bindings: Bindings; Variables: Variables }>()
  .get('/', async (c) => {
    const oauth = c.env.OAUTH_PROVIDER;
    try {
      const request = await oauth.parseAuthRequest(c.req.raw);
      const details = await oauth.describeConsent(request);
      const consent = await oauth.beginConsent(request);
      const nonce = scriptNonce();
      const headers = consent.headers;
      for (const [key, value] of Object.entries(HTML_HEADERS)) headers.set(key, value);
      // beginConsent の frame-ancestors を残し、Google と Apple のサインインに要る分だけ足す。
      // form-action は付けない。許可のあとの client への 302 を、ブラウザがフォームの送り先として止めるため
      headers.set(
        'Content-Security-Policy',
        [
          headers.get('Content-Security-Policy'),
          "default-src 'none'",
          "base-uri 'none'",
          `script-src 'nonce-${nonce}' https://accounts.google.com/gsi/client https://appleid.cdn-apple.com`,
          "style-src 'unsafe-inline' https://accounts.google.com/gsi/style",
          "img-src 'self' data: https://appleid.cdn-apple.com",
          "connect-src 'self' https://accounts.google.com/gsi/ https://appleid.apple.com",
          'frame-src https://accounts.google.com/gsi/ https://appleid.apple.com',
        ]
          .filter(Boolean)
          .join('; '),
      );
      return new Response(consentPage(details, consent.handle, nonce, c.env), { headers });
    } catch (error) {
      return handleAuthorizationFailure(error);
    }
  })
  .post('/', async (c) => {
    const oauth = c.env.OAUTH_PROVIDER;
    const form = await c.req.raw.clone().formData();
    const handle = String(form.get('handle') ?? '');
    try {
      if (form.get('decision') === 'deny') {
        const denied = await oauth.denyConsent(c.req.raw, handle);
        return new Response(null, { status: 302, headers: denied.headers });
      }

      // 同意の handle は1回しか使えない。ログインを確かめてから消費する
      let userId: string;
      try {
        userId = await verifySessionJwt(String(form.get('session') ?? ''), c.env.WORKER_JWT_SECRET);
      } catch {
        return errorPage('ログインを確認できませんでした。', 401);
      }

      const access = String(form.get('access'));
      // 読めない値は、広い権限ではなく狭い方に倒す
      const scope = [...ACCESS_LEVELS[access === 'write' ? 'write' : 'read']];
      const approved = await oauth.approveConsent(c.req.raw, handle, { scope });
      const { redirectTo } = await oauth.completeAuthorization({
        request: approved.request,
        userId: grantUserId(userId),
        metadata: {},
        scope: approved.request.scope,
        props: { userId },
      });
      approved.headers.set('Location', redirectTo);
      return new Response(null, { status: 302, headers: approved.headers });
    } catch (error) {
      return handleAuthorizationFailure(error);
    }
  });

export default authorize;
