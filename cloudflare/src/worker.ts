import OAuthProvider from '@cloudflare/workers-oauth-provider';
import app from './index';
import { mcpHandler } from './mcp/server';
import { READ_SCOPE, WRITE_SCOPE } from './oauth/scopes';
import type { Bindings } from './types';

// resourceMetadata.resource は構築時に決まる固定の URL が要る。環境ごとに違うので、origin ごとに1つ作って使い回す
const providers = new Map<string, OAuthProvider<Bindings>>();

function providerFor(origin: string): OAuthProvider<Bindings> {
  let provider = providers.get(origin);
  if (!provider) {
    provider = new OAuthProvider<Bindings>({
      apiRoute: '/mcp',
      apiHandler: mcpHandler,
      defaultHandler: app,
      authorizeEndpoint: '/authorize',
      tokenEndpoint: '/oauth/token',
      clientRegistrationEndpoint: '/oauth/register',
      scopesSupported: [READ_SCOPE, WRITE_SCOPE, 'offline_access'],
      clientIdMetadataDocumentEnabled: true,
      // requiredScopes は付けない。見るだけか記録もするかは、client ではなく同意画面で選ぶ
      resourceMetadata: {
        resource: `${origin}/mcp`,
        authorization_servers: [origin],
        resource_name: 'BiteLog',
      },
    });
    providers.set(origin, provider);
  }
  return provider;
}

// OAuthProvider は、温まっていない isolate で作って最初の要求を通すまでに CPU を約1ms 使う。
// アプリの API は OAuth も env.OAUTH_PROVIDER も使わないので、通さずに渡す。
// ここに挙げない道は OAuthProvider を通すので、新しい道が OAUTH_PROVIDER を使っても動く
function skipsOAuth(pathname: string): boolean {
  if (pathname === '/health') return true;
  return pathname.startsWith('/api/') && !pathname.startsWith('/api/ai-connections');
}

export default {
  fetch(request: Request, env: Bindings, ctx: ExecutionContext): Promise<Response> {
    if (skipsOAuth(new URL(request.url).pathname)) return Promise.resolve(app.fetch(request, env, ctx));
    return providerFor(env.PUBLIC_ORIGIN).fetch(request, env, ctx);
  },
} satisfies ExportedHandler<Bindings>;
