// public/_routes.json に挙げた道だけがここに来る。AI 接続の入口を bitelog-web.pages.dev に
// 置くため、要求を変えずに Worker へ渡す。リダイレクトにすると Authorization が落ちる
interface Env {
  API: { fetch: (request: Request) => Promise<Response> };
}

export const onRequest = ({ request, env }: { request: Request; env: Env }) => env.API.fetch(request);
