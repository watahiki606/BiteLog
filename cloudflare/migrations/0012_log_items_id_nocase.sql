-- 記録の id を大文字小文字を区別せずに比べる。food_masters.id と同じ。
-- log_food と CSV の取り込みは小文字の UUID で作り、iOS は大文字にして送るので、区別すると編集と削除が 404 になる。
-- SQLite は列の照合順序を変えられないので、表を作り直す。ほかの列、外部キー、インデックスは変えない。
-- 大文字小文字だけ違う id の組があれば、主キーの重複で失敗させる
-- D1 では foreign_keys を切れないので、外部キーの確認を最後まで延ばす
PRAGMA defer_foreign_keys = true;

CREATE TABLE log_items_new (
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

INSERT INTO log_items_new (
  id, user_id, timestamp, log_date, meal_type, number_of_servings,
  food_master_id, nutrition_snapshot_json, is_master_deleted
)
SELECT
  id, user_id, timestamp, log_date, meal_type, number_of_servings,
  food_master_id, nutrition_snapshot_json, is_master_deleted
FROM log_items;

DROP TABLE log_items;
ALTER TABLE log_items_new RENAME TO log_items;

CREATE INDEX idx_log_items_user_date ON log_items(user_id, log_date);
CREATE INDEX idx_log_items_timestamp ON log_items(timestamp);
