-- Fix ai_models table: add missing columns (table existed without them)
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'ai_models' AND column_name = 'display_name') THEN
    ALTER TABLE ai_models ADD COLUMN display_name text NOT NULL DEFAULT '';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'ai_models' AND column_name = 'icon') THEN
    ALTER TABLE ai_models ADD COLUMN icon text DEFAULT 'sparkles';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'ai_models' AND column_name = 'is_active') THEN
    ALTER TABLE ai_models ADD COLUMN is_active boolean DEFAULT true;
  END IF;
END $$;