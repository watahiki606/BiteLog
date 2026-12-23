/// <reference types="@cloudflare/vitest-pool-workers" />
import { describe, it, expect, beforeAll, afterAll, vi } from 'vitest';
import { generateKeyPair, exportJWK, SignJWT } from 'jose';
import { issueSessionJwt, verifyAppleToken, verifyGoogleToken, verifySessionJwt } from './auth';

const IOS_BUNDLE_ID = 'com.watahiki.BiteLog';
const WEB_SERVICE_ID = 'com.watahiki.BiteLog.web';
const IOS_GOOGLE_CLIENT = 'ios-client.apps.googleusercontent.com';
const WEB_GOOGLE_CLIENT = 'web-client.apps.googleusercontent.com';

let privateKey: CryptoKey;

beforeAll(async () => {
  const pair = await generateKeyPair('RS256', { extractable: true });
  privateKey = pair.privateKey as CryptoKey;
  const publicJwk = {
    ...(await exportJWK(pair.publicKey as CryptoKey)),
    kid: 'test-kid',
    alg: 'RS256',
    use: 'sig',
  };

  // Apple/GoogleのJWKS取得をモック
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = input.toString();
    if (
      url === 'https://appleid.apple.com/auth/keys' ||
      url === 'https://www.googleapis.com/oauth2/v3/certs'
    ) {
      return Response.json({ keys: [publicJwk] });
    }
    throw new Error(`Unexpected fetch in test: ${url}`);
  });
});

afterAll(() => {
  vi.unstubAllGlobals();
});

async function signIdentityToken(opts: {
  iss: string;
  aud: string;
  sub?: string;
  expiresIn?: string;
}): Promise<string> {
  return await new SignJWT({})
    .setProtectedHeader({ alg: 'RS256', kid: 'test-kid' })
    .setIssuer(opts.iss)
    .setAudience(opts.aud)
    .setSubject(opts.sub ?? 'user-123')
    .setIssuedAt()
    .setExpirationTime(opts.expiresIn ?? '1h')
    .sign(privateKey);
}

// 署名中間のビットを反転する（末尾文字はbase64urlの詰め物ビットのみの場合があり改ざんにならない）
function tamperSignature(token: string): string {
  const [h, p, sig] = token.split('.');
  const i = 10;
  const flipped = sig[i] === 'A' ? 'B' : 'A';
  return `${h}.${p}.${sig.slice(0, i)}${flipped}${sig.slice(i + 1)}`;
}

describe('verifyAppleToken', () => {
  const allowed = [IOS_BUNDLE_ID, WEB_SERVICE_ID];

  it('iOSバンドルIDのaudを持つトークンを受理する(回帰)', async () => {
    const token = await signIdentityToken({
      iss: 'https://appleid.apple.com',
      aud: IOS_BUNDLE_ID,
      sub: 'apple-sub-1',
    });
    expect(await verifyAppleToken(token, allowed)).toBe('apple:apple-sub-1');
  });

  it('許可リストに含まれるWeb Services IDのaudを受理する', async () => {
    const token = await signIdentityToken({
      iss: 'https://appleid.apple.com',
      aud: WEB_SERVICE_ID,
      sub: 'apple-sub-1',
    });
    expect(await verifyAppleToken(token, allowed)).toBe('apple:apple-sub-1');
  });

  it('許可リスト外のaudは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://appleid.apple.com',
      aud: 'com.evil.app',
    });
    await expect(verifyAppleToken(token, allowed)).rejects.toThrow();
  });

  it('期限切れトークンは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://appleid.apple.com',
      aud: IOS_BUNDLE_ID,
      expiresIn: '-1h',
    });
    await expect(verifyAppleToken(token, allowed)).rejects.toThrow();
  });

  it('issが不正なトークンは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://evil.example.com',
      aud: IOS_BUNDLE_ID,
    });
    await expect(verifyAppleToken(token, allowed)).rejects.toThrow();
  });

  it('署名が不正なトークンは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://appleid.apple.com',
      aud: IOS_BUNDLE_ID,
    });
    await expect(verifyAppleToken(tamperSignature(token), allowed)).rejects.toThrow();
  });
});

describe('verifyGoogleToken', () => {
  const allowed = [IOS_GOOGLE_CLIENT, WEB_GOOGLE_CLIENT];

  it('iOSクライアントIDのaudを持つトークンを受理する(回帰)', async () => {
    const token = await signIdentityToken({
      iss: 'https://accounts.google.com',
      aud: IOS_GOOGLE_CLIENT,
      sub: 'google-sub-1',
    });
    expect(await verifyGoogleToken(token, allowed)).toBe('google:google-sub-1');
  });

  it('許可リストに含まれるWebクライアントIDのaudを受理する', async () => {
    const token = await signIdentityToken({
      iss: 'https://accounts.google.com',
      aud: WEB_GOOGLE_CLIENT,
      sub: 'google-sub-1',
    });
    expect(await verifyGoogleToken(token, allowed)).toBe('google:google-sub-1');
  });

  it('iss が accounts.google.com (httpsなし) のトークンも受理する', async () => {
    const token = await signIdentityToken({
      iss: 'accounts.google.com',
      aud: WEB_GOOGLE_CLIENT,
      sub: 'google-sub-1',
    });
    expect(await verifyGoogleToken(token, allowed)).toBe('google:google-sub-1');
  });

  it('許可リスト外のaudは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://accounts.google.com',
      aud: 'other-client.apps.googleusercontent.com',
    });
    await expect(verifyGoogleToken(token, allowed)).rejects.toThrow();
  });

  it('期限切れトークンは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://accounts.google.com',
      aud: IOS_GOOGLE_CLIENT,
      expiresIn: '-1h',
    });
    await expect(verifyGoogleToken(token, allowed)).rejects.toThrow();
  });

  it('署名が不正なトークンは拒否する', async () => {
    const token = await signIdentityToken({
      iss: 'https://accounts.google.com',
      aud: IOS_GOOGLE_CLIENT,
    });
    await expect(verifyGoogleToken(tamperSignature(token), allowed)).rejects.toThrow();
  });
});

describe('verifySessionJwt', () => {
  const SECRET = 'session-secret';
  const hs256 = (payload: Record<string, unknown>, secret = SECRET, alg = 'HS256') =>
    new SignJWT(payload).setProtectedHeader({ alg }).sign(new TextEncoder().encode(secret));

  it('issueSessionJwt で作ったトークンから利用者の ID を取り出す', async () => {
    expect(await verifySessionJwt(await issueSessionJwt('user-1', SECRET), SECRET)).toBe('user-1');
  });

  // アプリは30日のあいだ、前に発行したトークンを持ち続ける
  it('前に jose で発行したトークンも受け付ける', async () => {
    const exp = Math.floor(Date.now() / 1000) + 3600;
    expect(await verifySessionJwt(await hs256({ sub: 'user-1', iat: exp - 7200, exp }), SECRET)).toBe('user-1');
  });

  it('別の秘密鍵で署名したトークン、改ざんしたトークンは受け付けない', async () => {
    const token = await issueSessionJwt('user-1', 'another-secret');
    await expect(verifySessionJwt(token, SECRET)).rejects.toThrow();
    await expect(verifySessionJwt(tamperSignature(await issueSessionJwt('user-1', SECRET)), SECRET)).rejects.toThrow();
  });

  it('期限の切れたトークン、期限や利用者の ID の無いトークンは受け付けない', async () => {
    const now = Math.floor(Date.now() / 1000);
    await expect(verifySessionJwt(await hs256({ sub: 'user-1', exp: now - 1 }), SECRET)).rejects.toThrow();
    await expect(verifySessionJwt(await hs256({ sub: 'user-1' }), SECRET)).rejects.toThrow();
    await expect(verifySessionJwt(await hs256({ exp: now + 3600 }), SECRET)).rejects.toThrow();
  });

  it('HS256 以外の方式を名乗るトークンは受け付けない', async () => {
    const exp = Math.floor(Date.now() / 1000) + 3600;
    const [, payload, signature] = (await hs256({ sub: 'user-1', exp })).split('.');
    const none = btoa(JSON.stringify({ alg: 'none' })).replace(/=+$/, '');
    await expect(verifySessionJwt(`${none}.${payload}.`, SECRET)).rejects.toThrow();
    await expect(verifySessionJwt(`${none}.${payload}.${signature}`, SECRET)).rejects.toThrow();
    await expect(verifySessionJwt(await hs256({ sub: 'user-1', exp }, SECRET, 'HS512'), SECRET)).rejects.toThrow();
  });

  it('5分で切れるトークンは、5分を過ぎると受け付けない', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-01T00:00:00Z'));
      const token = await issueSessionJwt('user-1', SECRET, 5 * 60);
      vi.setSystemTime(new Date('2026-12-01T00:04:59Z'));
      expect(await verifySessionJwt(token, SECRET)).toBe('user-1');
      vi.setSystemTime(new Date('2026-12-01T00:05:01Z'));
      await expect(verifySessionJwt(token, SECRET)).rejects.toThrow();
    } finally {
      vi.useRealTimers();
    }
  });
});
