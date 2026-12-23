import app from '../index';
import { issueSessionJwt } from '../middleware/auth';
import type { Bindings } from '../types';

export type ApiResponse = { ok: boolean; status: number; body: unknown };

export type Api = {
  get(path: string): Promise<ApiResponse>;
  post(path: string, body: unknown): Promise<ApiResponse>;
  delete(path: string): Promise<ApiResponse>;
};

// 内部で1回の MCP 呼び出しの間だけ使う。使い回されても5分で切れる
const INTERNAL_SESSION_TTL_SECONDS = 5 * 60;

/**
 * 既存の API ルートを、その利用者のセッションで呼ぶ。
 * userId の絞り込みは各ルートが持つので、ここでは SQL も権限の判定も書かない。
 */
export function createApi(userId: string, env: Bindings): Api {
  let token: Promise<string> | undefined;
  const sessionToken = () => (token ??= issueSessionJwt(userId, env.WORKER_JWT_SECRET, INTERNAL_SESSION_TTL_SECONDS));

  async function call(path: string, init: RequestInit): Promise<ApiResponse> {
    const headers = new Headers(init.headers);
    headers.set('Authorization', `Bearer ${await sessionToken()}`);
    const res = await app.request(path, { ...init, headers }, env);
    const body: unknown = await res.json().catch(() => null);
    return { ok: res.ok, status: res.status, body };
  }

  return {
    get: (path) => call(path, { method: 'GET' }),
    post: (path, body) =>
      call(path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
    delete: (path) => call(path, { method: 'DELETE' }),
  };
}
