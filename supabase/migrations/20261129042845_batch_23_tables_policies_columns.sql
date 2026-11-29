-- Batch 23 part 2: token packages, transactions, pro_tools, categories, countdown, galleries, bookmarks, ai_models, columns, realtime, grants

CREATE TABLE IF NOT EXISTS token_packages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  tokens integer NOT NULL,
  price_myr numeric(10,2) NOT NULL,
  bonus_tokens integer NOT NULL DEFAULT 0,
  is_popular boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  display_order integer NOT NULL DEFAULT 0,
  color_from text NOT NULL DEFAULT 'from-blue-500',
  color_to text NOT NULL DEFAULT 'to-cyan-500',
  stripe_price_id text,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE token_packages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active token packages" ON token_packages;
CREATE POLICY "Anyone can view active token packages"
  ON token_packages FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage token packages" ON token_packages;
CREATE POLICY "Admins can manage token packages"
  ON token_packages FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS token_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  type text NOT NULL CHECK (type IN ('topup', 'usage', 'bonus', 'refund')),
  amount integer NOT NULL,
  balance_after integer NOT NULL DEFAULT 0,
  description text NOT NULL DEFAULT '',
  reference_id text,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE token_transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can read own transactions" ON token_transactions;
CREATE POLICY "Users can read own transactions"
  ON token_transactions FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can insert own transactions" ON token_transactions;
CREATE POLICY "Users can insert own transactions"
  ON token_transactions FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS idx_user_tokens_user_id ON user_tokens(user_id);
CREATE INDEX IF NOT EXISTS idx_token_transactions_user_id ON token_transactions(user_id);

INSERT INTO token_packages (name, tokens, bonus_tokens, price_myr, is_popular, display_order, color_from, color_to)
VALUES
  ('Starter', 100, 0, 5.00, false, 1, 'from-gray-600', 'to-gray-800'),
  ('Pro', 300, 50, 12.00, true, 2, 'from-blue-500', 'to-cyan-500'),
  ('Power', 700, 150, 25.00, false, 3, 'from-amber-500', 'to-orange-600'),
  ('Elite', 1500, 400, 45.00, false, 4, 'from-rose-500', 'to-orange-500')
ON CONFLICT DO NOTHING;

CREATE TABLE IF NOT EXISTS pro_tools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text,
  tool_type text NOT NULL DEFAULT 'image',
  icon text DEFAULT 'image',
  category text DEFAULT 'general',
  image_url text,
  video_url text,
  instructions text,
  example_prompt text,
  default_prompt text,
  token_cost integer DEFAULT 1,
  is_active boolean DEFAULT true,
  display_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE pro_tools ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active pro tools" ON pro_tools;
CREATE POLICY "Anyone can view active pro tools"
  ON pro_tools FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage pro tools" ON pro_tools;
CREATE POLICY "Admins can manage pro tools"
  ON pro_tools FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS prompt_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  icon text DEFAULT 'folder',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE prompt_categories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active categories" ON prompt_categories;
CREATE POLICY "Anyone can view active categories"
  ON prompt_categories FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage categories" ON prompt_categories;
CREATE POLICY "Admins can manage categories"
  ON prompt_categories FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS countdown_settings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL DEFAULT 'Limited Time Offer',
  description text,
  target_date timestamptz,
  is_active boolean DEFAULT false,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE countdown_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view countdown" ON countdown_settings;
CREATE POLICY "Anyone can view countdown"
  ON countdown_settings FOR SELECT TO public USING (true);
DROP POLICY IF EXISTS "Admins can manage countdown" ON countdown_settings;
CREATE POLICY "Admins can manage countdown"
  ON countdown_settings FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS user_galleries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  added_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);
ALTER TABLE user_galleries ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users can view own gallery" ON user_galleries;
CREATE POLICY "Users can view own gallery"
  ON user_galleries FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can add to gallery" ON user_galleries;
CREATE POLICY "Users can add to gallery"
  ON user_galleries FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can remove from gallery" ON user_galleries;
CREATE POLICY "Users can remove from gallery"
  ON user_galleries FOR DELETE TO authenticated USING (auth.uid() = user_id);

CREATE TABLE IF NOT EXISTS user_bookmarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);
ALTER TABLE user_bookmarks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users can view own bookmarks" ON user_bookmarks;
CREATE POLICY "Users can view own bookmarks"
  ON user_bookmarks FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can add bookmarks" ON user_bookmarks;
CREATE POLICY "Users can add bookmarks"
  ON user_bookmarks FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can delete bookmarks" ON user_bookmarks;
CREATE POLICY "Users can delete bookmarks"
  ON user_bookmarks FOR DELETE TO authenticated USING (auth.uid() = user_id);

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'stripe_price_id') THEN
    ALTER TABLE membership_tiers ADD COLUMN stripe_price_id text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'display_order') THEN
    ALTER TABLE membership_tiers ADD COLUMN display_order integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'is_sold_out') THEN
    ALTER TABLE membership_tiers ADD COLUMN is_sold_out boolean DEFAULT false;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'billing_interval') THEN
    ALTER TABLE membership_tiers ADD COLUMN billing_interval text DEFAULT 'monthly';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'token_bonus') THEN
    ALTER TABLE membership_tiers ADD COLUMN token_bonus integer DEFAULT 0;
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS ai_models (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  display_name text NOT NULL,
  icon text DEFAULT 'sparkles',
  is_active boolean DEFAULT true,
  display_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE ai_models ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone can view active AI models" ON ai_models;
CREATE POLICY "Anyone can view active AI models"
  ON ai_models FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage AI models" ON ai_models;
CREATE POLICY "Admins can manage AI models"
  ON ai_models FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'subtitle') THEN
    ALTER TABLE prompts ADD COLUMN subtitle text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'ai_model') THEN
    ALTER TABLE prompts ADD COLUMN ai_model text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'storyboard') THEN
    ALTER TABLE prompts ADD COLUMN storyboard jsonb;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'learning_content' AND column_name = 'required_tier') THEN
    ALTER TABLE learning_content ADD COLUMN required_tier text;
  END IF;
END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE user_subscriptions;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE countdown_settings;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE pro_tools;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE token_transactions;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

GRANT SELECT ON pro_tools TO anon, authenticated;
GRANT SELECT ON prompt_categories TO anon, authenticated;
GRANT SELECT ON countdown_settings TO anon, authenticated;
GRANT SELECT ON ai_models TO anon, authenticated;
GRANT SELECT ON user_tokens TO authenticated;
GRANT SELECT ON token_transactions TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON user_galleries TO authenticated;
GRANT SELECT, INSERT, DELETE ON user_bookmarks TO authenticated;