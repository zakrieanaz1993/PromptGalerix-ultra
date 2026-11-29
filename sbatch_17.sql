/*
  # Add Bank Details to Admin Submissions View

  1. Changes
    - Update admin_get_submissions function to include bank details
    - Include bank_name, bank_account_number, bank_account_name from user_profiles
    - Makes it easier for admin to process payments

  2. Security
    - Only accessible by admins with valid session token
*/

-- Update admin_get_submissions to include bank details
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

  -- Get submissions with contributor info and bank details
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
      'earning_amount', cs.earning_amount,
      'payment_status', cs.payment_status,
      'paid_at', cs.paid_at,
      'admin_notes', cs.admin_notes,
      'created_at', cs.created_at,
      'contributor_email', up.email,
      'contributor_name', up.full_name,
      'bank_name', up.bank_name,
      'bank_account_number', up.bank_account_number,
      'bank_account_name', up.bank_account_name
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
$$;/*
  # Create Admin Withdrawal View Functions

  1. New Functions
    - `admin_get_contributor_withdrawals` - Fetch all contributor withdrawal requests
    - `admin_get_affiliate_withdrawals` - Fetch all affiliate withdrawal requests

  2. Security
    - Verify admin session token before returning data
    - SECURITY DEFINER to bypass RLS

  3. Important Notes
    - These functions allow admins to view withdrawal requests
    - Include user profile data in response
*/

-- Function to get all contributor withdrawal requests for admin
CREATE OR REPLACE FUNCTION admin_get_contributor_withdrawals(
  p_session_token TEXT
)
RETURNS TABLE (
  id UUID,
  contributor_id UUID,
  amount DECIMAL,
  status TEXT,
  payment_method TEXT,
  account_details TEXT,
  notes TEXT,
  admin_notes TEXT,
  processed_by UUID,
  processed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ,
  user_email TEXT,
  user_name TEXT,
  bank_name TEXT,
  bank_account_number TEXT,
  bank_account_name TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  -- Return all contributor withdrawal requests with user details
  RETURN QUERY
  SELECT
    cwr.id,
    cwr.contributor_id,
    cwr.amount,
    cwr.status,
    cwr.payment_method,
    cwr.account_details,
    cwr.notes,
    cwr.admin_notes,
    cwr.processed_by,
    cwr.processed_at,
    cwr.created_at,
    COALESCE(up.email, 'Unknown') as user_email,
    COALESCE(up.full_name, 'Unknown User') as user_name,
    COALESCE(up.bank_name, '') as bank_name,
    COALESCE(up.bank_account_number, '') as bank_account_number,
    COALESCE(up.bank_account_name, '') as bank_account_name
  FROM contributor_withdrawal_requests cwr
  LEFT JOIN user_profiles up ON up.id = cwr.contributor_id
  ORDER BY cwr.created_at DESC;
END;
$$;

-- Function to get all affiliate withdrawal requests for admin
CREATE OR REPLACE FUNCTION admin_get_affiliate_withdrawals(
  p_session_token TEXT
)
RETURNS TABLE (
  id UUID,
  user_id UUID,
  amount DECIMAL,
  status TEXT,
  payment_method TEXT,
  payment_details JSONB,
  admin_notes TEXT,
  transaction_id TEXT,
  processed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ,
  user_email TEXT,
  user_name TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  -- Return all affiliate withdrawal requests with user details
  RETURN QUERY
  SELECT
    wr.id,
    wr.user_id,
    wr.amount,
    wr.status,
    wr.payment_method,
    wr.payment_details,
    wr.admin_notes,
    wr.transaction_id,
    wr.processed_at,
    wr.created_at,
    COALESCE(up.email, 'Unknown') as user_email,
    COALESCE(up.full_name, 'Unknown User') as user_name
  FROM withdrawal_requests wr
  LEFT JOIN user_profiles up ON up.id = wr.user_id
  ORDER BY wr.created_at DESC;
END;
$$;/*
  # Fix Contributor Earnings Tracking

  1. Changes
    - Update contributor_profiles when submission is marked as paid
    - Track pending_earnings and paid_earnings properly
    - Add trigger to auto-update earnings fields

  2. Important Notes
    - pending_earnings = approved submissions with payment_status='pending'
    - paid_earnings = approved submissions with payment_status='paid'
    - total_earnings = pending_earnings + paid_earnings
*/

-- Update admin_mark_submission_paid to also update contributor_profiles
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
  v_contributor_id UUID;
  v_earning_amount DECIMAL;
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

  -- Get submission details
  SELECT contributor_id, earning_amount 
  INTO v_contributor_id, v_earning_amount
  FROM contributor_submissions
  WHERE id = p_submission_id
    AND status IN ('approved', 'published');

  IF v_contributor_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Submission not found or not approved'
    );
  END IF;

  -- Update payment status
  UPDATE contributor_submissions
  SET 
    payment_status = 'paid',
    paid_at = NOW()
  WHERE id = p_submission_id;

  -- Update contributor earnings
  -- Move from pending to paid
  UPDATE contributor_profiles
  SET 
    pending_earnings = pending_earnings - v_earning_amount,
    paid_earnings = paid_earnings + v_earning_amount
  WHERE user_id = v_contributor_id;

  v_result := json_build_object(
    'success', true,
    'message', 'Payment status updated successfully'
  );

  RETURN v_result;
END;
$$;

-- Update admin_review_submission to properly set earnings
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
    admin_reviewed = true,
    payment_status = 'pending'
  WHERE id = p_submission_id;

  -- If approved/published, create the prompt in main gallery and update earnings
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

    -- Update contributor pending earnings
    UPDATE contributor_profiles
    SET 
      total_earnings = total_earnings + p_earning_amount,
      pending_earnings = pending_earnings + p_earning_amount
    WHERE user_id = v_submission.contributor_id;
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Submission reviewed successfully'
  );

  RETURN v_result;
END;
$$;/*
  # Fix Contributor Submissions Admin RLS

  1. Changes
    - Fix admin RLS policies for contributor_submissions
    - Use session token instead of auth.uid()
    - Allow admin to view and update all submissions

  2. Important Notes
    - Admin doesn't use Supabase auth, they have their own admin_sessions
    - Need to check against x-admin-session header
*/

-- Drop old admin policies
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admin sessions can view all submissions" ON contributor_submissions;
DROP POLICY IF EXISTS "Admin sessions can update all submissions" ON contributor_submissions;

-- Create new admin policies using session token from headers
CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'x-admin-session'
      AND admin_sessions.expires_at > NOW()
    )
  );

CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE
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
  );/*
  # Create Admin Submissions View Function

  1. New Functions
    - `admin_get_contributor_submissions` - Fetch all submissions with user details and earnings

  2. Security
    - Verify admin session token before returning data
    - SECURITY DEFINER to bypass RLS

  3. Important Notes
    - This function allows admins to view all submission details
    - Include user profile and bank details for payment processing
*/

-- Function to get all contributor submissions for admin
CREATE OR REPLACE FUNCTION admin_get_contributor_submissions(
  p_session_token TEXT,
  p_status_filter TEXT DEFAULT NULL
)
RETURNS TABLE (
  id UUID,
  contributor_id UUID,
  title TEXT,
  description TEXT,
  category TEXT,
  prompt_text TEXT,
  image_url TEXT,
  tags TEXT[],
  status TEXT,
  admin_notes TEXT,
  reviewed_by UUID,
  reviewed_at TIMESTAMPTZ,
  earning_amount DECIMAL,
  payment_status TEXT,
  paid_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ,
  contributor_email TEXT,
  contributor_name TEXT,
  bank_name TEXT,
  bank_account_number TEXT,
  bank_account_name TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
BEGIN
  -- Verify admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > NOW()
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  -- Return submissions with user details
  RETURN QUERY
  SELECT
    cs.id,
    cs.contributor_id,
    cs.title,
    cs.description,
    cs.category,
    cs.prompt_text,
    cs.image_url,
    cs.tags,
    cs.status,
    cs.admin_notes,
    cs.reviewed_by,
    cs.reviewed_at,
    cs.earning_amount,
    COALESCE(cs.payment_status, 'pending') as payment_status,
    cs.paid_at,
    cs.created_at,
    COALESCE(up.email, 'Unknown') as contributor_email,
    COALESCE(up.full_name, 'Unknown User') as contributor_name,
    COALESCE(up.bank_name, '') as bank_name,
    COALESCE(up.bank_account_number, '') as bank_account_number,
    COALESCE(up.bank_account_name, '') as bank_account_name
  FROM contributor_submissions cs
  LEFT JOIN user_profiles up ON up.id = cs.contributor_id
  WHERE (p_status_filter IS NULL OR cs.status = p_status_filter)
  ORDER BY cs.created_at DESC;
END;
$$;/*
  # Fix Contributor Withdrawal to Allow Pending Earnings

  1. Changes
    - Update submit_contributor_withdrawal_request function
    - Allow withdrawal from pending_earnings instead of only paid_earnings
    - Admin will review and approve withdrawal requests

  2. Important Notes
    - Users can now request withdrawal from pending payment
    - Admin reviews and approves the request
    - This provides better user experience and cash flow
*/

-- Update function to allow withdrawal from pending earnings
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
  v_pending_balance DECIMAL;
  v_request_id UUID;
  v_result JSON;
  v_existing_pending_withdrawal DECIMAL;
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

  -- Get pending earnings from contributor profile
  SELECT COALESCE(pending_earnings, 0) INTO v_pending_balance
  FROM contributor_profiles
  WHERE user_id = v_contributor_id;

  IF v_pending_balance IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Contributor profile not found'
    );
  END IF;

  -- Check for existing pending withdrawal requests
  SELECT COALESCE(SUM(amount), 0) INTO v_existing_pending_withdrawal
  FROM contributor_withdrawal_requests
  WHERE contributor_id = v_contributor_id
    AND status = 'pending';

  -- Check if user has sufficient balance (pending - already requested)
  IF (v_pending_balance - v_existing_pending_withdrawal) < p_amount THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Insufficient balance. Available: RM' || (v_pending_balance - v_existing_pending_withdrawal)::TEXT || '. You have RM' || v_existing_pending_withdrawal::TEXT || ' in pending withdrawal requests.'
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
    'message', 'Withdrawal request submitted successfully. Admin will review your request.',
    'request_id', v_request_id
  );

  RETURN v_result;
END;
$$;

-- Update admin process function to move earnings from pending to paid when completed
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
  v_contributor_id UUID;
  v_amount DECIMAL;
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

  -- Get withdrawal request details
  SELECT contributor_id, amount INTO v_contributor_id, v_amount
  FROM contributor_withdrawal_requests
  WHERE id = p_request_id;

  IF v_contributor_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Withdrawal request not found'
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

  -- If completed, move from pending_earnings to paid_earnings
  IF p_status = 'completed' THEN
    UPDATE contributor_profiles
    SET 
      pending_earnings = pending_earnings - v_amount,
      paid_earnings = paid_earnings + v_amount
    WHERE user_id = v_contributor_id;
  END IF;

  v_result := json_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );

  RETURN v_result;
END;
$$;
/*
  # Create Custom Profile Buttons System

  1. New Table
    - `custom_profile_buttons`
      - `id` (uuid, primary key)
      - `title` (text) - Button text display
      - `url` (text) - Button link URL
      - `icon_name` (text) - Lucide icon name
      - `display_order` (integer) - Order of button (1, 2, 3)
      - `is_active` (boolean) - Show/hide button
      - `created_at` (timestamptz)
      - `updated_at` (timestamptz)

  2. Security
    - Enable RLS
    - Everyone can view active buttons
    - Only admins can manage buttons

  3. Features
    - Admin can customize 3 buttons with custom links
    - Buttons appear on profile page
    - Support for icon customization
    - Can enable/disable individual buttons
*/

-- Create custom_profile_buttons table
CREATE TABLE IF NOT EXISTS custom_profile_buttons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  url text NOT NULL,
  icon_name text NOT NULL DEFAULT 'Link',
  display_order integer NOT NULL CHECK (display_order BETWEEN 1 AND 3),
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(display_order)
);

-- Create index for ordering
CREATE INDEX IF NOT EXISTS idx_custom_profile_buttons_display_order 
ON custom_profile_buttons(display_order) WHERE is_active = true;

-- Enable RLS
ALTER TABLE custom_profile_buttons ENABLE ROW LEVEL SECURITY;

-- RLS: Everyone can view active buttons
CREATE POLICY "Anyone can view active custom profile buttons"
  ON custom_profile_buttons
  FOR SELECT
  USING (is_active = true);

-- RLS: Admins can view all buttons (including inactive)
CREATE POLICY "Admins can view all custom profile buttons"
  ON custom_profile_buttons
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- RLS: Admins can manage buttons
CREATE POLICY "Admins can manage custom profile buttons"
  ON custom_profile_buttons
  FOR ALL
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- Insert default 3 buttons (inactive by default)
INSERT INTO custom_profile_buttons (title, url, icon_name, display_order, is_active) VALUES
  ('Custom Plugin 1', 'https://example.com/plugin1', 'Puzzle', 1, false),
  ('Custom Plugin 2', 'https://example.com/plugin2', 'Package', 2, false),
  ('Custom Plugin 3', 'https://example.com/plugin3', 'Zap', 3, false)
ON CONFLICT (display_order) DO NOTHING;

-- Function to update custom button (admin only)
CREATE OR REPLACE FUNCTION update_custom_profile_button(
  p_button_id uuid,
  p_title text,
  p_url text,
  p_icon_name text,
  p_is_active boolean
)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  -- Verify admin access
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Unauthorized: Admin access required';
  END IF;

  -- Update button
  UPDATE custom_profile_buttons
  SET 
    title = p_title,
    url = p_url,
    icon_name = p_icon_name,
    is_active = p_is_active,
    updated_at = now()
  WHERE id = p_button_id;
END;
$$;

-- Enable realtime for live updates
ALTER PUBLICATION supabase_realtime ADD TABLE custom_profile_buttons;/*
  # Add Storyboard Field to Prompts Table

  1. Changes
    - Add `storyboard` column to `prompts` table
      - Type: text
      - Nullable: true
      - Description: Optional storyboard or description for the prompt
  
  2. Notes
    - This field will allow users to add additional context or storyboard
      information when uploading prompts
*/

-- Add storyboard column to prompts table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'storyboard'
  ) THEN
    ALTER TABLE prompts ADD COLUMN storyboard text;
  END IF;
END $$;
/*
  # Admin Password Reset System

  ## Purpose
  Allow admins to reset user passwords from the admin panel with complete audit trail.

  ## Changes
  1. New Tables
    - `password_reset_logs` - Track all password reset activities
      - `id` (uuid, primary key)
      - `user_id` (uuid, references user_profiles)
      - `admin_id` (uuid, references admin_users)
      - `reset_at` (timestamptz)
      - `temp_password_used` (boolean)
      - `new_password_set` (boolean)

  2. Schema Changes
    - Add `password_reset_required` column to user_profiles
    - Add `password_reset_at` column to user_profiles

  3. Functions
    - `admin_reset_user_password()` - Reset user password with admin verification
    - Returns success message with user details

  4. Security
    - Admin token verification required
    - Only admins can reset passwords
    - Complete audit logging
    - RLS policies for password_reset_logs table
*/

-- Add password reset tracking columns to user_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'password_reset_required'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN password_reset_required boolean DEFAULT false;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'password_reset_at'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN password_reset_at timestamptz;
  END IF;
END $$;

-- Create password_reset_logs table
CREATE TABLE IF NOT EXISTS password_reset_logs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES user_profiles(id) ON DELETE CASCADE NOT NULL,
  admin_id uuid REFERENCES admin_users(id) ON DELETE SET NULL,
  reset_at timestamptz DEFAULT now() NOT NULL,
  temp_password_used boolean DEFAULT false,
  new_password_set boolean DEFAULT false,
  reset_reason text,
  created_at timestamptz DEFAULT now() NOT NULL
);

-- Enable RLS on password_reset_logs
ALTER TABLE password_reset_logs ENABLE ROW LEVEL SECURITY;

-- Policy: Admins can view all password reset logs
CREATE POLICY "Admins can view all password reset logs"
  ON password_reset_logs FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = (
        SELECT admin_id FROM admin_sessions
        WHERE token = current_setting('request.headers', true)::json->>'authorization'
        AND expires_at > now()
        LIMIT 1
      )
    )
  );

-- Policy: System can insert password reset logs
CREATE POLICY "System can insert password reset logs"
  ON password_reset_logs FOR INSERT
  TO authenticated
  WITH CHECK (true);

-- Create index for faster lookups
CREATE INDEX IF NOT EXISTS idx_password_reset_logs_user_id ON password_reset_logs(user_id);
CREATE INDEX IF NOT EXISTS idx_password_reset_logs_admin_id ON password_reset_logs(admin_id);
CREATE INDEX IF NOT EXISTS idx_password_reset_logs_reset_at ON password_reset_logs(reset_at DESC);

-- Function to reset user password (admin only)
CREATE OR REPLACE FUNCTION admin_reset_user_password(
  p_admin_token text,
  p_user_id uuid,
  p_new_password text DEFAULT 'user123*'
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_admin_id uuid;
  v_user_email text;
  v_user_name text;
  v_auth_user_id uuid;
BEGIN
  -- Verify admin session token
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_admin_token
    AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid or expired admin session'
    );
  END IF;

  -- Get user details
  SELECT email, full_name, id INTO v_user_email, v_user_name, v_auth_user_id
  FROM user_profiles
  WHERE id = p_user_id;

  IF v_user_email IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'message', 'User not found'
    );
  END IF;

  -- Update password in auth.users table
  UPDATE auth.users
  SET
    encrypted_password = crypt(p_new_password, gen_salt('bf')),
    updated_at = now()
  WHERE id = v_auth_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Failed to update password in auth system'
    );
  END IF;

  -- Mark user as requiring password reset
  UPDATE user_profiles
  SET
    password_reset_required = true,
    password_reset_at = now(),
    updated_at = now()
  WHERE id = p_user_id;

  -- Log the password reset
  INSERT INTO password_reset_logs (user_id, admin_id, reset_reason)
  VALUES (p_user_id, v_admin_id, 'Admin reset from user management panel');

  -- Return success with user details
  RETURN json_build_object(
    'success', true,
    'message', 'Password reset successfully',
    'user_email', v_user_email,
    'user_name', v_user_name,
    'temp_password', p_new_password
  );
END;
$$;/*
  # Create Affiliate Withdrawal System

  1. New Tables
    - `affiliate_withdrawal_requests`
      - `id` (uuid, primary key)
      - `affiliate_id` (uuid, references auth.users)
      - `amount` (numeric, minimum 50)
      - `status` (text: pending, approved, rejected, completed)
      - `payment_method` (text)
      - `bank_name` (text)
      - `bank_account_number` (text)
      - `bank_account_name` (text)
      - `notes` (text, optional)
      - `admin_notes` (text, optional)
      - `processed_by` (uuid, references admin_users)
      - `processed_at` (timestamptz)
      - `created_at` (timestamptz)

  2. Security
    - Enable RLS on affiliate_withdrawal_requests table
    - Add policies for affiliates to create and view own requests
    - Add policies for admins to view and update all requests

  3. Functions
    - submit_affiliate_withdrawal_request: For affiliates to submit withdrawal requests
*/

-- Create affiliate_withdrawal_requests table
CREATE TABLE IF NOT EXISTS affiliate_withdrawal_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  affiliate_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount NUMERIC NOT NULL CHECK (amount >= 50.00),
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'completed')),
  payment_method TEXT NOT NULL DEFAULT 'bank_transfer',
  bank_name TEXT,
  bank_account_number TEXT,
  bank_account_name TEXT,
  notes TEXT,
  admin_notes TEXT,
  processed_by UUID REFERENCES admin_users(id),
  processed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ DEFAULT now()
);

-- Enable RLS
ALTER TABLE affiliate_withdrawal_requests ENABLE ROW LEVEL SECURITY;

-- Drop existing policies if they exist
DROP POLICY IF EXISTS "Affiliates can view own withdrawals" ON affiliate_withdrawal_requests;
DROP POLICY IF EXISTS "Affiliates can create withdrawal requests" ON affiliate_withdrawal_requests;
DROP POLICY IF EXISTS "Admins can view all affiliate withdrawals" ON affiliate_withdrawal_requests;
DROP POLICY IF EXISTS "Admins can update affiliate withdrawals" ON affiliate_withdrawal_requests;

-- Policy: Affiliates can view own withdrawal requests
CREATE POLICY "Affiliates can view own withdrawals"
  ON affiliate_withdrawal_requests
  FOR SELECT
  TO authenticated
  USING (affiliate_id = auth.uid());

-- Policy: Affiliates can create withdrawal requests
CREATE POLICY "Affiliates can create withdrawal requests"
  ON affiliate_withdrawal_requests
  FOR INSERT
  TO authenticated
  WITH CHECK (affiliate_id = auth.uid());

-- Policy: Admins can view all withdrawal requests
CREATE POLICY "Admins can view all affiliate withdrawals"
  ON affiliate_withdrawal_requests
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = (current_setting('request.headers', true)::json->>'x-admin-session')
      AND admin_sessions.expires_at > now()
    )
  );

-- Policy: Admins can update withdrawal requests
CREATE POLICY "Admins can update affiliate withdrawals"
  ON affiliate_withdrawal_requests
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = (current_setting('request.headers', true)::json->>'x-admin-session')
      AND admin_sessions.expires_at > now()
    )
  );

-- Create index for better query performance
CREATE INDEX IF NOT EXISTS idx_affiliate_withdrawal_requests_affiliate_id 
  ON affiliate_withdrawal_requests(affiliate_id);
CREATE INDEX IF NOT EXISTS idx_affiliate_withdrawal_requests_status 
  ON affiliate_withdrawal_requests(status);

-- Function: Submit affiliate withdrawal request
CREATE OR REPLACE FUNCTION submit_affiliate_withdrawal_request(
  p_amount NUMERIC,
  p_payment_method TEXT,
  p_bank_name TEXT,
  p_bank_account_number TEXT,
  p_bank_account_name TEXT,
  p_notes TEXT DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_affiliate_id UUID;
  v_pending_balance DECIMAL;
  v_request_id UUID;
  v_existing_pending_withdrawal DECIMAL;
BEGIN
  v_affiliate_id := auth.uid();

  IF v_affiliate_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not authenticated'
    );
  END IF;

  IF p_amount < 50.00 THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Minimum withdrawal amount is RM50.00'
    );
  END IF;

  SELECT COALESCE(pending_earnings, 0) INTO v_pending_balance
  FROM affiliate_profiles
  WHERE user_id = v_affiliate_id;

  IF v_pending_balance IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Affiliate profile not found'
    );
  END IF;

  SELECT COALESCE(SUM(amount), 0) INTO v_existing_pending_withdrawal
  FROM affiliate_withdrawal_requests
  WHERE affiliate_id = v_affiliate_id
  AND status = 'pending';

  IF (v_pending_balance - v_existing_pending_withdrawal) < p_amount THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Insufficient balance. Available: RM' || (v_pending_balance - v_existing_pending_withdrawal)::TEXT
    );
  END IF;

  INSERT INTO affiliate_withdrawal_requests (
    affiliate_id,
    amount,
    payment_method,
    bank_name,
    bank_account_number,
    bank_account_name,
    notes
  ) VALUES (
    v_affiliate_id,
    p_amount,
    p_payment_method,
    p_bank_name,
    p_bank_account_number,
    p_bank_account_name,
    p_notes
  ) RETURNING id INTO v_request_id;

  RETURN json_build_object(
    'success', true,
    'message', 'Withdrawal request submitted successfully. Admin will review your request.',
    'request_id', v_request_id
  );
END;
$$;

-- Drop and recreate admin function
DROP FUNCTION IF EXISTS admin_get_affiliate_withdrawals(TEXT);

CREATE FUNCTION admin_get_affiliate_withdrawals(p_session_token TEXT)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_result JSON;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('error', 'Invalid or expired admin session');
  END IF;

  SELECT json_agg(row_to_json(t))
  INTO v_result
  FROM (
    SELECT 
      awr.id,
      awr.affiliate_id as user_id,
      awr.amount,
      awr.status,
      awr.payment_method,
      awr.bank_name,
      awr.bank_account_number,
      awr.bank_account_name,
      awr.notes,
      awr.admin_notes,
      awr.processed_at,
      awr.created_at,
      json_build_object(
        'bank_name', awr.bank_name,
        'bank_account_number', awr.bank_account_number,
        'bank_account_name', awr.bank_account_name
      ) as payment_details,
      up.full_name as user_name,
      up.email as user_email
    FROM affiliate_withdrawal_requests awr
    LEFT JOIN user_profiles up ON up.id = awr.affiliate_id
    ORDER BY awr.created_at DESC
  ) t;

  RETURN COALESCE(v_result, '[]'::json);
END;
$$;

-- Drop and recreate admin process function
DROP FUNCTION IF EXISTS admin_process_withdrawal(UUID, TEXT, TEXT, TEXT, TEXT);

CREATE FUNCTION admin_process_withdrawal(
  p_request_id UUID,
  p_status TEXT,
  p_admin_notes TEXT DEFAULT NULL,
  p_transaction_id TEXT DEFAULT NULL,
  p_session_token TEXT DEFAULT NULL
)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id UUID;
  v_affiliate_id UUID;
  v_amount DECIMAL;
  v_current_status TEXT;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
  AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  SELECT affiliate_id, amount, status 
  INTO v_affiliate_id, v_amount, v_current_status
  FROM affiliate_withdrawal_requests
  WHERE id = p_request_id;

  IF v_affiliate_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Withdrawal request not found');
  END IF;

  IF v_current_status != 'pending' THEN
    RETURN json_build_object('success', false, 'error', 'Request has already been processed');
  END IF;

  UPDATE affiliate_withdrawal_requests
  SET 
    status = p_status,
    admin_notes = p_admin_notes,
    processed_by = v_admin_id,
    processed_at = now()
  WHERE id = p_request_id;

  IF p_status = 'completed' OR p_status = 'paid' THEN
    UPDATE affiliate_profiles
    SET 
      pending_earnings = pending_earnings - v_amount,
      paid_earnings = paid_earnings + v_amount,
      updated_at = now()
    WHERE user_id = v_affiliate_id;
  END IF;

  RETURN json_build_object(
    'success', true,
    'message', 'Withdrawal request processed successfully'
  );
END;
$$;
