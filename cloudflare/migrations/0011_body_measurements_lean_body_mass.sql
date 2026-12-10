-- InBody がヘルスケアへ書く除脂肪量。TANITA の筋肉量 muscle_mass_kg とは別の量なので、別の列に入れる
ALTER TABLE body_measurements ADD COLUMN lean_body_mass_kg REAL;
