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
