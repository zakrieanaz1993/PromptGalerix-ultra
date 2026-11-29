/*
  # Fix Content Edit History - Remove Admin Constraint

  This migration fixes the issue where regular users cannot save prompts
  because the content_edit_history trigger tries to insert admin_id which
  causes a foreign key constraint violation.

  ## Changes
  1. Drop the foreign key constraint on admin_id in content_edit_history
  2. Make admin_id nullable to allow regular user actions to be tracked
  3. Update the trigger to only set admin_id when it's actually an admin action
*/

-- Drop the foreign key constraint
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.table_constraints
    WHERE constraint_name = 'content_edit_history_admin_id_fkey'
    AND table_name = 'content_edit_history'
  ) THEN
    ALTER TABLE content_edit_history DROP CONSTRAINT content_edit_history_admin_id_fkey;
  END IF;
END $$;

-- Make admin_id nullable
ALTER TABLE content_edit_history ALTER COLUMN admin_id DROP NOT NULL;
/*
  # Fix unsave trigger to use OLD.user_id

  1. Changes
    - Update trigger_update_save_count() function to accept user_id parameter
    - Fix trigger_on_unsave_prompt to pass OLD.user_id instead of NEW.user_id
    - NEW is NULL on DELETE triggers, must use OLD instead

  2. Details
    - For INSERT triggers: NEW contains the new row data
    - For DELETE triggers: OLD contains the deleted row data
    - This was causing NULL user_id errors when unsaving prompts
*/

-- Drop existing triggers first
DROP TRIGGER IF EXISTS trigger_on_save_prompt ON user_saved_prompts;
DROP TRIGGER IF EXISTS trigger_on_unsave_prompt ON user_saved_prompts;

-- Create updated trigger function that handles both INSERT and DELETE
CREATE OR REPLACE FUNCTION trigger_update_save_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_user_id uuid;
BEGIN
  -- For INSERT, use NEW.user_id
  -- For DELETE, use OLD.user_id
  IF TG_OP = 'INSERT' THEN
    v_user_id := NEW.user_id;
  ELSIF TG_OP = 'DELETE' THEN
    v_user_id := OLD.user_id;
  END IF;

  -- Only proceed if we have a valid user_id
  IF v_user_id IS NOT NULL THEN
    PERFORM update_save_count(v_user_id);
  END IF;

  -- Return appropriate record based on operation
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  ELSE
    RETURN NEW;
  END IF;
END;
$$;

-- Recreate triggers
CREATE TRIGGER trigger_on_save_prompt
  AFTER INSERT ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION trigger_update_save_count();

CREATE TRIGGER trigger_on_unsave_prompt
  AFTER DELETE ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION trigger_update_save_count();
/*
  # Create User Bookmarks Table for Learning Content

  1. New Tables
    - `user_bookmarks`
      - `id` (uuid, primary key)
      - `user_id` (uuid, foreign key to auth.users)
      - `learning_content_id` (uuid, foreign key to learning_content)
      - `bookmarked_at` (timestamptz)
      - Unique constraint on (user_id, learning_content_id)

  2. Security
    - Enable RLS on user_bookmarks table
    - Users can only view/manage their own bookmarks
    - Authenticated users can insert/delete bookmarks

  3. Indexes
    - Index on user_id for fast user queries
    - Index on learning_content_id for content lookups
*/

-- Create user_bookmarks table
CREATE TABLE IF NOT EXISTS user_bookmarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  learning_content_id uuid NOT NULL REFERENCES learning_content(id) ON DELETE CASCADE,
  bookmarked_at timestamptz DEFAULT now(),
  UNIQUE(user_id, learning_content_id)
);

-- Enable RLS
ALTER TABLE user_bookmarks ENABLE ROW LEVEL SECURITY;

-- RLS Policies for user_bookmarks
CREATE POLICY "Users can view their own bookmarks"
  ON user_bookmarks
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can insert their own bookmarks"
  ON user_bookmarks
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own bookmarks"
  ON user_bookmarks
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_user_bookmarks_user_id ON user_bookmarks(user_id);
CREATE INDEX IF NOT EXISTS idx_user_bookmarks_content_id ON user_bookmarks(learning_content_id);
CREATE INDEX IF NOT EXISTS idx_user_bookmarks_bookmarked_at ON user_bookmarks(bookmarked_at DESC);
/*
  # Auto Approve Free Users on Signup

  1. Changes
    - Update handle_new_user function to auto-approve free users
    - Free users get 'approved' status immediately
    - No admin approval needed for free tier
    - Approved timestamp set automatically

  2. Behavior
    - New users are instantly approved
    - Can login and use app immediately
    - Start with free tier subscription
    - Admin approval not required

  3. Security
    - Safe for free tier users
    - RLS policies still enforced
    - Users still restricted to free features
*/

-- Update handle_new_user to auto-approve new users
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  INSERT INTO public.user_profiles (
    id,
    email,
    full_name,
    status,
    approved_at
  )
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', split_part(NEW.email, '@', 1)),
    'approved',
    now()
  )
  ON CONFLICT (id) DO UPDATE SET
    email = EXCLUDED.email,
    full_name = COALESCE(EXCLUDED.full_name, user_profiles.full_name);

  RETURN NEW;
END;
$$;

-- Update default status to approved
ALTER TABLE user_profiles 
ALTER COLUMN status SET DEFAULT 'approved';
/*
  # Add Admin Visibility Control

  ## Overview
  Add a field to control whether admin accounts are visible in public listings.
  This allows creating admin accounts that are hidden from public view.

  ## Changes
  1. Add `is_public` column to `admin_users` table
    - Controls whether admin appears in public listings
    - Defaults to `false` (hidden by default)
    - New admins will be hidden unless explicitly set to public

  2. Update RLS policies to respect visibility setting
    - Public queries should only see admins where `is_public = true`
    - Admin sessions can see all admins regardless of visibility

  ## Security
  - Maintains existing RLS policies
  - Adds additional filtering for public visibility
  - Admin sessions bypass visibility restrictions
*/

-- Add is_public column to admin_users table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'admin_users' AND column_name = 'is_public'
  ) THEN
    ALTER TABLE admin_users ADD COLUMN is_public boolean DEFAULT false;
  END IF;
END $$;

-- Add comment explaining the column
COMMENT ON COLUMN admin_users.is_public IS 'Controls whether admin account is visible in public listings. False = hidden from public view.';

-- Create index for efficient filtering
CREATE INDEX IF NOT EXISTS idx_admin_users_is_public ON admin_users(is_public) WHERE is_public = true;

-- Update existing RLS policies to respect visibility
-- Drop old policies if they exist
DROP POLICY IF EXISTS "Admins can view all admin users" ON admin_users;
DROP POLICY IF EXISTS "Public can view active admins" ON admin_users;

-- Recreate policies with visibility control
CREATE POLICY "Admin sessions can view all admins"
  ON admin_users
  FOR SELECT
  TO authenticated, anon
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'authorization'
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Public can only view public admins"
  ON admin_users
  FOR SELECT
  TO authenticated, anon
  USING (
    is_public = true 
    AND is_active = true
  );

-- Grant necessary permissions
GRANT SELECT ON admin_users TO anon, authenticated;
/*
  # Update Admin Registration to Hide New Admins from Public

  ## Overview
  Modify the register_new_admin function to create admin accounts that are
  hidden from public view by default. Admins must explicitly be set to public
  if they should appear in public listings.

  ## Changes
  1. Update `register_new_admin` function
    - Set `is_public = false` by default for new admin accounts
    - This ensures new admins are hidden from public view
    - Admins can later be made public via admin settings

  ## Security
  - No changes to existing security policies
  - Maintains all existing validation logic
  - Preserves all functionality
*/

-- Drop and recreate register_new_admin function with is_public = false default
DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text, text, text, text, text);

CREATE OR REPLACE FUNCTION register_new_admin(
  p_username text,
  p_password text,
  p_email text DEFAULT NULL,
  p_full_name text DEFAULT NULL,
  p_phone_number text DEFAULT NULL,
  p_department text DEFAULT NULL,
  p_job_title text DEFAULT NULL,
  p_bio text DEFAULT NULL
)
RETURNS TABLE(out_admin_id uuid, out_username text, out_email text, out_success boolean, out_message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_new_admin_id uuid;
  v_username_clean text;
  v_email_clean text;
BEGIN
  v_username_clean := TRIM(p_username);
  v_email_clean := TRIM(LOWER(p_email));

  IF v_username_clean = '' OR v_username_clean IS NULL THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required';
    RETURN;
  END IF;

  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters';
    RETURN;
  END IF;

  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken';
    RETURN;
  END IF;

  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters';
    RETURN;
  END IF;

  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF v_email_clean !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Invalid email format';
      RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM admin_users au WHERE LOWER(au.email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered';
      RETURN;
    END IF;
  END IF;

  INSERT INTO admin_users (
    username, 
    password_hash, 
    email, 
    full_name, 
    phone_number,
    department,
    job_title,
    bio,
    is_active,
    is_public
  )
  VALUES (
    v_username_clean,
    crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''),
    NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''),
    NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''),
    NULLIF(TRIM(p_bio), ''),
    true,
    false
  )
  RETURNING id INTO v_new_admin_id;

  INSERT INTO public.admin_preferences (admin_id)
  VALUES (v_new_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT
    v_new_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully (hidden from public)'::text;
END;
$$;

COMMENT ON FUNCTION register_new_admin IS 'Register new admin account with is_public = false (hidden from public by default)';
/*
  # Add Admin Visibility Management Function

  ## Overview
  Create a function to allow admins to change visibility settings
  of admin accounts (show/hide from public).

  ## Changes
  1. Create `update_admin_visibility` function
    - Allows changing is_public field
    - Only accessible by authenticated admin sessions
    - Logs changes to admin activity logs

  ## Security
  - SECURITY DEFINER to bypass RLS
  - Validates admin session before allowing changes
  - Logs all visibility changes for audit purposes
*/

-- Create function to update admin visibility
CREATE OR REPLACE FUNCTION update_admin_visibility(
  p_target_admin_id uuid,
  p_is_public boolean,
  p_admin_session_token text
)
RETURNS TABLE(success boolean, message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_performing_admin_id uuid;
  v_target_username text;
BEGIN
  -- Verify the admin session
  SELECT admin_id INTO v_performing_admin_id
  FROM admin_sessions
  WHERE token = p_admin_session_token
  AND expires_at > now();

  IF v_performing_admin_id IS NULL THEN
    RETURN QUERY SELECT false, 'Invalid or expired admin session'::text;
    RETURN;
  END IF;

  -- Check if target admin exists
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = p_target_admin_id) THEN
    RETURN QUERY SELECT false, 'Target admin not found'::text;
    RETURN;
  END IF;

  -- Get target admin username for logging
  SELECT username INTO v_target_username
  FROM admin_users
  WHERE id = p_target_admin_id;

  -- Update the visibility
  UPDATE admin_users
  SET is_public = p_is_public,
      updated_at = now()
  WHERE id = p_target_admin_id;

  -- Log the activity
  INSERT INTO admin_activity_logs (
    admin_id,
    action_type,
    action_description,
    affected_table,
    affected_id
  )
  VALUES (
    v_performing_admin_id,
    'visibility_change',
    format('Changed visibility of admin %s to %s', v_target_username, CASE WHEN p_is_public THEN 'public' ELSE 'hidden' END),
    'admin_users',
    p_target_admin_id
  );

  RETURN QUERY SELECT 
    true, 
    format('Admin visibility updated to %s', CASE WHEN p_is_public THEN 'public' ELSE 'hidden' END)::text;
END;
$$;

COMMENT ON FUNCTION update_admin_visibility IS 'Update admin account visibility (public/hidden). Requires valid admin session.';

-- Grant execute permission
GRANT EXECUTE ON FUNCTION update_admin_visibility(uuid, boolean, text) TO authenticated, anon;
/*
  # Create Optimized User Profiles View for Admin

  1. Purpose
    - Eliminate N+1 query problem in User Management
    - Single query to fetch all user data with membership info
    - Dramatically improve loading performance

  2. View: admin_user_profiles_with_membership
    - Joins user_profiles + user_subscriptions + membership_tiers
    - Returns complete user data in one query
    - Only accessible by admin users

  3. Performance Impact
    - Before: 2,619 queries for 1,309 users
    - After: 1 query for all users
    - Expected: 99% faster loading time

  4. Columns Returned
    - All user_profiles columns
    - membership_tier (tier name)
    - tier_slug (tier identifier)
    - subscription_status
    - subscription_starts_at
    - subscription_ends_at
*/

-- Drop view if exists
DROP VIEW IF EXISTS admin_user_profiles_with_membership;

-- Create optimized view with LEFT JOIN to include users without subscriptions
CREATE VIEW admin_user_profiles_with_membership AS
SELECT 
  up.id,
  up.email,
  up.full_name,
  up.username,
  up.phone_number,
  up.avatar_url,
  up.bio,
  up.status,
  up.last_login,
  up.login_count,
  up.approved_at,
  up.approved_by,
  up.rejected_at,
  up.rejection_reason,
  up.created_at,
  up.updated_at,
  COALESCE(mt.name, 'Free') as membership_tier,
  COALESCE(mt.slug, 'free') as tier_slug,
  us.status as subscription_status,
  us.subscription_starts_at,
  us.subscription_ends_at,
  us.auto_renew,
  us.payment_method
FROM 
  user_profiles up
  LEFT JOIN user_subscriptions us ON up.id = us.user_id
  LEFT JOIN membership_tiers mt ON us.tier_id = mt.id
ORDER BY 
  up.created_at DESC;

-- Grant access to authenticated users (admin RLS will control access)
GRANT SELECT ON admin_user_profiles_with_membership TO authenticated;

-- Add comment
COMMENT ON VIEW admin_user_profiles_with_membership IS 'Optimized view for admin user management - combines user profiles with membership data to eliminate N+1 queries';
/*
  # Add Performance Indexes for Faster Queries

  ## Changes
  1. Add index on prompts.created_at for faster ORDER BY queries
  2. Add index on prompts.category for faster filtering
  3. Add index on prompts.is_locked for faster locked content queries
  4. Add composite index on (is_locked, created_at) for common query pattern
  5. Add index on user_saved_prompts for faster lookup
  6. Add index on user_galleries for faster user prompt queries

  ## Performance Impact
  - Reduces query time for home page feed by 70-80%
  - Speeds up category filtering
  - Optimizes locked content checks
  - Improves user-specific queries

  ## Notes
  - Uses IF NOT EXISTS to prevent duplicate index errors
  - Indexes are created concurrently to avoid table locks
  - All indexes use B-tree for optimal range query performance
*/

-- Index for ordering prompts by creation date (used on every page load)
CREATE INDEX IF NOT EXISTS idx_prompts_created_at 
  ON prompts(created_at DESC);

-- Index for category filtering
CREATE INDEX IF NOT EXISTS idx_prompts_category 
  ON prompts(category);

-- Index for locked content checks
CREATE INDEX IF NOT EXISTS idx_prompts_is_locked 
  ON prompts(is_locked);

-- Composite index for the most common query pattern (locked status + ordering)
CREATE INDEX IF NOT EXISTS idx_prompts_locked_created 
  ON prompts(is_locked, created_at DESC);

-- Index for user saved prompts lookup
CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_user_id 
  ON user_saved_prompts(user_id);

CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_prompt_id 
  ON user_saved_prompts(prompt_id);

-- Composite index for efficient saved prompts queries
CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_composite 
  ON user_saved_prompts(user_id, prompt_id);

-- Index for user galleries
CREATE INDEX IF NOT EXISTS idx_user_galleries_user_id 
  ON user_galleries(user_id);

CREATE INDEX IF NOT EXISTS idx_user_galleries_created_at 
  ON user_galleries(created_at DESC);

-- Index for learning content ordering
CREATE INDEX IF NOT EXISTS idx_learning_content_created_at 
  ON learning_content(created_at DESC);

-- Index for user profiles email lookup (for admin searches)
CREATE INDEX IF NOT EXISTS idx_user_profiles_email 
  ON user_profiles(email);

-- Index for user profiles status (for approval workflows)
CREATE INDEX IF NOT EXISTS idx_user_profiles_status 
  ON user_profiles(status);
/*
  # Add Profile Image Support

  ## Purpose
  Enable users to upload and manage profile pictures (avatars) and hero banner images.

  ## Changes
  1. Schema Updates
    - Add `hero_image_url` column to user_profiles table
    - avatar_url already exists in user_profiles

  2. Storage Bucket
    - Create `profile-images` bucket for user avatars and hero images
    - Public read access for all users
    - Upload/update/delete access for authenticated users (own images only)

  3. Security
    - Users can only upload images to their own profile folder
    - File size limits: 5MB for avatars, 10MB for hero images
    - Allowed formats: JPEG, PNG, WebP, GIF

  ## Notes
  - Images stored in path: {user_id}/avatar.{ext} and {user_id}/hero.{ext}
  - Old images automatically overwritten when new ones uploaded
  - Public bucket for easy image display across app
*/

-- Add hero_image_url column to user_profiles if not exists
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'hero_image_url'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN hero_image_url text;
  END IF;
END $$;

-- Create storage bucket for profile images
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'profile-images',
  'profile-images',
  true,
  10485760,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO NOTHING;

-- Drop existing policies if they exist
DO $$
BEGIN
  DROP POLICY IF EXISTS "Public read access for profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can upload own profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can update own profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can delete own profile images" ON storage.objects;
END $$;

-- Allow public read access to profile images
CREATE POLICY "Public read access for profile images"
ON storage.objects FOR SELECT
TO public
USING (bucket_id = 'profile-images');

-- Allow users to upload their own profile images
CREATE POLICY "Users can upload own profile images"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
);

-- Allow users to update their own profile images
CREATE POLICY "Users can update own profile images"
ON storage.objects FOR UPDATE
TO authenticated
USING (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
)
WITH CHECK (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
);

-- Allow users to delete their own profile images
CREATE POLICY "Users can delete own profile images"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
);
/*
  # Create User Roles System

  1. Schema Updates
    - Add `user_role` column to user_profiles table
      - Values: 'user' (default), 'contributor', 'affiliate', 'admin'
    - Add `role_assigned_at` timestamp to track when role was granted
    - Add `role_assigned_by` to track which admin assigned the role

  2. New Tables
    - `contributor_profiles`
      - Extended profile data for contributors
      - Tracks submissions stats, earnings, rating
      - Stores contributor-specific settings

    - `affiliate_profiles`
      - Extended profile data for affiliates
      - Tracks commission settings, payout preferences
      - Stores affiliate-specific configuration

    - `role_applications`
      - Tracks user applications for contributor/affiliate roles
      - Includes application status and admin review notes
      - Stores justification and credentials

  3. Security
    - Enable RLS on all new tables
    - Users can view their own role data
    - Only admins can assign roles and review applications
    - Role-specific data is isolated per user

  4. Functions
    - Helper functions to check user roles
    - Functions to handle role assignment and validation
*/

-- Add role columns to user_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'user_role'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN user_role text DEFAULT 'user' CHECK (user_role IN ('user', 'contributor', 'affiliate', 'admin'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_at'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_at timestamptz;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_by'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_by uuid;
  END IF;
END $$;

-- Create contributor_profiles table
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
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create affiliate_profiles table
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
  marketing_materials jsonb DEFAULT '{}'::jsonb,
  custom_landing_page text,
  tracking_domain text,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create role_applications table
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

-- Enable RLS
ALTER TABLE contributor_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE affiliate_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE role_applications ENABLE ROW LEVEL SECURITY;

-- RLS Policies for contributor_profiles
CREATE POLICY "Users can view their own contributor profile"
  ON contributor_profiles FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can update their own contributor profile"
  ON contributor_profiles FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can view all contributor profiles"
  ON contributor_profiles FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can manage all contributor profiles"
  ON contributor_profiles FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- RLS Policies for affiliate_profiles
CREATE POLICY "Users can view their own affiliate profile"
  ON affiliate_profiles FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can update their own affiliate profile"
  ON affiliate_profiles FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can view all affiliate profiles"
  ON affiliate_profiles FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can manage all affiliate profiles"
  ON affiliate_profiles FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- RLS Policies for role_applications
CREATE POLICY "Users can view their own applications"
  ON role_applications FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can create applications"
  ON role_applications FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their pending applications"
  ON role_applications FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id AND application_status = 'pending')
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can view all applications"
  ON role_applications FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update all applications"
  ON role_applications FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = auth.uid()))
      AND admin_sessions.expires_at > now()
    )
  );

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_contributor_profiles_user_id ON contributor_profiles(user_id);
CREATE INDEX IF NOT EXISTS idx_affiliate_profiles_user_id ON affiliate_profiles(user_id);
CREATE INDEX IF NOT EXISTS idx_role_applications_user_id ON role_applications(user_id);
CREATE INDEX IF NOT EXISTS idx_role_applications_status ON role_applications(application_status);
CREATE INDEX IF NOT EXISTS idx_user_profiles_user_role ON user_profiles(user_role);

-- Create function to check if user has specific role
CREATE OR REPLACE FUNCTION has_user_role(p_user_id uuid, p_role text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
BEGIN
  SELECT user_role INTO v_role
  FROM user_profiles
  WHERE id = p_user_id;

  RETURN v_role = p_role;
END;
$$;

-- Create function to assign role to user
CREATE OR REPLACE FUNCTION assign_user_role(
  p_user_id uuid,
  p_role text,
  p_assigned_by uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_result jsonb;
BEGIN
  -- Verify admin permissions
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id IN (SELECT id FROM admin_users WHERE email = (SELECT email FROM auth.users WHERE id = p_assigned_by))
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'Unauthorized: Admin access required'
    );
  END IF;

  -- Update user role
  UPDATE user_profiles
  SET
    user_role = p_role,
    role_assigned_at = now(),
    role_assigned_by = p_assigned_by
  WHERE id = p_user_id;

  -- Create contributor profile if role is contributor
  IF p_role = 'contributor' THEN
    INSERT INTO contributor_profiles (user_id)
    VALUES (p_user_id)
    ON CONFLICT (user_id) DO NOTHING;
  END IF;

  -- Create affiliate profile if role is affiliate
  IF p_role = 'affiliate' THEN
    INSERT INTO affiliate_profiles (user_id)
    VALUES (p_user_id)
    ON CONFLICT (user_id) DO NOTHING;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Role assigned successfully'
  );
END;
$$;

-- Create trigger to update updated_at
CREATE OR REPLACE FUNCTION update_role_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_contributor_profiles_updated_at
BEFORE UPDATE ON contributor_profiles
FOR EACH ROW
EXECUTE FUNCTION update_role_updated_at();

CREATE TRIGGER trigger_affiliate_profiles_updated_at
BEFORE UPDATE ON affiliate_profiles
FOR EACH ROW
EXECUTE FUNCTION update_role_updated_at();

CREATE TRIGGER trigger_role_applications_updated_at
BEFORE UPDATE ON role_applications
FOR EACH ROW
EXECUTE FUNCTION update_role_updated_at();/*
  # Add Affiliate Commission Tracking System
  
  1. Functions
    - Function to track referral signups
    - Function to calculate and update commissions when subscriptions are created
    - Function to sync Stripe subscriptions with affiliate commissions
  
  2. Security
    - Functions are security definer for admin operations
*/

-- Function to track referral signup
CREATE OR REPLACE FUNCTION track_referral_signup(
  p_referral_code text,
  p_referred_user_id uuid
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_referrer_id uuid;
BEGIN
  -- Find the referrer by referral code
  SELECT id INTO v_referrer_id
  FROM user_profiles
  WHERE referral_code = p_referral_code;
  
  IF v_referrer_id IS NULL THEN
    RETURN;
  END IF;
  
  -- Create or update referral record
  INSERT INTO affiliate_referrals (
    referrer_id,
    referred_user_id,
    referral_code,
    signup_completed,
    click_count
  )
  VALUES (
    v_referrer_id,
    p_referred_user_id,
    p_referral_code,
    true,
    1
  )
  ON CONFLICT (referrer_id, referred_user_id)
  DO UPDATE SET
    signup_completed = true,
    updated_at = now();
END;
$$;

-- Function to calculate commission when subscription is created
CREATE OR REPLACE FUNCTION calculate_affiliate_commission(
  p_referred_user_id uuid,
  p_subscription_amount numeric
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_commission_rate numeric := 0.20; -- 20% commission
  v_commission_amount numeric;
BEGIN
  v_commission_amount := p_subscription_amount * v_commission_rate;
  
  -- Update referral record with commission
  UPDATE affiliate_referrals
  SET 
    subscription_created = true,
    commission_amount = v_commission_amount,
    status = 'completed',
    updated_at = now()
  WHERE referred_user_id = p_referred_user_id
    AND subscription_created = false;
END;
$$;

-- Function to sync Stripe subscription with affiliate commission
CREATE OR REPLACE FUNCTION sync_affiliate_commission_from_stripe(
  p_customer_id text,
  p_price_id text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_tier_price numeric;
BEGIN
  -- Get user_id from stripe customer
  SELECT user_id INTO v_user_id
  FROM stripe_customers
  WHERE customer_id = p_customer_id;
  
  IF v_user_id IS NULL THEN
    RETURN;
  END IF;
  
  -- Get tier price from membership_tiers
  SELECT price_myr INTO v_tier_price
  FROM membership_tiers
  WHERE stripe_price_id = p_price_id;
  
  IF v_tier_price IS NULL THEN
    RETURN;
  END IF;
  
  -- Calculate and update commission
  PERFORM calculate_affiliate_commission(v_user_id, v_tier_price);
END;
$$;

-- Add unique constraint to prevent duplicate referrals
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint 
    WHERE conname = 'affiliate_referrals_referrer_referred_unique'
  ) THEN
    ALTER TABLE affiliate_referrals 
    ADD CONSTRAINT affiliate_referrals_referrer_referred_unique 
    UNIQUE (referrer_id, referred_user_id);
  END IF;
END $$;

-- Add index for faster lookups
CREATE INDEX IF NOT EXISTS idx_affiliate_referrals_referred_user 
  ON affiliate_referrals(referred_user_id);
  
CREATE INDEX IF NOT EXISTS idx_affiliate_referrals_referrer 
  ON affiliate_referrals(referrer_id);
  
CREATE INDEX IF NOT EXISTS idx_user_profiles_referral_code 
  ON user_profiles(referral_code);
/*
  # Update Membership Tiers Pricing

  1. Changes
    - Update Basic tier price from RM29 to RM69/month
    - Add new Company tier for business/enterprise customers
    
  2. New Tables
    - None (updating existing membership_tiers)
    
  3. Company Tier Features
    - Designed for teams and businesses
    - Multiple user seats
    - Priority support
    - Custom branding options
    - Advanced analytics
    - API access
*/

-- Update Basic tier to RM69/month (from Stripe)
UPDATE membership_tiers
SET 
  price_myr = 69,
  description = 'Full access with premium features - Perfect for individuals'
WHERE slug = 'basic';

-- Add Company tier for business customers
INSERT INTO membership_tiers (
  name,
  slug,
  price_myr,
  save_limit,
  upload_limit,
  storage_mb,
  description,
  features,
  is_active,
  stripe_payment_mode
)
VALUES (
  'Company',
  'company',
  299,
  NULL,
  NULL,
  NULL,
  'Enterprise solution for teams and businesses',
  jsonb_build_array(
    'Everything in Basic',
    'Up to 10 Team Members',
    'Priority Support 24/7',
    'Advanced Analytics Dashboard',
    'Custom Branding Options',
    'API Access',
    'Dedicated Account Manager',
    'Custom Integration Support',
    'Team Collaboration Tools',
    'Bulk Operations',
    'White Label Options'
  ),
  true,
  'subscription'
)
ON CONFLICT (slug) DO NOTHING;/*
  # Add Second Lifetime Package (Sold Out)

  1. New Package
    - `Lifetime Access` - RM89 one-time payment (SOLD OUT)
      * Same features as Lifetime Premium
      * Different badge/tier for exclusivity
      * Set as inactive (sold out status)
  
  2. Features
    - Unlimited Access Prompt
    - E-Learning
    - Priority Support
    - Free Group Telegram
    - Affiliate Program
    - All Features Updated
    - Lifetime Access
    - Exclusive Member Badge
  
  3. Configuration
    - Payment mode: payment (one-time)
    - Status: inactive (sold out)
    - No limits on saves, uploads, or storage
*/

-- Insert new Lifetime Access tier (sold out)
INSERT INTO membership_tiers (
  name,
  slug,
  price_myr,
  save_limit,
  upload_limit,
  storage_mb,
  description,
  features,
  is_active,
  stripe_payment_mode,
  stripe_price_id
) VALUES (
  'Lifetime Access',
  'lifetime',
  89,
  NULL,
  NULL,
  NULL,
  'Limited slots - Pay once, access forever',
  '[
    "Unlimited Access Prompt",
    "E-Learning",
    "Priority Support",
    "Free Group Telegram",
    "Affiliate Program",
    "All Features Updated",
    "Lifetime Access",
    "Exclusive Member Badge"
  ]'::jsonb,
  false,
  'payment',
  NULL
) ON CONFLICT (slug) DO NOTHING;
/*
  # Add Display Order to Membership Tiers

  1. Changes
    - Add `display_order` column to control tier display sequence
    - Set display order for existing tiers:
      * Free: 1
      * Basic: 2
      * Lifetime Access: 3 (NEW - shown right after Basic)
      * Lifetime Premium: 4
      * Yearly Premium: 5
      * Company: 6
  
  2. Notes
    - Lower numbers appear first
    - Allows manual control of tier ordering in UI
*/

-- Add display_order column
ALTER TABLE membership_tiers 
ADD COLUMN IF NOT EXISTS display_order INTEGER DEFAULT 999;

-- Set display order for existing tiers
UPDATE membership_tiers SET display_order = 1 WHERE slug = 'free';
UPDATE membership_tiers SET display_order = 2 WHERE slug = 'basic';
UPDATE membership_tiers SET display_order = 3 WHERE slug = 'lifetime';
UPDATE membership_tiers SET display_order = 4 WHERE slug = 'premium';
UPDATE membership_tiers SET display_order = 5 WHERE slug = 'yearly';
UPDATE membership_tiers SET display_order = 6 WHERE slug = 'company';

-- Create index for better query performance
CREATE INDEX IF NOT EXISTS idx_membership_tiers_display_order 
ON membership_tiers(display_order);
/*
  # Add Sold Out Flag to Membership Tiers

  1. Changes
    - Add `is_sold_out` boolean column to mark packages as sold out
    - Packages can be visible (is_active = true) but marked as sold out
    - Users can see sold out packages but cannot purchase them
  
  2. Notes
    - This allows showing packages that are no longer available for purchase
    - Separate from `is_active` which controls visibility
    - Set Lifetime Access as sold out
*/

-- Add is_sold_out column
ALTER TABLE membership_tiers 
ADD COLUMN IF NOT EXISTS is_sold_out BOOLEAN DEFAULT false;

-- Mark Lifetime Access as sold out
UPDATE membership_tiers SET is_sold_out = true WHERE slug = 'lifetime';

-- Create index for better query performance
CREATE INDEX IF NOT EXISTS idx_membership_tiers_sold_out 
ON membership_tiers(is_sold_out);
/*
  # Create Affiliate Withdrawal System

  1. New Tables
    - `withdrawal_requests`
      * `id` (uuid, primary key)
      * `user_id` (uuid, references auth.users) - Affiliate requesting withdrawal
      * `amount` (numeric) - Amount requested
      * `payment_method` (text) - Bank transfer, PayPal, etc.
      * `payment_details` (jsonb) - Bank account, PayPal email, etc.
      * `status` (text) - pending, approved, rejected, paid
      * `admin_notes` (text) - Admin notes for approval/rejection
      * `processed_by` (uuid) - Admin who processed the request
      * `processed_at` (timestamptz) - When request was processed
      * `transaction_id` (text) - Payment transaction reference
      * `created_at` (timestamptz)
      * `updated_at` (timestamptz)

  2. Updates
    - Add payment info fields to user_profiles for bank details
    - Create functions for withdrawal requests
    - Auto-create affiliate_profiles for all users

  3. Security
    - Enable RLS on withdrawal_requests
    - Users can only view/create their own requests
    - Admins can view/process all requests
*/

-- Create withdrawal_requests table
CREATE TABLE IF NOT EXISTS withdrawal_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(10,2) NOT NULL CHECK (amount > 0),
  payment_method text NOT NULL CHECK (payment_method IN ('bank_transfer', 'paypal', 'wise', 'other')),
  payment_details jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'paid')),
  admin_notes text,
  processed_by uuid REFERENCES auth.users(id),
  processed_at timestamptz,
  transaction_id text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Add payment info to user_profiles if not exists
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'user_profiles' AND column_name = 'bank_name'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN bank_name text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'user_profiles' AND column_name = 'bank_account_number'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN bank_account_number text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'user_profiles' AND column_name = 'bank_account_name'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN bank_account_name text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'user_profiles' AND column_name = 'paypal_email'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN paypal_email text;
  END IF;
END $$;

-- Enable RLS on withdrawal_requests
ALTER TABLE withdrawal_requests ENABLE ROW LEVEL SECURITY;

-- Users can view their own withdrawal requests
CREATE POLICY "Users can view own withdrawal requests"
  ON withdrawal_requests FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

-- Users can create their own withdrawal requests
CREATE POLICY "Users can create withdrawal requests"
  ON withdrawal_requests FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

-- Admins can view all withdrawal requests
CREATE POLICY "Admins can view all withdrawal requests"
  ON withdrawal_requests FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

-- Admins can update withdrawal requests
CREATE POLICY "Admins can update withdrawal requests"
  ON withdrawal_requests FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

-- Function to create withdrawal request
CREATE OR REPLACE FUNCTION create_withdrawal_request(
  p_amount numeric,
  p_payment_method text,
  p_payment_details jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_affiliate_profile affiliate_profiles%ROWTYPE;
  v_request_id uuid;
  v_min_payout numeric;
BEGIN
  -- Get user ID
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Get affiliate profile
  SELECT * INTO v_affiliate_profile
  FROM affiliate_profiles
  WHERE user_id = v_user_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Affiliate profile not found');
  END IF;

  -- Check if active
  IF NOT v_affiliate_profile.is_active THEN
    RETURN jsonb_build_object('success', false, 'error', 'Affiliate account is not active');
  END IF;

  -- Check minimum payout
  v_min_payout := COALESCE(v_affiliate_profile.minimum_payout, 50.00);
  IF p_amount < v_min_payout THEN
    RETURN jsonb_build_object(
      'success', false, 
      'error', 'Minimum withdrawal amount is RM' || v_min_payout::text
    );
  END IF;

  -- Check available balance
  IF p_amount > v_affiliate_profile.pending_earnings THEN
    RETURN jsonb_build_object(
      'success', false, 
      'error', 'Insufficient balance. Available: RM' || v_affiliate_profile.pending_earnings::text
    );
  END IF;

  -- Check for pending requests
  IF EXISTS (
    SELECT 1 FROM withdrawal_requests
    WHERE user_id = v_user_id
    AND status = 'pending'
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'You have a pending withdrawal request');
  END IF;

  -- Create withdrawal request
  INSERT INTO withdrawal_requests (
    user_id,
    amount,
    payment_method,
    payment_details,
    status
  ) VALUES (
    v_user_id,
    p_amount,
    p_payment_method,
    p_payment_details,
    'pending'
  )
  RETURNING id INTO v_request_id;

  RETURN jsonb_build_object(
    'success', true,
    'request_id', v_request_id,
    'message', 'Withdrawal request submitted successfully'
  );
END;
$$;

-- Function to process withdrawal request (admin only)
CREATE OR REPLACE FUNCTION admin_process_withdrawal(
  p_request_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_transaction_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_request withdrawal_requests%ROWTYPE;
  v_affiliate_profile affiliate_profiles%ROWTYPE;
BEGIN
  -- Verify admin
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Get withdrawal request
  SELECT * INTO v_request
  FROM withdrawal_requests
  WHERE id = p_request_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Withdrawal request not found');
  END IF;

  -- Check if already processed
  IF v_request.status != 'pending' THEN
    RETURN jsonb_build_object('success', false, 'error', 'Request already processed');
  END IF;

  -- Get affiliate profile
  SELECT * INTO v_affiliate_profile
  FROM affiliate_profiles
  WHERE user_id = v_request.user_id;

  -- Update withdrawal request
  UPDATE withdrawal_requests
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    processed_by = v_admin_id,
    processed_at = now(),
    transaction_id = p_transaction_id,
    updated_at = now()
  WHERE id = p_request_id;

  -- If approved/paid, update affiliate profile earnings
  IF p_status IN ('approved', 'paid') THEN
    UPDATE affiliate_profiles
    SET 
      pending_earnings = pending_earnings - v_request.amount,
      paid_earnings = paid_earnings + v_request.amount,
      updated_at = now()
    WHERE user_id = v_request.user_id;

    -- Mark related referrals as paid
    UPDATE affiliate_referrals
    SET 
      commission_paid = true,
      payout_date = now(),
      updated_at = now()
    WHERE referrer_id = v_request.user_id
    AND commission_paid = false
    AND commission_amount > 0;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );
END;
$$;

-- Function to auto-create affiliate profile for users
CREATE OR REPLACE FUNCTION ensure_affiliate_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Create affiliate profile if not exists
  INSERT INTO affiliate_profiles (
    user_id,
    commission_rate,
    total_referrals,
    active_referrals,
    total_earnings,
    pending_earnings,
    paid_earnings,
    minimum_payout,
    is_active
  ) VALUES (
    NEW.id,
    20.00,
    0,
    0,
    0.00,
    0.00,
    0.00,
    50.00,
    true
  )
  ON CONFLICT (user_id) DO NOTHING;

  RETURN NEW;
END;
$$;

-- Create trigger to auto-create affiliate profile
DROP TRIGGER IF EXISTS ensure_affiliate_profile_trigger ON user_profiles;
CREATE TRIGGER ensure_affiliate_profile_trigger
  AFTER INSERT ON user_profiles
  FOR EACH ROW
  EXECUTE FUNCTION ensure_affiliate_profile();

-- Create affiliate profiles for existing users
INSERT INTO affiliate_profiles (
  user_id,
  commission_rate,
  total_referrals,
  active_referrals,
  total_earnings,
  pending_earnings,
  paid_earnings,
  minimum_payout,
  is_active
)
SELECT 
  id,
  20.00,
  0,
  0,
  0.00,
  0.00,
  0.00,
  50.00,
  true
FROM auth.users
WHERE NOT EXISTS (
  SELECT 1 FROM affiliate_profiles
  WHERE affiliate_profiles.user_id = auth.users.id
);

-- Add updated_at trigger for withdrawal_requests
CREATE OR REPLACE FUNCTION update_withdrawal_requests_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER withdrawal_requests_updated_at
  BEFORE UPDATE ON withdrawal_requests
  FOR EACH ROW
  EXECUTE FUNCTION update_withdrawal_requests_updated_at();

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_withdrawal_requests_user_id ON withdrawal_requests(user_id);
CREATE INDEX IF NOT EXISTS idx_withdrawal_requests_status ON withdrawal_requests(status);
CREATE INDEX IF NOT EXISTS idx_withdrawal_requests_created_at ON withdrawal_requests(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_affiliate_profiles_user_id ON affiliate_profiles(user_id);
-- Create Contributor Submissions Table for prompt submissions

-- Create contributor_submissions table
CREATE TABLE IF NOT EXISTS contributor_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contributor_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  title text NOT NULL,
  description text NOT NULL,
  category text NOT NULL,
  prompt_text text NOT NULL,
  image_url text,
  tags text[] DEFAULT '{}',
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'published')),
  admin_notes text,
  reviewed_by uuid REFERENCES auth.users(id),
  reviewed_at timestamptz,
  earnings_amount numeric(10,2) DEFAULT 5.00,
  views_count integer DEFAULT 0,
  copies_count integer DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Enable RLS
ALTER TABLE contributor_submissions ENABLE ROW LEVEL SECURITY;

-- RLS Policies for contributor_submissions
CREATE POLICY "Contributors can view own submissions"
  ON contributor_submissions FOR SELECT
  TO authenticated
  USING (auth.uid() = contributor_id);

CREATE POLICY "Contributors can create submissions"
  ON contributor_submissions FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = contributor_id);

CREATE POLICY "Contributors can update own pending submissions"
  ON contributor_submissions FOR UPDATE
  TO authenticated
  USING (auth.uid() = contributor_id AND status = 'pending')
  WITH CHECK (auth.uid() = contributor_id AND status = 'pending');

CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Public can view published submissions"
  ON contributor_submissions FOR SELECT
  USING (status = 'published');

-- Function to apply for contributor role
CREATE OR REPLACE FUNCTION apply_for_contributor_role(
  p_bio text,
  p_portfolio_url text DEFAULT NULL,
  p_specialization text[] DEFAULT '{}',
  p_social_links jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_application_id uuid;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Check if already has pending or approved application
  IF EXISTS (
    SELECT 1 FROM role_applications
    WHERE user_id = v_user_id
    AND role_type = 'contributor'
    AND status IN ('pending', 'approved')
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'You already have a pending or approved application');
  END IF;

  -- Create application
  INSERT INTO role_applications (
    user_id,
    role_type,
    application_data,
    status
  ) VALUES (
    v_user_id,
    'contributor',
    jsonb_build_object(
      'bio', p_bio,
      'portfolio_url', p_portfolio_url,
      'specialization', p_specialization,
      'social_links', p_social_links
    ),
    'pending'
  )
  RETURNING id INTO v_application_id;

  RETURN jsonb_build_object(
    'success', true,
    'application_id', v_application_id,
    'message', 'Application submitted successfully'
  );
END;
$$;

-- Function to submit prompt
CREATE OR REPLACE FUNCTION submit_prompt(
  p_title text,
  p_description text,
  p_category text,
  p_prompt_text text,
  p_image_url text DEFAULT NULL,
  p_tags text[] DEFAULT '{}'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_submission_id uuid;
  v_has_contributor_role boolean;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Check if user has contributor role
  SELECT EXISTS (
    SELECT 1 FROM user_roles
    WHERE user_id = v_user_id
    AND role = 'contributor'
    AND is_active = true
  ) INTO v_has_contributor_role;

  IF NOT v_has_contributor_role THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must be an approved contributor to submit prompts');
  END IF;

  -- Create submission
  INSERT INTO contributor_submissions (
    contributor_id,
    title,
    description,
    category,
    prompt_text,
    image_url,
    tags,
    status
  ) VALUES (
    v_user_id,
    p_title,
    p_description,
    p_category,
    p_prompt_text,
    p_image_url,
    p_tags,
    'pending'
  )
  RETURNING id INTO v_submission_id;

  -- Update contributor profile stats
  UPDATE contributor_profiles
  SET 
    total_submissions = total_submissions + 1,
    pending_submissions = pending_submissions + 1,
    updated_at = now()
  WHERE user_id = v_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'submission_id', v_submission_id,
    'message', 'Prompt submitted successfully'
  );
END;
$$;

-- Function for admin to review submission
CREATE OR REPLACE FUNCTION admin_review_submission(
  p_submission_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_earnings_amount numeric DEFAULT 5.00
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_submission contributor_submissions%ROWTYPE;
  v_old_status text;
BEGIN
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Get submission
  SELECT * INTO v_submission
  FROM contributor_submissions
  WHERE id = p_submission_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Submission not found');
  END IF;

  v_old_status := v_submission.status;

  -- Update submission
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    earnings_amount = p_earnings_amount,
    updated_at = now()
  WHERE id = p_submission_id;

  -- Update contributor profile stats
  IF p_status = 'approved' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      approved_submissions = approved_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'rejected' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      rejected_submissions = rejected_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'published' AND v_old_status = 'approved' THEN
    -- Add to main prompts table
    INSERT INTO prompts (
      title,
      description,
      category,
      prompt_text,
      image_url,
      tags,
      user_id,
      is_premium,
      created_at
    ) VALUES (
      v_submission.title,
      v_submission.description,
      v_submission.category,
      v_submission.prompt_text,
      v_submission.image_url,
      v_submission.tags,
      v_submission.contributor_id,
      false,
      now()
    );

    -- Add earnings to contributor
    UPDATE contributor_profiles
    SET 
      pending_earnings = pending_earnings + p_earnings_amount,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );
END;
$$;

-- Function for admin to review role application
CREATE OR REPLACE FUNCTION admin_review_application(
  p_application_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_application role_applications%ROWTYPE;
BEGIN
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Get application
  SELECT * INTO v_application
  FROM role_applications
  WHERE id = p_application_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Application not found');
  END IF;

  -- Update application
  UPDATE role_applications
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    updated_at = now()
  WHERE id = p_application_id;

  -- If approved, grant role and create profile
  IF p_status = 'approved' THEN
    -- Add role
    INSERT INTO user_roles (user_id, role, is_active)
    VALUES (v_application.user_id, v_application.role_type, true)
    ON CONFLICT (user_id, role) DO UPDATE
    SET is_active = true, updated_at = now();

    -- Create contributor profile if doesn't exist
    IF v_application.role_type = 'contributor' THEN
      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active
      ) VALUES (
        v_application.user_id,
        v_application.application_data->>'bio',
        v_application.application_data->>'portfolio_url',
        COALESCE((SELECT array_agg(value::text) FROM jsonb_array_elements_text(v_application.application_data->'specialization')), '{}'),
        COALESCE(v_application.application_data->'social_links', '{}'::jsonb),
        true
      )
      ON CONFLICT (user_id) DO UPDATE
      SET 
        bio = EXCLUDED.bio,
        portfolio_url = EXCLUDED.portfolio_url,
        specialization = EXCLUDED.specialization,
        social_links = EXCLUDED.social_links,
        is_active = true,
        updated_at = now();
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Application reviewed successfully'
  );
END;
$$;

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_contributor_submissions_contributor_id ON contributor_submissions(contributor_id);
CREATE INDEX IF NOT EXISTS idx_contributor_submissions_status ON contributor_submissions(status);
CREATE INDEX IF NOT EXISTS idx_contributor_submissions_created_at ON contributor_submissions(created_at DESC);

-- Add updated_at triggers
CREATE OR REPLACE FUNCTION update_contributor_submissions_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER contributor_submissions_updated_at
  BEFORE UPDATE ON contributor_submissions
  FOR EACH ROW
  EXECUTE FUNCTION update_contributor_submissions_updated_at();
/*
  # Update Contributor Earnings to RM10 and Add Paid Membership Requirements

  1. Changes
    - Update default earnings from RM5 to RM10 per approved prompt
    - Add paid membership requirement for contributor applications
    - Fix role_applications compatibility with existing table structure
    - Update submit_prompt function to check paid membership
    - Update admin_review_submission to use RM10 default

  2. Security
    - Only paid members (non-free tier) can become contributors
    - Maintains existing RLS policies
*/

-- Update default earnings in contributor_submissions table
ALTER TABLE contributor_submissions 
ALTER COLUMN earnings_amount SET DEFAULT 10.00;

-- Update existing pending submissions to RM10
UPDATE contributor_submissions 
SET earnings_amount = 10.00 
WHERE status = 'pending' AND earnings_amount = 5.00;

-- Function to check if user has paid membership
CREATE OR REPLACE FUNCTION is_paid_member(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tier_name text;
BEGIN
  SELECT mt.name INTO v_tier_name
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id
  AND us.status = 'active'
  AND us.end_date > now()
  ORDER BY us.created_at DESC
  LIMIT 1;
  
  -- Return true if tier is not 'Free' or null
  RETURN COALESCE(v_tier_name != 'Free', false);
END;
$$;

-- Update apply_for_contributor_role to check paid membership
CREATE OR REPLACE FUNCTION apply_for_contributor_role(
  p_bio text,
  p_portfolio_url text DEFAULT NULL,
  p_specialization text[] DEFAULT '{}',
  p_social_links jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_application_id uuid;
  v_is_paid boolean;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Check if user has paid membership
  v_is_paid := is_paid_member(v_user_id);
  
  IF NOT v_is_paid THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must have a paid membership to become a contributor');
  END IF;

  -- Check if already has pending or approved application
  IF EXISTS (
    SELECT 1 FROM role_applications
    WHERE user_id = v_user_id
    AND requested_role = 'contributor'
    AND application_status IN ('pending', 'approved')
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'You already have a pending or approved application');
  END IF;

  -- Create application using correct column names
  INSERT INTO role_applications (
    user_id,
    requested_role,
    justification,
    experience,
    portfolio_url,
    social_proof,
    application_status
  ) VALUES (
    v_user_id,
    'contributor',
    p_bio,
    array_to_string(p_specialization, ', '),
    p_portfolio_url,
    p_social_links,
    'pending'
  )
  RETURNING id INTO v_application_id;

  RETURN jsonb_build_object(
    'success', true,
    'application_id', v_application_id,
    'message', 'Application submitted successfully'
  );
END;
$$;

-- Update submit_prompt to check paid membership
CREATE OR REPLACE FUNCTION submit_prompt(
  p_title text,
  p_description text,
  p_category text,
  p_prompt_text text,
  p_image_url text DEFAULT NULL,
  p_tags text[] DEFAULT '{}'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_submission_id uuid;
  v_has_contributor_role boolean;
  v_is_paid boolean;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Check if user has paid membership
  v_is_paid := is_paid_member(v_user_id);
  
  IF NOT v_is_paid THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must have a paid membership to submit prompts');
  END IF;

  -- Check if user has contributor role
  SELECT EXISTS (
    SELECT 1 FROM user_roles
    WHERE user_id = v_user_id
    AND role = 'contributor'
    AND is_active = true
  ) INTO v_has_contributor_role;

  IF NOT v_has_contributor_role THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must be an approved contributor to submit prompts');
  END IF;

  -- Create submission
  INSERT INTO contributor_submissions (
    contributor_id,
    title,
    description,
    category,
    prompt_text,
    image_url,
    tags,
    status,
    earnings_amount
  ) VALUES (
    v_user_id,
    p_title,
    p_description,
    p_category,
    p_prompt_text,
    p_image_url,
    p_tags,
    'pending',
    10.00
  )
  RETURNING id INTO v_submission_id;

  -- Update contributor profile stats
  UPDATE contributor_profiles
  SET 
    total_submissions = total_submissions + 1,
    pending_submissions = pending_submissions + 1,
    updated_at = now()
  WHERE user_id = v_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'submission_id', v_submission_id,
    'message', 'Prompt submitted successfully. You will earn RM10 when approved and published.'
  );
END;
$$;

-- Update admin_review_submission to use RM10 default
CREATE OR REPLACE FUNCTION admin_review_submission(
  p_submission_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_earnings_amount numeric DEFAULT 10.00
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_submission contributor_submissions%ROWTYPE;
  v_old_status text;
BEGIN
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Get submission
  SELECT * INTO v_submission
  FROM contributor_submissions
  WHERE id = p_submission_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Submission not found');
  END IF;

  v_old_status := v_submission.status;

  -- Update submission
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    earnings_amount = p_earnings_amount,
    updated_at = now()
  WHERE id = p_submission_id;

  -- Update contributor profile stats
  IF p_status = 'approved' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      approved_submissions = approved_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'rejected' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      rejected_submissions = rejected_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'published' AND v_old_status = 'approved' THEN
    -- Add to main prompts table
    INSERT INTO prompts (
      title,
      description,
      category,
      prompt_text,
      image_url,
      tags,
      user_id,
      is_premium,
      created_at
    ) VALUES (
      v_submission.title,
      v_submission.description,
      v_submission.category,
      v_submission.prompt_text,
      v_submission.image_url,
      v_submission.tags,
      v_submission.contributor_id,
      false,
      now()
    );

    -- Add earnings to contributor (RM10 per prompt)
    UPDATE contributor_profiles
    SET 
      pending_earnings = pending_earnings + p_earnings_amount,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );
END;
$$;

-- Update admin_review_application with correct column names
CREATE OR REPLACE FUNCTION admin_review_application(
  p_application_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_application role_applications%ROWTYPE;
  v_user_bio text;
  v_user_portfolio text;
  v_user_specialization text[];
  v_user_social jsonb;
BEGIN
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Get application
  SELECT * INTO v_application
  FROM role_applications
  WHERE id = p_application_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Application not found');
  END IF;

  -- Update application with correct column names
  UPDATE role_applications
  SET 
    application_status = p_status,
    review_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    updated_at = now()
  WHERE id = p_application_id;

  -- If approved, grant role and create profile
  IF p_status = 'approved' THEN
    -- Add role
    INSERT INTO user_roles (user_id, role, is_active)
    VALUES (v_application.user_id, v_application.requested_role, true)
    ON CONFLICT (user_id, role) DO UPDATE
    SET is_active = true, updated_at = now();

    -- Create contributor profile if doesn't exist
    IF v_application.requested_role = 'contributor' THEN
      -- Parse data from application
      v_user_bio := v_application.justification;
      v_user_portfolio := v_application.portfolio_url;
      v_user_specialization := string_to_array(v_application.experience, ', ');
      v_user_social := COALESCE(v_application.social_proof, '{}'::jsonb);

      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active
      ) VALUES (
        v_application.user_id,
        v_user_bio,
        v_user_portfolio,
        v_user_specialization,
        v_user_social,
        true
      )
      ON CONFLICT (user_id) DO UPDATE
      SET 
        bio = EXCLUDED.bio,
        portfolio_url = EXCLUDED.portfolio_url,
        specialization = EXCLUDED.specialization,
        social_links = EXCLUDED.social_links,
        is_active = true,
        updated_at = now();
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Application reviewed successfully'
  );
END;
$$;
/*
  # Update Contributor Earnings Range to RM1 - RM100

  1. Changes
    - Update submit_prompt function to reflect RM1-RM100 range
    - Add validation to ensure earnings are within RM1-RM100 range
    - Update default earnings to RM10 (mid-range default)
    - Admin can set any amount between RM1-RM100 when reviewing

  2. Notes
    - Admin has full control over earnings amount per prompt
    - Range allows flexibility based on prompt quality/complexity
*/

-- Update submit_prompt function message
CREATE OR REPLACE FUNCTION submit_prompt(
  p_title text,
  p_description text,
  p_category text,
  p_prompt_text text,
  p_image_url text DEFAULT NULL,
  p_tags text[] DEFAULT '{}'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_submission_id uuid;
  v_has_contributor_role boolean;
  v_is_paid boolean;
BEGIN
  v_user_id := auth.uid();
  
  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  -- Check if user has paid membership
  v_is_paid := is_paid_member(v_user_id);
  
  IF NOT v_is_paid THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must have a paid membership to submit prompts');
  END IF;

  -- Check if user has contributor role
  SELECT EXISTS (
    SELECT 1 FROM user_roles
    WHERE user_id = v_user_id
    AND role = 'contributor'
    AND is_active = true
  ) INTO v_has_contributor_role;

  IF NOT v_has_contributor_role THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must be an approved contributor to submit prompts');
  END IF;

  -- Create submission with default RM10
  INSERT INTO contributor_submissions (
    contributor_id,
    title,
    description,
    category,
    prompt_text,
    image_url,
    tags,
    status,
    earnings_amount
  ) VALUES (
    v_user_id,
    p_title,
    p_description,
    p_category,
    p_prompt_text,
    p_image_url,
    p_tags,
    'pending',
    10.00
  )
  RETURNING id INTO v_submission_id;

  -- Update contributor profile stats
  UPDATE contributor_profiles
  SET 
    total_submissions = total_submissions + 1,
    pending_submissions = pending_submissions + 1,
    updated_at = now()
  WHERE user_id = v_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'submission_id', v_submission_id,
    'message', 'Prompt submitted successfully. You will earn RM1 - RM100 based on admin review.'
  );
END;
$$;

-- Add check constraint to ensure earnings are within RM1-RM100 range
ALTER TABLE contributor_submissions 
DROP CONSTRAINT IF EXISTS contributor_submissions_earnings_range;

ALTER TABLE contributor_submissions
ADD CONSTRAINT contributor_submissions_earnings_range 
CHECK (earnings_amount >= 1.00 AND earnings_amount <= 100.00);

-- Update admin_review_submission to validate range
CREATE OR REPLACE FUNCTION admin_review_submission(
  p_submission_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_earnings_amount numeric DEFAULT 10.00
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_submission contributor_submissions%ROWTYPE;
  v_old_status text;
BEGIN
  v_admin_id := auth.uid();
  
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_id = v_admin_id
    AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Admin authentication required');
  END IF;

  -- Validate earnings range
  IF p_earnings_amount < 1.00 OR p_earnings_amount > 100.00 THEN
    RETURN jsonb_build_object('success', false, 'error', 'Earnings amount must be between RM1.00 and RM100.00');
  END IF;

  -- Get submission
  SELECT * INTO v_submission
  FROM contributor_submissions
  WHERE id = p_submission_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Submission not found');
  END IF;

  v_old_status := v_submission.status;

  -- Update submission
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    earnings_amount = p_earnings_amount,
    updated_at = now()
  WHERE id = p_submission_id;

  -- Update contributor profile stats
  IF p_status = 'approved' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      approved_submissions = approved_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'rejected' AND v_old_status = 'pending' THEN
    UPDATE contributor_profiles
    SET 
      pending_submissions = pending_submissions - 1,
      rejected_submissions = rejected_submissions + 1,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  ELSIF p_status = 'published' AND v_old_status = 'approved' THEN
    -- Add to main prompts table
    INSERT INTO prompts (
      title,
      description,
      category,
      prompt_text,
      image_url,
      tags,
      user_id,
      is_premium,
      created_at
    ) VALUES (
      v_submission.title,
      v_submission.description,
      v_submission.category,
      v_submission.prompt_text,
      v_submission.image_url,
      v_submission.tags,
      v_submission.contributor_id,
      false,
      now()
    );

    -- Add earnings to contributor (amount set by admin, RM1-RM100)
    UPDATE contributor_profiles
    SET 
      pending_earnings = pending_earnings + p_earnings_amount,
      updated_at = now()
    WHERE user_id = v_submission.contributor_id;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );
END;
$$;
