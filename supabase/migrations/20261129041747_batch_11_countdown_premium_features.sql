/*
  # Admin Membership Management Functions
  
  1. New Functions
    - admin_update_user_subscription: Update existing subscription
    - admin_create_user_subscription: Create new subscription
    - admin_get_user_subscription: Get current subscription
  
  2. Security
    - Functions use SECURITY DEFINER to bypass RLS
    - Admin validation using admin_sessions table
    - Validates session token and expiry
  
  3. Purpose
    - Allow admins to manage user subscriptions without auth.uid()
    - Secure admin operations with session validation
*/

-- Function to validate admin session token
CREATE OR REPLACE FUNCTION validate_admin_session(p_token text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  -- Check if session exists and is valid
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_token
  AND expires_at > now();
  
  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;
  
  RETURN v_admin_id;
END;
$$;

-- Function to get user's current subscription
CREATE OR REPLACE FUNCTION admin_get_user_subscription(
  p_admin_token text,
  p_user_id uuid
)
RETURNS TABLE (
  subscription_id uuid,
  tier_id uuid,
  tier_name text,
  status text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  -- Validate admin session
  v_admin_id := validate_admin_session(p_admin_token);
  
  -- Return subscription info
  RETURN QUERY
  SELECT 
    us.id,
    us.tier_id,
    mt.name,
    us.status
  FROM user_subscriptions us
  JOIN membership_tiers mt ON mt.id = us.tier_id
  WHERE us.user_id = p_user_id;
END;
$$;

-- Function to update user subscription
CREATE OR REPLACE FUNCTION admin_update_user_subscription(
  p_admin_token text,
  p_subscription_id uuid,
  p_new_tier_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_result json;
BEGIN
  -- Validate admin session
  v_admin_id := validate_admin_session(p_admin_token);
  
  -- Update subscription
  UPDATE user_subscriptions
  SET 
    tier_id = p_new_tier_id,
    updated_at = now()
  WHERE id = p_subscription_id;
  
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription not found';
  END IF;
  
  -- Return success
  v_result := json_build_object(
    'success', true,
    'message', 'Subscription updated successfully'
  );
  
  RETURN v_result;
END;
$$;

-- Function to create user subscription
CREATE OR REPLACE FUNCTION admin_create_user_subscription(
  p_admin_token text,
  p_user_id uuid,
  p_tier_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_result json;
  v_subscription_id uuid;
BEGIN
  -- Validate admin session
  v_admin_id := validate_admin_session(p_admin_token);
  
  -- Create subscription
  INSERT INTO user_subscriptions (
    user_id,
    tier_id,
    status,
    subscription_starts_at,
    auto_renew,
    created_at,
    updated_at
  )
  VALUES (
    p_user_id,
    p_tier_id,
    'active',
    now(),
    true,
    now(),
    now()
  )
  RETURNING id INTO v_subscription_id;
  
  -- Return success
  v_result := json_build_object(
    'success', true,
    'message', 'Subscription created successfully',
    'subscription_id', v_subscription_id
  );
  
  RETURN v_result;
END;
$$;

-- Function to update or create user subscription (upsert)
CREATE OR REPLACE FUNCTION admin_upsert_user_subscription(
  p_admin_token text,
  p_user_id uuid,
  p_tier_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_subscription_id uuid;
  v_result json;
BEGIN
  -- Validate admin session
  v_admin_id := validate_admin_session(p_admin_token);
  
  -- Check if subscription exists
  SELECT id INTO v_subscription_id
  FROM user_subscriptions
  WHERE user_id = p_user_id;
  
  IF v_subscription_id IS NOT NULL THEN
    -- Update existing subscription
    UPDATE user_subscriptions
    SET 
      tier_id = p_tier_id,
      updated_at = now()
    WHERE id = v_subscription_id;
    
    v_result := json_build_object(
      'success', true,
      'message', 'Subscription updated successfully',
      'action', 'updated',
      'subscription_id', v_subscription_id
    );
  ELSE
    -- Create new subscription
    INSERT INTO user_subscriptions (
      user_id,
      tier_id,
      status,
      subscription_starts_at,
      auto_renew,
      created_at,
      updated_at
    )
    VALUES (
      p_user_id,
      p_tier_id,
      'active',
      now(),
      true,
      now(),
      now()
    )
    RETURNING id INTO v_subscription_id;
    
    v_result := json_build_object(
      'success', true,
      'message', 'Subscription created successfully',
      'action', 'created',
      'subscription_id', v_subscription_id
    );
  END IF;
  
  RETURN v_result;
END;
$$;
/*
  # Enable Realtime for User Subscriptions
  
  1. Changes
    - Enable realtime replication for user_subscriptions table
    - Set replica identity to FULL for complete row data
  
  2. Purpose
    - Allow admin UI to receive live updates when subscriptions change
    - Automatic refresh of membership labels in user management
*/

-- Enable replica identity for full row tracking
ALTER TABLE user_subscriptions REPLICA IDENTITY FULL;

-- Add table to realtime publication if not already added
DO $$
BEGIN
  -- Check if publication exists and add table
  IF EXISTS (
    SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime'
  ) THEN
    -- Add user_subscriptions to the publication
    ALTER PUBLICATION supabase_realtime ADD TABLE user_subscriptions;
  END IF;
EXCEPTION
  WHEN duplicate_object THEN
    -- Table already in publication, ignore
    NULL;
END $$;
/*
  # Allow Anonymous Read for User Subscriptions
  
  1. Changes
    - Add SELECT policy for anon role on user_subscriptions
    - Enable admin dashboard to read subscription data
  
  2. Security
    - Only SELECT is allowed for anon
    - INSERT/UPDATE/DELETE still require authentication
    - Data is read-only for non-authenticated users
*/

-- Allow anon role to read user_subscriptions
-- This enables admin dashboard (using custom auth) to fetch subscription data
CREATE POLICY "Allow anon to view user subscriptions"
  ON user_subscriptions
  FOR SELECT
  TO anon
  USING (true);
/*
  # Add Stripe Price ID to Membership Tiers
  
  1. Changes
    - Add stripe_price_id column to membership_tiers table
    - Add stripe_payment_mode column (payment vs subscription)
    - Update existing tiers with placeholder price IDs
  
  2. Purpose
    - Store actual Stripe price IDs in membership tiers
    - Enable proper Stripe checkout integration
    - Support both one-time and subscription payments
*/

-- Add stripe_price_id column
ALTER TABLE membership_tiers
ADD COLUMN IF NOT EXISTS stripe_price_id text,
ADD COLUMN IF NOT EXISTS stripe_payment_mode text DEFAULT 'subscription' CHECK (stripe_payment_mode IN ('payment', 'subscription'));

-- Create index for faster lookups
CREATE INDEX IF NOT EXISTS idx_membership_tiers_stripe_price_id 
ON membership_tiers(stripe_price_id) WHERE stripe_price_id IS NOT NULL;

-- Add comment
COMMENT ON COLUMN membership_tiers.stripe_price_id IS 'Stripe Price ID for checkout (e.g., price_1ABC123...)';
COMMENT ON COLUMN membership_tiers.stripe_payment_mode IS 'Stripe checkout mode: payment for one-time, subscription for recurring';
/*
  # Create Countdown Timer Settings Table
  
  1. New Tables
    - `countdown_settings`
      - `id` (uuid, primary key) - Unique identifier
      - `name` (text) - Setting name for reference
      - `target_date` (timestamptz) - Target date for countdown
      - `is_active` (boolean) - Whether countdown is active
      - `title` (text) - Display title for the offer
      - `description` (text) - Display description
      - `button_text` (text) - CTA button text
      - `button_url` (text) - CTA button link
      - `created_at` (timestamptz) - Creation timestamp
      - `updated_at` (timestamptz) - Last update timestamp
  
  2. Security
    - Enable RLS on `countdown_settings` table
    - Add policy for public read access (anon users can view active countdowns)
    - Add policy for admin-only write access
  
  3. Data
    - Insert default countdown timer setting
*/

CREATE TABLE IF NOT EXISTS countdown_settings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL DEFAULT 'Limited Offer',
  target_date timestamptz NOT NULL DEFAULT (now() + interval '30 days'),
  is_active boolean DEFAULT true,
  title text DEFAULT 'Lifetime PromptGalerix',
  description text DEFAULT 'Get unlimited access forever - One payment, lifetime benefits!',
  button_text text DEFAULT 'Get Offer Now →',
  button_url text DEFAULT 'https://nazzakrie.onpay.my/order/form/20',
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

ALTER TABLE countdown_settings ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone can view active countdowns"
  ON countdown_settings
  FOR SELECT
  TO public
  USING (is_active = true);

CREATE POLICY "Admins can manage countdown settings"
  ON countdown_settings
  FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users 
      WHERE admin_users.email = auth.jwt()->>'email'
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_users 
      WHERE admin_users.email = auth.jwt()->>'email'
    )
  );

-- Insert default countdown setting
INSERT INTO countdown_settings (name, target_date, title, description, button_text, button_url)
VALUES (
  'Lifetime Offer 2025',
  '2025-12-31 23:59:59+00'::timestamptz,
  'Lifetime PromptGalerix',
  'Get unlimited access forever - One payment, lifetime benefits!',
  'Get Offer Now →',
  'https://nazzakrie.onpay.my/order/form/20'
)
ON CONFLICT DO NOTHING;

CREATE INDEX IF NOT EXISTS idx_countdown_settings_active ON countdown_settings(is_active);
/*
  # Fix Countdown Settings RLS for Admin Sessions
  
  1. Changes
    - Drop existing admin policy that relies on auth.jwt()
    - Create new policy that uses is_current_user_admin() helper function
    - This allows admin users with proper authentication to update countdown settings
  
  2. Security
    - Maintains strict admin-only access
    - Uses existing is_current_user_admin() function for authentication
    - Public users can still view active countdowns
*/

-- Drop the old policy
DROP POLICY IF EXISTS "Admins can manage countdown settings" ON countdown_settings;

-- Create new policy using is_current_user_admin() helper
CREATE POLICY "Admins can manage countdown settings"
  ON countdown_settings
  FOR ALL
  TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());
/*
  # Create Admin Update Countdown Function
  
  1. New Function
    - admin_update_countdown_settings - Allows authenticated admin to update countdown settings
    - Verifies admin session token from admin_sessions table
    - Bypasses RLS using SECURITY DEFINER
    
  2. Security
    - Validates admin session token exists and is not expired
    - Only admins with valid sessions can update countdown settings
    - Function runs with elevated privileges but checks are strict
*/

CREATE OR REPLACE FUNCTION public.admin_update_countdown_settings(
  p_admin_token text,
  p_countdown_id uuid,
  p_target_date timestamptz,
  p_is_active boolean,
  p_title text,
  p_description text,
  p_button_text text,
  p_button_url text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_result jsonb;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_admin_token
    AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Invalid or expired admin session'
    );
  END IF;

  -- Check if admin is active
  IF NOT EXISTS (
    SELECT 1 FROM admin_users
    WHERE id = v_admin_id AND is_active = true
  ) THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Admin account is not active'
    );
  END IF;

  -- Update countdown settings
  UPDATE countdown_settings
  SET 
    target_date = p_target_date,
    is_active = p_is_active,
    title = p_title,
    description = p_description,
    button_text = p_button_text,
    button_url = p_button_url,
    updated_at = now()
  WHERE id = p_countdown_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Countdown settings not found'
    );
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Countdown settings updated successfully'
  );
END;
$$;
/*
  # Enable Realtime for Countdown Settings
  
  1. Changes
    - Enable realtime replication for countdown_settings table
    - Allows frontend to subscribe to changes and update automatically
    
  2. Purpose
    - When admin updates countdown settings, all connected clients will see the changes immediately
    - No need to refresh the page
*/

ALTER PUBLICATION supabase_realtime ADD TABLE countdown_settings;
/*
  # Add Premium-Only Features to Membership System
  
  1. Updates to Membership Tiers
    - Remove "Affiliate Program" from Free tier
    - Add "My Gallerix" feature to Basic and Premium tiers
    - Add "Contributor Access" feature to Basic and Premium tiers
    - Keep "Affiliate Program" in Basic and Premium tiers
  
  2. Feature Descriptions
    - **My Gallerix**: Create and showcase your personal prompt collection
    - **Contributor Access**: Submit your own prompts to the gallery
    - **Affiliate Program**: Earn commission by referring new members
  
  3. Notes
    - Free tier will have limited features only
    - Basic (RM29/month) and Premium (RM89/year) get all three premium features
    - These features will show "Coming Soon" status initially
*/

-- Update Free tier - remove premium features
UPDATE membership_tiers
SET 
  features = '[
    "Free access Gallery",
    "E-Learning",
    "Free Group Telegram",
    "Free Join Class Basic"
  ]'::jsonb,
  description = 'Limited access to get started'
WHERE slug = 'free';

-- Update Basic tier - add all premium features
UPDATE membership_tiers
SET 
  features = '[
    "Unlimited Access Prompt",
    "E-Learning",
    "Basic Support",
    "Free Group Telegram",
    "My Gallerix - Create your collection",
    "Contributor Access - Submit prompts",
    "Affiliate Program - Earn commissions",
    "All Features Updated",
    "Cancel Anytime"
  ]'::jsonb,
  description = 'Full access with premium features'
WHERE slug = 'basic';

-- Update Premium tier - add all premium features
UPDATE membership_tiers
SET 
  features = '[
    "Unlimited Access Prompt",
    "E-Learning",
    "Priority Support",
    "Free Group Telegram",
    "My Gallerix - Create your collection",
    "Contributor Access - Submit prompts",
    "Affiliate Program - Earn commissions",
    "All Features Updated",
    "Lifetime Access"
  ]'::jsonb,
  description = 'One-time payment for lifetime premium access'
WHERE slug = 'premium';
/*
  # Create Premium Features System
  
  1. New Tables
    - `affiliate_referrals`
      - Tracks referral codes, clicks, signups, and conversions
      - Links referrer to referred user
      - Tracks commission earnings and payout status
    
    - `user_galleries`
      - Stores user's custom prompt collections (My Gallerix)
      - Supports public/private galleries with custom themes
      - Tracks views, likes, and featured status
    
    - `prompt_submissions`
      - Stores user-submitted prompts awaiting approval (Contributor)
      - Includes review status, feedback, and approval workflow
      - Links approved submissions to main prompts table
  
  2. Updates to Existing Tables
    - Add `referral_code` to user_profiles (unique code per user)
    - Add `referred_by` to user_profiles (track who referred them)
    - Add `contributor_points` to user_profiles (gamification)
  
  3. Security
    - Enable RLS on all new tables
    - Users can only manage their own galleries and submissions
    - Admins have full access to review submissions and manage features
    - Referral data is protected but viewable by referrer
  
  4. Indexes
    - Add indexes for performance on frequently queried fields
*/

-- Add referral tracking fields to user_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'referral_code'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN referral_code text UNIQUE;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'referred_by'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN referred_by uuid REFERENCES auth.users(id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'contributor_points'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN contributor_points integer DEFAULT 0;
  END IF;
END $$;

-- Create affiliate_referrals table
CREATE TABLE IF NOT EXISTS affiliate_referrals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  referral_code text NOT NULL,
  click_count integer DEFAULT 0,
  signup_completed boolean DEFAULT false,
  subscription_created boolean DEFAULT false,
  commission_amount numeric(10,2) DEFAULT 0.00,
  commission_paid boolean DEFAULT false,
  payout_date timestamptz,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'completed', 'cancelled')),
  metadata jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create user_galleries table
CREATE TABLE IF NOT EXISTS user_galleries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  name text NOT NULL,
  description text,
  slug text UNIQUE NOT NULL,
  cover_image_url text,
  theme text DEFAULT 'default',
  is_public boolean DEFAULT false,
  is_featured boolean DEFAULT false,
  view_count integer DEFAULT 0,
  like_count integer DEFAULT 0,
  prompt_count integer DEFAULT 0,
  order_index integer DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create gallery_items table to store prompts in galleries
CREATE TABLE IF NOT EXISTS gallery_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gallery_id uuid REFERENCES user_galleries(id) ON DELETE CASCADE,
  prompt_id uuid REFERENCES prompts(id) ON DELETE CASCADE,
  order_index integer DEFAULT 0,
  notes text,
  added_at timestamptz DEFAULT now(),
  UNIQUE(gallery_id, prompt_id)
);

-- Create prompt_submissions table
CREATE TABLE IF NOT EXISTS prompt_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  title text NOT NULL,
  content text NOT NULL,
  category text NOT NULL DEFAULT 'General',
  tags text[] DEFAULT '{}',
  image_url text,
  image_path text,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'revision_requested')),
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  review_notes text,
  approved_prompt_id uuid REFERENCES prompts(id),
  rejection_reason text,
  revision_notes text,
  submission_count integer DEFAULT 1,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create gallery_likes table
CREATE TABLE IF NOT EXISTS gallery_likes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  gallery_id uuid REFERENCES user_galleries(id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now(),
  UNIQUE(gallery_id, user_id)
);

-- Enable RLS
ALTER TABLE affiliate_referrals ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_galleries ENABLE ROW LEVEL SECURITY;
ALTER TABLE gallery_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE prompt_submissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE gallery_likes ENABLE ROW LEVEL SECURITY;

-- RLS Policies for affiliate_referrals
CREATE POLICY "Users can view their own referral data"
  ON affiliate_referrals FOR SELECT
  TO authenticated
  USING (referrer_id = auth.uid());

CREATE POLICY "Admins can view all referral data"
  ON affiliate_referrals FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "System can insert referral records"
  ON affiliate_referrals FOR INSERT
  TO authenticated
  WITH CHECK (true);

CREATE POLICY "Admins can update referral data"
  ON affiliate_referrals FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- RLS Policies for user_galleries
CREATE POLICY "Users can view public galleries"
  ON user_galleries FOR SELECT
  TO authenticated
  USING (is_public = true OR user_id = auth.uid());

CREATE POLICY "Users can create their own galleries"
  ON user_galleries FOR INSERT
  TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Users can update their own galleries"
  ON user_galleries FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Users can delete their own galleries"
  ON user_galleries FOR DELETE
  TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY "Admins can manage all galleries"
  ON user_galleries FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- RLS Policies for gallery_items
CREATE POLICY "Users can view items in accessible galleries"
  ON gallery_items FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM user_galleries
      WHERE user_galleries.id = gallery_items.gallery_id
      AND (user_galleries.is_public = true OR user_galleries.user_id = auth.uid())
    )
  );

CREATE POLICY "Users can manage items in their galleries"
  ON gallery_items FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM user_galleries
      WHERE user_galleries.id = gallery_items.gallery_id
      AND user_galleries.user_id = auth.uid()
    )
  );

-- RLS Policies for prompt_submissions
CREATE POLICY "Users can view their own submissions"
  ON prompt_submissions FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

CREATE POLICY "Users can create submissions"
  ON prompt_submissions FOR INSERT
  TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Users can update their pending submissions"
  ON prompt_submissions FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid() AND status = 'pending')
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Admins can view all submissions"
  ON prompt_submissions FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update all submissions"
  ON prompt_submissions FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- RLS Policies for gallery_likes
CREATE POLICY "Users can view likes on accessible galleries"
  ON gallery_likes FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM user_galleries
      WHERE user_galleries.id = gallery_likes.gallery_id
      AND (user_galleries.is_public = true OR user_galleries.user_id = auth.uid())
    )
  );

CREATE POLICY "Users can like galleries"
  ON gallery_likes FOR INSERT
  TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY "Users can unlike galleries"
  ON gallery_likes FOR DELETE
  TO authenticated
  USING (user_id = auth.uid());

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_affiliate_referrals_referrer_id ON affiliate_referrals(referrer_id);
CREATE INDEX IF NOT EXISTS idx_affiliate_referrals_referred_user_id ON affiliate_referrals(referred_user_id);
CREATE INDEX IF NOT EXISTS idx_affiliate_referrals_referral_code ON affiliate_referrals(referral_code);
CREATE INDEX IF NOT EXISTS idx_user_galleries_user_id ON user_galleries(user_id);
CREATE INDEX IF NOT EXISTS idx_user_galleries_slug ON user_galleries(slug);
CREATE INDEX IF NOT EXISTS idx_user_galleries_is_public ON user_galleries(is_public);
CREATE INDEX IF NOT EXISTS idx_gallery_items_gallery_id ON gallery_items(gallery_id);
CREATE INDEX IF NOT EXISTS idx_gallery_items_prompt_id ON gallery_items(prompt_id);
CREATE INDEX IF NOT EXISTS idx_prompt_submissions_user_id ON prompt_submissions(user_id);
CREATE INDEX IF NOT EXISTS idx_prompt_submissions_status ON prompt_submissions(status);
CREATE INDEX IF NOT EXISTS idx_gallery_likes_gallery_id ON gallery_likes(gallery_id);
CREATE INDEX IF NOT EXISTS idx_gallery_likes_user_id ON gallery_likes(user_id);

-- Create function to generate unique referral code
CREATE OR REPLACE FUNCTION generate_referral_code()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_code text;
  v_exists boolean;
BEGIN
  LOOP
    -- Generate 8-character alphanumeric code
    v_code := upper(substring(md5(random()::text || clock_timestamp()::text) from 1 for 8));
    
    -- Check if code already exists
    SELECT EXISTS(SELECT 1 FROM user_profiles WHERE referral_code = v_code) INTO v_exists;
    
    EXIT WHEN NOT v_exists;
  END LOOP;
  
  RETURN v_code;
END;
$$;

-- Create trigger to auto-generate referral codes for existing users
CREATE OR REPLACE FUNCTION auto_generate_referral_code()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.referral_code IS NULL THEN
    NEW.referral_code := generate_referral_code();
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_auto_generate_referral_code
BEFORE INSERT OR UPDATE ON user_profiles
FOR EACH ROW
EXECUTE FUNCTION auto_generate_referral_code();

-- Generate referral codes for existing users
UPDATE user_profiles
SET referral_code = generate_referral_code()
WHERE referral_code IS NULL;
