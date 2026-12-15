import { insufficientScope, type OAuthResourceContext } from '@cloudflare/workers-oauth-provider';
import type { Bindings } from '../types';
import { createApi } from './api';
import { READ_SCOPE } from '../oauth/scopes';
import { TOOLS, ToolError, type Tool } from './tools';

/** OAuthProvider が completeAuthorization の props から渡す。userId は Worker の利用者 ID そのまま */
export type McpProps = { userId: string };
type McpContext = OAuthResourceContext<McpProps>;

// 2026 版以降の client は対応外の版のヘッダーを 400 で返されると initialize に戻る
const SUPPORTED_VERSIONS = ['2025-03-26', '2025-06-18', '2025-11-25'];
const LATEST_VERSION = '2025-11-25';

const SERVER_INFO = { name: 'bitelog', title: 'BiteLog', version: '1.0.0' };
const INSTRUCTIONS =
  "BiteLog records and reads the user's meals. Dates are the user's local calendar day in YYYY-MM-DD; ask the user for today's date if you do not know it. Use search_foods before log_food. If a food is not found, do not log a guess: tell the user to register it in the BiteLog app.";

const PARSE_ERROR = -32700;
const INVALID_REQUEST = -32600;
const METHOD_NOT_FOUND = -32601;
const INVALID_PARAMS = -32602;
const INTERNAL_ERROR = -32603;

type RpcId = string | number | null;

const JSON_HEADERS = { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' };

function rpcResult(id: RpcId, result: unknown): Response {
  return Response.json({ jsonrpc: '2.0', id, result }, { headers: JSON_HEADERS });
}

function rpcError(id: RpcId, code: number, message: string, status = 200): Response {
  return Response.json({ jsonrpc: '2.0', id, error: { code, message } }, { status, headers: JSON_HEADERS });
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function describeTool({ name, title, description, inputSchema, annotations }: Tool) {
  return { name, title, description, inputSchema, annotations };
}

async function callTool(tool: Tool, args: unknown, userId: string, env: Bindings): Promise<unknown> {
  try {
    const data = await tool.run(args, createApi(userId, env));
    return { content: [{ type: 'text', text: JSON.stringify(data) }], structuredContent: data };
  } catch (error) {
    if (!(error instanceof ToolError)) throw error;
    return { content: [{ type: 'text', text: error.message }], isError: true };
  }
}

async function handleMessage(message: Record<string, unknown>, id: RpcId, ctx: McpContext, env: Bindings): Promise<Response> {
  const params = isRecord(message.params) ? message.params : {};
  const granted = (tool: Tool) => ctx.auth.scope.includes(tool.scope);

  switch (message.method) {
    case 'initialize': {
      const requested = params.protocolVersion;
      const protocolVersion = SUPPORTED_VERSIONS.includes(requested as string) ? requested : LATEST_VERSION;
      return rpcResult(id, {
        protocolVersion,
        capabilities: { tools: {} },
        serverInfo: SERVER_INFO,
        instructions: INSTRUCTIONS,
      });
    }
    case 'ping':
      return rpcResult(id, {});
    case 'tools/list':
      return rpcResult(id, { tools: TOOLS.filter(granted).map(describeTool) });
    case 'tools/call': {
      const tool = TOOLS.find((t) => t.name === params.name);
      if (!tool) return rpcError(id, INVALID_PARAMS, `Unknown tool: ${String(params.name)}`);
      // 見るだけで許可された client が書き込みを呼んだら、スコープの追加を求める 403 を返す
      if (!granted(tool)) return insufficientScope(ctx.auth, [READ_SCOPE, tool.scope]);
      return rpcResult(id, await callTool(tool, params.arguments, ctx.props.userId, env));
    }
    default:
      return rpcError(id, METHOD_NOT_FOUND, `Method not found: ${String(message.method)}`);
  }
}

export const mcpHandler = {
  // OAuthProvider は検証したトークンの props と auth を ctx に付けて呼ぶ。型は unknown なので、入口で1度だけ絞る
  async fetch(request: Request, env: Bindings, executionContext: ExecutionContext): Promise<Response> {
    const ctx = executionContext as McpContext;
    if (request.method !== 'POST') {
      return new Response(null, { status: 405, headers: { Allow: 'POST' } });
    }
    // ブラウザの JS から呼ばせない。MCP の client は Origin を付けない
    if (request.headers.has('Origin')) return new Response(null, { status: 403 });
    const version = request.headers.get('MCP-Protocol-Version');
    if (version !== null && !SUPPORTED_VERSIONS.includes(version)) return new Response(null, { status: 400 });

    let message: unknown;
    try {
      message = await request.json();
    } catch {
      return rpcError(null, PARSE_ERROR, 'Parse error', 400);
    }
    if (Array.isArray(message)) return rpcError(null, INVALID_REQUEST, 'Batch requests are not supported', 400);
    if (!isRecord(message) || message.jsonrpc !== '2.0') return rpcError(null, INVALID_REQUEST, 'Invalid request', 400);

    // 通知と、client から届いた応答には返す中身が無い
    if (message.id === undefined) return new Response(null, { status: 202 });
    if (typeof message.id !== 'string' && typeof message.id !== 'number') return rpcError(null, INVALID_REQUEST, 'Invalid id', 400);
    if (typeof message.method !== 'string') return rpcError(message.id, INVALID_REQUEST, 'Invalid request');

    try {
      return await handleMessage(message, message.id, ctx, env);
    } catch (error) {
      console.error('MCP request failed:', error);
      return rpcError(message.id, INTERNAL_ERROR, 'Internal error');
    }
  },
};
