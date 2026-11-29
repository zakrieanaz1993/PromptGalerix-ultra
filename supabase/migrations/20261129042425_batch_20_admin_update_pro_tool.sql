/*
  # Fix Stripe Price to Tier Mapping

  1. Data Changes
    - Insert mappings for active Stripe price IDs to their corresponding membership tiers
    - Maps `price_1SXPl3FAVpvw1YXSNRHfjBry` to Basic tier (RM69)
    - Maps `price_1SWoZhFAVpvw1YXSUCoTHTsF` to Yearly Premium tier (RM229)

  2. Important Notes
    - These mappings enable the webhook to correctly upgrade users after payment
    - Without these mappings, payments succeed but memberships don't activate
*/

-- Insert Basic tier mapping
INSERT INTO stripe_price_to_tier (stripe_price_id, tier_id)
SELECT 'price_1SXPl3FAVpvw1YXSNRHfjBry', id
FROM membership_tiers
WHERE slug = 'basic'
ON CONFLICT (stripe_price_id) DO NOTHING;

-- Insert Yearly Premium tier mapping
INSERT INTO stripe_price_to_tier (stripe_price_id, tier_id)
SELECT 'price_1SWoZhFAVpvw1YXSUCoTHTsF', id
FROM membership_tiers
WHERE slug = 'yearly'
ON CONFLICT (stripe_price_id) DO NOTHING;
/*
  # Create Function for One-Time Payment Membership Sync

  1. New Functions
    - `sync_one_time_payment_to_membership` - Upgrades user membership after successful one-time payment
    - Used for lifetime packages where mode is 'payment' (not subscription)

  2. How it Works
    - Receives customer_id and the checkout session's line item price_id
    - Looks up the user and the corresponding membership tier
    - Activates the membership with no expiry (lifetime)

  3. Security
    - SECURITY DEFINER function, only callable by service_role
*/

CREATE OR REPLACE FUNCTION sync_one_time_payment_to_membership(
  p_customer_id text,
  p_price_id text
)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_user_id uuid;
  v_tier_id uuid;
BEGIN
  -- Get user_id from stripe_customers
  SELECT user_id INTO v_user_id
  FROM stripe_customers
  WHERE customer_id = p_customer_id
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RAISE NOTICE 'No user found for customer_id: %', p_customer_id;
    RETURN;
  END IF;

  -- Get tier_id from price mapping
  SELECT tier_id INTO v_tier_id
  FROM stripe_price_to_tier
  WHERE stripe_price_id = p_price_id
  LIMIT 1;

  -- If no mapping, try from membership_tiers directly
  IF v_tier_id IS NULL THEN
    SELECT id INTO v_tier_id
    FROM membership_tiers
    WHERE stripe_price_id = p_price_id
    LIMIT 1;
  END IF;

  IF v_tier_id IS NULL THEN
    RAISE NOTICE 'No tier mapping found for price_id: %', p_price_id;
    RETURN;
  END IF;

  -- Update or insert user subscription (lifetime = no expiry)
  INSERT INTO user_subscriptions (
    user_id,
    tier_id,
    status,
    subscription_starts_at,
    subscription_ends_at,
    auto_renew,
    payment_method,
    updated_at
  ) VALUES (
    v_user_id,
    v_tier_id,
    'active',
    now(),
    '2099-12-31T23:59:59Z'::timestamptz,
    false,
    'stripe',
    now()
  )
  ON CONFLICT (user_id) 
  DO UPDATE SET
    tier_id = EXCLUDED.tier_id,
    status = 'active',
    subscription_starts_at = now(),
    subscription_ends_at = '2099-12-31T23:59:59Z'::timestamptz,
    auto_renew = false,
    payment_method = 'stripe',
    updated_at = now();

  RAISE NOTICE 'Successfully synced one-time payment membership for user: %', v_user_id;
END;
$$;

GRANT EXECUTE ON FUNCTION sync_one_time_payment_to_membership(text, text) TO service_role;
/*
  # Add Subtitle Field to Prompts

  1. Changes
    - Add `subtitle` column to `prompts` table
    - Optional text field for admin to explain what the prompt is used for
    - Displayed below the title on prompt cards

  2. Notes
    - Column is nullable, no default needed
    - Existing prompts will show no subtitle until updated
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'subtitle'
  ) THEN
    ALTER TABLE prompts ADD COLUMN subtitle text;
  END IF;
END $$;
/*
  # Add subtitle support to admin_update_prompt function

  1. Changes
    - Add `subtitle` field to the UPDATE SET clause
    - Add `subtitle` to the RETURNING jsonb object
    - Allows admin to update the subtitle/description below prompt titles

  2. Notes
    - subtitle is nullable, so uses CASE to allow clearing it
*/

CREATE OR REPLACE FUNCTION admin_update_prompt(
  p_session_token text,
  p_prompt_id uuid,
  p_updates jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_admin_id uuid;
  v_admin_username text;
  v_updated_prompt jsonb;
BEGIN
  -- Verify admin session
  SELECT au.id, au.username
  INTO v_admin_id, v_admin_username
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  -- Perform the update with all provided fields
  UPDATE prompts
  SET
    title = COALESCE((p_updates->>'title')::text, title),
    subtitle = CASE
      WHEN p_updates ? 'subtitle' THEN (p_updates->>'subtitle')::text
      ELSE subtitle
    END,
    content = COALESCE((p_updates->>'content')::text, content),
    category = COALESCE((p_updates->>'category')::text, category),
    image_url = COALESCE((p_updates->>'image_url')::text, image_url),
    ai_model = CASE
      WHEN p_updates ? 'ai_model' THEN (p_updates->>'ai_model')::text
      ELSE ai_model
    END,
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE
      WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text
      ELSE lock_reason
    END,
    locked_at = CASE
      WHEN (p_updates->>'is_locked')::boolean = true THEN now()
      WHEN (p_updates->>'is_locked')::boolean = false THEN NULL
      ELSE locked_at
    END,
    locked_by = CASE
      WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id
      WHEN (p_updates->>'is_locked')::boolean = false THEN NULL
      ELSE locked_by
    END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object(
    'id', id,
    'title', title,
    'subtitle', subtitle,
    'content', content,
    'category', category,
    'image_url', image_url,
    'ai_model', ai_model,
    'is_locked', is_locked,
    'lock_reason', lock_reason,
    'locked_at', locked_at,
    'locked_by', locked_by,
    'created_at', created_at,
    'copy_count', copy_count
  ) INTO v_updated_prompt;

  IF v_updated_prompt IS NULL THEN
    RAISE EXCEPTION 'Prompt not found';
  END IF;

  -- Log the activity
  PERFORM log_admin_activity(
    v_admin_id,
    'content_update',
    'Updated prompt: ' || (v_updated_prompt->>'title'),
    'prompts',
    p_prompt_id,
    NULL,
    NULL
  );

  RETURN v_updated_prompt;
END;
$$;
/*
  # Create prompt categories table

  1. New Tables
    - `prompt_categories`
      - `id` (uuid, primary key)
      - `name` (text, unique, not null) - category display name
      - `slug` (text, unique, not null) - URL-friendly identifier
      - `display_order` (integer, default 0) - ordering position
      - `is_active` (boolean, default true) - whether category is visible
      - `created_at` (timestamptz)
      - `updated_at` (timestamptz)

  2. Security
    - Enable RLS on `prompt_categories` table
    - Public read access for active categories (needed for frontend display)
    - Admin-only write access via admin session token

  3. Seed Data
    - Insert all existing categories from the static config to preserve continuity
*/

-- Create the categories table
CREATE TABLE IF NOT EXISTS prompt_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text UNIQUE NOT NULL,
  slug text UNIQUE NOT NULL,
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Enable RLS
ALTER TABLE prompt_categories ENABLE ROW LEVEL SECURITY;

-- Anyone can read active categories
CREATE POLICY "Anyone can read active categories"
  ON prompt_categories
  FOR SELECT
  TO authenticated, anon
  USING (is_active = true);

-- Admin can read all categories (including inactive)
CREATE POLICY "Admin can read all categories"
  ON prompt_categories
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Admin can insert categories
CREATE POLICY "Admin can insert categories"
  ON prompt_categories
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Admin can update categories
CREATE POLICY "Admin can update categories"
  ON prompt_categories
  FOR UPDATE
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

-- Admin can delete categories
CREATE POLICY "Admin can delete categories"
  ON prompt_categories
  FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Seed existing categories
INSERT INTO prompt_categories (name, slug, display_order, is_active) VALUES
  ('General', 'general', 1, true),
  ('Fashion', 'fashion', 2, true),
  ('Food', 'food', 3, true),
  ('Product', 'product', 4, true),
  ('Personal', 'personal', 5, true),
  ('Video', 'video', 6, true),
  ('Marketing', 'marketing', 7, true),
  ('Agent', 'agent', 8, true),
  ('Free', 'free', 9, true),
  ('Model', 'model', 10, true),
  ('Hand', 'hand', 11, true),
  ('Studio', 'studio', 12, true),
  ('Photography', 'photography', 13, true),
  ('Cinematic', 'cinematic', 14, true),
  ('Advertising', 'advertising', 15, true),
  ('Affiliate', 'affiliate', 16, true),
  ('Storyboard', 'storyboard', 17, true),
  ('Pose', 'pose', 18, true),
  ('Outfits', 'outfits', 19, true),
  ('Effect', 'effect', 20, true),
  ('Filter', 'filter', 21, true)
ON CONFLICT (name) DO NOTHING;

-- Create index for ordering
CREATE INDEX IF NOT EXISTS idx_prompt_categories_order ON prompt_categories(display_order);
CREATE INDEX IF NOT EXISTS idx_prompt_categories_active ON prompt_categories(is_active);
/*
  # Fix reference-images bucket to allow audio and video uploads

  1. Changes
    - Update `reference-images` bucket allowed MIME types to include audio (mp3, wav, ogg, mpeg) and video (mp4, webm) formats
    - This enables Infinitalk lipsync feature which requires audio file uploads
    - Increase file size limit to 50MB for video/audio files

  2. Important Notes
    - Previously only image types (jpeg, png, webp, gif) were allowed
    - Now supports all media types needed for AI video generation
*/

UPDATE storage.buckets
SET
  allowed_mime_types = ARRAY[
    'image/jpeg', 'image/png', 'image/webp', 'image/gif',
    'audio/mpeg', 'audio/mp3', 'audio/wav', 'audio/ogg', 'audio/x-wav', 'audio/wave',
    'video/mp4', 'video/webm'
  ],
  file_size_limit = 52428800
WHERE name = 'reference-images';
/*
  # Add Stripe Price ID to Token Packages & Create Token Purchases Table

  1. Modified Tables
    - `token_packages`
      - Added `stripe_price_id` (text) - links to Stripe Price for checkout

  2. New Tables
    - `token_purchases`
      - `id` (uuid, primary key)
      - `user_id` (uuid, references auth.users)
      - `package_id` (uuid, references token_packages)
      - `stripe_session_id` (text) - Stripe Checkout Session ID
      - `stripe_payment_intent_id` (text) - Stripe Payment Intent ID
      - `tokens_credited` (integer) - total tokens given (base + bonus)
      - `amount_paid` (numeric) - amount in MYR
      - `status` (text) - pending, completed, failed
      - `created_at` (timestamptz)
      - `completed_at` (timestamptz)

  3. Security
    - Enable RLS on `token_purchases`
    - Users can read their own purchases
    - Admin sessions can read all purchases
*/

-- Add stripe_price_id to token_packages
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'token_packages' AND column_name = 'stripe_price_id'
  ) THEN
    ALTER TABLE token_packages ADD COLUMN stripe_price_id text;
  END IF;
END $$;

-- Create token_purchases table
CREATE TABLE IF NOT EXISTS token_purchases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  package_id uuid REFERENCES token_packages(id),
  stripe_session_id text,
  stripe_payment_intent_id text,
  tokens_credited integer NOT NULL DEFAULT 0,
  amount_paid numeric(10,2) NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'pending',
  created_at timestamptz DEFAULT now(),
  completed_at timestamptz
);

-- Indexes
CREATE INDEX IF NOT EXISTS idx_token_purchases_user_id ON token_purchases(user_id);
CREATE INDEX IF NOT EXISTS idx_token_purchases_stripe_session_id ON token_purchases(stripe_session_id);
CREATE INDEX IF NOT EXISTS idx_token_purchases_status ON token_purchases(status);
CREATE INDEX IF NOT EXISTS idx_token_purchases_created_at ON token_purchases(created_at DESC);

-- Enable RLS
ALTER TABLE token_purchases ENABLE ROW LEVEL SECURITY;

-- Users can read their own purchases
CREATE POLICY "Users can read own token purchases"
  ON token_purchases FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

-- Admin sessions can read all purchases
CREATE POLICY "Admin can read all token purchases"
  ON token_purchases FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = (current_setting('request.headers', true)::json->>'x-admin-token')::text
      AND expires_at > now()
    )
  );
/*
  # Enable Realtime for Token Tables

  1. Changes
    - Enable realtime replication for `token_purchases` table
    - Enable realtime replication for `token_transactions` table
    - Enable realtime replication for `user_tokens` table

  2. Purpose
    - Allow admin dashboard to receive live updates when users purchase or use tokens
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'token_purchases'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE token_purchases;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'token_transactions'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE token_transactions;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'user_tokens'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE user_tokens;
  END IF;
END $$;
/*
  # Add Foreign Keys from Token Tables to User Profiles

  ## Summary
  Adds foreign key constraints from user_tokens, token_transactions, and token_purchases
  to user_profiles so PostgREST can resolve direct joins without going through auth.users.

  ## Changes
  - user_tokens.user_id -> user_profiles.id FK
  - token_transactions.user_id -> user_profiles.id FK
  - token_purchases.user_id -> user_profiles.id FK

  ## Important Notes
  These FKs enable the admin token monitor to fetch user profile data
  alongside token data using Supabase's embedded resource syntax.
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.table_constraints
    WHERE constraint_name = 'user_tokens_user_id_user_profiles_fk'
    AND table_name = 'user_tokens'
  ) THEN
    ALTER TABLE user_tokens
      ADD CONSTRAINT user_tokens_user_id_user_profiles_fk
      FOREIGN KEY (user_id) REFERENCES user_profiles(id) ON DELETE CASCADE;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.table_constraints
    WHERE constraint_name = 'token_transactions_user_id_user_profiles_fk'
    AND table_name = 'token_transactions'
  ) THEN
    ALTER TABLE token_transactions
      ADD CONSTRAINT token_transactions_user_id_user_profiles_fk
      FOREIGN KEY (user_id) REFERENCES user_profiles(id) ON DELETE CASCADE;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.table_constraints
    WHERE constraint_name = 'token_purchases_user_id_user_profiles_fk'
    AND table_name = 'token_purchases'
  ) THEN
    ALTER TABLE token_purchases
      ADD CONSTRAINT token_purchases_user_id_user_profiles_fk
      FOREIGN KEY (user_id) REFERENCES user_profiles(id) ON DELETE CASCADE;
  END IF;
END $$;
/*
  # Fix prompt_categories RLS for admin sessions via anon role

  1. Problem
    - Admin users connect as anon role (not authenticated via Supabase Auth)
    - Existing INSERT/UPDATE/DELETE policies only target authenticated role
    - This prevents admin from editing or deleting categories

  2. Changes
    - Add INSERT policy for anon role with admin session token check
    - Add UPDATE policy for anon role with admin session token check
    - Add DELETE policy for anon role with admin session token check

  3. Security
    - All new policies still require a valid, non-expired admin session token
*/

-- Admin (anon role) can insert categories
CREATE POLICY "Admin anon can insert categories"
  ON prompt_categories
  FOR INSERT
  TO anon
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Admin (anon role) can update categories
CREATE POLICY "Admin anon can update categories"
  ON prompt_categories
  FOR UPDATE
  TO anon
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

-- Admin (anon role) can delete categories
CREATE POLICY "Admin anon can delete categories"
  ON prompt_categories
  FOR DELETE
  TO anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Also allow anon admin to read ALL categories (including inactive)
CREATE POLICY "Admin anon can read all categories"
  ON prompt_categories
  FOR SELECT
  TO anon
  USING (
    is_active = true
    OR EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );
