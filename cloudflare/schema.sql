-- food_masters: 全ユーザー共有のグローバル食品マスタ
CREATE TABLE IF NOT EXISTS food_masters (
  id TEXT PRIMARY KEY COLLATE NOCASE,
  brand_name TEXT NOT NULL DEFAULT '',
  product_name TEXT NOT NULL,
  calories REAL NOT NULL DEFAULT 0,
  dietary_fiber REAL NOT NULL DEFAULT 0,
  net_carbs REAL NOT NULL DEFAULT 0,
  fat REAL NOT NULL DEFAULT 0,
  protein REAL NOT NULL DEFAULT 0,
  portion_size REAL NOT NULL DEFAULT 1.0,
  portion_unit TEXT NOT NULL DEFAULT 'g',
  unique_key TEXT NOT NULL UNIQUE,
  created_by TEXT NOT NULL,
  -- 最初の5項目より後に足した栄養素。NULL は「分からない」
  salt_equivalent REAL,
  saturated_fat REAL,
  potassium REAL,
  calcium REAL,
  magnesium REAL,
  iron REAL,
  vitamin_a REAL,
  vitamin_d REAL,
  vitamin_c REAL,
  -- 詳しい栄養素。食品表示に載ることがまれ
  phosphorus REAL,
  zinc REAL,
  copper REAL,
  manganese REAL,
  iodine REAL,
  selenium REAL,
  chromium REAL,
  molybdenum REAL,
  vitamin_e REAL,
  vitamin_k REAL,
  vitamin_b1 REAL,
  vitamin_b2 REAL,
  niacin REAL,
  vitamin_b6 REAL,
  vitamin_b12 REAL,
  folate REAL,
  pantothenic_acid REAL,
  biotin REAL,
  n3_fatty_acids REAL,
  n6_fatty_acids REAL,
  -- 値の出典。label、composition_table、ai_estimate、manual のどれか。NULL は分からない
  nutrient_source TEXT,
  -- 出典の参照先。成分表の食品番号か URL
  nutrient_source_ref TEXT
);

-- 食品マスタの一覧・検索・件数が、毎回 food_masters を全部読まずに済むようにする。
-- D1 は読んだ行数に上限があり、全部読むと食品の数だけ毎回かかる。
--
-- 名前の索引: 名前を小文字にし、各文字から始まる4文字までを1行にする。
-- 「鶏むね」が名前に含まれる食品は、どこかの行が「鶏むね」で始まるので、行の範囲で絞れる。
-- 全文検索の FTS5 は使わない。trigram は2文字以下の語を探せず、仮想表があると d1 export もできない。
-- 位置の並びは json_each で作る。トリガーの中では WITH RECURSIVE が使えないため。
-- hex(zeroblob(n)) は '00' が n 個並ぶので、それを JSON の配列にして key を 0 から n-1 の位置に使う。
CREATE TABLE IF NOT EXISTS food_master_name_grams (
  gram TEXT NOT NULL,
  food_master_id TEXT NOT NULL COLLATE NOCASE,
  PRIMARY KEY (gram, food_master_id)
) WITHOUT ROWID;

CREATE TRIGGER IF NOT EXISTS food_masters_name_grams_insert AFTER INSERT ON food_masters
BEGIN
  INSERT OR IGNORE INTO food_master_name_grams (gram, food_master_id)
  SELECT substr(lower(name.value), pos.key + 1, 4), NEW.id
  FROM json_each(json_array(NEW.brand_name, NEW.product_name)) AS name,
    json_each('[' || rtrim(replace(hex(zeroblob(length(name.value))), '00', '0,'), ',') || ']') AS pos;
END;

-- 成分表の取り込みは名前を変えなくても product_name を SET する。そのたびに作り直すと書き込みが増えるので、変わったときだけにする
CREATE TRIGGER IF NOT EXISTS food_masters_name_grams_update AFTER UPDATE OF brand_name, product_name ON food_masters
WHEN OLD.brand_name IS NOT NEW.brand_name OR OLD.product_name IS NOT NEW.product_name
BEGIN
  DELETE FROM food_master_name_grams WHERE food_master_id = OLD.id AND gram IN (
    SELECT substr(lower(name.value), pos.key + 1, 4)
    FROM json_each(json_array(OLD.brand_name, OLD.product_name)) AS name,
      json_each('[' || rtrim(replace(hex(zeroblob(length(name.value))), '00', '0,'), ',') || ']') AS pos);
  INSERT OR IGNORE INTO food_master_name_grams (gram, food_master_id)
  SELECT substr(lower(name.value), pos.key + 1, 4), NEW.id
  FROM json_each(json_array(NEW.brand_name, NEW.product_name)) AS name,
    json_each('[' || rtrim(replace(hex(zeroblob(length(name.value))), '00', '0,'), ',') || ']') AS pos;
END;

CREATE TRIGGER IF NOT EXISTS food_masters_name_grams_delete AFTER DELETE ON food_masters
BEGIN
  DELETE FROM food_master_name_grams WHERE food_master_id = OLD.id AND gram IN (
    SELECT substr(lower(name.value), pos.key + 1, 4)
    FROM json_each(json_array(OLD.brand_name, OLD.product_name)) AS name,
      json_each('[' || rtrim(replace(hex(zeroblob(length(name.value))), '00', '0,'), ',') || ']') AS pos);
END;

-- 作った人ごとの食品の数。一覧の件数を COUNT(*) で数えると全部読むことになる
CREATE TABLE IF NOT EXISTS food_master_counts (
  created_by TEXT PRIMARY KEY,
  food_count INTEGER NOT NULL
);

CREATE TRIGGER IF NOT EXISTS food_masters_count_insert AFTER INSERT ON food_masters
BEGIN
  INSERT INTO food_master_counts (created_by, food_count) VALUES (NEW.created_by, 1)
  ON CONFLICT(created_by) DO UPDATE SET food_count = food_count + 1;
END;

CREATE TRIGGER IF NOT EXISTS food_masters_count_delete AFTER DELETE ON food_masters
BEGIN
  UPDATE food_master_counts SET food_count = food_count - 1 WHERE created_by = OLD.created_by;
END;

CREATE TRIGGER IF NOT EXISTS food_masters_count_update AFTER UPDATE OF created_by ON food_masters
WHEN OLD.created_by IS NOT NEW.created_by
BEGIN
  UPDATE food_master_counts SET food_count = food_count - 1 WHERE created_by = OLD.created_by;
  INSERT INTO food_master_counts (created_by, food_count) VALUES (NEW.created_by, 1)
  ON CONFLICT(created_by) DO UPDATE SET food_count = food_count + 1;
END;

-- 検索語の無い一覧は、並び順の区分ごとに先頭から読む。区分の中の並びと同じ順のインデックス
CREATE INDEX IF NOT EXISTS idx_food_masters_creator_name ON food_masters(created_by, product_name, id);
CREATE INDEX IF NOT EXISTS idx_food_masters_shared_name ON food_masters(product_name, id)
  WHERE created_by <> 'composition';
CREATE INDEX IF NOT EXISTS idx_food_masters_creator_name_length ON food_masters(created_by, length(product_name), product_name, id);

-- log_items: ユーザーごとの食事ログ（user_idで分離）
CREATE TABLE IF NOT EXISTS log_items (
  id TEXT PRIMARY KEY COLLATE NOCASE,
  user_id TEXT NOT NULL,
  timestamp TEXT NOT NULL,
  log_date TEXT NOT NULL,
  meal_type TEXT NOT NULL CHECK(meal_type IN ('Breakfast','Lunch','Dinner','Snack')),
  number_of_servings REAL NOT NULL DEFAULT 1.0,
  food_master_id TEXT COLLATE NOCASE REFERENCES food_masters(id) ON DELETE SET NULL,
  nutrition_snapshot_json TEXT,
  is_master_deleted INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_log_items_user_date ON log_items(user_id, log_date);
CREATE INDEX IF NOT EXISTS idx_log_items_timestamp ON log_items(timestamp);

-- user_food_stats: ユーザーごとの食品使用統計（パーソナライズされた検索順位のため）
CREATE TABLE IF NOT EXISTS user_food_stats (
  user_id TEXT NOT NULL,
  food_master_id TEXT NOT NULL COLLATE NOCASE REFERENCES food_masters(id) ON DELETE CASCADE,
  usage_count INTEGER NOT NULL DEFAULT 0,
  last_used_date TEXT,
  last_number_of_servings REAL NOT NULL DEFAULT 1.0,
  PRIMARY KEY (user_id, food_master_id)
);

CREATE INDEX IF NOT EXISTS idx_user_food_stats_usage
  ON user_food_stats(user_id, usage_count DESC, last_used_date DESC);

-- body_measurements: ユーザーごとの体組成計測データ（HealthPlanet由来のCSV全17列と、ヘルスケア経由の除脂肪量）
-- measured_at（計測のISOタイムスタンプ）を自然キーとし、再インポート時の重複を防ぐ
CREATE TABLE IF NOT EXISTS body_measurements (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  source_date TEXT,
  measured_at TEXT NOT NULL,
  measurement_date_raw TEXT,
  measurement_time_raw TEXT,
  measurement_index INTEGER,
  item_count INTEGER,
  input_method TEXT,
  weight_kg REAL,
  body_fat_percent REAL,
  muscle_mass_kg REAL,
  muscle_score REAL,
  visceral_fat_level REAL,
  basal_metabolism_kcal REAL,
  metabolic_age INTEGER,
  bone_mass_kg REAL,
  body_water_percent REAL,
  page_url TEXT,
  lean_body_mass_kg REAL,
  UNIQUE(user_id, measured_at)
);

CREATE INDEX IF NOT EXISTS idx_body_measurements_user_date
  ON body_measurements(user_id, measured_at);

-- 一覧は暦日で絞る。式は bodyMeasurements.ts の day と同じ形にする。違うとこのインデックスは使われない
CREATE INDEX IF NOT EXISTS idx_body_measurements_user_day
  ON body_measurements(user_id, COALESCE(source_date, substr(measured_at, 1, 10)));

-- nutrition_goals: ユーザーごとの栄養目標（user_idで分離）
CREATE TABLE IF NOT EXISTS nutrition_goals (
  user_id TEXT PRIMARY KEY,
  target_protein REAL NOT NULL DEFAULT 150,
  target_fat REAL NOT NULL DEFAULT 80,
  target_net_carbs REAL NOT NULL DEFAULT 250,
  target_fiber REAL NOT NULL DEFAULT 25
);
