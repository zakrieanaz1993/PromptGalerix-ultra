ALTER TABLE membership_tiers ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();
