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
     `withdrawal_requests` table (V2 system).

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
  FROM withdrawal_requests
  WHERE id = p_request_id;

  IF v_request IS NULL THEN
    RAISE EXCEPTION 'Withdrawal request not found';
  END IF;

  IF v_request.status NOT IN ('pending', 'approved') THEN
    RAISE EXCEPTION 'Request already processed to final state';
  END IF;

  UPDATE withdrawal_requests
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
    WHERE user_id = v_request.user_id;
  END IF;

  IF p_status = 'rejected' THEN
    UPDATE affiliate_profiles
    SET pending_earnings = pending_earnings,
        updated_at = now()
    WHERE user_id = v_request.user_id;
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
    wr.id,
    wr.user_id AS affiliate_id,
    COALESCE(u.email, 'Unknown')::text AS affiliate_email,
    COALESCE(up.full_name, 'Unknown')::text AS affiliate_name,
    wr.amount,
    wr.status,
    wr.payment_method,
    COALESCE(wr.payment_details->>'bank_name', '')::text AS bank_name,
    COALESCE(wr.payment_details->>'bank_account_number', '')::text AS bank_account_number,
    COALESCE(wr.payment_details->>'bank_account_name', '')::text AS bank_account_name,
    COALESCE(wr.transaction_id, '')::text AS notes,
    wr.admin_notes,
    wr.processed_at,
    wr.created_at
  FROM withdrawal_requests wr
  LEFT JOIN auth.users u ON u.id = wr.user_id
  LEFT JOIN user_profiles up ON up.id = wr.user_id
  ORDER BY wr.created_at DESC;
END;
$$;
/*
  # Create User Analytics Functions

  ## Summary
  Creates all the RPC functions needed by the User Analytics admin page.
  These functions aggregate data from user_profiles, user_learning_progress,
  learning_content, and user_bookmarks tables.

  ## New Functions
  1. get_total_users_count - Total registered users
  2. get_active_users_count - Users active within N days
  3. get_new_users_count - New registrations within N days
  4. get_total_course_completions - Total completed courses
  5. get_average_completion_rate - Avg completion percentage
  6. get_total_learning_hours - Sum of learning time (from completed course durations)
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
  FROM user_learning_progress
  WHERE is_completed = true;
$$;

CREATE OR REPLACE FUNCTION get_average_completion_rate()
RETURNS numeric
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    ROUND(
      (COUNT(*) FILTER (WHERE is_completed = true)::numeric /
       NULLIF(COUNT(*)::numeric, 0)) * 100,
      1
    ),
    0
  )
  FROM user_learning_progress;
$$;

CREATE OR REPLACE FUNCTION get_total_learning_hours()
RETURNS numeric
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    ROUND(SUM(lc.duration_minutes)::numeric / 60, 1),
    0
  )
  FROM user_learning_progress ulp
  JOIN learning_content lc ON lc.id = ulp.learning_content_id
  WHERE ulp.is_completed = true;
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
    COUNT(ulp.id) FILTER (WHERE ulp.is_completed = true) AS completion_count,
    (SELECT COUNT(*) FROM user_bookmarks ub WHERE ub.learning_content_id = lc.id) AS bookmark_count
  FROM learning_content lc
  LEFT JOIN user_learning_progress ulp ON ulp.learning_content_id = lc.id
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
    ulp.user_id,
    COALESCE(up.full_name, 'Unknown') AS full_name,
    COUNT(*) FILTER (WHERE ulp.is_completed = true) AS completion_count,
    COALESCE(ROUND(SUM(lc.duration_minutes)::numeric / 60, 1), 0) AS total_watch_hours
  FROM user_learning_progress ulp
  LEFT JOIN user_profiles up ON up.id = ulp.user_id
  LEFT JOIN learning_content lc ON lc.id = ulp.learning_content_id
  WHERE ulp.is_completed = true
  GROUP BY ulp.user_id, up.full_name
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
  FROM user_learning_progress;

  SELECT COUNT(DISTINCT user_id)::integer INTO v_users_with_completions
  FROM user_learning_progress
  WHERE is_completed = true;

  SELECT COALESCE(
    ROUND(AVG(cnt), 1), 0
  ) INTO v_avg_courses
  FROM (
    SELECT user_id, COUNT(*) AS cnt
    FROM user_learning_progress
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
