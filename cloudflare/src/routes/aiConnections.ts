import type { GrantSummary, OAuthHelpers } from '@cloudflare/workers-oauth-provider';
import { Hono } from 'hono';
import type { Bindings, Variables } from '../types';
import { authMiddleware } from '../middleware/auth';
import { grantUserId } from '../oauth/grantUser';

/** その利用者の許可をすべて読む。ライブラリは1回で返す数に上限があるので、続きがあれば読み足す */
async function userGrants(oauth: OAuthHelpers, userId: string): Promise<GrantSummary[]> {
  const grants: GrantSummary[] = [];
  let cursor: string | undefined;
  do {
    const page = await oauth.listUserGrants(grantUserId(userId), { limit: 1000, cursor });
    grants.push(...page.items);
    cursor = page.cursor;
  } while (cursor);
  return grants;
}

// 利用者がつないでいる AI(OAuth の許可)。許可の一覧と取り消しだけを扱う
const aiConnections = new Hono<{ Bindings: Bindings; Variables: Variables }>()
  .use('*', authMiddleware)
  .get('/', async (c) => {
    const { OAUTH_PROVIDER: oauth } = c.env;
    const grants = await userGrants(oauth, c.get('userId'));
    const items = await Promise.all(
      grants.map(async (grant) => {
        const client = await oauth.lookupClient(grant.clientId).catch(() => null);
        return {
          id: grant.id,
          clientName: client?.clientName ?? grant.clientId,
          scope: grant.scope,
          createdAt: new Date(grant.createdAt * 1000).toISOString(),
        };
      }),
    );
    return c.json({ items });
  })
  .delete('/:grantId', async (c) => {
    const { OAUTH_PROVIDER: oauth } = c.env;
    const userId = c.get('userId');
    const grantId = c.req.param('grantId');
    // ライブラリは他人の許可を指定されても何もせずに終わる。取り消せたと誤って伝えないよう、自分の許可か先に確かめる
    const grants = await userGrants(oauth, userId);
    if (!grants.some((grant) => grant.id === grantId)) return c.json({ error: 'Not found' }, 404);
    await oauth.revokeGrant(grantId, grantUserId(userId));
    return c.json({ ok: true });
  });

export default aiConnections;
