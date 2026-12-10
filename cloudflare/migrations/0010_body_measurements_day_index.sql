-- 体組成の一覧は暦日 COALESCE(source_date, substr(measured_at, 1, 10)) で絞る。
-- (user_id, measured_at) のインデックスでは、その人の計測を全部読んでから絞ることになり、数年分で数千行になる。
-- 式は bodyMeasurements.ts の day と同じ形にする。違うとこのインデックスは使われない
CREATE INDEX IF NOT EXISTS idx_body_measurements_user_day
  ON body_measurements(user_id, COALESCE(source_date, substr(measured_at, 1, 10)));
