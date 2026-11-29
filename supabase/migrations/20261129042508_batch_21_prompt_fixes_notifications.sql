/*
  # Create admin category management functions

  1. New Functions
    - `admin_update_category` - Updates category name/slug with session token validation
    - `admin_delete_category` - Deletes a category with session token validation
    - `admin_toggle_category_active` - Toggles is_active with session token validation
    - `admin_reorder_categories` - Swaps display_order between two categories

  2. Security
    - All functions validate admin session token before executing
    - Functions use SECURITY DEFINER to bypass RLS
    - search_path set to public for safety
*/

-- Ensure prompt_categories table exists (referenced by functions below)
CREATE TABLE IF NOT EXISTS prompt_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

ALTER TABLE prompt_categories ENABLE ROW LEVEL SECURITY;

-- Anyone can read active categories
DROP POLICY IF EXISTS "Anyone can read active prompt categories" ON prompt_categories;
CREATE POLICY "Anyone can read active prompt categories"
  ON prompt_categories FOR SELECT TO anon, authenticated
  USING (is_active = true);

-- Admin can read all (including inactive)
DROP POLICY IF EXISTS "Admin can read all prompt categories" ON prompt_categories;
CREATE POLICY "Admin can read all prompt categories"
  ON prompt_categories FOR SELECT TO anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Function to update a category name
CREATE OR REPLACE FUNCTION admin_update_category(
  p_session_token text,
  p_category_id uuid,
  p_name text,
  p_slug text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  UPDATE prompt_categories
  SET name = p_name, slug = p_slug, updated_at = now()
  WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category updated');
END;
$$;

-- Function to delete a category
CREATE OR REPLACE FUNCTION admin_delete_category(
  p_session_token text,
  p_category_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
  v_name text;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  SELECT name INTO v_name FROM prompt_categories WHERE id = p_category_id;

  IF v_name IS NULL THEN
    RETURN json_build_object('success', false, 'message', 'Category not found');
  END IF;

  DELETE FROM prompt_categories WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category deleted', 'name', v_name);
END;
$$;

-- Function to toggle category active status
CREATE OR REPLACE FUNCTION admin_toggle_category_active(
  p_session_token text,
  p_category_id uuid,
  p_is_active boolean
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  UPDATE prompt_categories
  SET is_active = p_is_active, updated_at = now()
  WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category status updated');
END;
$$;

-- Function to swap display order between two categories
CREATE OR REPLACE FUNCTION admin_reorder_categories(
  p_session_token text,
  p_category_id_1 uuid,
  p_order_1 integer,
  p_category_id_2 uuid,
  p_order_2 integer
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  UPDATE prompt_categories SET display_order = p_order_1 WHERE id = p_category_id_1;
  UPDATE prompt_categories SET display_order = p_order_2 WHERE id = p_category_id_2;

  RETURN json_build_object('success', true, 'message', 'Order updated');
END;
$$;

-- Grant execute to anon and authenticated
GRANT EXECUTE ON FUNCTION admin_update_category TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_delete_category TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_toggle_category_active TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_reorder_categories TO anon, authenticated;
/*
  # Fix sync_subscription_to_membership to prevent downgrades

  1. Changes
    - Updated `sync_subscription_to_membership` function to never downgrade users
    - If a user's current tier has higher priority (lifetime > yearly > basic > free), keep it
    - Only upgrade or maintain current tier
    - Added tier priority lookup using display_order from membership_tiers

  2. Security
    - Function remains SECURITY DEFINER with search_path set to public
    - No RLS changes needed (function bypasses RLS)

  3. Notes
    - This prevents admin-upgraded users from being accidentally downgraded by Stripe webhooks
    - Users manually set to Lifetime by admin will stay Lifetime even if Stripe says Basic
*/

CREATE OR REPLACE FUNCTION sync_subscription_to_membership(
  p_customer_id text,
  p_price_id text,
  p_status text,
  p_current_period_end bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_tier_id uuid;
  v_subscription_ends_at timestamptz;
  v_current_tier_id uuid;
  v_current_tier_priority int;
  v_new_tier_priority int;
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

  IF v_tier_id IS NULL THEN
    RAISE NOTICE 'No tier mapping found for price_id: %', p_price_id;
    RETURN;
  END IF;

  -- Convert Unix timestamp to timestamptz
  v_subscription_ends_at := to_timestamp(p_current_period_end);

  -- Check current subscription
  SELECT tier_id INTO v_current_tier_id
  FROM user_subscriptions
  WHERE user_id = v_user_id;

  -- If user already has a subscription, check if we should upgrade or keep current
  IF v_current_tier_id IS NOT NULL AND p_status = 'active' THEN
    -- Get priority of current tier (lower display_order = lower priority for free)
    -- We use a custom priority: free=0, basic=1, yearly=2, lifetime/premium=3, company=4
    SELECT CASE 
      WHEN slug = 'free' THEN 0
      WHEN slug = 'basic' THEN 1
      WHEN slug = 'yearly' THEN 2
      WHEN slug IN ('premium', 'lifetime') THEN 3
      WHEN slug = 'company' THEN 4
      ELSE 1
    END INTO v_current_tier_priority
    FROM membership_tiers WHERE id = v_current_tier_id;

    SELECT CASE 
      WHEN slug = 'free' THEN 0
      WHEN slug = 'basic' THEN 1
      WHEN slug = 'yearly' THEN 2
      WHEN slug IN ('premium', 'lifetime') THEN 3
      WHEN slug = 'company' THEN 4
      ELSE 1
    END INTO v_new_tier_priority
    FROM membership_tiers WHERE id = v_tier_id;

    -- Only downgrade if subscription is being canceled/expired
    IF v_new_tier_priority < v_current_tier_priority AND p_status = 'active' THEN
      -- Don't downgrade - just update the period end
      UPDATE user_subscriptions
      SET subscription_ends_at = v_subscription_ends_at,
          auto_renew = true,
          payment_method = 'stripe',
          updated_at = now()
      WHERE user_id = v_user_id;
      RAISE NOTICE 'Kept higher tier for user: %, current priority: %, new priority: %', v_user_id, v_current_tier_priority, v_new_tier_priority;
      RETURN;
    END IF;
  END IF;

  -- Update or insert user subscription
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
    CASE 
      WHEN p_status = 'active' THEN 'active'
      WHEN p_status = 'canceled' THEN 'cancelled'
      WHEN p_status = 'past_due' THEN 'expired'
      ELSE 'expired'
    END,
    now(),
    v_subscription_ends_at,
    p_status = 'active',
    'stripe',
    now()
  )
  ON CONFLICT (user_id) 
  DO UPDATE SET
    tier_id = EXCLUDED.tier_id,
    status = EXCLUDED.status,
    subscription_ends_at = EXCLUDED.subscription_ends_at,
    auto_renew = EXCLUDED.auto_renew,
    payment_method = EXCLUDED.payment_method,
    updated_at = now();

  RAISE NOTICE 'Successfully synced subscription for user: %', v_user_id;
END;
$$;
/*
  # Add fallback tier lookup to sync_subscription_to_membership

  1. Changes
    - If `stripe_price_to_tier` has no mapping, falls back to checking `membership_tiers.stripe_price_id`
    - This ensures subscriptions still get synced even if the mapping table is incomplete

  2. Notes
    - This matches the fallback logic already present in `sync_one_time_payment_to_membership`
*/

CREATE OR REPLACE FUNCTION sync_subscription_to_membership(
  p_customer_id text,
  p_price_id text,
  p_status text,
  p_current_period_end bigint
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_tier_id uuid;
  v_subscription_ends_at timestamptz;
  v_current_tier_id uuid;
  v_current_tier_priority int;
  v_new_tier_priority int;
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

  -- Fallback: check membership_tiers directly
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

  -- Convert Unix timestamp to timestamptz
  v_subscription_ends_at := to_timestamp(p_current_period_end);

  -- Check current subscription
  SELECT tier_id INTO v_current_tier_id
  FROM user_subscriptions
  WHERE user_id = v_user_id;

  -- If user already has a subscription and new status is active, check priority
  IF v_current_tier_id IS NOT NULL AND p_status = 'active' THEN
    SELECT CASE 
      WHEN slug = 'free' THEN 0
      WHEN slug = 'basic' THEN 1
      WHEN slug = 'yearly' THEN 2
      WHEN slug IN ('premium', 'lifetime') THEN 3
      WHEN slug = 'company' THEN 4
      ELSE 1
    END INTO v_current_tier_priority
    FROM membership_tiers WHERE id = v_current_tier_id;

    SELECT CASE 
      WHEN slug = 'free' THEN 0
      WHEN slug = 'basic' THEN 1
      WHEN slug = 'yearly' THEN 2
      WHEN slug IN ('premium', 'lifetime') THEN 3
      WHEN slug = 'company' THEN 4
      ELSE 1
    END INTO v_new_tier_priority
    FROM membership_tiers WHERE id = v_tier_id;

    -- Don't downgrade active users
    IF v_new_tier_priority < v_current_tier_priority THEN
      UPDATE user_subscriptions
      SET subscription_ends_at = v_subscription_ends_at,
          auto_renew = true,
          payment_method = 'stripe',
          updated_at = now()
      WHERE user_id = v_user_id;
      RAISE NOTICE 'Kept higher tier for user: %', v_user_id;
      RETURN;
    END IF;
  END IF;

  -- Update or insert user subscription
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
    CASE 
      WHEN p_status = 'active' THEN 'active'
      WHEN p_status = 'canceled' THEN 'cancelled'
      WHEN p_status = 'past_due' THEN 'expired'
      ELSE 'expired'
    END,
    now(),
    v_subscription_ends_at,
    p_status = 'active',
    'stripe',
    now()
  )
  ON CONFLICT (user_id) 
  DO UPDATE SET
    tier_id = EXCLUDED.tier_id,
    status = EXCLUDED.status,
    subscription_ends_at = EXCLUDED.subscription_ends_at,
    auto_renew = EXCLUDED.auto_renew,
    payment_method = EXCLUDED.payment_method,
    updated_at = now();

  RAISE NOTICE 'Successfully synced subscription for user: %', v_user_id;
END;
$$;
/*
  # Add subscription bonus tokens and payment failure handling

  1. New Tables
    - `subscription_bonus_tokens` - Tracks bonus tokens given per subscription to prevent duplicates
      - `id` (uuid, primary key)
      - `user_id` (uuid, FK to user_profiles)
      - `tier_slug` (text) - which tier triggered the bonus
      - `tokens_credited` (integer)
      - `subscription_period` (text) - period identifier to prevent duplicate credits
      - `created_at` (timestamptz)

  2. New Functions
    - `credit_subscription_bonus_tokens` - Credits bonus tokens when subscription activates
    - `handle_subscription_payment_failure` - Downgrades user to Free on payment failure

  3. Security
    - RLS enabled on `subscription_bonus_tokens`
    - Users can only view their own bonus records

  4. Notes
    - Basic (RM69) subscribers receive Pro-level bonus tokens (350)
    - Yearly Premium (RM229) subscribers receive Power-level bonus tokens (850)
    - Bonus is credited once per subscription period to prevent duplicates
    - Payment failure triggers downgrade to Free tier
*/

-- Table to track subscription bonus tokens (prevent duplicate credits)
CREATE TABLE IF NOT EXISTS subscription_bonus_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES user_profiles(id) ON DELETE CASCADE,
  tier_slug text NOT NULL,
  tokens_credited integer NOT NULL DEFAULT 0,
  subscription_period text NOT NULL,
  created_at timestamptz DEFAULT now()
);

ALTER TABLE subscription_bonus_tokens ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Users can view own bonus token records"
  ON subscription_bonus_tokens
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

-- Unique constraint to prevent duplicate bonus credits per user per period
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_indexes 
    WHERE indexname = 'idx_subscription_bonus_unique_period'
  ) THEN
    CREATE UNIQUE INDEX idx_subscription_bonus_unique_period 
    ON subscription_bonus_tokens (user_id, subscription_period);
  END IF;
END $$;

-- Function to credit bonus tokens on subscription activation
CREATE OR REPLACE FUNCTION credit_subscription_bonus_tokens(
  p_user_id uuid,
  p_tier_slug text,
  p_period_identifier text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_bonus_tokens integer;
  v_package_name text;
  v_already_credited boolean;
BEGIN
  -- Determine bonus tokens based on tier
  IF p_tier_slug = 'basic' THEN
    v_bonus_tokens := 350;
    v_package_name := 'Pro';
  ELSIF p_tier_slug = 'yearly' THEN
    v_bonus_tokens := 850;
    v_package_name := 'Power';
  ELSE
    RETURN;
  END IF;

  -- Check if already credited for this period
  SELECT EXISTS (
    SELECT 1 FROM subscription_bonus_tokens
    WHERE user_id = p_user_id AND subscription_period = p_period_identifier
  ) INTO v_already_credited;

  IF v_already_credited THEN
    RAISE NOTICE 'Bonus tokens already credited for user % period %', p_user_id, p_period_identifier;
    RETURN;
  END IF;

  -- Credit the bonus tokens
  PERFORM add_user_tokens(
    p_user_id,
    v_bonus_tokens,
    'Bonus token ' || v_package_name || ' - langganan ' || p_tier_slug,
    NULL
  );

  -- Record the bonus credit
  INSERT INTO subscription_bonus_tokens (user_id, tier_slug, tokens_credited, subscription_period)
  VALUES (p_user_id, p_tier_slug, v_bonus_tokens, p_period_identifier);

  RAISE NOTICE 'Credited % bonus tokens (%) to user %', v_bonus_tokens, v_package_name, p_user_id;
END;
$$;

-- Function to handle payment failure - downgrade to free
CREATE OR REPLACE FUNCTION handle_subscription_payment_failure(
  p_customer_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_free_tier_id uuid;
BEGIN
  -- Get user_id
  SELECT user_id INTO v_user_id
  FROM stripe_customers
  WHERE customer_id = p_customer_id
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RETURN;
  END IF;

  -- Get free tier id
  SELECT id INTO v_free_tier_id
  FROM membership_tiers
  WHERE slug = 'free'
  LIMIT 1;

  -- Downgrade to free
  UPDATE user_subscriptions
  SET tier_id = v_free_tier_id,
      status = 'expired',
      auto_renew = false,
      updated_at = now()
  WHERE user_id = v_user_id;

  -- Create a notification for the user
  INSERT INTO notifications (user_id, title, message, type)
  VALUES (
    v_user_id,
    'Langganan Tamat',
    'Pembayaran langganan anda gagal. Akaun anda telah diturunkan ke pelan Free. Sila kemas kini maklumat pembayaran anda untuk meneruskan langganan.',
    'warning'
  );

  RAISE NOTICE 'Downgraded user % to free due to payment failure', v_user_id;
END;
$$;

GRANT EXECUTE ON FUNCTION credit_subscription_bonus_tokens TO authenticated;
GRANT EXECUTE ON FUNCTION handle_subscription_payment_failure TO authenticated;

CREATE OR REPLACE FUNCTION admin_insert_category(
  p_session_token text,
  p_name text,
  p_slug text,
  p_display_order integer DEFAULT 0
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
  v_id uuid;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  -- Check for duplicate name
  IF EXISTS (SELECT 1 FROM prompt_categories WHERE name = p_name) THEN
    RETURN json_build_object('success', false, 'message', 'Kategori ini sudah wujud');
  END IF;

  -- Check for duplicate slug
  IF EXISTS (SELECT 1 FROM prompt_categories WHERE slug = p_slug) THEN
    RETURN json_build_object('success', false, 'message', 'Slug kategori sudah wujud');
  END IF;

  INSERT INTO prompt_categories (name, slug, display_order, is_active)
  VALUES (p_name, p_slug, p_display_order, true)
  RETURNING id INTO v_id;

  RETURN json_build_object('success', true, 'message', 'Kategori berjaya ditambah', 'id', v_id);
END;
$$;

GRANT EXECUTE ON FUNCTION admin_insert_category TO anon, authenticated;

-- Create learning categories table
CREATE TABLE IF NOT EXISTS learning_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

ALTER TABLE learning_categories ENABLE ROW LEVEL SECURITY;

-- Anyone can read active categories
CREATE POLICY "Anyone can read active learning categories"
  ON learning_categories FOR SELECT TO anon, authenticated
  USING (is_active = true);

-- Admin can read all (including inactive)
CREATE POLICY "Admin can read all learning categories"
  ON learning_categories FOR SELECT TO anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE token = current_setting('request.headers', true)::json->>'x-admin-token'
      AND expires_at > now()
    )
  );

-- Insert default categories
INSERT INTO learning_categories (name, slug, display_order) VALUES
  ('Beginner', 'beginner', 1),
  ('Intermediate', 'intermediate', 2),
  ('Advanced', 'advanced', 3),
  ('Tips', 'tips', 4),
  ('Best Practices', 'best-practices', 5),
  ('General', 'general', 6)
ON CONFLICT (name) DO NOTHING;

-- Admin RPC: insert learning category
CREATE OR REPLACE FUNCTION admin_insert_learning_category(
  p_session_token text,
  p_name text,
  p_slug text,
  p_display_order integer DEFAULT 0
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
  v_id uuid;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  IF EXISTS (SELECT 1 FROM learning_categories WHERE name = p_name) THEN
    RETURN json_build_object('success', false, 'message', 'Kategori ini sudah wujud');
  END IF;

  INSERT INTO learning_categories (name, slug, display_order, is_active)
  VALUES (p_name, p_slug, p_display_order, true)
  RETURNING id INTO v_id;

  RETURN json_build_object('success', true, 'message', 'Kategori berjaya ditambah', 'id', v_id);
END;
$$;

-- Admin RPC: update learning category
CREATE OR REPLACE FUNCTION admin_update_learning_category(
  p_session_token text,
  p_category_id uuid,
  p_name text,
  p_slug text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  UPDATE learning_categories
  SET name = p_name, slug = p_slug, updated_at = now()
  WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category updated');
END;
$$;

-- Admin RPC: delete learning category
CREATE OR REPLACE FUNCTION admin_delete_learning_category(
  p_session_token text,
  p_category_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
  v_name text;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  SELECT name INTO v_name FROM learning_categories WHERE id = p_category_id;

  IF v_name IS NULL THEN
    RETURN json_build_object('success', false, 'message', 'Category not found');
  END IF;

  DELETE FROM learning_categories WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category deleted');
END;
$$;

-- Admin RPC: toggle active
CREATE OR REPLACE FUNCTION admin_toggle_learning_category_active(
  p_session_token text,
  p_category_id uuid,
  p_is_active boolean
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE token = p_session_token
    AND expires_at > now()
  ) INTO v_valid;

  IF NOT v_valid THEN
    RETURN json_build_object('success', false, 'message', 'Invalid or expired session');
  END IF;

  UPDATE learning_categories
  SET is_active = p_is_active, updated_at = now()
  WHERE id = p_category_id;

  RETURN json_build_object('success', true, 'message', 'Category status updated');
END;
$$;

GRANT EXECUTE ON FUNCTION admin_insert_learning_category TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_update_learning_category TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_delete_learning_category TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_toggle_learning_category_active TO anon, authenticated;
/*
  # Add Video and Coding prompt categories

  Ensures the "Video" and "Coding" categories exist and are active,
  so they appear in the sidebar category list, search and upload forms.
  Safe to run more than once.
*/

INSERT INTO prompt_categories (name, slug, display_order, is_active)
VALUES
  ('Video', 'video', COALESCE((SELECT MAX(display_order) FROM prompt_categories), 0) + 1, true),
  ('Coding', 'coding', COALESCE((SELECT MAX(display_order) FROM prompt_categories), 0) + 2, true)
ON CONFLICT (name) DO UPDATE SET is_active = true, updated_at = now();
/*
  # Contributor earnings: pay per copy (replaces fixed RM1–RM100 per prompt)

  1. Model
    - Contributors earn for every copy of their published prompts.
    - Default rate: RM10 per 1,000 copies (RM0.01 per copy), stored in
      site_settings.contributor_rate_per_1000_copies so admin can change it.

  2. Fair counting (anti-abuse)
    - Only signed-in users count; guests still increase copy_count but earn nothing.
    - A contributor copying their own prompt does not earn.
    - Each user earns the contributor at most once per prompt
      (contributor_copy_events has a unique (prompt_id, user_id) key).

  3. Changes
    - New column site_settings.contributor_rate_per_1000_copies (default 10.00)
    - New columns prompts.contributor_paid_copies, prompts.contributor_earnings
    - New column contributor_profiles.paid_copies
    - Earnings columns widened to numeric(12,4) so small per-copy amounts stay exact
    - New table contributor_copy_events (RLS: contributors read their own)
    - increment_copy_count(prompt_id) now credits the contributor
    - admin_review_submission no longer adds a fixed amount on approval

  4. Notes
    - Earnings already credited under the old model are kept as they are.
    - Signature of increment_copy_count and admin_review_submission is unchanged,
      so the app keeps working without code changes elsewhere.
*/

-- 1. Settings
ALTER TABLE site_settings
  ADD COLUMN IF NOT EXISTS contributor_rate_per_1000_copies numeric(10,2) NOT NULL DEFAULT 10.00;

-- 2. Tracking columns
ALTER TABLE prompts
  ADD COLUMN IF NOT EXISTS contributor_paid_copies integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS contributor_earnings numeric(12,4) NOT NULL DEFAULT 0;

ALTER TABLE contributor_profiles
  ADD COLUMN IF NOT EXISTS paid_copies integer NOT NULL DEFAULT 0;

ALTER TABLE contributor_profiles
  ALTER COLUMN total_earnings TYPE numeric(12,4),
  ALTER COLUMN pending_earnings TYPE numeric(12,4),
  ALTER COLUMN paid_earnings TYPE numeric(12,4);

-- 3. One paid copy per user per prompt
CREATE TABLE IF NOT EXISTS contributor_copy_events (
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  contributor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(12,4) NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (prompt_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_contributor_copy_events_contributor ON contributor_copy_events(contributor_id, created_at DESC);

ALTER TABLE contributor_copy_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Contributors can view copy events for their prompts" ON contributor_copy_events;
CREATE POLICY "Contributors can view copy events for their prompts"
  ON contributor_copy_events
  FOR SELECT
  TO authenticated
  USING (contributor_id = auth.uid());

-- 4. Copy counter that also pays the contributor
CREATE OR REPLACE FUNCTION increment_copy_count(prompt_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner uuid;
  v_created_by text;
  v_viewer uuid := auth.uid();
  v_rate numeric;
  v_amount numeric(12,4);
  v_inserted integer;
BEGIN
  UPDATE prompts
  SET copy_count = COALESCE(copy_count, 0) + 1
  WHERE id = increment_copy_count.prompt_id
  RETURNING user_id, created_by INTO v_owner, v_created_by;

  -- Only contributor prompts, signed-in viewers, and not the owner
  IF v_owner IS NULL
     OR v_created_by IS DISTINCT FROM 'Contributor'
     OR v_viewer IS NULL
     OR v_viewer = v_owner THEN
    RETURN;
  END IF;

  SELECT COALESCE(MAX(contributor_rate_per_1000_copies), 10.00) INTO v_rate FROM site_settings;
  v_amount := ROUND(v_rate / 1000.0, 4);
  IF v_amount <= 0 THEN
    RETURN;
  END IF;

  INSERT INTO contributor_copy_events (prompt_id, user_id, contributor_id, amount)
  VALUES (increment_copy_count.prompt_id, v_viewer, v_owner, v_amount)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  IF v_inserted = 0 THEN
    RETURN; -- this user already earned the contributor for this prompt
  END IF;

  UPDATE prompts
  SET contributor_paid_copies = contributor_paid_copies + 1,
      contributor_earnings = contributor_earnings + v_amount
  WHERE id = increment_copy_count.prompt_id;

  INSERT INTO contributor_profiles (user_id) VALUES (v_owner)
  ON CONFLICT (user_id) DO NOTHING;

  UPDATE contributor_profiles
  SET paid_copies = paid_copies + 1,
      total_earnings = COALESCE(total_earnings, 0) + v_amount,
      pending_earnings = COALESCE(pending_earnings, 0) + v_amount
  WHERE user_id = v_owner;
END;
$$;

GRANT EXECUTE ON FUNCTION increment_copy_count(uuid) TO anon, authenticated;

-- 5. Approving a submission publishes it; earnings now come from copies
CREATE OR REPLACE FUNCTION admin_review_submission(
  p_submission_id UUID,
  p_status TEXT,
  p_admin_feedback TEXT DEFAULT NULL,
  p_session_token TEXT DEFAULT NULL,
  p_earning_amount DECIMAL DEFAULT 0.00
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_submission contributor_submissions%ROWTYPE;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF p_status NOT IN ('approved', 'rejected', 'published') THEN
    RETURN json_build_object('success', false, 'error', 'Invalid status. Must be approved, rejected, or published');
  END IF;

  SELECT * INTO v_submission FROM contributor_submissions WHERE id = p_submission_id;
  IF v_submission.id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Submission not found');
  END IF;

  UPDATE contributor_submissions
  SET status = p_status,
      admin_notes = p_admin_feedback,
      reviewed_by = v_admin_id,
      reviewed_at = NOW(),
      earning_amount = 0,
      admin_reviewed = true,
      payment_status = 'pending'
  WHERE id = p_submission_id;

  -- Publish to the gallery once (re-reviewing does not create duplicates)
  IF p_status IN ('approved', 'published') AND v_submission.status NOT IN ('approved', 'published') THEN
    INSERT INTO prompts (title, content, category, tags, image_url, created_by, user_id, is_public, is_locked)
    VALUES (
      v_submission.title,
      v_submission.prompt_text,
      v_submission.category,
      v_submission.tags,
      v_submission.image_url,
      'Contributor',
      v_submission.contributor_id,
      true,
      false
    );
  END IF;

  RETURN json_build_object('success', true, 'message', 'Submission reviewed successfully');
END;
$$;
/*
  # Affiliate: 20% commission when a referred customer subscribes

  Before this migration the referral link (?ref=CODE) was never linked to new
  accounts and the Stripe webhook never credited commission, so affiliates
  were not actually paid. This wires the whole flow:

    1. claim_referral(code)  – called by the app after a referred user signs in.
       Links the new user to the affiliate (one referrer per user, no self-referral).
    2. record_affiliate_commission(user, amount, source_id) – called by the
       stripe-webhook (service role) for every successful paid membership
       payment. Credits commission_percent of the amount to the affiliate's
       affiliate_profiles.pending_earnings (the balance used for withdrawals).

  Settings (site_settings):
    - affiliate_commission_percent  default 20
    - affiliate_commission_recurring default true  (also pay on renewals;
      set false to pay on the first payment only)

  Safety:
    - Each Stripe invoice / checkout session is credited at most once
      (affiliate_commissions.source_id is unique).
    - Only users with an affiliate profile (approved affiliates) earn.
    - Referral must be claimed within 7 days of the account being created.
*/

-- 1. Settings
ALTER TABLE site_settings
  ADD COLUMN IF NOT EXISTS affiliate_commission_percent numeric(5,2) NOT NULL DEFAULT 20.00,
  ADD COLUMN IF NOT EXISTS affiliate_commission_recurring boolean NOT NULL DEFAULT true;

-- 2. Commission ledger
CREATE TABLE IF NOT EXISTS affiliate_commissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referral_id uuid REFERENCES affiliate_referrals(id) ON DELETE SET NULL,
  source_id text NOT NULL UNIQUE,
  gross_amount numeric(10,2) NOT NULL,
  commission_percent numeric(5,2) NOT NULL,
  commission_amount numeric(10,2) NOT NULL,
  is_renewal boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_affiliate_commissions_referrer ON affiliate_commissions(referrer_id, created_at DESC);

ALTER TABLE affiliate_commissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Affiliates can view their own commissions" ON affiliate_commissions;
CREATE POLICY "Affiliates can view their own commissions"
  ON affiliate_commissions
  FOR SELECT
  TO authenticated
  USING (referrer_id = auth.uid());

-- 3. Link a new user to the affiliate who referred them
CREATE OR REPLACE FUNCTION claim_referral(p_referral_code text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_code text;
  v_referrer_id uuid;
  v_created_at timestamptz;
BEGIN
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'not_signed_in');
  END IF;

  SELECT created_at, COALESCE(NULLIF(TRIM(p_referral_code), ''), raw_user_meta_data->>'referral_code')
  INTO v_created_at, v_code
  FROM auth.users WHERE id = v_user_id;

  IF v_code IS NULL OR v_code = '' THEN
    RETURN jsonb_build_object('success', false, 'error', 'no_code');
  END IF;

  -- Only new accounts can be referred
  IF v_created_at < now() - interval '7 days' THEN
    RETURN jsonb_build_object('success', false, 'error', 'account_too_old');
  END IF;

  -- One referrer per user
  IF EXISTS (SELECT 1 FROM affiliate_referrals WHERE referred_user_id = v_user_id) THEN
    RETURN jsonb_build_object('success', true, 'already', true);
  END IF;

  SELECT id INTO v_referrer_id FROM user_profiles WHERE UPPER(referral_code) = UPPER(v_code) LIMIT 1;

  IF v_referrer_id IS NULL OR v_referrer_id = v_user_id THEN
    RETURN jsonb_build_object('success', false, 'error', 'invalid_code');
  END IF;

  INSERT INTO affiliate_referrals (referrer_id, referred_user_id, referral_code, signup_completed, click_count, status)
  VALUES (v_referrer_id, v_user_id, v_code, true, 1, 'pending')
  ON CONFLICT (referrer_id, referred_user_id) DO NOTHING;

  UPDATE affiliate_profiles
  SET total_referrals = COALESCE(total_referrals, 0) + 1
  WHERE user_id = v_referrer_id;

  RETURN jsonb_build_object('success', true);
END;
$$;

GRANT EXECUTE ON FUNCTION claim_referral(text) TO authenticated;

-- 4. Credit commission for a successful membership payment (webhook only)
CREATE OR REPLACE FUNCTION record_affiliate_commission(
  p_referred_user_id uuid,
  p_amount numeric,
  p_source_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_referral affiliate_referrals%ROWTYPE;
  v_percent numeric;
  v_recurring boolean;
  v_commission numeric(10,2);
  v_is_renewal boolean;
  v_inserted integer;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 OR p_source_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'invalid_input');
  END IF;

  SELECT * INTO v_referral
  FROM affiliate_referrals
  WHERE referred_user_id = p_referred_user_id
  ORDER BY created_at
  LIMIT 1;

  IF v_referral.id IS NULL THEN
    RETURN jsonb_build_object('success', true, 'skipped', 'not_referred');
  END IF;

  -- Referrer must be an approved affiliate
  IF NOT EXISTS (SELECT 1 FROM affiliate_profiles WHERE user_id = v_referral.referrer_id) THEN
    RETURN jsonb_build_object('success', true, 'skipped', 'referrer_not_affiliate');
  END IF;

  SELECT COALESCE(MAX(affiliate_commission_percent), 20.00),
         COALESCE(bool_or(affiliate_commission_recurring), true)
  INTO v_percent, v_recurring
  FROM site_settings;

  v_is_renewal := EXISTS (SELECT 1 FROM affiliate_commissions WHERE referred_user_id = p_referred_user_id);

  IF v_is_renewal AND NOT v_recurring THEN
    RETURN jsonb_build_object('success', true, 'skipped', 'first_payment_only');
  END IF;

  v_commission := ROUND(p_amount * v_percent / 100.0, 2);
  IF v_commission <= 0 THEN
    RETURN jsonb_build_object('success', true, 'skipped', 'zero_commission');
  END IF;

  INSERT INTO affiliate_commissions (referrer_id, referred_user_id, referral_id, source_id, gross_amount, commission_percent, commission_amount, is_renewal)
  VALUES (v_referral.referrer_id, p_referred_user_id, v_referral.id, p_source_id, p_amount, v_percent, v_commission, v_is_renewal)
  ON CONFLICT (source_id) DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  IF v_inserted = 0 THEN
    RETURN jsonb_build_object('success', true, 'skipped', 'already_credited');
  END IF;

  UPDATE affiliate_referrals
  SET subscription_created = true,
      commission_amount = COALESCE(commission_amount, 0) + v_commission,
      status = 'completed',
      updated_at = now()
  WHERE id = v_referral.id;

  UPDATE affiliate_profiles
  SET total_earnings = COALESCE(total_earnings, 0) + v_commission,
      pending_earnings = COALESCE(pending_earnings, 0) + v_commission,
      active_referrals = COALESCE(active_referrals, 0) + CASE WHEN v_is_renewal THEN 0 ELSE 1 END
  WHERE user_id = v_referral.referrer_id;

  RETURN jsonb_build_object('success', true, 'commission', v_commission);
END;
$$;

REVOKE ALL ON FUNCTION record_affiliate_commission(uuid, numeric, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION record_affiliate_commission(uuid, numeric, text) TO service_role;

-- 5. Old helpers stay callable but no longer allowed from the browser
REVOKE ALL ON FUNCTION calculate_affiliate_commission(uuid, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION track_referral_signup(text, uuid) FROM PUBLIC, anon, authenticated;
/*
  # Admin platform analytics (monitoring)

  One call returns everything the admin Analitik page needs, for a period
  (7 / 30 / 90 days) compared with the period before it:

    - users: total, new, active (logged in), pending approval, daily sign-ups
    - copies: all-time, in period, daily copies, top prompts and categories
    - subscriptions: paid members by tier and an estimated monthly revenue
    - money owed: affiliate and contributor balances, pending withdrawals,
      commissions and copy earnings credited in the period
    - learning: completions in period

  Admins are not Supabase Auth users, so RLS hides most tables from them.
  This function is SECURITY DEFINER and checks the admin session token first.
*/

CREATE OR REPLACE FUNCTION admin_get_platform_analytics(
  p_session_token text,
  p_days integer DEFAULT 30
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_days integer := LEAST(GREATEST(COALESCE(p_days, 30), 1), 365);
  v_from timestamptz;
  v_prev timestamptz;
  v_result jsonb;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions WHERE token = p_session_token AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  v_from := date_trunc('day', now()) - make_interval(days => v_days - 1);
  v_prev := v_from - make_interval(days => v_days);

  SELECT jsonb_build_object(
    'success', true,
    'days', v_days,

    'users', jsonb_build_object(
      'total', (SELECT count(*) FROM user_profiles),
      'new', (SELECT count(*) FROM user_profiles WHERE created_at >= v_from),
      'new_prev', (SELECT count(*) FROM user_profiles WHERE created_at >= v_prev AND created_at < v_from),
      'active', (SELECT count(*) FROM user_profiles WHERE last_login >= v_from),
      'pending', (SELECT count(*) FROM user_profiles WHERE status = 'pending')
    ),

    'signups_by_day', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('d', to_char(d, 'YYYY-MM-DD'), 'n', COALESCE(c.n, 0)) ORDER BY d), '[]'::jsonb)
      FROM generate_series(v_from, date_trunc('day', now()), interval '1 day') AS d
      LEFT JOIN (
        SELECT date_trunc('day', created_at) AS day, count(*) AS n
        FROM user_profiles WHERE created_at >= v_from GROUP BY 1
      ) c ON c.day = d
    ),

    'copies', jsonb_build_object(
      'all_time', (SELECT COALESCE(sum(copy_count), 0) FROM prompts),
      'period', (SELECT count(*) FROM user_prompt_copies WHERE created_at >= v_from),
      'prev', (SELECT count(*) FROM user_prompt_copies WHERE created_at >= v_prev AND created_at < v_from)
    ),

    'copies_by_day', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('d', to_char(d, 'YYYY-MM-DD'), 'n', COALESCE(c.n, 0)) ORDER BY d), '[]'::jsonb)
      FROM generate_series(v_from, date_trunc('day', now()), interval '1 day') AS d
      LEFT JOIN (
        SELECT date_trunc('day', created_at) AS day, count(*) AS n
        FROM user_prompt_copies WHERE created_at >= v_from GROUP BY 1
      ) c ON c.day = d
    ),

    'top_prompts', (
      SELECT COALESCE(jsonb_agg(t ORDER BY t.n DESC), '[]'::jsonb) FROM (
        SELECT p.id, p.title, p.category, p.image_url, count(*) AS n
        FROM user_prompt_copies c JOIN prompts p ON p.id = c.prompt_id
        WHERE c.created_at >= v_from
        GROUP BY p.id, p.title, p.category, p.image_url
        ORDER BY n DESC LIMIT 5
      ) t
    ),

    'categories', (
      SELECT COALESCE(jsonb_agg(t ORDER BY t.n DESC), '[]'::jsonb) FROM (
        SELECT COALESCE(p.category, 'Lain-lain') AS category, count(*) AS n
        FROM user_prompt_copies c JOIN prompts p ON p.id = c.prompt_id
        WHERE c.created_at >= v_from
        GROUP BY 1 ORDER BY n DESC LIMIT 8
      ) t
    ),

    'subscriptions', jsonb_build_object(
      'paid_active', (
        SELECT count(*) FROM user_subscriptions s JOIN membership_tiers t ON t.id = s.tier_id
        WHERE s.status = 'active' AND t.price_myr > 0
          AND (s.subscription_ends_at IS NULL OR s.subscription_ends_at > now())
      ),
      'new_paid', (
        SELECT count(*) FROM user_subscriptions s JOIN membership_tiers t ON t.id = s.tier_id
        WHERE t.price_myr > 0 AND s.subscription_starts_at >= v_from
      ),
      'est_monthly_revenue', (
        SELECT COALESCE(sum(t.price_myr), 0) FROM user_subscriptions s JOIN membership_tiers t ON t.id = s.tier_id
        WHERE s.status = 'active' AND t.price_myr > 0
          AND t.slug NOT IN ('lifetime', 'company')
          AND (s.subscription_ends_at IS NULL OR s.subscription_ends_at > now())
      ),
      'by_tier', (
        SELECT COALESCE(jsonb_agg(x ORDER BY x.price DESC), '[]'::jsonb) FROM (
          SELECT t.name, t.slug, t.price_myr AS price, count(s.id) AS n
          FROM membership_tiers t
          LEFT JOIN user_subscriptions s ON s.tier_id = t.id AND s.status = 'active'
            AND (s.subscription_ends_at IS NULL OR s.subscription_ends_at > now())
          WHERE t.price_myr > 0
          GROUP BY t.name, t.slug, t.price_myr
        ) x
      )
    ),

    'payouts', jsonb_build_object(
      'affiliate_balance', (SELECT COALESCE(sum(pending_earnings), 0) FROM affiliate_profiles),
      'contributor_balance', (SELECT COALESCE(sum(pending_earnings), 0) FROM contributor_profiles),
      'commissions_period', (SELECT COALESCE(sum(commission_amount), 0) FROM affiliate_commissions WHERE created_at >= v_from),
      'copy_earnings_period', (SELECT COALESCE(sum(amount), 0) FROM contributor_copy_events WHERE created_at >= v_from),
      'withdrawals_pending', (
        (SELECT COALESCE(sum(amount), 0) FROM withdrawal_requests WHERE status = 'pending')
        + (SELECT COALESCE(sum(amount), 0) FROM contributor_withdrawal_requests WHERE status = 'pending')
      ),
      'affiliates', (SELECT count(*) FROM affiliate_profiles),
      'contributors', (SELECT count(*) FROM contributor_profiles),
      'referrals_period', (SELECT count(*) FROM affiliate_referrals WHERE created_at >= v_from)
    ),

    'learning', jsonb_build_object(
      'completions_period', (SELECT count(*) FROM user_learning_progress WHERE is_completed AND completed_at >= v_from)
    )
  ) INTO v_result;

  RETURN v_result;
END;
$$;

GRANT EXECUTE ON FUNCTION admin_get_platform_analytics(text, integer) TO anon, authenticated;