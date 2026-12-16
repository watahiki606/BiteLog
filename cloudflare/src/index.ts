import { Hono } from 'hono';
import { cors } from 'hono/cors';
import { LinearRouter } from 'hono/router/linear-router';
import type { Bindings, Variables } from './types';
import auth from './routes/auth';
import foodMasters from './routes/foodMasters';
import logItems from './routes/logItems';
import nutritionGoals from './routes/nutritionGoals';
import userData from './routes/userData';
import csvImport from './routes/csvImport';
import aiAnalyze from './routes/aiAnalyze';
import bodyMeasurements from './routes/bodyMeasurements';
import statistics from './routes/statistics';
import aiConnections from './routes/aiConnections';
import authorize from './oauth/authorize';

// 利用者が少なく、要求の多くは温まっていない isolate に来る。既定の SmartRouter は最初の要求で
// 道の正規表現を組み立て、それだけで CPU を約3ms 使う。LinearRouter は組み立てずに順に照らす
const base = new Hono<{ Bindings: Bindings; Variables: Variables }>({ router: new LinearRouter() });

// CORS設定（PagesドメインとローカルDevを許可）
base.use('*', cors({
  origin: (origin) => {
    const allowed = [
      'https://bitelog-web.pages.dev',
      'http://localhost:3000',
      'http://localhost:5173',
      'http://localhost:8788',
    ];
    return allowed.includes(origin ?? '') ? origin : '';
  },
  allowHeaders: ['Content-Type', 'Authorization'],
  allowMethods: ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
}));

// ルート登録（メソッドチェーンで型スキーマを蓄積する）
const app = base
  .route('/api/auth', auth)
  .route('/api/food-masters', foodMasters)
  .route('/api/log-items', logItems)
  .route('/api/nutrition-goals', nutritionGoals)
  .route('/api/user-data', userData)
  .route('/api/csv', csvImport)
  .route('/api/ai', aiAnalyze)
  .route('/api/body-measurements', bodyMeasurements)
  .route('/api/statistics', statistics)
  .route('/api/ai-connections', aiConnections)
  .route('/authorize', authorize)
  .get('/health', (c) => c.json({ ok: true }));

export default app;
export type AppType = typeof app;
