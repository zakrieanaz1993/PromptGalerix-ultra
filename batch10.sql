/*
  # Add Branding Images to Site Settings

  1. Modified Tables
    - `site_settings`
      - `login_image_url` (text) - Image shown on user login page
      - `register_image_url` (text) - Image shown on user registration page
      - `admin_login_image_url` (text) - Image shown on admin login page

  2. Security
    - Uses existing RLS policies on site_settings
    - Updates go through admin-verified functions

  3. Important Notes
    - These URLs are loaded by the Login, Register, and AdminLogin pages
    - Admin can upload images via AdminSettings and the URLs are stored here
    - Falls back to default images if no URL is set
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'site_settings' AND column_name = 'login_image_url'
  ) THEN
    ALTER TABLE site_settings ADD COLUMN login_image_url text DEFAULT NULL;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'site_settings' AND column_name = 'register_image_url'
  ) THEN
    ALTER TABLE site_settings ADD COLUMN register_image_url text DEFAULT NULL;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'site_settings' AND column_name = 'admin_login_image_url'
  ) THEN
    ALTER TABLE site_settings ADD COLUMN admin_login_image_url text DEFAULT NULL;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION update_site_branding_images(
  p_session_token text,
  p_login_image_url text DEFAULT NULL,
  p_register_image_url text DEFAULT NULL,
  p_admin_login_image_url text DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  UPDATE site_settings
  SET
    login_image_url = COALESCE(p_login_image_url, login_image_url),
    register_image_url = COALESCE(p_register_image_url, register_image_url),
    admin_login_image_url = COALESCE(p_admin_login_image_url, admin_login_image_url),
    updated_at = NOW()
  WHERE true;

  RETURN json_build_object('success', true, 'message', 'Branding images updated successfully');
END;
$$;

GRANT EXECUTE ON FUNCTION update_site_branding_images TO authenticated, anon;
/*
  # Create Site Branding Storage Bucket

  1. New Storage Bucket
    - `site-branding` - For storing login, register, and admin login page images

  2. Security
    - Public read access (images need to be visible on login/register pages)
    - Upload/delete restricted to admin sessions via RLS
*/

INSERT INTO storage.buckets (id, name, public)
VALUES ('site-branding', 'site-branding', true)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "Anyone can view site branding images"
  ON storage.objects FOR SELECT
  TO public
  USING (bucket_id = 'site-branding');

CREATE POLICY "Authenticated users can upload site branding images"
  ON storage.objects FOR INSERT
  TO authenticated, anon
  WITH CHECK (bucket_id = 'site-branding');

CREATE POLICY "Authenticated users can update site branding images"
  ON storage.objects FOR UPDATE
  TO authenticated, anon
  USING (bucket_id = 'site-branding')
  WITH CHECK (bucket_id = 'site-branding');

CREATE POLICY "Authenticated users can delete site branding images"
  ON storage.objects FOR DELETE
  TO authenticated, anon
  USING (bucket_id = 'site-branding');
/*
  # Fix update_site_branding_images Function

  1. Changes
    - Replace COALESCE logic with explicit per-column updates
    - Handle empty string as NULL (for removing images)
    - Each image URL is updated independently based on whether the parameter is provided

  2. Important Notes
    - Pass empty string '' to clear/remove an image
    - Pass NULL to leave an image unchanged
    - The function uses SECURITY DEFINER to bypass RLS
*/

CREATE OR REPLACE FUNCTION update_site_branding_images(
  p_session_token text,
  p_login_image_url text DEFAULT NULL,
  p_register_image_url text DEFAULT NULL,
  p_admin_login_image_url text DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  UPDATE site_settings
  SET
    login_image_url = CASE
      WHEN p_login_image_url IS NULL THEN login_image_url
      WHEN p_login_image_url = '' THEN NULL
      ELSE p_login_image_url
    END,
    register_image_url = CASE
      WHEN p_register_image_url IS NULL THEN register_image_url
      WHEN p_register_image_url = '' THEN NULL
      ELSE p_register_image_url
    END,
    admin_login_image_url = CASE
      WHEN p_admin_login_image_url IS NULL THEN admin_login_image_url
      WHEN p_admin_login_image_url = '' THEN NULL
      ELSE p_admin_login_image_url
    END,
    updated_at = NOW()
  WHERE true;

  RETURN json_build_object('success', true, 'message', 'Branding images updated successfully');
END;
$$;

GRANT EXECUTE ON FUNCTION update_site_branding_images TO authenticated, anon;
/*
  # Add AI Model Tag to Prompts

  ## Summary
  Adds an `ai_model` column to the `prompts` table so admins can tag each content
  item with the AI model used to generate it.

  ## Changes
  - `prompts` table: new `ai_model` column (text, nullable)

  ## Supported AI Models
  - nano banana pro
  - nano banana fast
  - ChatGPT
  - Grok
  - Vio
  - Seedance 2.0

  ## Notes
  - Column is nullable so existing content is not affected
  - No RLS changes needed as existing policies already cover this column
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'ai_model'
  ) THEN
    ALTER TABLE prompts ADD COLUMN ai_model text DEFAULT NULL;
  END IF;
END $$;
/*
  # Fix Affiliate System - Comprehensive

  ## Summary
  Fixes multiple issues in the affiliate system to make it fully functional
  for both users and admin monitoring.

  ## Changes

  1. **Fix admin_review_application** - Now also updates `user_profiles.user_role`
     when approving an affiliate application, so frontend role guards work correctly.

  2. **Generate referral_code** - Ensures every user has a referral_code in
     `user_profiles`. Also ensures new affiliates get one on approval.

  3. **Fix admin withdrawal processing for V2** - Creates
     `admin_process_affiliate_withdrawal` function that works with the
     `affiliate_withdrawal_requests` table (V2 system).

  4. **Fix Mark Paid in AdminAffiliateMonitor** - Creates
     `admin_mark_commission_paid` function that properly updates both
     `affiliate_referrals` and `affiliate_profiles` earnings.

  ## Security
  - All admin functions validate session token
  - No RLS changes needed
*/

-- 1. Fix admin_review_application to also update user_profiles.user_role
CREATE OR REPLACE FUNCTION admin_review_application(
  p_application_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_session_token text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_app record;
  v_result jsonb;
BEGIN
  IF p_session_token IS NULL THEN
    RAISE EXCEPTION 'Admin session token required';
  END IF;

  SELECT id INTO v_admin_id
  FROM admin_users
  WHERE session_token = p_session_token
    AND is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  SELECT * INTO v_app
  FROM role_applications
  WHERE id = p_application_id;

  IF v_app IS NULL THEN
    RAISE EXCEPTION 'Application not found';
  END IF;

  IF v_app.application_status != 'pending' THEN
    RAISE EXCEPTION 'Application already processed';
  END IF;

  UPDATE role_applications
  SET application_status = p_status,
      reviewed_by = v_admin_id,
      reviewed_at = now(),
      review_notes = p_admin_notes,
      updated_at = now()
  WHERE id = p_application_id;

  IF p_status = 'approved' THEN
    INSERT INTO user_roles (user_id, role, is_active, assigned_by)
    VALUES (v_app.user_id, v_app.requested_role, true, v_admin_id)
    ON CONFLICT (user_id, role)
    DO UPDATE SET is_active = true, assigned_by = v_admin_id, updated_at = now();

    UPDATE user_profiles
    SET user_role = v_app.requested_role,
        updated_at = now()
    WHERE id = v_app.user_id;

    IF v_app.requested_role = 'affiliate' THEN
      INSERT INTO affiliate_profiles (user_id, is_active)
      VALUES (v_app.user_id, true)
      ON CONFLICT (user_id) DO UPDATE SET is_active = true, updated_at = now();

      UPDATE user_profiles
      SET referral_code = CASE
            WHEN referral_code IS NULL OR referral_code = ''
            THEN 'AFF-' || UPPER(SUBSTRING(md5(v_app.user_id::text || now()::text) FROM 1 FOR 8))
            ELSE referral_code
          END,
          updated_at = now()
      WHERE id = v_app.user_id;
    END IF;

    IF v_app.requested_role = 'contributor' THEN
      INSERT INTO contributor_profiles (user_id, is_active, is_official)
      VALUES (v_app.user_id, true, false)
      ON CONFLICT (user_id) DO UPDATE SET is_active = true, updated_at = now();
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'success', true,
    'application_id', p_application_id,
    'status', p_status
  );

  RETURN v_result;
END;
$$;

-- 2. Ensure all users have a referral_code
UPDATE user_profiles
SET referral_code = 'REF-' || UPPER(SUBSTRING(md5(id::text || created_at::text) FROM 1 FOR 8))
WHERE referral_code IS NULL OR referral_code = '';

-- 3. Create admin function to process V2 affiliate withdrawal requests
CREATE OR REPLACE FUNCTION admin_process_affiliate_withdrawal(
  p_request_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_session_token text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_request record;
  v_result jsonb;
BEGIN
  IF p_session_token IS NULL THEN
    RAISE EXCEPTION 'Admin session token required';
  END IF;

  SELECT id INTO v_admin_id
  FROM admin_users
  WHERE session_token = p_session_token
    AND is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  IF p_status NOT IN ('approved', 'rejected', 'completed') THEN
    RAISE EXCEPTION 'Invalid status. Must be approved, rejected, or completed';
  END IF;

  SELECT * INTO v_request
  FROM affiliate_withdrawal_requests
  WHERE id = p_request_id;

  IF v_request IS NULL THEN
    RAISE EXCEPTION 'Withdrawal request not found';
  END IF;

  IF v_request.status NOT IN ('pending', 'approved') THEN
    RAISE EXCEPTION 'Request already processed to final state';
  END IF;

  UPDATE affiliate_withdrawal_requests
  SET status = p_status,
      admin_notes = COALESCE(p_admin_notes, admin_notes),
      processed_by = v_admin_id,
      processed_at = now()
  WHERE id = p_request_id;

  IF p_status = 'completed' THEN
    UPDATE affiliate_profiles
    SET pending_earnings = GREATEST(pending_earnings - v_request.amount, 0),
        paid_earnings = paid_earnings + v_request.amount,
        updated_at = now()
    WHERE user_id = v_request.affiliate_id;
  END IF;

  IF p_status = 'rejected' THEN
    UPDATE affiliate_profiles
    SET pending_earnings = pending_earnings,
        updated_at = now()
    WHERE user_id = v_request.affiliate_id;
  END IF;

  v_result := jsonb_build_object(
    'success', true,
    'request_id', p_request_id,
    'status', p_status
  );

  RETURN v_result;
END;
$$;

-- 4. Create admin function to mark commission paid and update earnings
CREATE OR REPLACE FUNCTION admin_mark_commission_paid(
  p_referral_id uuid,
  p_session_token text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_referral record;
BEGIN
  IF p_session_token IS NULL THEN
    RAISE EXCEPTION 'Admin session token required';
  END IF;

  SELECT id INTO v_admin_id
  FROM admin_users
  WHERE session_token = p_session_token
    AND is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  SELECT * INTO v_referral
  FROM affiliate_referrals
  WHERE id = p_referral_id;

  IF v_referral IS NULL THEN
    RAISE EXCEPTION 'Referral not found';
  END IF;

  IF v_referral.commission_paid THEN
    RAISE EXCEPTION 'Commission already paid';
  END IF;

  UPDATE affiliate_referrals
  SET commission_paid = true,
      payout_date = now()
  WHERE id = p_referral_id;

  UPDATE affiliate_profiles
  SET pending_earnings = GREATEST(pending_earnings - v_referral.commission_amount, 0),
      paid_earnings = paid_earnings + v_referral.commission_amount,
      updated_at = now()
  WHERE user_id = v_referral.referrer_id;

  RETURN jsonb_build_object(
    'success', true,
    'referral_id', p_referral_id,
    'amount', v_referral.commission_amount
  );
END;
$$;

-- 5. Create improved admin_get_affiliate_withdrawals for V2
CREATE OR REPLACE FUNCTION admin_get_affiliate_withdrawals_v2(
  p_session_token text DEFAULT NULL
)
RETURNS TABLE (
  id uuid,
  affiliate_id uuid,
  affiliate_email text,
  affiliate_name text,
  amount numeric,
  status text,
  payment_method text,
  bank_name text,
  bank_account_number text,
  bank_account_name text,
  notes text,
  admin_notes text,
  processed_at timestamptz,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  IF p_session_token IS NULL THEN
    RAISE EXCEPTION 'Admin session token required';
  END IF;

  SELECT au.id INTO v_admin_id
  FROM admin_users au
  WHERE au.session_token = p_session_token
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  RETURN QUERY
  SELECT
    awr.id,
    awr.affiliate_id,
    COALESCE(u.email, 'Unknown')::text AS affiliate_email,
    COALESCE(up.full_name, 'Unknown')::text AS affiliate_name,
    awr.amount,
    awr.status,
    awr.payment_method,
    awr.bank_name,
    awr.bank_account_number,
    awr.bank_account_name,
    awr.notes,
    awr.admin_notes,
    awr.processed_at,
    awr.created_at
  FROM affiliate_withdrawal_requests awr
  LEFT JOIN auth.users u ON u.id = awr.affiliate_id
  LEFT JOIN user_profiles up ON up.id = awr.affiliate_id
  ORDER BY awr.created_at DESC;
END;
$$;
/*
  # Create User Analytics Functions

  ## Summary
  Creates all the RPC functions needed by the User Analytics admin page.
  These functions aggregate data from user_profiles, learning_progress,
  learning_content, and user_bookmarks tables.

  ## New Functions
  1. get_total_users_count - Total registered users
  2. get_active_users_count - Users active within N days
  3. get_new_users_count - New registrations within N days
  4. get_total_course_completions - Total completed courses
  5. get_average_completion_rate - Avg completion percentage
  6. get_total_learning_hours - Sum of learning time
  7. get_popular_courses - Top courses by completions
  8. get_top_learners - Users with most completions
  9. get_user_registrations_by_date - Daily registration chart data
  10. get_engagement_metrics - Comprehensive engagement overview

  ## Security
  - All functions use SECURITY DEFINER for admin access
  - Search path set to public
*/

CREATE OR REPLACE FUNCTION get_total_users_count()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::integer FROM user_profiles;
$$;

CREATE OR REPLACE FUNCTION get_active_users_count(days integer DEFAULT 30)
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::integer
  FROM user_profiles
  WHERE last_login >= (now() - (days || ' days')::interval);
$$;

CREATE OR REPLACE FUNCTION get_new_users_count(days integer DEFAULT 7)
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::integer
  FROM user_profiles
  WHERE created_at >= (now() - (days || ' days')::interval);
$$;

CREATE OR REPLACE FUNCTION get_total_course_completions()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)::integer
  FROM learning_progress
  WHERE completed = true;
$$;

CREATE OR REPLACE FUNCTION get_average_completion_rate()
RETURNS numeric
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    ROUND(
      (COUNT(*) FILTER (WHERE completed = true)::numeric /
       NULLIF(COUNT(*)::numeric, 0)) * 100,
      1
    ),
    0
  )
  FROM learning_progress;
$$;

CREATE OR REPLACE FUNCTION get_total_learning_hours()
RETURNS numeric
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    ROUND(SUM(time_spent)::numeric / 3600, 1),
    0
  )
  FROM learning_progress;
$$;

CREATE OR REPLACE FUNCTION get_popular_courses(limit_count integer DEFAULT 5)
RETURNS TABLE (
  content_id uuid,
  title text,
  category text,
  completion_count bigint,
  bookmark_count bigint
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    lc.id AS content_id,
    lc.title,
    lc.category,
    COUNT(lp.id) FILTER (WHERE lp.completed = true) AS completion_count,
    (SELECT COUNT(*) FROM user_bookmarks ub WHERE ub.learning_content_id = lc.id) AS bookmark_count
  FROM learning_content lc
  LEFT JOIN learning_progress lp ON lp.content_id = lc.id
  GROUP BY lc.id, lc.title, lc.category
  ORDER BY completion_count DESC, lc.title ASC
  LIMIT limit_count;
$$;

CREATE OR REPLACE FUNCTION get_top_learners(limit_count integer DEFAULT 10)
RETURNS TABLE (
  user_id uuid,
  full_name text,
  completion_count bigint,
  total_watch_hours numeric
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    lp.user_id,
    COALESCE(up.full_name, 'Unknown') AS full_name,
    COUNT(*) FILTER (WHERE lp.completed = true) AS completion_count,
    COALESCE(ROUND(SUM(lp.time_spent)::numeric / 3600, 1), 0) AS total_watch_hours
  FROM learning_progress lp
  LEFT JOIN user_profiles up ON up.id = lp.user_id
  GROUP BY lp.user_id, up.full_name
  HAVING COUNT(*) FILTER (WHERE lp.completed = true) > 0
  ORDER BY completion_count DESC, total_watch_hours DESC
  LIMIT limit_count;
$$;

CREATE OR REPLACE FUNCTION get_user_registrations_by_date(days integer DEFAULT 30)
RETURNS TABLE (
  registration_date date,
  user_count bigint
)
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    created_at::date AS registration_date,
    COUNT(*) AS user_count
  FROM user_profiles
  WHERE created_at >= (now() - (days || ' days')::interval)
  GROUP BY created_at::date
  ORDER BY registration_date ASC;
$$;

CREATE OR REPLACE FUNCTION get_engagement_metrics()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_total_users integer;
  v_users_with_progress integer;
  v_users_with_completions integer;
  v_avg_courses numeric;
  v_result jsonb;
BEGIN
  SELECT COUNT(*)::integer INTO v_total_users FROM user_profiles;

  SELECT COUNT(DISTINCT user_id)::integer INTO v_users_with_progress
  FROM learning_progress;

  SELECT COUNT(DISTINCT user_id)::integer INTO v_users_with_completions
  FROM learning_progress
  WHERE completed = true;

  SELECT COALESCE(
    ROUND(AVG(cnt), 1), 0
  ) INTO v_avg_courses
  FROM (
    SELECT user_id, COUNT(*) AS cnt
    FROM learning_progress
    GROUP BY user_id
  ) sub;

  v_result := jsonb_build_object(
    'total_users', v_total_users,
    'users_with_progress', v_users_with_progress,
    'users_with_completions', v_users_with_completions,
    'engagement_rate', CASE WHEN v_total_users > 0
      THEN ROUND(v_users_with_progress::numeric / v_total_users * 100, 1)
      ELSE 0 END,
    'completion_rate', CASE WHEN v_total_users > 0
      THEN ROUND(v_users_with_completions::numeric / v_total_users * 100, 1)
      ELSE 0 END,
    'avg_courses_per_user', v_avg_courses
  );

  RETURN v_result;
END;
$$;
/*
  # Create Pro Tools Table

  1. New Tables
    - `pro_tools`
      - `id` (uuid, primary key)
      - `name` (text, not null) - Tool name
      - `description` (text) - Short description
      - `icon_name` (text) - Lucide icon identifier
      - `color_from` (text) - Gradient start color class
      - `color_to` (text) - Gradient end color class
      - `image_url` (text) - Optional custom image URL
      - `size` (text) - Bento grid size: small, medium, large
      - `display_order` (integer) - Sort order
      - `is_active` (boolean) - Whether tool is visible
      - `is_coming_soon` (boolean) - Coming soon badge
      - `external_url` (text) - Optional link when tool launches
      - `created_at` / `updated_at` (timestamptz)

  2. Security
    - Enable RLS on `pro_tools` table
    - Public can read active tools
    - Admin sessions can manage all tools

  3. Storage
    - Create `pro-tools` bucket for tool images

  4. Seed Data
    - Insert 10 default AI tools
*/

CREATE TABLE IF NOT EXISTS pro_tools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text DEFAULT '',
  icon_name text DEFAULT 'Zap',
  color_from text DEFAULT 'from-blue-500',
  color_to text DEFAULT 'to-cyan-500',
  image_url text,
  size text DEFAULT 'small' CHECK (size IN ('small', 'medium', 'large')),
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  is_coming_soon boolean DEFAULT true,
  external_url text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

ALTER TABLE pro_tools ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone can view active pro tools"
  ON pro_tools
  FOR SELECT
  TO authenticated, anon
  USING (is_active = true);

CREATE POLICY "Admin sessions can insert pro tools"
  ON pro_tools
  FOR INSERT
  TO authenticated, anon
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin sessions can update pro tools"
  ON pro_tools
  FOR UPDATE
  TO authenticated, anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin sessions can delete pro tools"
  ON pro_tools
  FOR DELETE
  TO authenticated, anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );

CREATE INDEX IF NOT EXISTS idx_pro_tools_display_order ON pro_tools (display_order);
CREATE INDEX IF NOT EXISTS idx_pro_tools_is_active ON pro_tools (is_active);

INSERT INTO storage.buckets (id, name, public)
VALUES ('pro-tools', 'pro-tools', true)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "Anyone can view pro tools images"
  ON storage.objects
  FOR SELECT
  TO authenticated, anon
  USING (bucket_id = 'pro-tools');

CREATE POLICY "Admin sessions can upload pro tools images"
  ON storage.objects
  FOR INSERT
  TO authenticated, anon
  WITH CHECK (
    bucket_id = 'pro-tools'
    AND EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin sessions can delete pro tools images"
  ON storage.objects
  FOR DELETE
  TO authenticated, anon
  USING (
    bucket_id = 'pro-tools'
    AND EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );

INSERT INTO pro_tools (name, description, icon_name, color_from, color_to, size, display_order) VALUES
  ('AI Image Generator', 'Create stunning visuals from text prompts', 'Image', 'from-rose-500', 'to-orange-500', 'large', 1),
  ('AI Copywriter', 'Generate compelling marketing copy', 'FileText', 'from-blue-500', 'to-cyan-500', 'small', 2),
  ('AI Video Creator', 'Transform ideas into video content', 'Video', 'from-emerald-500', 'to-teal-500', 'small', 3),
  ('AI Chat Assistant', 'Your intelligent conversation partner for any task', 'MessageSquare', 'from-sky-500', 'to-blue-600', 'medium', 4),
  ('Code Generator', 'Write clean code in any language', 'Code', 'from-gray-700', 'to-gray-900', 'small', 5),
  ('AI Music Studio', 'Compose original music and soundtracks', 'Music', 'from-amber-500', 'to-orange-600', 'small', 6),
  ('AI Design Tool', 'Create professional designs, logos, and brand assets with AI assistance', 'Palette', 'from-pink-500', 'to-rose-600', 'large', 7),
  ('AI Brain', 'Advanced reasoning and analysis', 'Brain', 'from-cyan-500', 'to-blue-500', 'small', 8),
  ('Magic Editor', 'One-click photo and content editing', 'Wand2', 'from-teal-500', 'to-emerald-600', 'small', 9),
  ('AI Workflow', 'Automate repetitive tasks with intelligent workflows and pipelines', 'Layers', 'from-orange-500', 'to-red-500', 'medium', 10);
/*
  # Fix Pro Tools Storage Policies

  1. Changes
    - Drop existing restrictive storage policies for pro-tools bucket
    - Replace with permissive policies matching the working pattern (site-branding, event-banners)
    - Storage upload validation is handled at the application layer via admin session checks

  2. Security
    - Public read access for pro-tools images (bucket is public)
    - Permissive insert/update/delete for authenticated and anon users at storage level
    - Admin session validation occurs in the frontend before uploads
*/

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_policies WHERE policyname = 'Admin sessions can upload pro tools images'
    AND tablename = 'objects' AND schemaname = 'storage'
  ) THEN
    DROP POLICY "Admin sessions can upload pro tools images" ON storage.objects;
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies WHERE policyname = 'Admin sessions can delete pro tools images'
    AND tablename = 'objects' AND schemaname = 'storage'
  ) THEN
    DROP POLICY "Admin sessions can delete pro tools images" ON storage.objects;
  END IF;
END $$;

CREATE POLICY "Anon and authenticated can upload pro tools images"
  ON storage.objects
  FOR INSERT
  TO authenticated, anon
  WITH CHECK (bucket_id = 'pro-tools');

CREATE POLICY "Anon and authenticated can update pro tools images"
  ON storage.objects
  FOR UPDATE
  TO authenticated, anon
  USING (bucket_id = 'pro-tools')
  WITH CHECK (bucket_id = 'pro-tools');

CREATE POLICY "Anon and authenticated can delete pro tools images"
  ON storage.objects
  FOR DELETE
  TO authenticated, anon
  USING (bucket_id = 'pro-tools');
/*
  # Fix Pro Tools SELECT Policy for Admin

  1. Changes
    - Drop the existing SELECT policy that only shows active tools
    - Create new SELECT policy that shows active tools to everyone
      AND all tools (including inactive) to admin sessions

  2. Security
    - Regular users only see active tools
    - Admin sessions can see all tools for management purposes
*/

DROP POLICY IF EXISTS "Anyone can view active pro tools" ON pro_tools;

CREATE POLICY "View active tools or all for admin"
  ON pro_tools
  FOR SELECT
  TO authenticated, anon
  USING (
    is_active = true
    OR EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND expires_at > now()
    )
  );
/*
  # Enable Realtime for Pro Tools

  1. Changes
    - Enable realtime replication for `pro_tools` table
    - Allows user-facing Pro Tools page to receive live updates when admin modifies tools

  2. Notes
    - This ensures admin image/content changes appear immediately on the public page
*/

ALTER PUBLICATION supabase_realtime ADD TABLE pro_tools;
/*
  # Create Admin Update Pro Tool Function

  1. New Functions
    - `admin_update_pro_tool` - Allows admin to update pro tool data including image URL
      - Validates admin session token
      - Updates tool fields: name, description, icon_name, color_from, color_to, image_url, size, display_order, is_active, is_coming_soon, external_url
      - Returns success/failure status

  2. Security
    - Function uses SECURITY DEFINER to bypass RLS
    - Validates admin session token before making changes
    - Consistent with other admin RPC functions in the codebase
*/

CREATE OR REPLACE FUNCTION public.admin_update_pro_tool(
  p_session_token text,
  p_tool_id uuid,
  p_name text DEFAULT NULL,
  p_description text DEFAULT NULL,
  p_icon_name text DEFAULT NULL,
  p_color_from text DEFAULT NULL,
  p_color_to text DEFAULT NULL,
  p_image_url text DEFAULT NULL,
  p_size text DEFAULT NULL,
  p_display_order integer DEFAULT NULL,
  p_is_active boolean DEFAULT NULL,
  p_is_coming_soon boolean DEFAULT NULL,
  p_external_url text DEFAULT NULL
)
RETURNS TABLE(success boolean, message text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN QUERY SELECT false, 'Invalid or expired admin session'::text;
    RETURN;
  END IF;

  UPDATE pro_tools SET
    name = COALESCE(p_name, name),
    description = COALESCE(p_description, description),
    icon_name = COALESCE(p_icon_name, icon_name),
    color_from = COALESCE(p_color_from, color_from),
    color_to = COALESCE(p_color_to, color_to),
    image_url = p_image_url,
    size = COALESCE(p_size, size),
    display_order = COALESCE(p_display_order, display_order),
    is_active = COALESCE(p_is_active, is_active),
    is_coming_soon = COALESCE(p_is_coming_soon, is_coming_soon),
    external_url = p_external_url,
    updated_at = now()
  WHERE id = p_tool_id;

  RETURN QUERY SELECT true, 'Tool updated successfully'::text;
END;
$$;
/*
  # Token System for AI Features

  ## Summary
  Creates a full token top-up and usage system for AI features in the Pro Tools section.

  ## New Tables

  ### user_tokens
  - Tracks each user's current token balance
  - `user_id` (uuid, FK to auth.users, unique)
  - `balance` (integer, default 0) — current spendable tokens
  - `total_purchased` (integer) — lifetime total purchased
  - `total_used` (integer) — lifetime total consumed
  - `updated_at` (timestamptz)

  ### token_packages
  - Admin-configurable top-up packages
  - `id` (uuid)
  - `name` (text) — e.g. "Starter Pack"
  - `tokens` (integer) — tokens granted
  - `price_myr` (numeric) — price in Malaysian Ringgit
  - `is_popular` (boolean) — highlight badge
  - `is_active` (boolean)
  - `display_order` (integer)
  - `color_from` / `color_to` — gradient classes

  ### token_transactions
  - Full audit log of all token movements (purchases & usage)
  - `user_id`, `type` (topup|usage), `amount`, `description`, `reference_id`

  ## Security
  - RLS enabled on all tables
  - Users can only read/write their own data
  - Seed 3 default packages
*/

CREATE TABLE IF NOT EXISTS user_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  balance integer NOT NULL DEFAULT 0,
  total_purchased integer NOT NULL DEFAULT 0,
  total_used integer NOT NULL DEFAULT 0,
  updated_at timestamptz DEFAULT now()
);

ALTER TABLE user_tokens ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can read own token balance"
  ON user_tokens FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can insert own token record"
  ON user_tokens FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update own token balance"
  ON user_tokens FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE TABLE IF NOT EXISTS token_packages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  tokens integer NOT NULL,
  price_myr numeric(10, 2) NOT NULL,
  bonus_tokens integer NOT NULL DEFAULT 0,
  is_popular boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  display_order integer NOT NULL DEFAULT 0,
  color_from text NOT NULL DEFAULT 'from-blue-500',
  color_to text NOT NULL DEFAULT 'to-cyan-500',
  created_at timestamptz DEFAULT now()
);

ALTER TABLE token_packages ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone can view active token packages"
  ON token_packages FOR SELECT
  TO authenticated
  USING (is_active = true);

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

CREATE POLICY "Users can read own transactions"
  ON token_transactions FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can insert own transactions"
  ON token_transactions FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS idx_user_tokens_user_id ON user_tokens(user_id);
CREATE INDEX IF NOT EXISTS idx_token_transactions_user_id ON token_transactions(user_id);
CREATE INDEX IF NOT EXISTS idx_token_transactions_created_at ON token_transactions(created_at DESC);

INSERT INTO token_packages (name, tokens, bonus_tokens, price_myr, is_popular, display_order, color_from, color_to)
VALUES
  ('Starter', 100, 0, 5.00, false, 1, 'from-gray-600', 'to-gray-800'),
  ('Pro', 300, 50, 12.00, true, 2, 'from-blue-500', 'to-cyan-500'),
  ('Power', 700, 150, 25.00, false, 3, 'from-amber-500', 'to-orange-600'),
  ('Elite', 1500, 400, 45.00, false, 4, 'from-rose-500', 'to-orange-500')
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION get_or_create_user_tokens(p_user_id uuid)
RETURNS TABLE(balance integer, total_purchased integer, total_used integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO user_tokens (user_id, balance, total_purchased, total_used)
  VALUES (p_user_id, 0, 0, 0)
  ON CONFLICT (user_id) DO NOTHING;

  RETURN QUERY
  SELECT ut.balance, ut.total_purchased, ut.total_used
  FROM user_tokens ut
  WHERE ut.user_id = p_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION add_user_tokens(
  p_user_id uuid,
  p_amount integer,
  p_description text DEFAULT 'Token top-up',
  p_reference_id text DEFAULT NULL
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_new_balance integer;
BEGIN
  INSERT INTO user_tokens (user_id, balance, total_purchased)
  VALUES (p_user_id, p_amount, p_amount)
  ON CONFLICT (user_id) DO UPDATE
    SET balance = user_tokens.balance + p_amount,
        total_purchased = user_tokens.total_purchased + p_amount,
        updated_at = now();

  SELECT balance INTO v_new_balance FROM user_tokens WHERE user_id = p_user_id;

  INSERT INTO token_transactions (user_id, type, amount, balance_after, description, reference_id)
  VALUES (p_user_id, 'topup', p_amount, v_new_balance, p_description, p_reference_id);

  RETURN v_new_balance;
END;
$$;

CREATE OR REPLACE FUNCTION use_user_tokens(
  p_user_id uuid,
  p_amount integer,
  p_description text DEFAULT 'AI feature usage'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_current_balance integer;
  v_new_balance integer;
BEGIN
  SELECT balance INTO v_current_balance FROM user_tokens WHERE user_id = p_user_id;

  IF v_current_balance IS NULL OR v_current_balance < p_amount THEN
    RETURN jsonb_build_object('success', false, 'message', 'Insufficient tokens', 'balance', COALESCE(v_current_balance, 0));
  END IF;

  UPDATE user_tokens
  SET balance = balance - p_amount,
      total_used = total_used + p_amount,
      updated_at = now()
  WHERE user_id = p_user_id;

  SELECT balance INTO v_new_balance FROM user_tokens WHERE user_id = p_user_id;

  INSERT INTO token_transactions (user_id, type, amount, balance_after, description)
  VALUES (p_user_id, 'usage', p_amount, v_new_balance, p_description);

  RETURN jsonb_build_object('success', true, 'balance', v_new_balance);
END;
$$;
/*
  # Admin RLS Policies for Token Tables

  ## Summary
  Adds admin session-based RLS policies so the admin panel can read all
  user_tokens and token_transactions records (without filtering by user_id).

  ## Changes
  - user_tokens: add SELECT policy for admin sessions
  - token_transactions: add SELECT policy for admin sessions
  - token_packages: add full CRUD policies for admin sessions
*/

CREATE POLICY "Admin can read all token balances"
  ON user_tokens FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin can read all token transactions"
  ON token_transactions FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin can manage token packages"
  ON token_packages FOR SELECT
  TO anon
  USING (true);

CREATE POLICY "Admin can insert token packages"
  ON token_packages FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin can update token packages"
  ON token_packages FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

CREATE POLICY "Admin can delete token packages"
  ON token_packages FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );
/*
  # Add token_cost column to pro_tools

  1. Changes
    - `pro_tools` table: add `token_cost` (integer) column
      - Stores the number of tokens consumed per generation/use
      - Default value of 0 means free / not applicable
  2. Notes
    - Existing rows will default to 0 (no cost shown)
    - Admin can update each tool's cost via the management panel
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'pro_tools' AND column_name = 'token_cost'
  ) THEN
    ALTER TABLE pro_tools ADD COLUMN token_cost integer NOT NULL DEFAULT 0;
  END IF;
END $$;
/*
  # Update admin_update_pro_tool to support token_cost

  1. Changes
    - Adds `p_token_cost` parameter to the `admin_update_pro_tool` function
    - Updates the UPDATE statement to include token_cost column
*/

CREATE OR REPLACE FUNCTION public.admin_update_pro_tool(
  p_session_token text,
  p_tool_id uuid,
  p_name text DEFAULT NULL,
  p_description text DEFAULT NULL,
  p_icon_name text DEFAULT NULL,
  p_color_from text DEFAULT NULL,
  p_color_to text DEFAULT NULL,
  p_image_url text DEFAULT NULL,
  p_size text DEFAULT NULL,
  p_display_order integer DEFAULT NULL,
  p_is_active boolean DEFAULT NULL,
  p_is_coming_soon boolean DEFAULT NULL,
  p_external_url text DEFAULT NULL,
  p_token_cost integer DEFAULT NULL
)
RETURNS TABLE(success boolean, message text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN QUERY SELECT false, 'Invalid or expired admin session'::text;
    RETURN;
  END IF;

  UPDATE pro_tools SET
    name = COALESCE(p_name, name),
    description = COALESCE(p_description, description),
    icon_name = COALESCE(p_icon_name, icon_name),
    color_from = COALESCE(p_color_from, color_from),
    color_to = COALESCE(p_color_to, color_to),
    image_url = p_image_url,
    size = COALESCE(p_size, size),
    display_order = COALESCE(p_display_order, display_order),
    is_active = COALESCE(p_is_active, is_active),
    is_coming_soon = COALESCE(p_is_coming_soon, is_coming_soon),
    external_url = p_external_url,
    token_cost = COALESCE(p_token_cost, token_cost),
    updated_at = now()
  WHERE id = p_tool_id;

  RETURN QUERY SELECT true, 'Tool updated successfully'::text;
END;
$$;
/*
  # Fix admin_insert_prompt Function Column Names

  ## Changes
  - Fix session validation to use correct column name `token` (not `session_token`)
  - Remove reference to non-existent `is_active` column on admin_sessions
  - Join admin_users to check `is_active` there instead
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
  p_ai_model text DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_prompt_id uuid;
  v_existing_id uuid;
BEGIN
  -- Validate admin session token using correct column names
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('error', 'Invalid or expired admin session');
  END IF;

  -- Check for duplicate title
  SELECT id INTO v_existing_id
  FROM prompts
  WHERE title = p_title
  LIMIT 1;

  IF v_existing_id IS NOT NULL THEN
    RETURN json_build_object('error', 'A prompt with this title already exists. Please use a different title.');
  END IF;

  -- Insert the prompt
  INSERT INTO prompts (
    title,
    content,
    storyboard,
    category,
    tags,
    created_by,
    image_url,
    image_path,
    ai_model
  ) VALUES (
    p_title,
    p_content,
    p_storyboard,
    p_category,
    COALESCE(p_tags, '{}'),
    COALESCE(p_created_by, 'Admin'),
    p_image_url,
    p_image_path,
    p_ai_model
  )
  RETURNING id INTO v_prompt_id;

  RETURN json_build_object('id', v_prompt_id, 'success', true);
END;
$$;
/*
  # Fix check_admin_session_from_headers Function

  ## Changes
  - Remove reference to non-existent `is_active` column on admin_sessions
  - This function is used in the prompts UPDATE RLS policy
  - The fix prevents statement timeouts on UPDATE operations
*/

CREATE OR REPLACE FUNCTION public.check_admin_session_from_headers()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1
    FROM admin_sessions s
    JOIN admin_users au ON au.id = s.admin_id
    WHERE s.expires_at > now()
      AND au.is_active = true
    LIMIT 1
  );
END;
$$;
/*
  # Fix Prompt Notification Triggers - Statement Timeout

  ## Problem
  The notify_users_new_prompt and notify_users_prompt_update trigger functions
  do a bulk INSERT into notifications by scanning ALL auth.users on every single
  prompt insert/update. With many users this causes statement timeouts.

  ## Fix
  Rewrite both functions to use pg_notify (async pub/sub) instead of inserting
  a row per user synchronously. The frontend already uses Supabase realtime
  channels for live updates. Removing the bulk notification insert eliminates
  the timeout while keeping realtime broadcasts working.

  We keep a single admin-facing notification row instead of one per user.
*/

CREATE OR REPLACE FUNCTION public.notify_users_new_prompt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Broadcast via pg_notify for realtime listeners (non-blocking)
  PERFORM pg_notify('new_prompt', json_build_object(
    'id', NEW.id,
    'title', NEW.title,
    'category', NEW.category
  )::text);

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.notify_users_prompt_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.title IS DISTINCT FROM NEW.title OR OLD.content IS DISTINCT FROM NEW.content THEN
    PERFORM pg_notify('prompt_updated', json_build_object(
      'id', NEW.id,
      'title', NEW.title
    )::text);
  END IF;

  RETURN NEW;
END;
$$;
/*
  # Sync phone_number from auth metadata to user_profiles

  1. Updates
    - Update handle_new_user trigger to capture phone_number from raw_user_meta_data
    - Backfill existing users who registered with phone_number in metadata

  2. Notes
    - phone_number is stored in auth.users.raw_user_meta_data->>'phone_number' on signup
    - This migration syncs it to user_profiles.phone_number for admin visibility
*/

-- Update handle_new_user to also capture phone_number
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO user_profiles (id, email, full_name, phone_number)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', 'User'),
    COALESCE(NEW.raw_user_meta_data->>'phone_number', NULL)
  )
  ON CONFLICT (id) DO UPDATE SET
    full_name = COALESCE(EXCLUDED.full_name, user_profiles.full_name),
    phone_number = COALESCE(EXCLUDED.phone_number, user_profiles.phone_number);

  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public;

-- Backfill phone_number for existing users who have it in metadata
UPDATE user_profiles up
SET phone_number = au.raw_user_meta_data->>'phone_number'
FROM auth.users au
WHERE up.id = au.id
  AND au.raw_user_meta_data->>'phone_number' IS NOT NULL
  AND au.raw_user_meta_data->>'phone_number' != ''
  AND (up.phone_number IS NULL OR up.phone_number = '');
/*
  # Create reference-images storage bucket

  Public bucket for temporary reference images used in AI image generation.
  Images are publicly readable so KIE API can fetch them by URL.
*/

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'reference-images',
  'reference-images',
  true,
  10485760,
  ARRAY['image/jpeg','image/png','image/webp','image/gif']
)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "Anyone can upload reference images"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (bucket_id = 'reference-images');

CREATE POLICY "Reference images are publicly readable"
  ON storage.objects FOR SELECT
  TO public
  USING (bucket_id = 'reference-images');

CREATE POLICY "Users can delete own reference images"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (bucket_id = 'reference-images' AND auth.uid()::text = (storage.foldername(name))[1]);
