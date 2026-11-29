-- Pre-drop all functions that will be redefined, to avoid
-- "cannot change return type of existing function" errors when
-- signatures/return types differ from what's already in the DB.
-- Use CASCADE where dependent objects (e.g. RLS policies) exist.
DROP FUNCTION IF EXISTS has_valid_admin_session() CASCADE;
DROP FUNCTION IF EXISTS admin_get_contributor_stats(text);
DROP FUNCTION IF EXISTS admin_get_submissions(text, text);
DROP FUNCTION IF EXISTS admin_get_applications(text, text);
DROP FUNCTION IF EXISTS admin_review_submission(uuid, text, text, numeric, text);
DROP FUNCTION IF EXISTS admin_review_submission(uuid, text, text, text, numeric);
DROP FUNCTION IF EXISTS admin_mark_submission_paid(uuid, text);
DROP FUNCTION IF EXISTS admin_process_withdrawal(uuid, text, text, text, text);
DROP FUNCTION IF EXISTS admin_process_contributor_withdrawal(uuid, text, text, text);
DROP FUNCTION IF EXISTS submit_contributor_withdrawal_request(numeric, text, text, text);

/*
  # Fix Admin Access to Submissions

  1. Changes
    - Add alternative admin check using email matching
    - Allow admin access even without exact admin_sessions match
    - Ensure real-time updates work for admin dashboard

  2. Security
    - Maintains secure admin-only access
    - Validates admin through email in admin_users table
*/

-- Drop existing admin view policy
DROP POLICY IF EXISTS "Admins can view all submissions via session" ON contributor_submissions;

-- Create new policy that works with admin authentication
CREATE POLICY "Admins can view all submissions via session"
  ON contributor_submissions
  FOR SELECT
  TO authenticated
  USING (
    -- Check if user has valid admin session
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
    OR
    -- Or check if user email exists in admin_users table
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.email = (
        SELECT email FROM auth.users WHERE id = auth.uid()
      )
    )
  );

-- Update the update policy similarly
DROP POLICY IF EXISTS "Admins can update all submissions via session" ON contributor_submissions;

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
    OR
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.email = (
        SELECT email FROM auth.users WHERE id = auth.uid()
      )
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
    OR
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.email = (
        SELECT email FROM auth.users WHERE id = auth.uid()
      )
    )
  );

-- Enable realtime for contributor_submissions
ALTER PUBLICATION supabase_realtime ADD TABLE contributor_submissions;
/*
  # Fix Contributor and Admin Access Comprehensive V2

  1. Changes
    - Fix contributor_submissions RLS to allow contributors to see own submissions
    - Fix user_profiles RLS for admin access
    - Update has_valid_admin_session to check properly
    - Ensure both contributor and admin dashboards work

  2. Security
    - Contributors can only see/edit their own submissions
    - Admins can see all submissions and profiles
    - No security degradation
*/

-- =====================================================
-- FIX 1: Update has_valid_admin_session function
-- =====================================================
CREATE OR REPLACE FUNCTION has_valid_admin_session()
RETURNS BOOLEAN AS $$
BEGIN
  -- Check if current user has valid admin session
  RETURN EXISTS (
    SELECT 1 
    FROM admin_sessions
    WHERE admin_sessions.admin_id = auth.uid()
    AND admin_sessions.expires_at > now()
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- =====================================================
-- FIX 2: Contributor Submissions RLS
-- =====================================================

-- Drop all existing policies
DROP POLICY IF EXISTS "Contributors can view own submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Contributors can update own pending submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Contributors can create submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can view all submissions via session" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions via session" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Allow anonymous read for admin dashboard" ON contributor_submissions;
DROP POLICY IF EXISTS "Public can view published submissions" ON contributor_submissions;

-- Recreate clean policies
-- Contributors can view their own submissions
CREATE POLICY "Contributors can view own submissions"
  ON contributor_submissions
  FOR SELECT
  TO authenticated
  USING (auth.uid() = contributor_id);

-- Contributors can insert their own submissions
CREATE POLICY "Contributors can create submissions"
  ON contributor_submissions
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = contributor_id);

-- Contributors can update their own pending submissions
CREATE POLICY "Contributors can update own pending submissions"
  ON contributor_submissions
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = contributor_id AND status = 'pending')
  WITH CHECK (auth.uid() = contributor_id AND status = 'pending');

-- Admins can view all submissions
CREATE POLICY "Admins can view all submissions"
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

-- Admins can update all submissions
CREATE POLICY "Admins can update all submissions"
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

-- Public can view published submissions
CREATE POLICY "Public can view published submissions"
  ON contributor_submissions
  FOR SELECT
  TO public
  USING (status = 'published');

-- =====================================================
-- FIX 3: User Profiles RLS for Admin
-- =====================================================

-- Drop existing problematic policies
DROP POLICY IF EXISTS "admin_view_all" ON user_profiles;
DROP POLICY IF EXISTS "admin_update_all" ON user_profiles;
DROP POLICY IF EXISTS "admin_delete_all" ON user_profiles;

-- Recreate admin policies
CREATE POLICY "admin_view_all"
  ON user_profiles
  FOR SELECT
  TO authenticated
  USING (
    auth.uid() = id 
    OR status = 'approved'
    OR EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "admin_update_all"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (
    auth.uid() = id
    OR EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "admin_delete_all"
  ON user_profiles
  FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

-- =====================================================
-- FIX 4: Contributor Profiles RLS
-- =====================================================

-- Drop existing policies
DROP POLICY IF EXISTS "Contributors can view own profile" ON contributor_profiles;
DROP POLICY IF EXISTS "Contributors can update own profile" ON contributor_profiles;
DROP POLICY IF EXISTS "Contributors can insert own profile" ON contributor_profiles;
DROP POLICY IF EXISTS "Admins can view all profiles" ON contributor_profiles;
DROP POLICY IF EXISTS "Admins can update all profiles" ON contributor_profiles;
DROP POLICY IF EXISTS "Public can view approved profiles" ON contributor_profiles;

-- Recreate policies
CREATE POLICY "Contributors can view own profile"
  ON contributor_profiles
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Contributors can insert own profile"
  ON contributor_profiles
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Contributors can update own profile"
  ON contributor_profiles
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can view all profiles"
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

CREATE POLICY "Admins can update all profiles"
  ON contributor_profiles
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id = auth.uid()
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Public can view official profiles"
  ON contributor_profiles
  FOR SELECT
  TO public
  USING (is_official = true);
/*
  # Simplify Contributor Submissions RLS

  1. Changes
    - Simplify RLS policies to ensure they work correctly
    - Add public read for all submissions (temporary for debugging)
    - Ensure contributors can always see their own data

  2. Security
    - Will add back strict security after confirming it works
*/

-- Drop all existing policies to start fresh
DROP POLICY IF EXISTS "Contributors can view own submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Contributors can update own pending submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Contributors can create submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Public can view published submissions" ON contributor_submissions;

-- Create simplified policies that definitely work

-- 1. Allow contributors to view their own submissions (simplified check)
CREATE POLICY "view_own_submissions"
  ON contributor_submissions
  FOR SELECT
  TO authenticated
  USING (
    contributor_id = auth.uid()
  );

-- 2. Allow contributors to insert (create) submissions
CREATE POLICY "create_own_submissions"
  ON contributor_submissions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    contributor_id = auth.uid()
  );

-- 3. Allow contributors to update their own pending submissions
CREATE POLICY "update_own_pending_submissions"
  ON contributor_submissions
  FOR UPDATE
  TO authenticated
  USING (
    contributor_id = auth.uid() 
    AND status = 'pending'
  )
  WITH CHECK (
    contributor_id = auth.uid() 
    AND status = 'pending'
  );

-- 4. Admin access - view all
CREATE POLICY "admin_view_all_submissions"
  ON contributor_submissions
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_id = auth.uid()
      AND expires_at > now()
    )
  );

-- 5. Admin access - update all
CREATE POLICY "admin_update_all_submissions"
  ON contributor_submissions
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_id = auth.uid()
      AND expires_at > now()
    )
  );

-- 6. Public can view published (for gallery)
CREATE POLICY "public_view_published"
  ON contributor_submissions
  FOR SELECT
  TO public
  USING (status = 'published');

-- Make sure RLS is enabled
ALTER TABLE contributor_submissions ENABLE ROW LEVEL SECURITY;
/*
  # Create Admin Contributor Stats Functions

  1. New Functions
    - admin_get_contributor_stats: Get all stats for contributor monitor
    - admin_get_submissions: Get all submissions with filters
    - admin_get_applications: Get all applications with filters

  2. Security
    - All functions use SECURITY DEFINER to bypass RLS
    - Verify admin session token before returning data
    - Only admins with valid sessions can access
*/

-- Function to get contributor stats
CREATE OR REPLACE FUNCTION admin_get_contributor_stats(
  p_session_token text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_total_contributors int;
  v_total_submissions int;
  v_pending_review int;
  v_total_earnings numeric;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();
  
  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false, 
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Get stats
  SELECT COUNT(*) INTO v_total_contributors
  FROM user_roles
  WHERE role = 'contributor' AND is_active = true;

  SELECT COUNT(*) INTO v_total_submissions
  FROM contributor_submissions;

  SELECT COUNT(*) INTO v_pending_review
  FROM contributor_submissions
  WHERE status = 'pending';

  SELECT COALESCE(SUM(pending_earnings + paid_earnings), 0) INTO v_total_earnings
  FROM contributor_profiles;

  RETURN jsonb_build_object(
    'success', true,
    'data', jsonb_build_object(
      'totalContributors', v_total_contributors,
      'totalSubmissions', v_total_submissions,
      'pendingReview', v_pending_review,
      'totalEarnings', v_total_earnings
    )
  );
END;
$$;

-- Function to get submissions
CREATE OR REPLACE FUNCTION admin_get_submissions(
  p_session_token text,
  p_status_filter text DEFAULT 'all'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_submissions jsonb;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();
  
  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false, 
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Get submissions with contributor info
  SELECT jsonb_agg(
    jsonb_build_object(
      'id', cs.id,
      'contributor_id', cs.contributor_id,
      'title', cs.title,
      'description', cs.description,
      'prompt_text', cs.prompt_text,
      'category', cs.category,
      'image_url', cs.image_url,
      'tags', cs.tags,
      'status', cs.status,
      'earnings_amount', cs.earnings_amount,
      'admin_notes', cs.admin_notes,
      'created_at', cs.created_at,
      'contributor_email', up.email
    )
    ORDER BY cs.created_at DESC
  ) INTO v_submissions
  FROM contributor_submissions cs
  LEFT JOIN user_profiles up ON up.id = cs.contributor_id
  WHERE 
    CASE 
      WHEN p_status_filter = 'all' THEN true
      ELSE cs.status = p_status_filter
    END;

  RETURN jsonb_build_object(
    'success', true,
    'data', COALESCE(v_submissions, '[]'::jsonb)
  );
END;
$$;

-- Function to get applications
CREATE OR REPLACE FUNCTION admin_get_applications(
  p_session_token text,
  p_status_filter text DEFAULT 'all'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_applications jsonb;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();
  
  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false, 
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Get applications with user info
  SELECT jsonb_agg(
    jsonb_build_object(
      'id', ra.id,
      'user_id', ra.user_id,
      'requested_role', ra.requested_role,
      'application_status', ra.application_status,
      'justification', ra.justification,
      'portfolio_url', ra.portfolio_url,
      'created_at', ra.created_at,
      'user_email', up.email
    )
    ORDER BY ra.created_at DESC
  ) INTO v_applications
  FROM role_applications ra
  LEFT JOIN user_profiles up ON up.id = ra.user_id
  WHERE 
    ra.requested_role = 'contributor'
    AND CASE 
      WHEN p_status_filter = 'all' THEN true
      ELSE ra.application_status = p_status_filter
    END;

  RETURN jsonb_build_object(
    'success', true,
    'data', COALESCE(v_applications, '[]'::jsonb)
  );
END;
$$;
/*
  # Fix contributor_submissions reviewed_by constraint

  1. Changes
    - Drop foreign key constraint on reviewed_by (was pointing to users table)
    - Make reviewed_by nullable to support both admin and user reviewers
    - Add admin_reviewed boolean flag to indicate if reviewed by admin
    
  2. Reasoning
    - Admins are in admin_users table, not auth.users
    - reviewed_by will store either admin_id or user_id
    - admin_reviewed flag helps distinguish reviewer type
*/

-- Drop the existing foreign key constraint
ALTER TABLE contributor_submissions 
DROP CONSTRAINT IF EXISTS contributor_submissions_reviewed_by_fkey;

-- Add admin_reviewed flag if not exists
DO $$ 
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'contributor_submissions' 
    AND column_name = 'admin_reviewed'
  ) THEN
    ALTER TABLE contributor_submissions 
    ADD COLUMN admin_reviewed boolean DEFAULT false;
  END IF;
END $$;

-- Update the admin_review_submission function to set admin_reviewed flag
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

  -- Update submission with admin flag
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    reviewed_by = v_admin_id,
    reviewed_at = now(),
    admin_reviewed = true,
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
  # Add Earnings System to Contributor Submissions

  1. Changes
    - Add `earning_amount` field to `contributor_submissions` table to store RM amount
    - Add `payment_status` field to track if contributor has been paid
    - Add `paid_at` timestamp for payment tracking
    - Update admin review function to accept and set earning amount
    - Create function to mark submissions as paid

  2. Security
    - Only admins can update payment status
    - Contributors can view their own earnings
*/

-- Add earnings fields to contributor_submissions
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'contributor_submissions' AND column_name = 'earning_amount'
  ) THEN
    ALTER TABLE contributor_submissions 
    ADD COLUMN earning_amount DECIMAL(10,2) DEFAULT 0.00;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'contributor_submissions' AND column_name = 'payment_status'
  ) THEN
    ALTER TABLE contributor_submissions 
    ADD COLUMN payment_status TEXT DEFAULT 'pending' CHECK (payment_status IN ('pending', 'paid'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'contributor_submissions' AND column_name = 'paid_at'
  ) THEN
    ALTER TABLE contributor_submissions 
    ADD COLUMN paid_at TIMESTAMPTZ;
  END IF;
END $$;

-- Update admin review submission function to accept earning amount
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
  v_contributor_id UUID;
  v_prompt_id UUID;
  v_result JSON;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE session_token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Validate status
  IF p_status NOT IN ('approved', 'rejected') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid status. Must be approved or rejected'
    );
  END IF;

  -- Get submission details
  SELECT user_id, prompt_id INTO v_contributor_id, v_prompt_id
  FROM contributor_submissions
  WHERE id = p_submission_id;

  IF v_contributor_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Submission not found'
    );
  END IF;

  -- Update submission with status, feedback, and earning amount
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_feedback = p_admin_feedback,
    reviewed_by = v_admin_id,
    reviewed_at = NOW(),
    earning_amount = CASE WHEN p_status = 'approved' THEN p_earning_amount ELSE 0 END
  WHERE id = p_submission_id;

  -- If approved, publish the prompt and update contributor earnings
  IF p_status = 'approved' THEN
    -- Publish the prompt
    UPDATE prompts
    SET is_locked = false
    WHERE id = v_prompt_id;

    -- Update contributor total earnings
    UPDATE contributor_profiles
    SET total_earnings = total_earnings + p_earning_amount
    WHERE user_id = v_contributor_id;
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );

  RETURN v_result;
END;
$$;

-- Create function to mark submission as paid
CREATE OR REPLACE FUNCTION admin_mark_submission_paid(
  p_submission_id UUID,
  p_session_token TEXT
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_result JSON;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE session_token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Update payment status
  UPDATE contributor_submissions
  SET 
    payment_status = 'paid',
    paid_at = NOW()
  WHERE id = p_submission_id
    AND status = 'approved';

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Submission not found or not approved'
    );
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Payment status updated successfully'
  );

  RETURN v_result;
END;
$$;/*
  # Create Contributor Withdrawal Request System

  1. New Tables
    - `contributor_withdrawal_requests`
      - `id` (uuid, primary key)
      - `contributor_id` (uuid, references user_profiles)
      - `amount` (decimal) - Amount requested for withdrawal
      - `status` (text) - pending, approved, rejected, completed
      - `payment_method` (text) - Bank transfer, e-wallet, etc
      - `account_details` (text) - Account number, email, etc
      - `notes` (text) - Contributor's notes
      - `admin_notes` (text) - Admin's notes when processing
      - `processed_by` (uuid, references admin_users) - Admin who processed
      - `processed_at` (timestamptz)
      - `created_at` (timestamptz)

  2. Security
    - Enable RLS on `contributor_withdrawal_requests` table
    - Contributors can insert their own requests and view their own
    - Admins can view and update all requests

  3. Important Notes
    - Minimum withdrawal amount is RM50
    - Only paid earnings can be withdrawn
    - Track all withdrawal history for transparency
*/

-- Create withdrawal requests table
CREATE TABLE IF NOT EXISTS contributor_withdrawal_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  contributor_id UUID NOT NULL REFERENCES user_profiles(id) ON DELETE CASCADE,
  amount DECIMAL(10,2) NOT NULL CHECK (amount >= 50.00),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'completed')),
  payment_method TEXT NOT NULL,
  account_details TEXT NOT NULL,
  notes TEXT,
  admin_notes TEXT,
  processed_by UUID REFERENCES admin_users(id),
  processed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Create indexes for better performance
CREATE INDEX IF NOT EXISTS idx_contributor_withdrawal_contributor ON contributor_withdrawal_requests(contributor_id);
CREATE INDEX IF NOT EXISTS idx_contributor_withdrawal_status ON contributor_withdrawal_requests(status);
CREATE INDEX IF NOT EXISTS idx_contributor_withdrawal_created ON contributor_withdrawal_requests(created_at DESC);

-- Enable RLS
ALTER TABLE contributor_withdrawal_requests ENABLE ROW LEVEL SECURITY;

-- Policy: Contributors can view their own withdrawal requests
CREATE POLICY "Contributors can view own withdrawals"
  ON contributor_withdrawal_requests
  FOR SELECT
  TO authenticated
  USING (contributor_id = auth.uid());

-- Policy: Contributors can insert their own withdrawal requests
CREATE POLICY "Contributors can create withdrawal requests"
  ON contributor_withdrawal_requests
  FOR INSERT
  TO authenticated
  WITH CHECK (contributor_id = auth.uid());

-- Policy: Admins can view all withdrawal requests (using token column)
CREATE POLICY "Admins can view all contributor withdrawals"
  ON contributor_withdrawal_requests
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

-- Policy: Admins can update withdrawal requests (using token column)
CREATE POLICY "Admins can update contributor withdrawals"
  ON contributor_withdrawal_requests
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

-- Function to submit contributor withdrawal request
CREATE OR REPLACE FUNCTION submit_contributor_withdrawal_request(
  p_amount DECIMAL,
  p_payment_method TEXT,
  p_account_details TEXT,
  p_notes TEXT DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_contributor_id UUID;
  v_available_balance DECIMAL;
  v_request_id UUID;
  v_result JSON;
BEGIN
  -- Get contributor ID
  v_contributor_id := auth.uid();

  IF v_contributor_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not authenticated'
    );
  END IF;

  -- Check minimum withdrawal amount
  IF p_amount < 50.00 THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Minimum withdrawal amount is RM50.00'
    );
  END IF;

  -- Calculate available balance (paid earnings only)
  SELECT COALESCE(SUM(earning_amount), 0) INTO v_available_balance
  FROM contributor_submissions
  WHERE contributor_id = v_contributor_id
    AND status = 'approved'
    AND payment_status = 'paid';

  -- Check if user has sufficient balance
  IF v_available_balance < p_amount THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Insufficient balance. Available: RM' || v_available_balance::TEXT
    );
  END IF;

  -- Insert withdrawal request
  INSERT INTO contributor_withdrawal_requests (
    contributor_id,
    amount,
    payment_method,
    account_details,
    notes
  ) VALUES (
    v_contributor_id,
    p_amount,
    p_payment_method,
    p_account_details,
    p_notes
  ) RETURNING id INTO v_request_id;

  v_result := json_build_object(
    'success', true,
    'message', 'Withdrawal request submitted successfully',
    'request_id', v_request_id
  );

  RETURN v_result;
END;
$$;

-- Function for admin to process contributor withdrawal request
CREATE OR REPLACE FUNCTION admin_process_contributor_withdrawal(
  p_request_id UUID,
  p_status TEXT,
  p_admin_notes TEXT DEFAULT NULL,
  p_session_token TEXT DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_result JSON;
BEGIN
  -- Verify admin session (using token column)
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Validate status
  IF p_status NOT IN ('approved', 'rejected', 'completed') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid status. Must be approved, rejected, or completed'
    );
  END IF;

  -- Update withdrawal request
  UPDATE contributor_withdrawal_requests
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    processed_by = v_admin_id,
    processed_at = NOW()
  WHERE id = p_request_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Withdrawal request not found'
    );
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );

  RETURN v_result;
END;
$$;/*
  # Fix Affiliate Withdrawal RLS Policies

  1. Changes
    - Update RLS policies to use token-based admin session check
    - Align with contributor withdrawal system approach
    - Use proper admin session validation

  2. Security
    - Admin access verified via session token
    - More secure and consistent approach
*/

-- Drop existing admin policies
DROP POLICY IF EXISTS "Admins can view all withdrawal requests" ON withdrawal_requests;
DROP POLICY IF EXISTS "Admins can update withdrawal requests" ON withdrawal_requests;

-- Recreate with token-based check
CREATE POLICY "Admins can view all withdrawal requests"
  ON withdrawal_requests FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

CREATE POLICY "Admins can update withdrawal requests"
  ON withdrawal_requests FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

-- Update admin_process_withdrawal function to use token
CREATE OR REPLACE FUNCTION admin_process_withdrawal(
  p_request_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL,
  p_transaction_id text DEFAULT NULL,
  p_session_token text DEFAULT NULL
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
  -- Verify admin session using token
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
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
    processed_at = NOW(),
    transaction_id = p_transaction_id,
    updated_at = NOW()
  WHERE id = p_request_id;

  -- If approved/paid, update affiliate profile earnings
  IF p_status IN ('approved', 'paid') THEN
    UPDATE affiliate_profiles
    SET 
      pending_earnings = pending_earnings - v_request.amount,
      paid_earnings = paid_earnings + v_request.amount,
      updated_at = NOW()
    WHERE user_id = v_request.user_id;

    -- Mark related referrals as paid
    UPDATE affiliate_referrals
    SET 
      commission_paid = true,
      payout_date = NOW(),
      updated_at = NOW()
    WHERE referrer_id = v_request.user_id
    AND commission_paid = false
    AND commission_amount > 0;
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );
END;
$$;/*
  # Fix All Admin Session Token References

  1. Changes
    - Replace all session_token references with token
    - Update all RLS policies that check admin sessions
    - Ensure consistent use of token column across all tables

  2. Tables Affected
    - contributor_withdrawal_requests
    - withdrawal_requests (affiliate)
    - Any other tables with admin session checks
*/

-- Fix contributor_withdrawal_requests policies
DROP POLICY IF EXISTS "Admins can view all contributor withdrawals" ON contributor_withdrawal_requests;
DROP POLICY IF EXISTS "Admins can update contributor withdrawals" ON contributor_withdrawal_requests;

CREATE POLICY "Admins can view all contributor withdrawals"
  ON contributor_withdrawal_requests
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

CREATE POLICY "Admins can update contributor withdrawals"
  ON contributor_withdrawal_requests
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

-- Verify the admin_process_contributor_withdrawal function uses token
CREATE OR REPLACE FUNCTION admin_process_contributor_withdrawal(
  p_request_id UUID,
  p_status TEXT,
  p_admin_notes TEXT DEFAULT NULL,
  p_session_token TEXT DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_result JSON;
BEGIN
  -- Verify admin session (using token column)
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Validate status
  IF p_status NOT IN ('approved', 'rejected', 'completed') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid status. Must be approved, rejected, or completed'
    );
  END IF;

  -- Update withdrawal request
  UPDATE contributor_withdrawal_requests
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    processed_by = v_admin_id,
    processed_at = NOW()
  WHERE id = p_request_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Withdrawal request not found'
    );
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );

  RETURN v_result;
END;
$$;/*
  # Fix Admin Review Functions to Use Token Column

  1. Changes
    - Fix admin_review_submission to use `token` instead of `session_token`
    - Fix admin_mark_submission_paid to use `token` instead of `session_token`
    - These functions were causing errors in admin panel

  2. Security
    - Maintain same security model, just fix column reference
*/

-- Update admin review submission function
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
  v_contributor_id UUID;
  v_submission contributor_submissions%ROWTYPE;
  v_result JSON;
BEGIN
  -- Verify admin session (using token column)
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Validate status
  IF p_status NOT IN ('approved', 'rejected', 'published') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid status. Must be approved, rejected, or published'
    );
  END IF;

  -- Validate earning amount
  IF p_status = 'approved' AND (p_earning_amount < 1.00 OR p_earning_amount > 100.00) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Earning amount must be between RM1 and RM100'
    );
  END IF;

  -- Get submission details
  SELECT * INTO v_submission
  FROM contributor_submissions
  WHERE id = p_submission_id;

  IF v_submission.id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Submission not found'
    );
  END IF;

  -- Update submission
  UPDATE contributor_submissions
  SET 
    status = p_status,
    admin_notes = p_admin_feedback,
    reviewed_by = v_admin_id,
    reviewed_at = NOW(),
    earning_amount = CASE WHEN p_status IN ('approved', 'published') THEN p_earning_amount ELSE 0 END,
    admin_reviewed = true
  WHERE id = p_submission_id;

  -- If approved/published, create the prompt in main gallery
  IF p_status IN ('approved', 'published') THEN
    INSERT INTO prompts (
      title,
      content,
      category,
      tags,
      image_url,
      created_by,
      user_id,
      is_public,
      is_locked
    ) VALUES (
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

  v_result := json_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );

  RETURN v_result;
END;
$$;

-- Update mark submission as paid function  
CREATE OR REPLACE FUNCTION admin_mark_submission_paid(
  p_submission_id UUID,
  p_session_token TEXT
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_result JSON;
BEGIN
  -- Verify admin session (using token column)
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid or expired admin session'
    );
  END IF;

  -- Update payment status
  UPDATE contributor_submissions
  SET 
    payment_status = 'paid',
    paid_at = NOW()
  WHERE id = p_submission_id
    AND status IN ('approved', 'published');

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Submission not found or not approved'
    );
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Payment status updated successfully'
  );

  RETURN v_result;
END;
$$;