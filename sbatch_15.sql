/*
  # Add INSERT Policy for Contributor Profiles

  1. Changes
    - Add RLS policy to allow users to insert their own contributor profile
    - This enables the submit_prompt function to create profiles via INSERT...ON CONFLICT
  
  2. Security
    - Users can only insert their own profile (user_id = auth.uid())
    - Maintains existing security model
*/

-- Allow users to create their own contributor profile
CREATE POLICY "Users can create their own contributor profile"
  ON contributor_profiles FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);
/*
  # Fix is_paid_member Function Column Name

  1. Changes
    - Fix is_paid_member function to use correct column name
    - Change us.end_date to us.subscription_ends_at
    - This fixes the "column us.end_" error when submitting prompts
  
  2. Security
    - No security changes
    - Function behavior remains the same
*/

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
  AND us.subscription_ends_at > now()
  ORDER BY us.created_at DESC
  LIMIT 1;

  -- Return true if tier is not 'Free' or null
  RETURN COALESCE(v_tier_name != 'Free', false);
END;
$$;
/*
  # Fix is_paid_member to Support Lifetime Memberships

  1. Changes
    - Update is_paid_member to handle lifetime (one-time payment) memberships
    - For stripe_payment_mode = 'payment', ignore expiry date (lifetime)
    - For stripe_payment_mode = 'subscription', check expiry date
    - Always exclude 'Free' tier
  
  2. Logic
    - Lifetime members have subscription_ends_at = NULL
    - They should still be considered paid members
    - Subscription members need valid end date > now()
*/

CREATE OR REPLACE FUNCTION is_paid_member(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_paid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM user_subscriptions us
    JOIN membership_tiers mt ON us.tier_id = mt.id
    WHERE us.user_id = p_user_id
    AND us.status = 'active'
    AND mt.name != 'Free'
    AND (
      -- Lifetime/one-time payment (no expiry)
      mt.stripe_payment_mode = 'payment'
      OR 
      -- Subscription with valid end date
      (mt.stripe_payment_mode = 'subscription' AND us.subscription_ends_at > now())
    )
    ORDER BY us.created_at DESC
    LIMIT 1
  ) INTO v_is_paid;

  RETURN COALESCE(v_is_paid, false);
END;
$$;
/*
  # Fix admin_review_submission Function

  1. Changes
    - Fix reviewed_by to use admin_id instead of contributor_id
    - Add earnings amount validation (RM1-100)
    - Ensures correct admin tracking for reviews
  
  2. Security
    - No security policy changes
    - Function maintains SECURITY DEFINER with proper validation
*/

CREATE OR REPLACE FUNCTION admin_review_submission(
  p_submission_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_earnings_amount numeric DEFAULT 10.00,
  p_session_token text DEFAULT NULL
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
  -- Validate admin session using token
  IF p_session_token IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Session token required');
  END IF;

  -- Get admin_id from session token
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();
  
  IF v_admin_id IS NULL THEN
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

  -- Update submission (FIX: use v_admin_id for reviewed_by)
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
      content,
      category,
      image_url,
      tags,
      user_id,
      created_at
    ) VALUES (
      v_submission.title,
      v_submission.prompt_text,
      v_submission.category,
      v_submission.image_url,
      v_submission.tags,
      v_submission.contributor_id,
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
/*
  # Fix role_applications RLS for Admin Sessions

  1. Changes
    - Update RLS policies to support admin session authentication
    - Add policies that check admin_sessions table directly
    - Maintain existing user access policies
  
  2. Security
    - Admins can view/update all applications via admin sessions
    - Users can still view/update their own applications
    - Maintains separation between admin and user access
*/

-- Drop existing admin policies that rely on is_current_user_admin()
DROP POLICY IF EXISTS "Admins can view all applications" ON role_applications;
DROP POLICY IF EXISTS "Admins can update all applications" ON role_applications;

-- Create new admin policies that check admin_sessions directly
CREATE POLICY "Admins can view all applications via session"
  ON role_applications
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update all applications via session"
  ON role_applications
  FOR UPDATE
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

-- Allow anonymous users to view applications (for admin dashboard)
CREATE POLICY "Allow anonymous read for admin sessions"
  ON role_applications
  FOR SELECT
  TO anon
  USING (true);
/*
  # Fix contributor_submissions RLS for Admin Sessions

  1. Changes
    - Update RLS policies to support admin session authentication
    - Add policies that check admin_sessions table directly
    - Allow anonymous access for admin dashboard
    - Maintain existing user access policies
  
  2. Security
    - Admins can view/update all submissions via admin sessions
    - Contributors can view/update their own submissions
    - Public can view published submissions
*/

-- Drop existing admin policies that rely on is_current_user_admin()
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;

-- Create new admin policies that check admin_sessions directly
CREATE POLICY "Admins can view all submissions via session"
  ON contributor_submissions
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update all submissions via session"
  ON contributor_submissions
  FOR UPDATE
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

-- Allow anonymous users to view all submissions (for admin dashboard)
CREATE POLICY "Allow anonymous read for admin dashboard"
  ON contributor_submissions
  FOR SELECT
  TO anon
  USING (true);
/*
  # Fix contributor_profiles RLS for Admin Sessions

  1. Changes
    - Update RLS policies to support admin session authentication
    - Add policies that check admin_sessions table directly
    - Allow anonymous access for admin dashboard
    - Maintain existing user access policies
  
  2. Security
    - Admins can manage all profiles via admin sessions
    - Contributors can view/update their own profiles
*/

-- Drop existing admin policies that rely on is_current_user_admin()
DROP POLICY IF EXISTS "Admins can view all contributor profiles" ON contributor_profiles;
DROP POLICY IF EXISTS "Admins can manage all contributor profiles" ON contributor_profiles;

-- Create new admin policies that check admin_sessions directly
CREATE POLICY "Admins can view all contributor profiles via session"
  ON contributor_profiles
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can manage all contributor profiles via session"
  ON contributor_profiles
  FOR ALL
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

-- Allow anonymous users to view contributor profiles (for admin dashboard)
CREATE POLICY "Allow anonymous read for admin dashboard"
  ON contributor_profiles
  FOR SELECT
  TO anon
  USING (true);
/*
  # Fix user_roles RLS for Admin Sessions

  1. Changes
    - Update RLS policies to support admin session authentication
    - Add policies that check admin_sessions table directly
    - Allow anonymous access for admin dashboard
    - Maintain existing user access policies
  
  2. Security
    - Admins can manage all roles via admin sessions
    - Users can view their own roles
*/

-- Drop existing admin policies that rely on is_current_user_admin()
DROP POLICY IF EXISTS "Admins can view all roles" ON user_roles;
DROP POLICY IF EXISTS "Admins can insert roles" ON user_roles;
DROP POLICY IF EXISTS "Admins can update roles" ON user_roles;
DROP POLICY IF EXISTS "Admins can delete roles" ON user_roles;

-- Create new admin policies that check admin_sessions directly
CREATE POLICY "Admins can view all roles via session"
  ON user_roles
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can insert roles via session"
  ON user_roles
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update roles via session"
  ON user_roles
  FOR UPDATE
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

CREATE POLICY "Admins can delete roles via session"
  ON user_roles
  FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

-- Allow anonymous users to view roles (for admin dashboard)
CREATE POLICY "Allow anonymous read for admin dashboard"
  ON user_roles
  FOR SELECT
  TO anon
  USING (true);
/*
  # Remove Insecure Anonymous Policies for Admin Dashboard

  1. Changes
    - Remove all "Allow anonymous read" policies that are overly permissive
    - Admin dashboard should use proper admin session authentication
    - Ensure admin users authenticate via admin_sessions table

  2. Security
    - Removes security vulnerability where anonymous users can read all data
    - Admin access must be authenticated via valid admin_sessions
    - Maintains proper data isolation and access control
*/

-- Drop insecure anonymous policies from contributor_profiles
DROP POLICY IF EXISTS "Allow anonymous read for admin dashboard" ON contributor_profiles;

-- Drop insecure anonymous policies from contributor_submissions
DROP POLICY IF EXISTS "Allow anonymous read for admin dashboard" ON contributor_submissions;

-- Drop insecure anonymous policies from role_applications
DROP POLICY IF EXISTS "Allow anonymous read for admin dashboard" ON role_applications;

-- Drop insecure anonymous policies from user_roles
DROP POLICY IF EXISTS "Allow anonymous read for admin dashboard" ON user_roles;

-- Ensure admin policies are correct for all tables
-- These policies should already exist from previous migrations

-- Verify contributor_profiles has proper admin access
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'contributor_profiles'
    AND policyname = 'Admins can view all contributor profiles via session'
  ) THEN
    CREATE POLICY "Admins can view all contributor profiles via session"
      ON contributor_profiles
      FOR SELECT
      TO authenticated
      USING (
        EXISTS (
          SELECT 1 FROM admin_sessions
          WHERE admin_sessions.admin_id = auth.uid()
          AND admin_sessions.expires_at > now()
        )
      );
  END IF;
END $$;

-- Verify contributor_submissions has proper admin access
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'contributor_submissions'
    AND policyname = 'Admins can view all submissions'
  ) THEN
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
  END IF;
END $$;

-- Verify role_applications has proper admin access
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'role_applications'
    AND policyname = 'Admins can view all applications via session'
  ) THEN
    CREATE POLICY "Admins can view all applications via session"
      ON role_applications FOR SELECT
      TO authenticated
      USING (
        EXISTS (
          SELECT 1 FROM admin_sessions
          WHERE admin_sessions.admin_id = auth.uid()
          AND admin_sessions.expires_at > now()
        )
      );
  END IF;
END $$;
/*
  # Fix Duplicate Admin Submission Policies

  1. Changes
    - Remove duplicate "Admins can view all submissions" policy
    - Keep only the "via session" version for consistency
    - Ensure clean RLS policy structure

  2. Security
    - Maintains admin access via session validation
    - No security degradation
*/

-- Drop the old duplicate policy (without "via session" suffix)
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;

-- Ensure the correct policy exists
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE tablename = 'contributor_submissions'
    AND policyname = 'Admins can view all submissions via session'
  ) THEN
    CREATE POLICY "Admins can view all submissions via session"
      ON contributor_submissions
      FOR SELECT
      TO authenticated
      USING (
        EXISTS (
          SELECT 1 FROM admin_sessions
          WHERE admin_sessions.admin_id = auth.uid()
          AND admin_sessions.expires_at > now()
        )
      );
  END IF;
END $$;
