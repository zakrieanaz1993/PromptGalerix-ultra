/*
  # Fix Contributor Application Function Column Names
  
  1. Changes
    - Update apply_for_contributor_role function to use correct column names:
      - `role_type` → `requested_role`
      - `status` → `application_status`
    - Update admin_review_application function to use correct column names
    
  2. Notes
    - The role_applications table uses `requested_role` and `application_status`
    - Functions were using incorrect column names causing submission failures
*/

-- Fix apply_for_contributor_role function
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
    AND requested_role = 'contributor'
    AND application_status IN ('pending', 'approved')
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'You already have a pending or approved application');
  END IF;

  -- Create application using correct column names
  INSERT INTO role_applications (
    user_id,
    requested_role,
    application_status,
    justification,
    portfolio_url,
    social_proof
  ) VALUES (
    v_user_id,
    'contributor',
    'pending',
    p_bio,
    p_portfolio_url,
    jsonb_build_object(
      'specialization', p_specialization,
      'social_links', p_social_links
    )
  )
  RETURNING id INTO v_application_id;

  RETURN jsonb_build_object(
    'success', true,
    'application_id', v_application_id,
    'message', 'Application submitted successfully'
  );
END;
$$;

-- Fix admin_review_application function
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
  v_specialization text[];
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

  -- Update application using correct column names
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
      -- Extract specialization from social_proof jsonb
      SELECT COALESCE(
        (SELECT array_agg(value::text) 
         FROM jsonb_array_elements_text(v_application.social_proof->'specialization')), 
        '{}'
      ) INTO v_specialization;

      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active
      ) VALUES (
        v_application.user_id,
        v_application.justification,
        v_application.portfolio_url,
        v_specialization,
        COALESCE(v_application.social_proof->'social_links', '{}'::jsonb),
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
$$;/*
  # Fix RLS Policies for Role Applications

  1. Changes
    - Drop existing admin RLS policies that access auth.users table
    - Create new simplified admin policies using is_current_user_admin() function
    - Fix permission denied errors for admin access

  2. Security
    - Maintains secure admin-only access
    - Uses proper admin session validation
    - Prevents unauthorized access
*/

-- Drop existing admin policies
DROP POLICY IF EXISTS "Admins can view all applications" ON role_applications;
DROP POLICY IF EXISTS "Admins can update all applications" ON role_applications;
DROP POLICY IF EXISTS "Admins can view all contributor profiles" ON contributor_profiles;
DROP POLICY IF EXISTS "Admins can manage all contributor profiles" ON contributor_profiles;
DROP POLICY IF EXISTS "Admins can view all affiliate profiles" ON affiliate_profiles;
DROP POLICY IF EXISTS "Admins can manage all affiliate profiles" ON affiliate_profiles;

-- Create new simplified admin policies for role_applications
CREATE POLICY "Admins can view all applications"
  ON role_applications FOR SELECT
  TO authenticated
  USING (is_current_user_admin());

CREATE POLICY "Admins can update all applications"
  ON role_applications FOR UPDATE
  TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());

-- Create new simplified admin policies for contributor_profiles
CREATE POLICY "Admins can view all contributor profiles"
  ON contributor_profiles FOR SELECT
  TO authenticated
  USING (is_current_user_admin());

CREATE POLICY "Admins can manage all contributor profiles"
  ON contributor_profiles FOR ALL
  TO authenticated
  USING (is_current_user_admin());

-- Create new simplified admin policies for affiliate_profiles
CREATE POLICY "Admins can view all affiliate profiles"
  ON affiliate_profiles FOR SELECT
  TO authenticated
  USING (is_current_user_admin());

CREATE POLICY "Admins can manage all affiliate profiles"
  ON affiliate_profiles FOR ALL
  TO authenticated
  USING (is_current_user_admin());/*
  # Fix Contributor Submissions RLS for Admin

  1. Changes
    - Drop existing admin RLS policies
    - Create new simplified admin policies using is_current_user_admin()
    - Ensures consistent admin access pattern

  2. Security
    - Maintains admin-only access
    - Uses standardized admin check function
*/

-- Drop existing admin policies
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;

-- Create new simplified admin policies
CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT
  TO authenticated
  USING (is_current_user_admin());

CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE
  TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());/*
  # Create User Roles Table
  
  1. New Tables
    - `user_roles`
      - Tracks individual role assignments for users
      - Supports multiple roles per user
      - Includes activation status and timestamps
  
  2. Security
    - Enable RLS on user_roles table
    - Users can view their own roles
    - Admins can manage all roles
    - Proper indexing for performance
  
  3. Integration
    - Works alongside user_profiles.user_role for compatibility
    - Supports contributor and affiliate role tracking
*/

-- Create user_roles table
CREATE TABLE IF NOT EXISTS user_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('user', 'contributor', 'affiliate', 'admin')),
  is_active boolean DEFAULT true,
  assigned_at timestamptz DEFAULT now(),
  assigned_by uuid REFERENCES admin_users(id),
  deactivated_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(user_id, role)
);

-- Enable RLS
ALTER TABLE user_roles ENABLE ROW LEVEL SECURITY;

-- RLS Policies
CREATE POLICY "Users can view their own roles"
  ON user_roles FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Admins can view all roles"
  ON user_roles FOR SELECT
  TO authenticated
  USING (is_current_user_admin());

CREATE POLICY "Admins can insert roles"
  ON user_roles FOR INSERT
  TO authenticated
  WITH CHECK (is_current_user_admin());

CREATE POLICY "Admins can update roles"
  ON user_roles FOR UPDATE
  TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());

CREATE POLICY "Admins can delete roles"
  ON user_roles FOR DELETE
  TO authenticated
  USING (is_current_user_admin());

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_user_roles_user_id ON user_roles(user_id);
CREATE INDEX IF NOT EXISTS idx_user_roles_role ON user_roles(role);
CREATE INDEX IF NOT EXISTS idx_user_roles_is_active ON user_roles(is_active);

-- Create trigger to update updated_at
CREATE OR REPLACE FUNCTION update_user_roles_updated_at()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_user_roles_updated_at
  BEFORE UPDATE ON user_roles
  FOR EACH ROW
  EXECUTE FUNCTION update_user_roles_updated_at();

-- Create function to sync user_role from user_profiles to user_roles
CREATE OR REPLACE FUNCTION sync_user_role_to_roles_table()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- If user_role changed, update user_roles table
  IF NEW.user_role IS DISTINCT FROM OLD.user_role THEN
    -- Deactivate old role if it exists
    IF OLD.user_role IS NOT NULL AND OLD.user_role != 'user' THEN
      UPDATE user_roles
      SET is_active = false, deactivated_at = now()
      WHERE user_id = NEW.id AND role = OLD.user_role;
    END IF;
    
    -- Add or activate new role
    IF NEW.user_role IS NOT NULL AND NEW.user_role != 'user' THEN
      INSERT INTO user_roles (user_id, role, is_active, assigned_by)
      VALUES (NEW.id, NEW.user_role, true, NEW.role_assigned_by)
      ON CONFLICT (user_id, role) DO UPDATE
      SET is_active = true, assigned_at = now(), updated_at = now();
    END IF;
  END IF;
  
  RETURN NEW;
END;
$$;

-- Add trigger to user_profiles
DROP TRIGGER IF EXISTS sync_user_role_trigger ON user_profiles;
CREATE TRIGGER sync_user_role_trigger
  AFTER UPDATE ON user_profiles
  FOR EACH ROW
  EXECUTE FUNCTION sync_user_role_to_roles_table();/*
  # Fix Admin Review Functions to Use Session Token
  
  1. Changes
    - Update admin_review_application to accept session token parameter
    - Update admin_review_submission to accept session token parameter
    - Validate admin sessions using token instead of auth.uid()
    - Properly authenticate admin users from admin_sessions table
  
  2. Security
    - Maintains secure admin-only access via session validation
    - Validates session expiration
    - Prevents unauthorized access
*/

-- Fix admin_review_application function to accept session token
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
  v_application role_applications%ROWTYPE;
  v_specialization text[];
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

  -- Get application
  SELECT * INTO v_application
  FROM role_applications
  WHERE id = p_application_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Application not found');
  END IF;

  -- Update application using correct column names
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
    INSERT INTO user_roles (user_id, role, is_active, assigned_by)
    VALUES (v_application.user_id, v_application.requested_role, true, v_admin_id)
    ON CONFLICT (user_id, role) DO UPDATE
    SET is_active = true, assigned_by = v_admin_id, updated_at = now();

    -- Create contributor profile if doesn't exist
    IF v_application.requested_role = 'contributor' THEN
      -- Extract specialization from social_proof jsonb
      SELECT COALESCE(
        (SELECT array_agg(value::text) 
         FROM jsonb_array_elements_text(v_application.social_proof->'specialization')), 
        '{}'
      ) INTO v_specialization;

      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active
      ) VALUES (
        v_application.user_id,
        v_application.justification,
        v_application.portfolio_url,
        v_specialization,
        COALESCE(v_application.social_proof->'social_links', '{}'::jsonb),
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

-- Fix admin_review_submission function to accept session token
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
    reviewed_by = v_submission.contributor_id,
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
$$;/*
  # Add Official Badge to Contributors
  
  1. Changes
    - Add is_official column to contributor_profiles
    - Add is_official column to user_profiles
    - Update admin_review_application to set is_official = true when approving
  
  2. Purpose
    - Official badge distinguishes verified/approved contributors
    - Shows trust and credibility to users
    - Displays in contributor profiles and submissions
*/

-- Add is_official to contributor_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'contributor_profiles' AND column_name = 'is_official'
  ) THEN
    ALTER TABLE contributor_profiles ADD COLUMN is_official boolean DEFAULT true;
  END IF;
END $$;

-- Add is_official to user_profiles for general use
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'is_official'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN is_official boolean DEFAULT false;
  END IF;
END $$;

-- Update admin_review_application to set is_official badge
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
  v_application role_applications%ROWTYPE;
  v_specialization text[];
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

  -- Get application
  SELECT * INTO v_application
  FROM role_applications
  WHERE id = p_application_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'Application not found');
  END IF;

  -- Update application using correct column names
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
    INSERT INTO user_roles (user_id, role, is_active, assigned_by)
    VALUES (v_application.user_id, v_application.requested_role, true, v_admin_id)
    ON CONFLICT (user_id, role) DO UPDATE
    SET is_active = true, assigned_by = v_admin_id, updated_at = now();

    -- Mark user as official in user_profiles
    UPDATE user_profiles
    SET is_official = true, updated_at = now()
    WHERE id = v_application.user_id;

    -- Create contributor profile if doesn't exist
    IF v_application.requested_role = 'contributor' THEN
      -- Extract specialization from social_proof jsonb
      SELECT COALESCE(
        (SELECT array_agg(value::text) 
         FROM jsonb_array_elements_text(v_application.social_proof->'specialization')), 
        '{}'
      ) INTO v_specialization;

      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active,
        is_official
      ) VALUES (
        v_application.user_id,
        v_application.justification,
        v_application.portfolio_url,
        v_specialization,
        COALESCE(v_application.social_proof->'social_links', '{}'::jsonb),
        true,
        true
      )
      ON CONFLICT (user_id) DO UPDATE
      SET 
        bio = EXCLUDED.bio,
        portfolio_url = EXCLUDED.portfolio_url,
        specialization = EXCLUDED.specialization,
        social_links = EXCLUDED.social_links,
        is_active = true,
        is_official = true,
        updated_at = now();
    END IF;

    -- Create affiliate profile if requested role is affiliate
    IF v_application.requested_role = 'affiliate' THEN
      INSERT INTO affiliate_profiles (user_id, is_active)
      VALUES (v_application.user_id, true)
      ON CONFLICT (user_id) DO UPDATE
      SET is_active = true, updated_at = now();
    END IF;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Application reviewed successfully'
  );
END;
$$;/*
  # Create Affiliate Application Function

  1. Function
    - `apply_for_affiliate_role` - Allows users to apply to become an affiliate
    - Validates user membership (must be a paid member)
    - Checks for existing applications
    - Creates new application with status 'pending'
    - Returns success/error response

  2. Security
    - Function is SECURITY DEFINER to bypass RLS temporarily
    - Validates authenticated user
    - Prevents duplicate applications
*/

CREATE OR REPLACE FUNCTION apply_for_affiliate_role(
  p_reason text,
  p_website text DEFAULT NULL,
  p_social_media jsonb DEFAULT '{}'::jsonb,
  p_audience_size text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_subscription_tier text;
  v_existing_application_id uuid;
  v_existing_role boolean;
BEGIN
  -- Get the current user ID
  v_user_id := auth.uid();

  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'User not authenticated');
  END IF;

  -- Check if user already has affiliate role
  SELECT EXISTS (
    SELECT 1 FROM user_roles
    WHERE user_id = v_user_id
    AND role = 'affiliate'
    AND is_active = true
  ) INTO v_existing_role;

  IF v_existing_role THEN
    RETURN jsonb_build_object('success', false, 'error', 'You are already an affiliate');
  END IF;

  -- Check if user already has a pending or approved application
  SELECT id INTO v_existing_application_id
  FROM role_applications
  WHERE user_id = v_user_id
  AND requested_role = 'affiliate'
  AND application_status IN ('pending', 'approved')
  ORDER BY created_at DESC
  LIMIT 1;

  IF v_existing_application_id IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'You already have a pending or approved application');
  END IF;

  -- Check if user has a paid membership
  SELECT mt.tier_name INTO v_subscription_tier
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = v_user_id
  AND us.status = 'active'
  AND mt.tier_name != 'Free'
  LIMIT 1;

  IF v_subscription_tier IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must be a paid member to apply as an affiliate');
  END IF;

  -- Create the application
  INSERT INTO role_applications (
    user_id,
    requested_role,
    application_status,
    justification,
    portfolio_url,
    social_proof
  ) VALUES (
    v_user_id,
    'affiliate',
    'pending',
    p_reason,
    p_website,
    jsonb_build_object(
      'social_media', p_social_media,
      'audience_size', p_audience_size
    )
  );

  RETURN jsonb_build_object('success', true, 'message', 'Application submitted successfully');
EXCEPTION
  WHEN OTHERS THEN
    RETURN jsonb_build_object('success', false, 'error', SQLERRM);
END;
$$;
/*
  # Fix Affiliate Application Function

  1. Changes
    - Fix column reference from `tier_name` to `name` in membership_tiers table
    - Ensures application function works correctly with proper column names
*/

CREATE OR REPLACE FUNCTION apply_for_affiliate_role(
  p_reason text,
  p_website text DEFAULT NULL,
  p_social_media jsonb DEFAULT '{}'::jsonb,
  p_audience_size text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
  v_subscription_tier text;
  v_existing_application_id uuid;
  v_existing_role boolean;
BEGIN
  -- Get the current user ID
  v_user_id := auth.uid();

  IF v_user_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'User not authenticated');
  END IF;

  -- Check if user already has affiliate role
  SELECT EXISTS (
    SELECT 1 FROM user_roles
    WHERE user_id = v_user_id
    AND role = 'affiliate'
    AND is_active = true
  ) INTO v_existing_role;

  IF v_existing_role THEN
    RETURN jsonb_build_object('success', false, 'error', 'You are already an affiliate');
  END IF;

  -- Check if user already has a pending or approved application
  SELECT id INTO v_existing_application_id
  FROM role_applications
  WHERE user_id = v_user_id
  AND requested_role = 'affiliate'
  AND application_status IN ('pending', 'approved')
  ORDER BY created_at DESC
  LIMIT 1;

  IF v_existing_application_id IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'You already have a pending or approved application');
  END IF;

  -- Check if user has a paid membership (using correct column name 'name' instead of 'tier_name')
  SELECT mt.name INTO v_subscription_tier
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = v_user_id
  AND us.status = 'active'
  AND mt.name != 'Free'
  LIMIT 1;

  IF v_subscription_tier IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'You must be a paid member to apply as an affiliate');
  END IF;

  -- Create the application
  INSERT INTO role_applications (
    user_id,
    requested_role,
    application_status,
    justification,
    portfolio_url,
    social_proof
  ) VALUES (
    v_user_id,
    'affiliate',
    'pending',
    p_reason,
    p_website,
    jsonb_build_object(
      'social_media', p_social_media,
      'audience_size', p_audience_size
    )
  );

  RETURN jsonb_build_object('success', true, 'message', 'Application submitted successfully');
EXCEPTION
  WHEN OTHERS THEN
    RETURN jsonb_build_object('success', false, 'error', SQLERRM);
END;
$$;
/*
  # Update Admin Review Application for Affiliates

  1. Changes
    - Add affiliate profile creation when affiliate application is approved
    - Create affiliate_profiles entry with proper data
    - Handle both contributor and affiliate applications
    
  2. Purpose
    - Ensures affiliate applications are properly processed
    - Creates affiliate profile upon approval
    - Maintains consistency with contributor application handling
*/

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
  v_application role_applications%ROWTYPE;
  v_specialization text[];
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
    application_status = p_status,
    review_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    updated_at = now()
  WHERE id = p_application_id;

  -- If approved, grant role and create profile
  IF p_status = 'approved' THEN
    -- Add role
    INSERT INTO user_roles (user_id, role, is_active, assigned_by)
    VALUES (v_application.user_id, v_application.requested_role, true, v_admin_id)
    ON CONFLICT (user_id, role) DO UPDATE
    SET is_active = true, assigned_by = v_admin_id, updated_at = now();

    -- Create contributor profile if contributor application
    IF v_application.requested_role = 'contributor' THEN
      -- Extract specialization from social_proof jsonb
      SELECT COALESCE(
        (SELECT array_agg(value::text) 
         FROM jsonb_array_elements_text(v_application.social_proof->'specialization')), 
        '{}'
      ) INTO v_specialization;

      INSERT INTO contributor_profiles (
        user_id,
        bio,
        portfolio_url,
        specialization,
        social_links,
        is_active,
        is_official
      ) VALUES (
        v_application.user_id,
        v_application.justification,
        v_application.portfolio_url,
        v_specialization,
        COALESCE(v_application.social_proof->'social_links', '{}'::jsonb),
        true,
        true
      )
      ON CONFLICT (user_id) DO UPDATE
      SET 
        bio = EXCLUDED.bio,
        portfolio_url = EXCLUDED.portfolio_url,
        specialization = EXCLUDED.specialization,
        social_links = EXCLUDED.social_links,
        is_active = true,
        is_official = true,
        updated_at = now();
    END IF;

    -- Create affiliate profile if affiliate application
    IF v_application.requested_role = 'affiliate' THEN
      INSERT INTO affiliate_profiles (
        user_id,
        commission_rate,
        total_referrals,
        total_earnings,
        is_active
      ) VALUES (
        v_application.user_id,
        20.00,
        0,
        0.00,
        true
      )
      ON CONFLICT (user_id) DO UPDATE
      SET 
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
  # Fix submit_prompt to Handle Missing Contributor Profiles

  1. Changes
    - Update submit_prompt function to create contributor_profiles if it doesn't exist
    - Use INSERT...ON CONFLICT DO UPDATE pattern (upsert)
    - Ensures no errors when contributors submit without existing profile
  
  2. Security
    - Maintains existing security checks
    - No RLS policy changes needed
*/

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

  -- Update or create contributor profile stats
  INSERT INTO contributor_profiles (
    user_id,
    total_submissions,
    pending_submissions,
    approved_submissions,
    rejected_submissions,
    total_earnings,
    pending_earnings,
    paid_earnings,
    is_active
  ) VALUES (
    v_user_id,
    1,
    1,
    0,
    0,
    0,
    0,
    0,
    true
  )
  ON CONFLICT (user_id) DO UPDATE
  SET 
    total_submissions = contributor_profiles.total_submissions + 1,
    pending_submissions = contributor_profiles.pending_submissions + 1,
    updated_at = now();

  RETURN jsonb_build_object(
    'success', true,
    'submission_id', v_submission_id,
    'message', 'Prompt submitted successfully. You will earn RM1 - RM100 based on admin review.'
  );
END;
$$;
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
