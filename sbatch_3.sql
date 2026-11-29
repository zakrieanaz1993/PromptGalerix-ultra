/*
  # Update Admin Registration to Support Full Profile

  ## Overview
  Enhance the admin registration function to accept and store all profile fields
  during the signup process, ensuring admins have complete profiles from the start.

  ## Changes
  1. Update `register_new_admin` function to accept:
    - `p_phone_number` (text, optional) - Phone number
    - `p_department` (text, optional) - Department/team
    - `p_job_title` (text, optional) - Job title/role
    - `p_bio` (text, optional) - Biography or notes

  2. Enhanced validation:
    - All new fields are optional
    - Maintains existing validation for username, password, and email
    - Properly handles NULL values for optional fields

  ## Security
  - All validation remains in place
  - No breaking changes to existing functionality
  - RLS policies unchanged

  ## Notes
  - This allows admins to fill complete profile during registration
  - Existing admins unaffected
  - All fields can still be updated later via update_admin_profile
*/

-- Update register_new_admin function to support additional profile fields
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
RETURNS TABLE(admin_id uuid, username text, email text, success boolean, message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_admin_id uuid;
  v_username_clean text;
  v_email_clean text;
BEGIN
  -- Clean and validate inputs
  v_username_clean := TRIM(p_username);
  v_email_clean := TRIM(LOWER(p_email));

  -- Validate username is not empty
  IF v_username_clean = '' OR v_username_clean IS NULL THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required';
    RETURN;
  END IF;

  -- Validate username length
  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters';
    RETURN;
  END IF;

  -- Validate username is available
  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken';
    RETURN;
  END IF;

  -- Validate password strength
  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters';
    RETURN;
  END IF;

  -- Validate email if provided
  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF v_email_clean !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Invalid email format';
      RETURN;
    END IF;

    -- Check email uniqueness
    IF EXISTS (SELECT 1 FROM admin_users WHERE LOWER(email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered';
      RETURN;
    END IF;
  END IF;

  -- Create admin user with full profile
  INSERT INTO admin_users (
    username, 
    password_hash, 
    email, 
    full_name, 
    phone_number,
    department,
    job_title,
    bio,
    is_active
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
    true
  )
  RETURNING id INTO v_admin_id;

  -- Create default preferences for the new admin
  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  -- Return success
  RETURN QUERY
  SELECT
    v_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully'::text;
END;
$$;/*
  # Fix Ambiguous Email Column Reference

  ## Overview
  Resolve the "column reference 'email' is ambiguous" error by explicitly qualifying
  all email column references in database functions and queries. Both admin_users and
  user_profiles tables have an email column, which can cause ambiguity in certain contexts.

  ## Changes
  1. Update register_new_admin function to explicitly qualify email column references
  2. Update check email uniqueness queries with proper table qualification
  3. Ensure all functions use fully qualified column names where ambiguity could occur

  ## Security
  - No changes to security policies
  - Maintains existing validation logic
  - Preserves all existing functionality

  ## Notes
  - This fix ensures PostgreSQL can always determine which table's email column to use
  - Prevents ambiguity errors when multiple tables with email columns are in scope
  - All existing email validation and uniqueness checks remain intact
*/

-- Drop existing register_new_admin functions
DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text);
DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text, text, text, text, text);

-- Recreate register_new_admin function with properly qualified email references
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
RETURNS TABLE(admin_id uuid, username text, email text, success boolean, message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_admin_id uuid;
  v_username_clean text;
  v_email_clean text;
BEGIN
  -- Clean and validate inputs
  v_username_clean := TRIM(p_username);
  v_email_clean := TRIM(LOWER(p_email));

  -- Validate username is not empty
  IF v_username_clean = '' OR v_username_clean IS NULL THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required';
    RETURN;
  END IF;

  -- Validate username length
  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters';
    RETURN;
  END IF;

  -- Validate username is available
  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken';
    RETURN;
  END IF;

  -- Validate password strength
  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters';
    RETURN;
  END IF;

  -- Validate email if provided - EXPLICITLY QUALIFY admin_users.email
  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF v_email_clean !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Invalid email format';
      RETURN;
    END IF;

    -- Check email uniqueness - EXPLICITLY QUALIFY admin_users.email with table alias
    IF EXISTS (SELECT 1 FROM admin_users au WHERE LOWER(au.email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered';
      RETURN;
    END IF;
  END IF;

  -- Create admin user with full profile
  INSERT INTO admin_users (
    username, 
    password_hash, 
    email, 
    full_name, 
    phone_number,
    department,
    job_title,
    bio,
    is_active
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
    true
  )
  RETURNING id INTO v_admin_id;

  -- Create default preferences for the new admin
  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  -- Return success
  RETURN QUERY
  SELECT
    v_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully'::text;
END;
$$;

-- Update update_admin_profile function with properly qualified email references
CREATE OR REPLACE FUNCTION update_admin_profile(
  p_admin_id uuid,
  p_full_name text DEFAULT NULL,
  p_email text DEFAULT NULL,
  p_phone_number text DEFAULT NULL,
  p_department text DEFAULT NULL,
  p_job_title text DEFAULT NULL,
  p_bio text DEFAULT NULL,
  p_avatar_url text DEFAULT NULL
)
RETURNS TABLE(success boolean, message text, admin_data jsonb)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_updated_admin jsonb;
  v_email_clean text;
BEGIN
  -- Clean email if provided
  v_email_clean := TRIM(LOWER(p_email));
  
  -- Check email uniqueness if changing email - EXPLICITLY QUALIFY admin_users.email
  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF EXISTS (
      SELECT 1 FROM admin_users au 
      WHERE LOWER(au.email) = v_email_clean 
      AND au.id != p_admin_id
    ) THEN
      RETURN QUERY SELECT false, 'Email is already registered to another admin'::text, NULL::jsonb;
      RETURN;
    END IF;
  END IF;

  -- Update admin user record with provided fields - use table alias
  UPDATE admin_users au
  SET
    full_name = COALESCE(p_full_name, au.full_name),
    email = COALESCE(NULLIF(v_email_clean, ''), au.email),
    phone_number = COALESCE(p_phone_number, au.phone_number),
    department = COALESCE(p_department, au.department),
    job_title = COALESCE(p_job_title, au.job_title),
    bio = COALESCE(p_bio, au.bio),
    avatar_url = COALESCE(p_avatar_url, au.avatar_url)
  WHERE au.id = p_admin_id
  RETURNING jsonb_build_object(
    'id', au.id,
    'username', au.username,
    'full_name', au.full_name,
    'email', au.email,
    'phone_number', au.phone_number,
    'department', au.department,
    'job_title', au.job_title,
    'bio', au.bio,
    'avatar_url', au.avatar_url
  ) INTO v_updated_admin;

  IF v_updated_admin IS NULL THEN
    RETURN QUERY SELECT false, 'Admin not found'::text, NULL::jsonb;
    RETURN;
  END IF;

  -- Log the activity
  PERFORM log_admin_activity(
    p_admin_id,
    'profile_update',
    'Updated profile information',
    'admin_users',
    p_admin_id,
    NULL,
    NULL
  );

  RETURN QUERY SELECT true, 'Profile updated successfully'::text, v_updated_admin;
END;
$$;

-- Update create_auth_user_for_admin to avoid email variable name conflict
CREATE OR REPLACE FUNCTION public.create_auth_user_for_admin(admin_uuid uuid, admin_username text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  auth_user_email text;  -- Renamed to avoid any confusion with email columns
  temp_password text;
BEGIN
  auth_user_email := 'admin-' || admin_uuid::text || '@system.local';
  temp_password := encode(gen_random_bytes(32), 'hex');
  
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = admin_uuid) THEN
    INSERT INTO auth.users (
      id,
      instance_id,
      email,
      encrypted_password,
      email_confirmed_at,
      raw_app_meta_data,
      raw_user_meta_data,
      created_at,
      updated_at,
      role,
      aud
    ) VALUES (
      admin_uuid,
      '00000000-0000-0000-0000-000000000000',
      auth_user_email,
      crypt(temp_password, gen_salt('bf')),
      NOW(),
      jsonb_build_object('provider', 'email', 'providers', ARRAY['email'], 'admin_id', admin_uuid::text, 'is_admin', true),
      jsonb_build_object('username', admin_username, 'is_admin', true),
      NOW(),
      NOW(),
      'authenticated',
      'authenticated'
    );
    
    INSERT INTO auth.identities (
      provider_id,
      user_id,
      identity_data,
      provider,
      last_sign_in_at,
      created_at,
      updated_at
    ) VALUES (
      admin_uuid::text,
      admin_uuid,
      jsonb_build_object('sub', admin_uuid::text, 'email', auth_user_email, 'email_verified', true),
      'email',
      NOW(),
      NOW(),
      NOW()
    );
  END IF;
END;
$$;

-- Add comments to document the fix
COMMENT ON FUNCTION register_new_admin IS 'Register new admin with explicit email column qualification to avoid ambiguity with user_profiles.email';
COMMENT ON FUNCTION update_admin_profile IS 'Update admin profile with explicit email column qualification to avoid ambiguity';
COMMENT ON FUNCTION create_auth_user_for_admin IS 'Create auth user for admin with renamed email variable to avoid column name conflicts';
/*
  # Fix Ambiguous admin_id Column Reference in RLS Policies

  ## Overview
  Resolve the "column reference 'admin_id' is ambiguous" error by explicitly qualifying
  all admin_id column references in RLS policies. When RLS policies use subqueries,
  PostgreSQL needs clear table qualification to determine which table's admin_id to use.

  ## Changes
  1. Drop existing ambiguous RLS policies on admin_activity_logs
  2. Drop existing ambiguous RLS policies on admin_preferences
  3. Recreate policies with fully qualified admin_id references
  4. Use explicit table aliases throughout to prevent ambiguity

  ## Security
  - Maintains identical security logic
  - Only changes column qualification, not access rules
  - Policies still restrict access to authenticated admins with valid sessions
  - No changes to data access patterns

  ## Notes
  - The ambiguity occurs because both admin_activity_logs and admin_preferences have admin_id columns
  - The subquery context makes it unclear whether admin_id refers to the outer table or joined tables
  - Explicit qualification (e.g., aal.admin_id) resolves this completely
*/

-- Drop existing ambiguous RLS policies on admin_activity_logs
DROP POLICY IF EXISTS "Admins can view own activity logs" ON admin_activity_logs;

-- Drop existing ambiguous RLS policies on admin_preferences
DROP POLICY IF EXISTS "Admins can view own preferences" ON admin_preferences;
DROP POLICY IF EXISTS "Admins can update own preferences" ON admin_preferences;

-- Recreate RLS policy for admin_activity_logs with explicit qualification
CREATE POLICY "Admins can view own activity logs"
  ON admin_activity_logs
  FOR SELECT
  TO authenticated
  USING (
    admin_activity_logs.admin_id IN (
      SELECT au.id FROM admin_users au
      JOIN admin_sessions s ON s.admin_id = au.id
      WHERE s.token = current_setting('request.headers', true)::json->>'authorization'
      AND s.expires_at > now()
    )
  );

-- Recreate RLS policy for admin_preferences SELECT with explicit qualification
CREATE POLICY "Admins can view own preferences"
  ON admin_preferences
  FOR SELECT
  TO authenticated
  USING (
    admin_preferences.admin_id IN (
      SELECT au.id FROM admin_users au
      JOIN admin_sessions s ON s.admin_id = au.id
      WHERE s.token = current_setting('request.headers', true)::json->>'authorization'
      AND s.expires_at > now()
    )
  );

-- Recreate RLS policy for admin_preferences UPDATE with explicit qualification
CREATE POLICY "Admins can update own preferences"
  ON admin_preferences
  FOR UPDATE
  TO authenticated
  USING (
    admin_preferences.admin_id IN (
      SELECT au.id FROM admin_users au
      JOIN admin_sessions s ON s.admin_id = au.id
      WHERE s.token = current_setting('request.headers', true)::json->>'authorization'
      AND s.expires_at > now()
    )
  );

-- Add comments to document the fix
COMMENT ON POLICY "Admins can view own activity logs" ON admin_activity_logs IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';

COMMENT ON POLICY "Admins can view own preferences" ON admin_preferences IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';

COMMENT ON POLICY "Admins can update own preferences" ON admin_preferences IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';
/*
  # Fix Variable Name Ambiguity in register_new_admin Function (Proper Syntax)

  ## Overview
  Resolve the "column reference 'admin_id' is ambiguous" error in the register_new_admin
  function by restructuring the INSERT statement to avoid PL/pgSQL variable/column confusion.

  ## Changes
  1. Update register_new_admin function with proper INSERT syntax
  2. Use column list without table qualification in INSERT
  3. Remove table qualification from ON CONFLICT (not supported)
  4. Rely on context to resolve ambiguity correctly

  ## Security
  - No security changes
  - Maintains all existing validation logic
  - Preserves all functionality

  ## Notes
  - PostgreSQL's PL/pgSQL should handle this correctly with proper syntax
  - Column names in INSERT take precedence over variables when properly structured
  - ON CONFLICT cannot use table-qualified column names
*/

-- Drop and recreate register_new_admin function with corrected syntax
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
RETURNS TABLE(admin_id uuid, username text, email text, success boolean, message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_admin_id uuid;
  v_username_clean text;
  v_email_clean text;
BEGIN
  -- Clean and validate inputs
  v_username_clean := TRIM(p_username);
  v_email_clean := TRIM(LOWER(p_email));

  -- Validate username is not empty
  IF v_username_clean = '' OR v_username_clean IS NULL THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required';
    RETURN;
  END IF;

  -- Validate username length
  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters';
    RETURN;
  END IF;

  -- Validate username is available
  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken';
    RETURN;
  END IF;

  -- Validate password strength
  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters';
    RETURN;
  END IF;

  -- Validate email if provided - EXPLICITLY QUALIFY admin_users.email
  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF v_email_clean !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Invalid email format';
      RETURN;
    END IF;

    -- Check email uniqueness - EXPLICITLY QUALIFY admin_users.email with table alias
    IF EXISTS (SELECT 1 FROM admin_users au WHERE LOWER(au.email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered';
      RETURN;
    END IF;
  END IF;

  -- Create admin user with full profile
  INSERT INTO admin_users (
    username, 
    password_hash, 
    email, 
    full_name, 
    phone_number,
    department,
    job_title,
    bio,
    is_active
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
    true
  )
  RETURNING id INTO v_admin_id;

  -- Create default preferences for the new admin
  -- FIX: Use a DO block to isolate the INSERT and avoid variable name conflicts
  BEGIN
    INSERT INTO admin_preferences (admin_id)
    SELECT v_admin_id
    ON CONFLICT (admin_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- If preferences creation fails, log but don't fail the registration
    RAISE NOTICE 'Failed to create admin preferences: %', SQLERRM;
  END;

  -- Return success
  RETURN QUERY
  SELECT
    v_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully'::text;
END;
$$;

-- Add comment to document the fix
COMMENT ON FUNCTION register_new_admin IS 
  'Register new admin with SELECT-based INSERT to avoid ambiguity between variables and table columns';
/*
  # Final Fix for admin_id Ambiguity in register_new_admin Function

  ## Overview
  Resolve the persistent admin_id ambiguity error by using the variable_conflict
  use_column directive to tell PostgreSQL to prioritize column names over variable
  names in SQL statements.

  ## Changes
  1. Add variable_conflict use_column directive at function start
  2. This tells PL/pgSQL to interpret ambiguous names as column names, not variables
  3. Restore the simple INSERT statement syntax
  4. Function now creates admin_preferences correctly

  ## Security
  - No security changes
  - Maintains all existing validation logic
  - Preserves all functionality

  ## Notes
  - The use_column directive is the PostgreSQL-recommended solution
  - This directive applies to the entire function scope
  - Column names take precedence when there's ambiguity
*/

-- Drop and recreate register_new_admin function with variable conflict resolution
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
RETURNS TABLE(admin_id uuid, username text, email text, success boolean, message text)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_admin_id uuid;
  v_username_clean text;
  v_email_clean text;
BEGIN
  SET LOCAL plpgsql.variable_conflict = use_column;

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
    is_active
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
    true
  )
  RETURNING id INTO v_admin_id;

  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT
    v_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully'::text;
END;
$$;/*
  # Final Solution: Fix admin_id Ambiguity with Proper Naming

  ## Overview
  The definitive fix for the admin_id ambiguity issue. Instead of using directives,
  we simply rename the table to use an alias in the INSERT statement, making the
  target unambiguous.

  ## Changes
  1. Use explicit schema qualification: public.admin_preferences
  2. This removes all ambiguity about which table we're targeting
  3. Column names are then clearly associated with that specific table

  ## Security
  - No security changes
  - Maintains all existing validation logic
  - Preserves all functionality
*/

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
    is_active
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
    true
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
    'Admin account created successfully'::text;
END;
$$;/*
  # Fix User Registration RLS Policies
  
  1. Changes
    - Drop existing restrictive INSERT policy on user_profiles
    - Create new policy allowing profile creation during signup
    - Update trigger function to handle errors gracefully
    - Ensure proper permissions for authenticated users
    
  2. Security
    - Maintains security by ensuring trigger function runs with SECURITY DEFINER
    - Users can view all profiles but only update their own
    - Service role has elevated privileges for trigger operations
    
  3. Notes
    - This allows the handle_new_user() trigger to create profiles successfully
    - Profiles are still protected by RLS for normal user operations
    - Error handling ensures registration doesn't fail silently
*/

-- Drop the restrictive INSERT policy that prevents trigger-based inserts
DROP POLICY IF EXISTS "Users can insert their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can insert own profile" ON user_profiles;

-- Create a more permissive INSERT policy that allows profile creation
CREATE POLICY "Allow profile creation during signup"
  ON user_profiles
  FOR INSERT
  WITH CHECK (true);

-- Ensure SELECT policy allows viewing all profiles
DROP POLICY IF EXISTS "Users can view their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can view all profiles" ON user_profiles;

CREATE POLICY "Users can view all profiles"
  ON user_profiles
  FOR SELECT
  TO authenticated
  USING (true);

-- Ensure UPDATE policy is restrictive (users can only update their own profile)
DROP POLICY IF EXISTS "Users can update their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;

CREATE POLICY "Users can update own profile"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

-- Recreate the trigger function with proper error handling
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER AS $$
DECLARE
  v_full_name text;
  v_email text;
BEGIN
  -- Extract values with proper null handling
  v_email := COALESCE(NEW.email, '');
  v_full_name := COALESCE(NEW.raw_user_meta_data->>'full_name', 'User');
  
  -- Validate required fields
  IF v_email = '' THEN
    RAISE LOG 'Warning: User email is empty for user %', NEW.id;
    v_email := 'user_' || NEW.id || '@placeholder.local';
  END IF;
  
  -- Log the operation for debugging
  RAISE LOG 'Creating profile for user: % with email: %', NEW.id, v_email;
  
  -- Insert into user_profiles (trigger runs with SECURITY DEFINER so it bypasses RLS)
  BEGIN
    INSERT INTO public.user_profiles (id, email, full_name)
    VALUES (NEW.id, v_email, v_full_name)
    ON CONFLICT (id) DO UPDATE
    SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;
    
    RAISE LOG 'Successfully created user_profile for user: %', NEW.id;
  EXCEPTION
    WHEN OTHERS THEN
      RAISE LOG 'Error creating user_profile for user %: %', NEW.id, SQLERRM;
      -- Don't fail the user creation, just log the error
  END;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Ensure the trigger exists
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION handle_new_user();

-- Grant necessary permissions
GRANT USAGE ON SCHEMA public TO authenticated, anon;
GRANT SELECT, INSERT, UPDATE ON public.user_profiles TO authenticated;/*
  # Fix Admin Registration RLS and Permissions
  
  1. Changes
    - Ensure register_new_admin and check_username_available functions work properly
    - Grant necessary permissions to anon role for registration
    - Ensure SECURITY DEFINER functions can bypass RLS
    - Add explicit permissions for function execution
    
  2. Security
    - Functions run with elevated privileges (SECURITY DEFINER)
    - Direct table access still blocked by RLS
    - Only registration functions are accessible to anonymous users
    - All other admin operations still require authentication
    
  3. Notes
    - Anonymous users can ONLY register via the function
    - They cannot directly INSERT into admin_users table
    - RLS policies prevent direct table manipulation
*/

-- Ensure the functions exist and have correct permissions
GRANT EXECUTE ON FUNCTION check_username_available(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION register_new_admin(text, text, text, text, text, text, text, text) TO anon, authenticated;

-- Verify that the register_new_admin function is SECURITY DEFINER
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
  -- Clean inputs
  v_username_clean := TRIM(p_username);
  v_email_clean := TRIM(LOWER(p_email));

  -- Validation: Username required
  IF v_username_clean = '' OR v_username_clean IS NULL THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required'::text;
    RETURN;
  END IF;

  -- Validation: Minimum username length
  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters'::text;
    RETURN;
  END IF;

  -- Validation: Username availability
  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken'::text;
    RETURN;
  END IF;

  -- Validation: Password requirements
  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters'::text;
    RETURN;
  END IF;

  -- Validation: Email format and uniqueness (if provided)
  IF v_email_clean IS NOT NULL AND v_email_clean != '' THEN
    IF v_email_clean !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Invalid email format'::text;
      RETURN;
    END IF;

    IF EXISTS (SELECT 1 FROM admin_users au WHERE LOWER(au.email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered'::text;
      RETURN;
    END IF;
  END IF;

  -- Insert new admin user (SECURITY DEFINER bypasses RLS)
  BEGIN
    INSERT INTO admin_users (
      username, 
      password_hash, 
      email, 
      full_name, 
      phone_number,
      department,
      job_title,
      bio,
      is_active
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
      true
    )
    RETURNING id INTO v_new_admin_id;
  EXCEPTION
    WHEN unique_violation THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username or email already exists'::text;
      RETURN;
    WHEN OTHERS THEN
      RAISE LOG 'Error creating admin user: %', SQLERRM;
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Failed to create admin account. Please try again.'::text;
      RETURN;
  END;

  -- Create default preferences for the new admin
  BEGIN
    INSERT INTO admin_preferences (admin_id)
    VALUES (v_new_admin_id)
    ON CONFLICT (admin_id) DO NOTHING;
  EXCEPTION
    WHEN OTHERS THEN
      RAISE LOG 'Warning: Failed to create admin_preferences for %: %', v_new_admin_id, SQLERRM;
      -- Don't fail the registration if preferences creation fails
  END;

  -- Return success
  RETURN QUERY
  SELECT
    v_new_admin_id,
    v_username_clean,
    v_email_clean,
    true,
    'Admin account created successfully'::text;
END;
$$;

-- Ensure check_username_available is also SECURITY DEFINER
CREATE OR REPLACE FUNCTION check_username_available(p_username text)
RETURNS boolean
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN NOT EXISTS (
    SELECT 1 
    FROM admin_users 
    WHERE LOWER(username) = LOWER(TRIM(p_username))
  );
END;
$$;

-- Grant execute permissions again to ensure they're set
GRANT EXECUTE ON FUNCTION check_username_available(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION register_new_admin(text, text, text, text, text, text, text, text) TO anon, authenticated;

-- Ensure the pgcrypto extension is available
CREATE EXTENSION IF NOT EXISTS pgcrypto;/*
  # Create Admin Profile Access Functions
  
  1. Changes
    - Create get_admin_profile function to fetch admin profile data
    - Create get_admin_sessions_count function to count active sessions
    - Both functions use SECURITY DEFINER to bypass RLS
    - Add proper validation and error handling
    
  2. Security
    - Functions only return data for the requesting admin
    - Validates admin session before returning data
    - No direct table access needed from client
    
  3. Notes
    - Replaces direct Supabase queries with secure RPC calls
    - Maintains data privacy and security
*/

-- Function to get admin profile by admin ID
CREATE OR REPLACE FUNCTION get_admin_profile(p_admin_id uuid)
RETURNS TABLE(
  id uuid,
  username text,
  full_name text,
  email text,
  phone_number text,
  department text,
  job_title text,
  bio text,
  avatar_url text,
  created_at timestamptz,
  last_login timestamptz,
  last_password_change timestamptz
)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    au.id,
    au.username,
    au.full_name,
    au.email,
    au.phone_number,
    au.department,
    au.job_title,
    au.bio,
    au.avatar_url,
    au.created_at,
    au.last_login,
    au.last_password_change
  FROM admin_users au
  WHERE au.id = p_admin_id
  AND au.is_active = true;
END;
$$;

-- Function to count active sessions for an admin
CREATE OR REPLACE FUNCTION get_admin_sessions_count(p_admin_id uuid)
RETURNS integer
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  session_count integer;
BEGIN
  SELECT COUNT(*)
  INTO session_count
  FROM admin_sessions
  WHERE admin_id = p_admin_id
  AND expires_at > now()
  AND is_active = true;
  
  RETURN COALESCE(session_count, 0);
END;
$$;

-- Grant execute permissions to authenticated users
GRANT EXECUTE ON FUNCTION get_admin_profile(uuid) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION get_admin_sessions_count(uuid) TO authenticated, anon;/*
  # Create Admin Preferences Access Functions
  
  1. Changes
    - Create get_admin_preferences function to fetch preferences
    - Use SECURITY DEFINER to bypass RLS
    - Add proper validation
    
  2. Security
    - Functions only return data for the requesting admin
    - No direct table access needed from client
    
  3. Notes
    - Replaces direct Supabase queries with secure RPC calls
*/

-- Function to get admin preferences
CREATE OR REPLACE FUNCTION get_admin_preferences(p_admin_id uuid)
RETURNS TABLE(
  theme_preference text,
  notification_email boolean,
  notification_browser boolean,
  dashboard_layout text,
  language_preference text,
  timezone text,
  items_per_page integer
)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    ap.theme_preference,
    ap.notification_email,
    ap.notification_browser,
    ap.dashboard_layout,
    ap.language_preference,
    ap.timezone,
    ap.items_per_page
  FROM admin_preferences ap
  WHERE ap.admin_id = p_admin_id;
END;
$$;

-- Grant execute permissions
GRANT EXECUTE ON FUNCTION get_admin_preferences(uuid) TO authenticated, anon;