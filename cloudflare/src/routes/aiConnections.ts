import { Hono } from 'hono';
import type { Bindings, Variables } from '../types';
import { authMiddleware } from '../middleware/auth';
import { grantUserId } from '../oauth/grantUser';

// 利用者がつないでいる AI(OAuth の許可)。許可の一覧と取り消しだけを扱う
const aiConnections = new Hono<{ Bindings: Bindings; Variables: Variables }>()
  .use('*', authMiddleware)
  .get('/', async (c) => {
    const { OAUTH_PROVIDER: oauth } = c.env;
    const { items: grants } = await oauth.listUserGrants(grantUserId(c.get('userId')));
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
    await c.env.OAUTH_PROVIDER.revokeGrant(c.req.param('grantId'), grantUserId(c.get('userId')));
    return c.json({ ok: true });
  });

export default aiConnections;
