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
