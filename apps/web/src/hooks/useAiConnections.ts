import useSWR from 'swr';
import { createClient } from '@/lib/api';

/** 利用者が BiteLog へのアクセスを許した AI アプリ1つ分。 */
export interface AiConnection {
  id: string;
  clientName: string;
  scope: string[];
  createdAt: string;
}

async function fetchAiConnections(): Promise<AiConnection[]> {
  const res = await createClient().api['ai-connections'].$get();
  if (!res.ok) throw new Error('ai-connections');
  return (await res.json()).items;
}

export function useAiConnections(onError?: () => void) {
  return useSWR<AiConnection[]>('ai-connections', fetchAiConnections, {
    revalidateOnFocus: false,
    onError,
  });
}
