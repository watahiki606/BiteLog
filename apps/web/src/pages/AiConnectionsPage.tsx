import { useState, useCallback } from 'react';
import { motion, AnimatePresence } from 'motion/react';
import { createClient } from '@/lib/api';
import { Modal } from '@/components/Modal';
import type { ToastMessage } from '@/components/Toast';
import { useAiConnections, type AiConnection } from '@/hooks/useAiConnections';
import { WRITE_SCOPE } from '../../../../cloudflare/src/oauth/scopes';

interface Props {
  onToast: (msg: Omit<ToastMessage, 'id'>) => void;
}

function accessLabel(scope: string[]): string {
  return scope.includes(WRITE_SCOPE) ? '見る・記録する' : '見るだけ';
}

function fmtDate(iso: string): string {
  return new Date(iso).toLocaleDateString('ja-JP', { year: 'numeric', month: 'short', day: 'numeric' });
}

export default function AiConnectionsPage({ onToast }: Props) {
  const onError = useCallback(
    () => onToast({ message: 'AI 接続の取得に失敗しました', type: 'error' }),
    [onToast]
  );
  const { data: connections, isLoading, mutate } = useAiConnections(onError);
  const [revokeTarget, setRevokeTarget] = useState<AiConnection | null>(null);

  async function handleRevoke(item: AiConnection) {
    try {
      const res = await createClient().api['ai-connections'][':grantId'].$delete({ param: { grantId: item.id } });
      if (!res.ok) throw new Error();
      onToast({ message: `${item.clientName} の接続を取り消しました`, type: 'success' });
      setRevokeTarget(null);
      mutate();
    } catch {
      onToast({ message: '取り消しに失敗しました', type: 'error' });
    }
  }

  return (
    <div className="flex flex-col h-full">
      <div className="px-6 py-4 border-b border-border-dim">
        <h2 className="text-sm font-bold tracking-widest text-neon-cyan text-glow-cyan uppercase">AI Connections</h2>
        <p className="text-xs text-muted-foreground mt-0.5">BiteLog へのアクセスを許した AI アプリ</p>
      </div>

      <div className="flex-1 overflow-auto px-6 py-6">
        <div className="max-w-2xl space-y-3">
          {isLoading && <div className="text-muted-foreground tracking-widest text-xs">LOADING...</div>}
          {connections?.length === 0 && (
            <p className="text-sm text-muted-foreground">
              つないでいる AI はありません。Claude のコネクタで BiteLog を追加してログインすると、ここに表示されます。
            </p>
          )}
          {connections?.map((item, i) => (
            <motion.div key={item.id} initial={{ opacity: 0, y: 6 }} animate={{ opacity: 1, y: 0 }} transition={{ delay: i * 0.04 }}
              className="bg-bg-card border border-border-dim p-4 flex items-center justify-between gap-4"
            >
              <div className="min-w-0">
                <div className="text-sm font-bold text-foreground truncate">{item.clientName}</div>
                <div className="text-xs text-muted-foreground mt-1">
                  {accessLabel(item.scope)} ・ {fmtDate(item.createdAt)} に許可
                </div>
              </div>
              <button onClick={() => setRevokeTarget(item)}
                className="px-3 py-1.5 text-xs text-destructive border border-destructive/30 hover:border-destructive hover:bg-destructive/10 transition-all flex-shrink-0"
              >取り消す</button>
            </motion.div>
          ))}
        </div>
      </div>

      <AnimatePresence>
        {revokeTarget && (
          <Modal title="REVOKE ACCESS" onClose={() => setRevokeTarget(null)} onSave={() => handleRevoke(revokeTarget)} saveLabel="REVOKE" danger>
            <p className="text-sm text-foreground">
              <span className="text-neon-cyan">{revokeTarget.clientName}</span> の接続を取り消しますか？
              取り消すとすぐに BiteLog のデータを読めなくなります。もう一度使うときは、その AI からログインし直してください。
            </p>
          </Modal>
        )}
      </AnimatePresence>
    </div>
  );
}
