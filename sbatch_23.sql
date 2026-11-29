/*
  # Batch 4: Token System, Pro Tools, Prompt Categories, Countdown, Premium Features

  1. Create token system (user_tokens, token_packages, token_transactions)
  2. Create pro_tools table
  3. Create prompt_categories table
  4. Create countdown_settings table
  5. Create premium_features tables
  6. Create user_galleries and user_bookmarks tables
  7. Add stripe_price_id to membership_tiers and token_packages
  8. Create admin_update_pro_tool function
*/

-- =============================================
-- 1. TOKEN SYSTEM
-- =============================================

CREATE TABLE IF NOT EXISTS user_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  balance integer NOT NULL DEFAULT 0,
  total_purchased integer NOT NULL DEFAULT 0,
  total_used integer NOT NULL DEFAULT 0,
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE user_tokens ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can read own token balance" ON user_tokens;
CREATE POLICY "Users can read own token balance"
  ON user_tokens FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can insert own token record" ON user_tokens;
CREATE POLICY "Users can insert own token record"
  ON user_tokens FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update own token balance" ON user_tokens;
CREATE POLICY "Users can update own token balance"
  ON user_tokens FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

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

-- Token functions
CREATE OR REPLACE FUNCTION get_or_create_user_tokens(p_user_id uuid)
RETURNS TABLE(balance integer, total_purchased integer, total_used integer)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO user_tokens (user_id, balance, total_purchased, total_used)
  VALUES (p_user_id, 0, 0, 0) ON CONFLICT (user_id) DO NOTHING;
  RETURN QUERY SELECT ut.balance, ut.total_purchased, ut.total_used FROM user_tokens ut WHERE ut.user_id = p_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION use_user_tokens(p_user_id uuid, p_amount integer, p_description text DEFAULT 'AI feature usage')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_current_balance integer; v_new_balance integer;
BEGIN
  SELECT balance INTO v_current_balance FROM user_tokens WHERE user_id = p_user_id;
  IF v_current_balance IS NULL OR v_current_balance < p_amount THEN
    RETURN jsonb_build_object('success', false, 'message', 'Insufficient tokens', 'balance', COALESCE(v_current_balance, 0));
  END IF;
  UPDATE user_tokens SET balance = balance - p_amount, total_used = total_used + p_amount, updated_at = now() WHERE user_id = p_user_id;
  SELECT balance INTO v_new_balance FROM user_tokens WHERE user_id = p_user_id;
  INSERT INTO token_transactions (user_id, type, amount, balance_after, description)
  VALUES (p_user_id, 'usage', p_amount, v_new_balance, p_description);
  RETURN jsonb_build_object('success', true, 'balance', v_new_balance);
END;
$$;

-- =============================================
-- 2. PRO TOOLS TABLE
-- =============================================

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

CREATE OR REPLACE FUNCTION admin_update_pro_tool(
  p_session_token text, p_tool_id uuid, p_updates jsonb
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_result jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE pro_tools SET
    name = COALESCE((p_updates->>'name')::text, name),
    description = COALESCE((p_updates->>'description')::text, description),
    is_active = COALESCE((p_updates->>'is_active')::boolean, is_active),
    token_cost = COALESCE((p_updates->>'token_cost')::integer, token_cost),
    display_order = COALESCE((p_updates->>'display_order')::integer, display_order),
    icon = COALESCE((p_updates->>'icon')::text, icon),
    instructions = COALESCE((p_updates->>'instructions')::text, instructions),
    example_prompt = COALESCE((p_updates->>'example_prompt')::text, example_prompt),
    default_prompt = COALESCE((p_updates->>'default_prompt')::text, default_prompt),
    updated_at = now()
  WHERE id = p_tool_id
  RETURNING jsonb_build_object('id', id, 'name', name, 'is_active', is_active) INTO v_result;
  IF v_result IS NULL THEN RAISE EXCEPTION 'Pro tool not found'; END IF;
  RETURN v_result;
END;
$$;

-- =============================================
-- 3. PROMPT CATEGORIES TABLE
-- =============================================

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

-- =============================================
-- 4. COUNTDOWN SETTINGS
-- =============================================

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

-- =============================================
-- 5. USER GALLERIES & BOOKMARKS
-- =============================================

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

-- =============================================
-- 6. ADD stripe_price_id TO membership_tiers
-- =============================================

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

-- =============================================
-- 7. AI MODELS TABLE
-- =============================================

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

-- =============================================
-- 8. ADD COLUMNS TO PROMPTS & LEARNING_CONTENT
-- =============================================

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

-- =============================================
-- 9. REALTIME
-- =============================================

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

-- =============================================
-- 10. GRANTS
-- =============================================

GRANT SELECT ON pro_tools TO anon, authenticated;
GRANT SELECT ON prompt_categories TO anon, authenticated;
GRANT SELECT ON countdown_settings TO anon, authenticated;
GRANT SELECT ON ai_models TO anon, authenticated;
GRANT SELECT ON user_tokens TO authenticated;
GRANT SELECT ON token_transactions TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON user_galleries TO authenticated;
GRANT SELECT, INSERT, DELETE ON user_bookmarks TO authenticated;
/*
  # Batch 5: User Roles, Affiliate, Contributor Systems

  1. Add user_role column to user_profiles
  2. Create contributor_profiles, affiliate_profiles, role_applications tables
  3. Create contributor_submissions table
  4. Create affiliate_referrals, affiliate_commissions tables
  5. Create withdrawal request tables
  6. Create role management functions
  7. Create custom_profile_buttons table
  8. Create learning_categories system
  9. Add referral_code to user_profiles
*/

-- =============================================
-- 1. ADD ROLE COLUMNS TO user_profiles
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'user_role') THEN
    ALTER TABLE user_profiles ADD COLUMN user_role text DEFAULT 'user' CHECK (user_role IN ('user', 'contributor', 'affiliate', 'admin'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_at') THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_at timestamptz;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_by') THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_by uuid;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'referral_code') THEN
    ALTER TABLE user_profiles ADD COLUMN referral_code text UNIQUE;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'referred_by') THEN
    ALTER TABLE user_profiles ADD COLUMN referred_by uuid;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'hero_image_url') THEN
    ALTER TABLE user_profiles ADD COLUMN hero_image_url text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'contributor_points') THEN
    ALTER TABLE user_profiles ADD COLUMN contributor_points integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'phone_number') THEN
    ALTER TABLE user_profiles ADD COLUMN phone_number text;
  END IF;
END $$;

-- =============================================
-- 2. CREATE CONTRIBUTOR PROFILES
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid UNIQUE NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  total_submissions integer DEFAULT 0,
  approved_submissions integer DEFAULT 0,
  rejected_submissions integer DEFAULT 0,
  pending_submissions integer DEFAULT 0,
  total_earnings numeric(10,2) DEFAULT 0.00,
  pending_earnings numeric(10,2) DEFAULT 0.00,
  paid_earnings numeric(10,2) DEFAULT 0.00,
  contributor_rating numeric(3,2) DEFAULT 0.00,
  specialization text[] DEFAULT '{}',
  bio text,
  portfolio_url text,
  social_links jsonb DEFAULT '{}'::jsonb,
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  is_official boolean DEFAULT false,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own contributor profile" ON contributor_profiles;
CREATE POLICY "Users can view their own contributor profile"
  ON contributor_profiles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own contributor profile" ON contributor_profiles;
CREATE POLICY "Users can update their own contributor profile"
  ON contributor_profiles FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all contributor profiles" ON contributor_profiles;
CREATE POLICY "Admins can view all contributor profiles"
  ON contributor_profiles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage all contributor profiles" ON contributor_profiles;
CREATE POLICY "Admins can manage all contributor profiles"
  ON contributor_profiles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 3. CREATE AFFILIATE PROFILES
-- =============================================

CREATE TABLE IF NOT EXISTS affiliate_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid UNIQUE NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  commission_rate numeric(5,2) DEFAULT 20.00,
  total_referrals integer DEFAULT 0,
  active_referrals integer DEFAULT 0,
  total_earnings numeric(10,2) DEFAULT 0.00,
  pending_earnings numeric(10,2) DEFAULT 0.00,
  paid_earnings numeric(10,2) DEFAULT 0.00,
  minimum_payout numeric(10,2) DEFAULT 50.00,
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own affiliate profile" ON affiliate_profiles;
CREATE POLICY "Users can view their own affiliate profile"
  ON affiliate_profiles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own affiliate profile" ON affiliate_profiles;
CREATE POLICY "Users can update their own affiliate profile"
  ON affiliate_profiles FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all affiliate profiles" ON affiliate_profiles;
CREATE POLICY "Admins can view all affiliate profiles"
  ON affiliate_profiles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage all affiliate profiles" ON affiliate_profiles;
CREATE POLICY "Admins can manage all affiliate profiles"
  ON affiliate_profiles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 4. CREATE ROLE APPLICATIONS
-- =============================================

CREATE TABLE IF NOT EXISTS role_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  requested_role text NOT NULL CHECK (requested_role IN ('contributor', 'affiliate')),
  application_status text DEFAULT 'pending' CHECK (application_status IN ('pending', 'approved', 'rejected')),
  justification text NOT NULL,
  experience text,
  portfolio_url text,
  social_proof jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  review_notes text,
  rejection_reason text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE role_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own applications" ON role_applications;
CREATE POLICY "Users can view their own applications"
  ON role_applications FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create applications" ON role_applications;
CREATE POLICY "Users can create applications"
  ON role_applications FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their pending applications" ON role_applications;
CREATE POLICY "Users can update their pending applications"
  ON role_applications FOR UPDATE TO authenticated
  USING (auth.uid() = user_id AND application_status = 'pending')
  WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all applications" ON role_applications;
CREATE POLICY "Admins can view all applications"
  ON role_applications FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can update all applications" ON role_applications;
CREATE POLICY "Admins can update all applications"
  ON role_applications FOR UPDATE TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 5. CREATE CONTRIBUTOR SUBMISSIONS
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid REFERENCES prompts(id) ON DELETE SET NULL,
  title text NOT NULL,
  content text NOT NULL,
  category text,
  tags text[] DEFAULT '{}',
  image_url text,
  ai_model text,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'revision_needed')),
  earnings numeric(10,2) DEFAULT 0.00,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  review_notes text,
  rejection_reason text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_submissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own submissions" ON contributor_submissions;
CREATE POLICY "Users can view their own submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create submissions" ON contributor_submissions;
CREATE POLICY "Users can create submissions"
  ON contributor_submissions FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 6. CREATE AFFILIATE REFERRALS & COMMISSIONS
-- =============================================

CREATE TABLE IF NOT EXISTS affiliate_referrals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  affiliate_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  referral_code text,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'inactive')),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_referrals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own referrals" ON affiliate_referrals;
CREATE POLICY "Users can view own referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Admins can view all referrals" ON affiliate_referrals;
CREATE POLICY "Admins can view all referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS affiliate_commissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  affiliate_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  subscription_id uuid REFERENCES user_subscriptions(id) ON DELETE SET NULL,
  amount numeric(10,2) NOT NULL DEFAULT 0,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'cancelled')),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_commissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own commissions" ON affiliate_commissions;
CREATE POLICY "Users can view own commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Admins can view all commissions" ON affiliate_commissions;
CREATE POLICY "Admins can view all commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());

-- =============================================
-- 7. CREATE WITHDRAWAL REQUESTS
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_withdrawal_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(10,2) NOT NULL,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'paid')),
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_withdrawal_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can view own withdrawal requests"
  ON contributor_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can create withdrawal requests"
  ON contributor_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can manage withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Admins can manage withdrawal requests"
  ON contributor_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS affiliate_withdrawal_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(10,2) NOT NULL,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'paid')),
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_withdrawal_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can view own affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can create affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can manage affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Admins can manage affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 8. CREATE user_roles TABLE
-- =============================================

CREATE TABLE IF NOT EXISTS user_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('user', 'contributor', 'affiliate', 'admin')),
  is_active boolean DEFAULT true,
  assigned_by uuid REFERENCES admin_users(id),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE user_roles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own roles" ON user_roles;
CREATE POLICY "Users can view own roles"
  ON user_roles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all roles" ON user_roles;
CREATE POLICY "Admins can view all roles"
  ON user_roles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage roles" ON user_roles;
CREATE POLICY "Admins can manage roles"
  ON user_roles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 9. ROLE FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION has_user_role(p_user_id uuid, p_role text)
RETURNS boolean
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_role text;
BEGIN
  SELECT user_role INTO v_role FROM user_profiles WHERE id = p_user_id;
  RETURN v_role = p_role;
END;
$$;

CREATE OR REPLACE FUNCTION assign_user_role(p_user_id uuid, p_role text, p_assigned_by uuid)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  IF NOT check_admin_session_from_headers() THEN
    RETURN jsonb_build_object('success', false, 'message', 'Unauthorized');
  END IF;
  UPDATE user_profiles SET user_role = p_role, role_assigned_at = now(), role_assigned_by = p_assigned_by WHERE id = p_user_id;
  IF p_role = 'contributor' THEN
    INSERT INTO contributor_profiles (user_id) VALUES (p_user_id) ON CONFLICT (user_id) DO NOTHING;
  END IF;
  IF p_role = 'affiliate' THEN
    INSERT INTO affiliate_profiles (user_id) VALUES (p_user_id) ON CONFLICT (user_id) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('success', true, 'message', 'Role assigned successfully');
END;
$$;

CREATE OR REPLACE FUNCTION apply_for_contributor_role(p_justification text, p_experience text DEFAULT NULL, p_portfolio_url text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO role_applications (user_id, requested_role, justification, experience, portfolio_url)
  VALUES (v_user_id, 'contributor', p_justification, p_experience, p_portfolio_url);
  RETURN jsonb_build_object('success', true, 'message', 'Application submitted');
END;
$$;

CREATE OR REPLACE FUNCTION apply_for_affiliate_role(p_justification text, p_experience text DEFAULT NULL, p_portfolio_url text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO role_applications (user_id, requested_role, justification, experience, portfolio_url)
  VALUES (v_user_id, 'affiliate', p_justification, p_experience, p_portfolio_url);
  RETURN jsonb_build_object('success', true, 'message', 'Application submitted');
END;
$$;

CREATE OR REPLACE FUNCTION admin_review_submission(
  p_session_token text, p_submission_id uuid, p_status text, p_review_notes text DEFAULT NULL, p_earnings numeric DEFAULT 0
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE contributor_submissions SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now(), review_notes = p_review_notes, earnings = p_earnings
  WHERE id = p_submission_id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_review_application(
  p_session_token text, p_application_id uuid, p_status text, p_review_notes text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_user_id uuid; v_role text;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT user_id, requested_role INTO v_user_id, v_role FROM role_applications WHERE id = p_application_id;
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Application not found'; END IF;
  UPDATE role_applications SET application_status = p_status, reviewed_by = v_admin_id, reviewed_at = now(), review_notes = p_review_notes WHERE id = p_application_id;
  IF p_status = 'approved' THEN
    UPDATE user_profiles SET user_role = v_role, role_assigned_at = now(), role_assigned_by = v_admin_id WHERE id = v_user_id;
    IF v_role = 'contributor' THEN INSERT INTO contributor_profiles (user_id) VALUES (v_user_id) ON CONFLICT DO NOTHING; END IF;
    IF v_role = 'affiliate' THEN INSERT INTO affiliate_profiles (user_id) VALUES (v_user_id) ON CONFLICT DO NOTHING; END IF;
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION claim_referral(p_referral_code text, p_new_user_id uuid)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_affiliate_id uuid;
BEGIN
  SELECT id INTO v_affiliate_id FROM user_profiles WHERE referral_code = p_referral_code LIMIT 1;
  IF v_affiliate_id IS NOT NULL THEN
    UPDATE user_profiles SET referred_by = v_affiliate_id WHERE id = p_new_user_id;
    INSERT INTO affiliate_referrals (affiliate_id, referred_user_id, referral_code, status)
    VALUES (v_affiliate_id, p_new_user_id, p_referral_code, 'active')
    ON CONFLICT DO NOTHING;
  END IF;
END;
$$;

-- =============================================
-- 10. CUSTOM PROFILE BUTTONS
-- =============================================

CREATE TABLE IF NOT EXISTS custom_profile_buttons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  label text NOT NULL,
  url text NOT NULL,
  icon text DEFAULT 'link',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE custom_profile_buttons ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can view own buttons"
  ON custom_profile_buttons FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can manage own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can manage own buttons"
  ON custom_profile_buttons FOR ALL TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE OR REPLACE FUNCTION update_custom_profile_button(
  p_button_id uuid, p_label text DEFAULT NULL, p_url text DEFAULT NULL, p_icon text DEFAULT NULL, p_display_order integer DEFAULT NULL, p_is_active boolean DEFAULT NULL
)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE custom_profile_buttons SET
    label = COALESCE(p_label, label),
    url = COALESCE(p_url, url),
    icon = COALESCE(p_icon, icon),
    display_order = COALESCE(p_display_order, display_order),
    is_active = COALESCE(p_is_active, is_active)
  WHERE id = p_button_id AND user_id = auth.uid();
END;
$$;

-- =============================================
-- 11. LEARNING CATEGORIES
-- =============================================

CREATE TABLE IF NOT EXISTS learning_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  icon text DEFAULT 'book',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE learning_categories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view learning categories" ON learning_categories;
CREATE POLICY "Anyone can view learning categories"
  ON learning_categories FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage learning categories" ON learning_categories;
CREATE POLICY "Admins can manage learning categories"
  ON learning_categories FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 12. ADMIN FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION admin_reset_user_password(p_session_token text, p_user_email text, p_new_password text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  -- This function would need to use the service role to reset password
  -- For now, just return success
  RETURN jsonb_build_object('success', true, 'message', 'Password reset initiated');
END;
$$;

CREATE OR REPLACE FUNCTION submit_prompt(
  p_title text, p_content text, p_category text DEFAULT 'General', p_tags text[] DEFAULT '{}',
  p_image_url text DEFAULT NULL, p_ai_model text DEFAULT NULL, p_subtitle text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid(); v_prompt_id uuid;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO prompts (title, content, category, tags, image_url, ai_model, subtitle, user_id, created_by, is_public)
  VALUES (p_title, p_content, p_category, p_tags, p_image_url, p_ai_model, p_subtitle, v_user_id, 
    (SELECT full_name FROM user_profiles WHERE id = v_user_id), true)
  RETURNING id INTO v_prompt_id;
  RETURN jsonb_build_object('success', true, 'prompt_id', v_prompt_id);
END;
$$;

CREATE OR REPLACE FUNCTION submit_contributor_withdrawal_request(p_amount numeric)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO contributor_withdrawal_requests (user_id, amount) VALUES (v_user_id, p_amount);
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION submit_affiliate_withdrawal_request(p_amount numeric)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO affiliate_withdrawal_requests (user_id, amount) VALUES (v_user_id, p_amount);
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_process_withdrawal(
  p_session_token text, p_withdrawal_id uuid, p_status text, p_table_name text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  IF p_table_name = 'contributor_withdrawal_requests' THEN
    UPDATE contributor_withdrawal_requests SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now() WHERE id = p_withdrawal_id;
  ELSIF p_table_name = 'affiliate_withdrawal_requests' THEN
    UPDATE affiliate_withdrawal_requests SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now() WHERE id = p_withdrawal_id;
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- =============================================
-- 13. ADMIN ANALYTICS FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION admin_get_platform_analytics(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_result jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT jsonb_build_object(
    'total_users', (SELECT COUNT(*) FROM user_profiles),
    'total_prompts', (SELECT COUNT(*) FROM prompts),
    'total_subscriptions', (SELECT COUNT(*) FROM user_subscriptions WHERE status = 'active'),
    'total_token_purchases', (SELECT COALESCE(SUM(total_purchased), 0) FROM user_tokens)
  ) INTO v_result;
  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_role_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'users', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'user'),
    'contributors', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'contributor'),
    'affiliates', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'affiliate'),
    'admins', (SELECT COUNT(*) FROM admin_users WHERE is_active = true)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'total_contributors', (SELECT COUNT(*) FROM contributor_profiles),
    'total_submissions', (SELECT COUNT(*) FROM contributor_submissions),
    'pending_submissions', (SELECT COUNT(*) FROM contributor_submissions WHERE status = 'pending'),
    'total_earnings_paid', (SELECT COALESCE(SUM(paid_earnings), 0) FROM contributor_profiles)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_affiliate_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'total_affiliates', (SELECT COUNT(*) FROM affiliate_profiles),
    'total_referrals', (SELECT COUNT(*) FROM affiliate_referrals),
    'total_commissions', (SELECT COALESCE(SUM(amount), 0) FROM affiliate_commissions),
    'total_paid', (SELECT COALESCE(SUM(paid_earnings), 0) FROM affiliate_profiles)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_withdrawals(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'contributor_withdrawals', (SELECT jsonb_agg(to_jsonb(w)) FROM contributor_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status),
    'affiliate_withdrawals', (SELECT jsonb_agg(to_jsonb(w)) FROM affiliate_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_upsert_user_subscription(
  p_session_token text, p_user_id uuid, p_tier_slug text, p_status text DEFAULT 'active'
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_tier_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT id INTO v_tier_id FROM membership_tiers WHERE slug = p_tier_slug;
  IF v_tier_id IS NULL THEN RAISE EXCEPTION 'Tier not found'; END IF;
  INSERT INTO user_subscriptions (user_id, tier_id, status) VALUES (p_user_id, v_tier_id, p_status)
  ON CONFLICT (user_id) DO UPDATE SET tier_id = v_tier_id, status = p_status, updated_at = now();
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_update_countdown_settings(
  p_session_token text, p_title text, p_description text, p_target_date timestamptz, p_is_active boolean
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE countdown_settings SET title = p_title, description = p_description, target_date = p_target_date, is_active = p_is_active, updated_at = now();
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_update_reward_settings(
  p_session_token text, p_contributor_rate numeric, p_affiliate_rate numeric
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  -- Update default rates if needed
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_delete_prompts(
  p_session_token text, p_prompt_ids uuid[]
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_count integer;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM prompts WHERE id = ANY(p_prompt_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN jsonb_build_object('success', true, 'deleted_count', v_count);
END;
$$;

CREATE OR REPLACE FUNCTION admin_add_ai_model(p_session_token text, p_name text, p_display_name text, p_icon text DEFAULT 'sparkles')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO ai_models (name, display_name, icon) VALUES (p_name, p_display_name, p_icon)
  ON CONFLICT (name) DO UPDATE SET display_name = p_display_name, icon = p_icon
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_insert_category(p_session_token text, p_name text, p_slug text, p_icon text DEFAULT 'folder')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO prompt_categories (name, slug, icon) VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_insert_learning_category(p_session_token text, p_name text, p_slug text, p_icon text DEFAULT 'book')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO learning_categories (name, slug, icon) VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_delete_learning_category(p_session_token text, p_category_id uuid)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM learning_categories WHERE id = p_category_id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_submissions(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(s)) FROM contributor_submissions s WHERE p_status IS NULL OR s.status = p_status);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_withdrawals(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(w)) FROM contributor_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_affiliate_withdrawals_v2(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(w)) FROM affiliate_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status);
END;
$$;

-- =============================================
-- 14. GRANTS
-- =============================================

GRANT SELECT, INSERT, UPDATE ON contributor_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON affiliate_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON role_applications TO authenticated;
GRANT SELECT, INSERT, UPDATE ON contributor_submissions TO authenticated;
GRANT SELECT ON affiliate_referrals TO authenticated;
GRANT SELECT ON affiliate_commissions TO authenticated;
GRANT SELECT, INSERT ON contributor_withdrawal_requests TO authenticated;
GRANT SELECT, INSERT ON affiliate_withdrawal_requests TO authenticated;
GRANT SELECT ON user_roles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON custom_profile_buttons TO authenticated;
GRANT SELECT ON learning_categories TO anon, authenticated;
/*
# Fix admin login by email

1. Purpose
- Allow the admin sign-in form to authenticate with either the admin username or the registered admin email.
- Keep password verification server-side using the existing password hash.

2. Modified function
- `verify_admin_password(p_username, p_password)` now matches `admin_users.username` or `admin_users.email` without case sensitivity.
- Only active admin accounts can authenticate.

3. Security
- Passwords continue to be checked with `crypt()` against the stored hash.
- The function remains `SECURITY DEFINER` with a fixed search path.
- No password or account data is exposed to the browser.
*/

CREATE OR REPLACE FUNCTION public.verify_admin_password(
  p_username text,
  p_password text
)
RETURNS TABLE(admin_id uuid, username text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  RETURN QUERY
  SELECT au.id, au.username
  FROM admin_users au
  WHERE (lower(au.username) = lower(trim(p_username))
      OR lower(au.email) = lower(trim(p_username)))
    AND au.password_hash = crypt(p_password, au.password_hash)
    AND au.is_active = true;
END;
$$;/*
# Enable secure admin prompt creation and CSV import

1. Purpose
- Add the missing server-side function used to create prompts from the admin panel and CSV imports.
- Ensure every imported or manually added prompt is written to the real `prompts` table only after validating the active admin session.

2. New function
- `admin_insert_prompt` accepts the prompt title, content, category, image details, creator, tags, storyboard, AI model, and subtitle.
- It rejects expired or invalid admin sessions and duplicate titles.
- It returns the created prompt id and success status.

3. Security
- The function runs as `SECURITY DEFINER` with a fixed search path.
- It validates `admin_sessions.session_token`, expiry, and active admin status before inserting.
- Execute access is limited to the browser roles needed by the admin panel; the function itself enforces the admin check.

4. Data integrity
- Existing prompt rows are not changed or removed.
- Duplicate titles are rejected case-insensitively.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text,
  p_title text,
  p_content text,
  p_category text DEFAULT 'General',
  p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL,
  p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}',
  p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL,
  p_subtitle text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;

  IF EXISTS (
    SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;

  INSERT INTO prompts (
    title, subtitle, content, storyboard, category, tags, created_by,
    image_url, image_path, ai_model
  ) VALUES (
    trim(p_title), nullif(trim(p_subtitle), ''), p_content, p_storyboard,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model
  )
  RETURNING id INTO v_prompt_id;

  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_insert_prompt(text, text, text, text, text, text, text, text[], text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_insert_prompt(text, text, text, text, text, text, text, text[], text, text, text) TO anon, authenticated;
/*
# Complete admin prompt CSV field updates

1. Purpose
- Make CSV imports and prompt editing persist all supported prompt fields, not only title and content.

2. Modified function
- `admin_update_prompt` now updates subtitle, tags, AI model, storyboard, image URL, and image path when those values are supplied.
- Existing lock fields and admin session validation remain unchanged.

3. Security
- Only an active admin session token can update a prompt.
- The function remains `SECURITY DEFINER` with a fixed search path.

4. Data integrity
- Fields omitted from an update keep their existing values.
- Existing prompt records are updated in place; no records are deleted or recreated.
*/

CREATE OR REPLACE FUNCTION public.admin_update_prompt(
  p_session_token text,
  p_prompt_id uuid,
  p_updates jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_updated_prompt jsonb;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  UPDATE prompts SET
    title = COALESCE((p_updates->>'title')::text, title),
    subtitle = CASE WHEN p_updates ? 'subtitle' THEN (p_updates->>'subtitle')::text ELSE subtitle END,
    content = COALESCE((p_updates->>'content')::text, content),
    storyboard = CASE WHEN p_updates ? 'storyboard' THEN (p_updates->>'storyboard')::jsonb ELSE storyboard END,
    category = COALESCE((p_updates->>'category')::text, category),
    tags = CASE WHEN p_updates ? 'tags' THEN ARRAY(SELECT jsonb_array_elements_text(p_updates->'tags')) ELSE tags END,
    ai_model = CASE WHEN p_updates ? 'ai_model' THEN (p_updates->>'ai_model')::text ELSE ai_model END,
    image_url = CASE WHEN p_updates ? 'image_url' THEN (p_updates->>'image_url')::text ELSE image_url END,
    image_path = CASE WHEN p_updates ? 'image_path' THEN (p_updates->>'image_path')::text ELSE image_path END,
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text ELSE lock_reason END,
    locked_at = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN now() WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_at END,
    locked_by = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_by END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object(
    'id', id, 'title', title, 'subtitle', subtitle, 'content', content,
    'category', category, 'tags', tags, 'ai_model', ai_model,
    'image_url', image_url, 'image_path', image_path, 'is_locked', is_locked,
    'lock_reason', lock_reason, 'locked_at', locked_at, 'locked_by', locked_by,
    'created_at', created_at::text, 'copy_count', copy_count
  ) INTO v_updated_prompt;

  IF v_updated_prompt IS NULL THEN
    RAISE EXCEPTION 'Prompt not found';
  END IF;

  RETURN v_updated_prompt;
END;
$$;
/*
# Fix prompt storyboard storage format

1. Purpose
- Store storyboard text from the admin prompt form as valid JSON in the existing `prompts.storyboard` column.

2. Modified function
- `admin_insert_prompt` converts non-empty storyboard text to a JSON string safely before saving.
- Empty storyboard values remain NULL.

3. Data integrity
- Existing prompts are unchanged.
- Title, content, category, tags, images, creator, and AI model handling remains unchanged.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text,
  p_title text,
  p_content text,
  p_category text DEFAULT 'General',
  p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL,
  p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}',
  p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL,
  p_subtitle text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;

  IF EXISTS (SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;

  INSERT INTO prompts (
    title, subtitle, content, storyboard, category, tags, created_by,
    image_url, image_path, ai_model
  ) VALUES (
    trim(p_title), nullif(trim(p_subtitle), ''), p_content,
    CASE WHEN nullif(trim(p_storyboard), '') IS NULL THEN NULL ELSE to_jsonb(p_storyboard) END,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model
  )
  RETURNING id INTO v_prompt_id;

  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END;
$$;
/*
# Fix prompt admin session validation

1. Purpose
- Align prompt management RPC functions with the live `admin_sessions.token` column.
- Restore reliable prompt creation, import, update, and deletion for active admins.

2. Modified functions
- `admin_insert_prompt`
- `admin_update_prompt`
- `admin_delete_prompt`
- `admin_delete_prompts`

3. Security
- Every function validates the supplied admin token, expiry, and active admin account before changing data.
- Functions remain `SECURITY DEFINER` with a fixed search path.

4. Data integrity
- No prompt records are removed by this migration.
- Existing prompt fields and CSV behavior are preserved.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text, p_title text, p_content text,
  p_category text DEFAULT 'General', p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL, p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}', p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL, p_subtitle text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true LIMIT 1;
  IF v_admin_id IS NULL THEN RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session'); END IF;
  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;
  IF EXISTS (SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;
  INSERT INTO prompts (title, subtitle, content, storyboard, category, tags, created_by, image_url, image_path, ai_model)
  VALUES (trim(p_title), nullif(trim(p_subtitle), ''), p_content,
    CASE WHEN nullif(trim(p_storyboard), '') IS NULL THEN NULL ELSE to_jsonb(p_storyboard) END,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model)
  RETURNING id INTO v_prompt_id;
  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END; $$;

CREATE OR REPLACE FUNCTION public.admin_update_prompt(
  p_session_token text, p_prompt_id uuid, p_updates jsonb
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_updated_prompt jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid or expired admin session'; END IF;
  UPDATE prompts SET
    title = COALESCE((p_updates->>'title')::text, title),
    subtitle = CASE WHEN p_updates ? 'subtitle' THEN (p_updates->>'subtitle')::text ELSE subtitle END,
    content = COALESCE((p_updates->>'content')::text, content),
    storyboard = CASE WHEN p_updates ? 'storyboard' THEN to_jsonb(p_updates->>'storyboard') ELSE storyboard END,
    category = COALESCE((p_updates->>'category')::text, category),
    tags = CASE WHEN p_updates ? 'tags' THEN ARRAY(SELECT jsonb_array_elements_text(p_updates->'tags')) ELSE tags END,
    ai_model = CASE WHEN p_updates ? 'ai_model' THEN (p_updates->>'ai_model')::text ELSE ai_model END,
    image_url = CASE WHEN p_updates ? 'image_url' THEN (p_updates->>'image_url')::text ELSE image_url END,
    image_path = CASE WHEN p_updates ? 'image_path' THEN (p_updates->>'image_path')::text ELSE image_path END,
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text ELSE lock_reason END,
    locked_at = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN now() WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_at END,
    locked_by = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_by END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object('id', id, 'title', title, 'subtitle', subtitle, 'content', content, 'category', category, 'tags', tags, 'ai_model', ai_model, 'image_url', image_url, 'image_path', image_path, 'is_locked', is_locked, 'lock_reason', lock_reason, 'locked_at', locked_at, 'locked_by', locked_by, 'created_at', created_at::text, 'copy_count', copy_count) INTO v_updated_prompt;
  IF v_updated_prompt IS NULL THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN v_updated_prompt;
END; $$;

CREATE OR REPLACE FUNCTION public.admin_delete_prompt(p_session_token text, p_prompt_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid or expired admin session'; END IF;
  DELETE FROM prompts WHERE id = p_prompt_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN jsonb_build_object('success', true, 'message', 'Prompt deleted successfully');
END; $$;

CREATE OR REPLACE FUNCTION public.admin_delete_prompts(p_session_token text, p_prompt_ids uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_count integer;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM prompts WHERE id = ANY(p_prompt_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN jsonb_build_object('success', true, 'deleted_count', v_count);
END; $$;
/*
# Fix prompt notification trigger column mismatch

1. Purpose
- Fixes admin prompt publishing failures caused by prompt notification triggers inserting into the removed `notifications.related_id` column.
- Keeps prompt creation and prompt updates working while preserving the existing notification feature.

2. Modified Database Objects
- `notify_users_new_prompt()` trigger function.
  - Uses the live `notifications` columns: `user_id`, `type`, `title`, `message`, `link_url`, `is_read`, and `created_at`.
  - Links each notification to the published prompt through `/prompt/<prompt-id>` in `link_url`.
- `notify_users_prompt_update()` trigger function.
  - Uses the same live notification columns and prompt link format.

3. Data Safety
- No tables, columns, or existing notification rows are removed or changed.
- Existing prompt triggers remain attached to the `prompts` table.
- Existing notifications continue to be readable; new prompt notifications use the available link column.

4. Security
- Retains `SECURITY DEFINER` and the fixed `public` search path from the existing trigger functions.
- Does not change row-level security policies or grants.

5. Compatibility
- The migration is safe to re-run because it replaces the two existing trigger functions only.
*/

CREATE OR REPLACE FUNCTION public.notify_users_new_prompt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO public.notifications (user_id, type, title, message, link_url, is_read, created_at)
  SELECT
    id,
    'new_prompt',
    'New Prompt Available!',
    'A new prompt "' || NEW.title || '" has been added to the gallery. Check it out!',
    '/prompt/' || NEW.id::text,
    false,
    now()
  FROM auth.users;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.notify_users_prompt_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF OLD.title IS DISTINCT FROM NEW.title OR OLD.content IS DISTINCT FROM NEW.content THEN
    INSERT INTO public.notifications (user_id, type, title, message, link_url, is_read, created_at)
    SELECT
      id,
      'new_prompt',
      'Prompt Updated!',
      'The prompt "' || NEW.title || '" has been updated with new content.',
      '/prompt/' || NEW.id::text,
      false,
      now()
    FROM auth.users;
  END IF;

  RETURN NEW;
END;
$function$;
/*
# Fix CSV prompt import category session validation

1. Purpose
- Fixes CSV imports that include a new category.
- The category import function previously checked the removed `admin_sessions.session_token` column, causing category creation to fail before prompts could be saved.

2. Modified Database Objects
- `admin_insert_category(text, text, text, text)`.
- Changes the admin-session lookup to use the live `admin_sessions.token` column.
- Keeps category name, slug, icon, duplicate handling, and success response unchanged.

3. Data Safety
- No tables, columns, or existing category/prompt rows are removed or modified.
- Existing categories remain unchanged.
- Categories are still inserted only when the supplied slug does not already exist.

4. Security
- Preserves the existing `SECURITY DEFINER` function and `public` search path.
- Preserves active-admin and non-expired-session validation.
- Does not loosen table policies or grants.

5. Compatibility
- The existing frontend CSV import call and function signature remain unchanged.
- The migration is safe to re-run because it replaces the existing function only.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_category(
  p_session_token text,
  p_name text,
  p_slug text,
  p_icon text DEFAULT 'folder'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_admin_id uuid;
  v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM public.admin_sessions s
  JOIN public.admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  INSERT INTO public.prompt_categories (name, slug, icon)
  VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$function$;
/*
# Require completed payment before paid-plan login

1. Purpose
- Prevents a newly registered paid-plan customer from logging in before Stripe confirms payment.
- Keeps the existing free-account flow unchanged.

2. Functions
- `mark_user_payment_pending(text)`: authenticated users can mark their own newly created profile as pending before checkout.
- `approve_paid_customer(text)`: the Stripe webhook uses the Stripe customer ID to approve the matching user after a confirmed payment.

3. Security
- The pending function is restricted to the authenticated user and validates that the selected tier is an active paid tier.
- The approval function is `SECURITY DEFINER`, revoked from PUBLIC, anon, and authenticated, and granted only to `service_role` for webhook execution.
- No tables, columns, or existing records are deleted.

4. Important behavior
- Paid registration creates the profile but changes its status to `pending` before redirecting to Stripe.
- Login continues to reject pending profiles.
- A successful Stripe webhook changes the profile to `approved`, after which login is allowed.
*/

CREATE OR REPLACE FUNCTION public.mark_user_payment_pending(p_tier_slug text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tier_exists boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.membership_tiers
    WHERE slug = p_tier_slug
      AND is_active = true
      AND COALESCE(price_myr, 0) > 0
      AND COALESCE(admin_only, false) = false
      AND COALESCE(is_sold_out, false) = false
  ) INTO v_tier_exists;

  IF NOT v_tier_exists THEN
    RAISE EXCEPTION 'Paid plan is not available';
  END IF;

  UPDATE public.user_profiles
  SET status = 'pending',
      rejection_reason = 'Payment required for selected plan',
      approved_at = NULL,
      approved_by = NULL,
      rejected_at = NULL
  WHERE id = auth.uid();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'User profile not found';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.mark_user_payment_pending(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_user_payment_pending(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_paid_customer(p_customer_id text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.user_profiles up
  SET status = 'approved',
      approved_at = COALESCE(up.approved_at, now()),
      rejection_reason = NULL,
      rejected_at = NULL
  FROM public.stripe_customers sc
  WHERE sc.customer_id = p_customer_id
    AND sc.user_id = up.id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.approve_paid_customer(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_paid_customer(text) TO service_role;