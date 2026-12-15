import { NUTRIENTS } from '../lib/nutrients';
import type { NutritionTotals } from '../lib/nutritionSql';
import type { foodMasterToResponse, logItemToResponse } from '../types';
import { READ_SCOPE, WRITE_SCOPE, type ToolScope } from '../oauth/scopes';
import type { Api, ApiResponse } from './api';


/** 引数の誤りや「無い」など、呼んだ側が直せる失敗。isError の結果として返す */
export class ToolError extends Error {}

export type Tool = {
  name: string;
  title: string;
  description: string;
  inputSchema: object;
  annotations: { title: string; readOnlyHint: boolean; destructiveHint: boolean; openWorldHint: false };
  scope: ToolScope;
  run(args: unknown, api: Api): Promise<Record<string, unknown>>;
};

type FoodResponse = ReturnType<typeof foodMasterToResponse>;
type LogItemResponse = ReturnType<typeof logItemToResponse>;
type Json = Record<string, unknown>;

const MEAL_TYPES = ['Breakfast', 'Lunch', 'Dinner', 'Snack'] as const;
type MealType = (typeof MEAL_TYPES)[number];

const MAX_STATS_DAYS = 93;
const DAY_MS = 24 * 60 * 60 * 1000;

// ---- 引数 ----

function objectArgs(raw: unknown): Json {
  if (raw === undefined || raw === null) return {};
  if (typeof raw !== 'object' || Array.isArray(raw)) throw new ToolError('Arguments must be a JSON object.');
  return raw as Json;
}

function stringArg(args: Json, key: string, maxLength: number): string {
  const value = args[key];
  if (typeof value !== 'string' || value.trim() === '') throw new ToolError(`"${key}" is required and must be a non-empty string.`);
  if (value.length > maxLength) throw new ToolError(`"${key}" must be at most ${maxLength} characters.`);
  return value.trim();
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * 記録と食品の id。どちらも UUID で作られる。id は既存の API の道に入れて呼ぶので、
 * 形を絞らないと `all` が一括削除の道 `DELETE /api/log-items/all` に当たる
 */
function idArg(args: Json, key: string): string {
  const value = stringArg(args, key, 36);
  if (!UUID.test(value)) throw new ToolError(`"${key}" must be an id returned by another BiteLog tool.`);
  return value;
}

/** 利用者の暦日。Worker は UTC なので「今日」を決められず、呼ぶ側が日付を渡す */
function dateArg(args: Json, key: string): string {
  const value = args[key];
  const valid =
    typeof value === 'string' &&
    /^\d{4}-\d{2}-\d{2}$/.test(value) &&
    new Date(`${value}T00:00:00Z`).toISOString().slice(0, 10) === value;
  if (!valid) throw new ToolError(`"${key}" is required and must be a calendar date in YYYY-MM-DD form.`);
  return value as string;
}

function numberArg(args: Json, key: string, bounds: { min: number; max: number; integer?: boolean }): number | undefined {
  const value = args[key];
  if (value === undefined) return undefined;
  const valid =
    typeof value === 'number' &&
    Number.isFinite(value) &&
    value >= bounds.min &&
    value <= bounds.max &&
    (!bounds.integer || Number.isInteger(value));
  if (!valid) {
    throw new ToolError(`"${key}" must be ${bounds.integer ? 'an integer' : 'a number'} from ${bounds.min} to ${bounds.max}.`);
  }
  return value as number;
}

function mealTypeArg(args: Json): MealType {
  const value = args.mealType;
  if (!MEAL_TYPES.includes(value as MealType)) throw new ToolError(`"mealType" must be one of ${MEAL_TYPES.join(', ')}.`);
  return value as MealType;
}

function dateRangeArgs(args: Json, maxDays?: number): { from: string; to: string } {
  const from = dateArg(args, 'from');
  const to = dateArg(args, 'to');
  if (from > to) throw new ToolError('"from" must not be after "to".');
  const days = (Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / DAY_MS + 1;
  if (maxDays !== undefined && days > maxDays) throw new ToolError(`The range must be at most ${maxDays} days.`);
  return { from, to };
}

// ---- 内部 API の応答 ----

function body<T>(res: ApiResponse, what: string): T {
  if (!res.ok) throw new ToolError(`BiteLog could not ${what} (HTTP ${res.status}). Try again later.`);
  return res.body as T;
}

const round = (n: number) => Math.round(n * 100) / 100;

/** 栄養素の値がある項目だけを、API のキーのまま取り出す */
function pickNutrients(source: Json, scale = 1): Record<string, number> {
  const out: Record<string, number> = {};
  for (const { id } of NUTRIENTS) {
    const value = source[id];
    if (typeof value === 'number') out[id] = round(value * scale);
  }
  return out;
}

/** 食品の栄養素は基準量あたり。記録の量に按分する */
function nutrientsForAmount(food: FoodResponse, amount: number): Record<string, number> {
  return pickNutrients(food, food.portionSize > 0 ? amount / food.portionSize : 0);
}

/**
 * 集計した合計。あとから足した栄養素は、値の分からない品があると合計が偽になるので、
 * 全品の値が分かっているときだけ出す。最初からある5項目は常に出す
 */
type Sums = { itemCount: number; sums: Record<string, number>; known: Record<string, number> };

const emptySums = (): Sums => ({ itemCount: 0, sums: {}, known: {} });

function addTotals(into: Sums, row: NutritionTotals): void {
  into.itemCount += row.itemCount;
  for (const { id, core } of NUTRIENTS) {
    const value = (row as Json)[id];
    if (typeof value === 'number') into.sums[id] = (into.sums[id] ?? 0) + value;
    into.known[id] = (into.known[id] ?? 0) + (core ? row.itemCount : row.knownCounts[id as keyof NutritionTotals['knownCounts']]);
  }
}

function reportSums({ itemCount, sums, known }: Sums): Record<string, number> {
  const out: Record<string, number> = {};
  for (const { id, core } of NUTRIENTS) {
    if (core) out[id] = round(sums[id] ?? 0);
    else if (itemCount > 0 && known[id] === itemCount && sums[id] !== undefined) out[id] = round(sums[id]);
  }
  return out;
}

function foodName(item: LogItemResponse) {
  const food: Json = item.foodMaster ?? (item.nutritionSnapshot as Json | null) ?? {};
  return {
    brandName: typeof food.brandName === 'string' ? food.brandName : '',
    productName: typeof food.productName === 'string' ? food.productName : '',
    unit: typeof food.portionUnit === 'string' ? food.portionUnit : '',
  };
}

function foodSummary(food: FoodResponse) {
  return {
    id: food.id,
    brandName: food.brandName,
    productName: food.productName,
    portionSize: food.portionSize,
    portionUnit: food.portionUnit,
    nutrientsPerPortion: pickNutrients(food),
    // 一度も使っていない食品の lastNumberOfServings は既定値の 1 なので、使った食品だけ出す
    lastAmount: food.lastUsedDate ? food.lastNumberOfServings : null,
  };
}

// ---- 6本のツール ----

const dateProperty = {
  type: 'string',
  pattern: '^\\d{4}-\\d{2}-\\d{2}$',
  description: "The user's local calendar date, YYYY-MM-DD. Ask the user if today's date is not known.",
};

const getDay: Tool = {
  name: 'get_day',
  title: 'Get a day of meals',
  description:
    "Read one day's logged foods with per-meal and daily nutrient totals, the user's daily goals, and what remains of each goal. Use it to review what the user ate or to see how much room is left.",
  inputSchema: {
    type: 'object',
    properties: { date: dateProperty },
    required: ['date'],
    additionalProperties: false,
  },
  annotations: { title: 'Get a day of meals', readOnlyHint: true, destructiveHint: false, openWorldHint: false },
  scope: READ_SCOPE,
  async run(raw, api) {
    const date = dateArg(objectArgs(raw), 'date');
    const [items, summary, goals] = await Promise.all([
      api.get(`/api/log-items?logDate=${date}`),
      api.get(`/api/log-items/summary?from=${date}&to=${date}`),
      api.get('/api/nutrition-goals'),
    ]);
    const logs = body<{ items: LogItemResponse[] }>(items, 'read the day').items;
    const rows = body<{ items: Array<NutritionTotals & { mealType: string }> }>(summary, 'read the totals').items;
    const target = body<Record<string, number>>(goals, 'read the goals');

    const day = emptySums();
    const meals: Record<string, Record<string, number>> = {};
    for (const row of rows) {
      const meal = emptySums();
      addTotals(meal, row);
      addTotals(day, row);
      meals[row.mealType] = reportSums(meal);
    }
    const total = reportSums(day);
    const goal = {
      protein: target.targetProtein,
      fat: target.targetFat,
      netCarbs: target.targetNetCarbs,
      dietaryFiber: target.targetFiber,
    };
    const remaining = Object.fromEntries(
      Object.entries(goal).map(([id, value]) => [id, round(value - (total[id] ?? 0))]),
    );

    return {
      date,
      items: logs.map((item) => {
        const { brandName, productName, unit } = foodName(item);
        return { id: item.id, mealType: item.mealType, brandName, productName, amount: item.numberOfServings, unit };
      }),
      meals,
      total,
      goal,
      remaining,
    };
  },
};

const searchFoods: Tool = {
  name: 'search_foods',
  title: 'Search foods',
  description:
    'Search the foods registered in BiteLog by name. Returns each food id, brand, product name, its reference amount and unit, nutrients per reference amount, and the amount the user logged last time. It never creates a food.',
  inputSchema: {
    type: 'object',
    properties: {
      query: { type: 'string', description: 'Part of the brand or product name. Several words must all match.' },
      limit: { type: 'integer', minimum: 1, maximum: 25, description: 'Number of results. Default 10.' },
    },
    required: ['query'],
    additionalProperties: false,
  },
  annotations: { title: 'Search foods', readOnlyHint: true, destructiveHint: false, openWorldHint: false },
  scope: READ_SCOPE,
  async run(raw, api) {
    const args = objectArgs(raw);
    const query = stringArg(args, 'query', 100);
    const limit = numberArg(args, 'limit', { min: 1, max: 25, integer: true }) ?? 10;
    const { items } = body<{ items: FoodResponse[] }>(
      await api.get(`/api/food-masters?q=${encodeURIComponent(query)}&limit=${limit}`),
      'search foods',
    );
    if (items.length === 0) {
      return {
        foods: [],
        message:
          'No matching food in BiteLog. Ask the user to register the food in the BiteLog app, then search again. Do not log a guessed food.',
      };
    }
    return { foods: items.map(foodSummary) };
  },
};

const logFood: Tool = {
  name: 'log_food',
  title: 'Log a food',
  description:
    'Log one registered food as a meal entry. Find the foodId with search_foods first. "amount" is the quantity in the food\'s own unit (portionUnit): for a food whose reference amount is 100 g, eating 150 g means amount 150. Nutrients are scaled by amount divided by portionSize. If amount is omitted, the last logged amount is used, or the reference amount for a food never logged.',
  inputSchema: {
    type: 'object',
    properties: {
      foodId: { type: 'string', description: 'The id returned by search_foods.' },
      date: dateProperty,
      mealType: { type: 'string', enum: [...MEAL_TYPES] },
      amount: { type: 'number', exclusiveMinimum: 0, description: "Quantity in the food's portionUnit." },
    },
    required: ['foodId', 'date', 'mealType'],
    additionalProperties: false,
  },
  annotations: { title: 'Log a food', readOnlyHint: false, destructiveHint: false, openWorldHint: false },
  scope: WRITE_SCOPE,
  async run(raw, api) {
    const args = objectArgs(raw);
    const foodId = idArg(args, 'foodId');
    const date = dateArg(args, 'date');
    const mealType = mealTypeArg(args);
    const requested = numberArg(args, 'amount', { min: 0, max: 100000 });
    if (requested === 0) throw new ToolError('"amount" must be greater than 0.');

    const foodRes = await api.get(`/api/food-masters/${encodeURIComponent(foodId)}`);
    if (foodRes.status === 404) {
      throw new ToolError('No food with that foodId. Use search_foods to find a valid id. Do not log a guessed food.');
    }
    const food = body<FoodResponse>(foodRes, 'read the food');
    const amount = requested ?? (food.lastUsedDate ? food.lastNumberOfServings : food.portionSize);

    const created = body<LogItemResponse>(
      await api.post('/api/log-items', {
        id: crypto.randomUUID(),
        timestamp: new Date().toISOString(),
        logDate: date,
        mealType,
        numberOfServings: amount,
        foodMasterId: food.id,
      }),
      'log the food',
    );
    return {
      logged: {
        id: created.id,
        date,
        mealType,
        brandName: food.brandName,
        productName: food.productName,
        amount,
        unit: food.portionUnit,
        nutrients: nutrientsForAmount(food, amount),
      },
    };
  },
};

const deleteLogItem: Tool = {
  name: 'delete_log_item',
  title: 'Delete a logged food',
  description: 'Delete one meal entry by its id, as returned by get_day or log_food. This cannot be undone.',
  inputSchema: {
    type: 'object',
    properties: { id: { type: 'string', description: 'The log item id.' } },
    required: ['id'],
    additionalProperties: false,
  },
  annotations: { title: 'Delete a logged food', readOnlyHint: false, destructiveHint: true, openWorldHint: false },
  scope: WRITE_SCOPE,
  async run(raw, api) {
    const id = idArg(objectArgs(raw), 'id');
    const res = await api.delete(`/api/log-items/${encodeURIComponent(id)}`);
    if (res.status === 404) throw new ToolError('No log item with that id. It may already be deleted.');
    body(res, 'delete the entry');
    return { deleted: id };
  },
};

const getStats: Tool = {
  name: 'get_stats',
  title: 'Get daily nutrition and body averages',
  description:
    'Read daily nutrient totals and averaged body measurements for a date range of at most 93 days. Days without any entry or measurement are left out.',
  inputSchema: {
    type: 'object',
    properties: {
      from: { ...dateProperty, description: 'First day, YYYY-MM-DD.' },
      to: { ...dateProperty, description: 'Last day, YYYY-MM-DD, at most 93 days after from.' },
    },
    required: ['from', 'to'],
    additionalProperties: false,
  },
  annotations: { title: 'Get daily nutrition and body averages', readOnlyHint: true, destructiveHint: false, openWorldHint: false },
  scope: READ_SCOPE,
  async run(raw, api) {
    const { from, to } = dateRangeArgs(objectArgs(raw), MAX_STATS_DAYS);
    const { items } = body<{ items: Array<NutritionTotals & { date: string } & Record<string, unknown>> }>(
      await api.get(`/api/statistics/daily?from=${from}&to=${to}`),
      'read the statistics',
    );
    const nutrientIds = new Set<string>([...NUTRIENTS.map((n) => n.id), 'date', 'itemCount', 'knownCounts']);
    return {
      from,
      to,
      days: items.map((item) => {
        const sums = emptySums();
        addTotals(sums, item);
        const bodyAverages = Object.fromEntries(
          Object.entries(item).filter(([key, value]) => !nutrientIds.has(key) && typeof value === 'number'),
        );
        return {
          date: item.date,
          nutrients: item.itemCount > 0 ? reportSums(sums) : null,
          body: Object.fromEntries(Object.entries(bodyAverages).map(([key, value]) => [key, round(value as number)])),
        };
      }),
    };
  },
};

const BODY_FIELDS = [
  'weightKg', 'bodyFatPercent', 'muscleMassKg', 'muscleScore', 'visceralFatLevel',
  'basalMetabolismKcal', 'metabolicAge', 'boneMassKg', 'bodyWaterPercent', 'leanBodyMassKg',
] as const;

const getBodyMeasurements: Tool = {
  name: 'get_body_measurements',
  title: 'Get body measurements',
  description:
    'Read individual body composition measurements (weight, body fat and so on) taken in a date range, newest first. Only values that were measured are included.',
  inputSchema: {
    type: 'object',
    properties: {
      from: { ...dateProperty, description: 'First day, YYYY-MM-DD.' },
      to: { ...dateProperty, description: 'Last day, YYYY-MM-DD.' },
      limit: { type: 'integer', minimum: 1, maximum: 200, description: 'Number of measurements. Default 50.' },
    },
    required: ['from', 'to'],
    additionalProperties: false,
  },
  annotations: { title: 'Get body measurements', readOnlyHint: true, destructiveHint: false, openWorldHint: false },
  scope: READ_SCOPE,
  async run(raw, api) {
    const args = objectArgs(raw);
    const { from, to } = dateRangeArgs(args);
    const limit = numberArg(args, 'limit', { min: 1, max: 200, integer: true }) ?? 50;
    const { items } = body<{ items: Json[] }>(
      await api.get(`/api/body-measurements?from=${from}&to=${to}&limit=${limit}`),
      'read the measurements',
    );
    return {
      measurements: items.map((item) => ({
        id: item.id,
        sourceDate: item.sourceDate,
        measuredAt: item.measuredAt,
        ...Object.fromEntries(BODY_FIELDS.filter((key) => item[key] !== null && item[key] !== undefined).map((key) => [key, item[key]])),
      })),
    };
  },
};

export const TOOLS: readonly Tool[] = [getDay, searchFoods, logFood, deleteLogItem, getStats, getBodyMeasurements];
