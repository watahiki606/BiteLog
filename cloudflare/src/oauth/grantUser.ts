/**
 * OAuth の許可に付ける利用者 ID。
 * ライブラリは `:` を含む ID を受けないが、Worker の利用者 ID は `google:…` `apple:…` の形なので、
 * 許可の保存と検索だけ符号化する。MCP に渡す props には元の ID を入れる。
 */
export const grantUserId = (userId: string): string => encodeURIComponent(userId);
