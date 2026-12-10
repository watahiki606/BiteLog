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

INSERT OR IGNORE INTO food_master_name_grams (gram, food_master_id)
SELECT substr(lower(name.value), pos.key + 1, 4), fm.id
FROM food_masters fm,
  json_each(json_array(fm.brand_name, fm.product_name)) AS name,
  json_each('[' || rtrim(replace(hex(zeroblob(length(name.value))), '00', '0,'), ',') || ']') AS pos;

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

INSERT OR REPLACE INTO food_master_counts (created_by, food_count)
SELECT created_by, COUNT(*) FROM food_masters GROUP BY created_by;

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
DROP INDEX IF EXISTS idx_food_masters_product_name;
CREATE INDEX IF NOT EXISTS idx_food_masters_creator_name ON food_masters(created_by, product_name, id);
CREATE INDEX IF NOT EXISTS idx_food_masters_shared_name ON food_masters(product_name, id)
  WHERE created_by <> 'composition';
CREATE INDEX IF NOT EXISTS idx_food_masters_creator_name_length ON food_masters(created_by, length(product_name), product_name, id);
