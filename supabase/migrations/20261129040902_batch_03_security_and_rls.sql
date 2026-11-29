/*
  # Update Admin Registration to Support Full Profile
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

    IF EXISTS (SELECT 1 FROM admin_users WHERE LOWER(email) = v_email_clean) THEN
      RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Email is already registered';
      RETURN;
    END IF;
  END IF;

  INSERT INTO admin_users (
    username, password_hash, email, full_name, phone_number,
    department, job_title, bio, is_active
  )
  VALUES (
    v_username_clean, crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
  )
  RETURNING id INTO v_admin_id;

  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT v_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

/*
  # Fix Ambiguous Email Column Reference
*/

DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text);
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
    username, password_hash, email, full_name, phone_number,
    department, job_title, bio, is_active
  )
  VALUES (
    v_username_clean, crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
  )
  RETURNING id INTO v_admin_id;

  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT v_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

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
  v_email_clean := TRIM(LOWER(p_email));
  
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
    'id', au.id, 'username', au.username, 'full_name', au.full_name,
    'email', au.email, 'phone_number', au.phone_number, 'department', au.department,
    'job_title', au.job_title, 'bio', au.bio, 'avatar_url', au.avatar_url
  ) INTO v_updated_admin;

  IF v_updated_admin IS NULL THEN
    RETURN QUERY SELECT false, 'Admin not found'::text, NULL::jsonb;
    RETURN;
  END IF;

  PERFORM log_admin_activity(
    p_admin_id, 'profile_update', 'Updated profile information',
    'admin_users', p_admin_id, NULL, NULL
  );

  RETURN QUERY SELECT true, 'Profile updated successfully'::text, v_updated_admin;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_auth_user_for_admin(admin_uuid uuid, admin_username text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  auth_user_email text;
  temp_password text;
BEGIN
  auth_user_email := 'admin-' || admin_uuid::text || '@system.local';
  temp_password := encode(gen_random_bytes(32), 'hex');
  
  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = admin_uuid) THEN
    INSERT INTO auth.users (
      id, instance_id, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
    ) VALUES (
      admin_uuid, '00000000-0000-0000-0000-000000000000',
      auth_user_email, crypt(temp_password, gen_salt('bf')), NOW(),
      jsonb_build_object('provider', 'email', 'providers', ARRAY['email'], 'admin_id', admin_uuid::text, 'is_admin', true),
      jsonb_build_object('username', admin_username, 'is_admin', true),
      NOW(), NOW(), 'authenticated', 'authenticated'
    );
    
    INSERT INTO auth.identities (
      provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at
    ) VALUES (
      admin_uuid::text, admin_uuid,
      jsonb_build_object('sub', admin_uuid::text, 'email', auth_user_email, 'email_verified', true),
      'email', NOW(), NOW(), NOW()
    );
  END IF;
END;
$$;

COMMENT ON FUNCTION register_new_admin IS 'Register new admin with explicit email column qualification to avoid ambiguity with user_profiles.email';
COMMENT ON FUNCTION update_admin_profile IS 'Update admin profile with explicit email column qualification to avoid ambiguity';
COMMENT ON FUNCTION create_auth_user_for_admin IS 'Create auth user for admin with renamed email variable to avoid column name conflicts';

/*
  # Fix Ambiguous admin_id Column Reference in RLS Policies
*/

DROP POLICY IF EXISTS "Admins can view own activity logs" ON admin_activity_logs;
DROP POLICY IF EXISTS "Admins can view own preferences" ON admin_preferences;
DROP POLICY IF EXISTS "Admins can update own preferences" ON admin_preferences;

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

COMMENT ON POLICY "Admins can view own activity logs" ON admin_activity_logs IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';
COMMENT ON POLICY "Admins can view own preferences" ON admin_preferences IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';
COMMENT ON POLICY "Admins can update own preferences" ON admin_preferences IS 
  'RLS policy with explicit admin_id qualification to avoid ambiguity in subqueries';

/*
  # Fix Variable Name Ambiguity in register_new_admin Function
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
    username, password_hash, email, full_name, phone_number,
    department, job_title, bio, is_active
  )
  VALUES (
    v_username_clean, crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
  )
  RETURNING id INTO v_admin_id;

  BEGIN
    INSERT INTO admin_preferences (admin_id)
    SELECT v_admin_id
    ON CONFLICT (admin_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Failed to create admin preferences: %', SQLERRM;
  END;

  RETURN QUERY
  SELECT v_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

COMMENT ON FUNCTION register_new_admin IS 
  'Register new admin with SELECT-based INSERT to avoid ambiguity between variables and table columns';

/*
  # Final Fix with variable_conflict use_column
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
    username, password_hash, email, full_name, phone_number,
    department, job_title, bio, is_active
  )
  VALUES (
    v_username_clean, crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
  )
  RETURNING id INTO v_admin_id;

  INSERT INTO admin_preferences (admin_id)
  VALUES (v_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT v_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

/*
  # Final Solution with renamed output columns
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
    username, password_hash, email, full_name, phone_number,
    department, job_title, bio, is_active
  )
  VALUES (
    v_username_clean, crypt(p_password, gen_salt('bf')),
    NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
    NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
    NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
  )
  RETURNING id INTO v_new_admin_id;

  INSERT INTO public.admin_preferences (admin_id)
  VALUES (v_new_admin_id)
  ON CONFLICT (admin_id) DO NOTHING;

  RETURN QUERY
  SELECT v_new_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

/*
  # Fix User Registration RLS Policies
*/

DROP POLICY IF EXISTS "Users can insert their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can insert own profile" ON user_profiles;

CREATE POLICY "Allow profile creation during signup"
  ON user_profiles
  FOR INSERT
  WITH CHECK (true);

DROP POLICY IF EXISTS "Users can view their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can view all profiles" ON user_profiles;

CREATE POLICY "Users can view all profiles"
  ON user_profiles
  FOR SELECT
  TO authenticated
  USING (true);

DROP POLICY IF EXISTS "Users can update their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;

CREATE POLICY "Users can update own profile"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER AS $$
DECLARE
  v_full_name text;
  v_email text;
BEGIN
  v_email := COALESCE(NEW.email, '');
  v_full_name := COALESCE(NEW.raw_user_meta_data->>'full_name', 'User');
  
  IF v_email = '' THEN
    RAISE LOG 'Warning: User email is empty for user %', NEW.id;
    v_email := 'user_' || NEW.id || '@placeholder.local';
  END IF;
  
  RAISE LOG 'Creating profile for user: % with email: %', NEW.id, v_email;
  
  BEGIN
    INSERT INTO public.user_profiles (id, email, full_name)
    VALUES (NEW.id, v_email, v_full_name)
    ON CONFLICT (id) DO UPDATE
    SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;
    
    RAISE LOG 'Successfully created user_profile for user: %', NEW.id;
  EXCEPTION
    WHEN OTHERS THEN
      RAISE LOG 'Error creating user_profile for user %: %', NEW.id, SQLERRM;
  END;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION handle_new_user();

GRANT USAGE ON SCHEMA public TO authenticated, anon;
GRANT SELECT, INSERT, UPDATE ON public.user_profiles TO authenticated;

/*
  # Fix Admin Registration RLS and Permissions
*/

GRANT EXECUTE ON FUNCTION check_username_available(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION register_new_admin(text, text, text, text, text, text, text, text) TO anon, authenticated;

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
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is required'::text;
    RETURN;
  END IF;

  IF LENGTH(v_username_clean) < 3 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username must be at least 3 characters'::text;
    RETURN;
  END IF;

  IF NOT check_username_available(v_username_clean) THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Username is already taken'::text;
    RETURN;
  END IF;

  IF p_password IS NULL OR LENGTH(p_password) < 6 THEN
    RETURN QUERY SELECT NULL::uuid, NULL::text, NULL::text, false, 'Password must be at least 6 characters'::text;
    RETURN;
  END IF;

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

  BEGIN
    INSERT INTO admin_users (
      username, password_hash, email, full_name, phone_number,
      department, job_title, bio, is_active
    )
    VALUES (
      v_username_clean, crypt(p_password, gen_salt('bf')),
      NULLIF(v_email_clean, ''), NULLIF(TRIM(p_full_name), ''),
      NULLIF(TRIM(p_phone_number), ''), NULLIF(TRIM(p_department), ''),
      NULLIF(TRIM(p_job_title), ''), NULLIF(TRIM(p_bio), ''), true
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

  BEGIN
    INSERT INTO admin_preferences (admin_id)
    VALUES (v_new_admin_id)
    ON CONFLICT (admin_id) DO NOTHING;
  EXCEPTION
    WHEN OTHERS THEN
      RAISE LOG 'Warning: Failed to create admin_preferences for %: %', v_new_admin_id, SQLERRM;
  END;

  RETURN QUERY
  SELECT v_new_admin_id, v_username_clean, v_email_clean, true,
         'Admin account created successfully'::text;
END;
$$;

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

GRANT EXECUTE ON FUNCTION check_username_available(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION register_new_admin(text, text, text, text, text, text, text, text) TO anon, authenticated;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

/*
  # Create Admin Profile Access Functions
*/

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
    au.id, au.username, au.full_name, au.email, au.phone_number,
    au.department, au.job_title, au.bio, au.avatar_url,
    au.created_at, au.last_login, au.last_password_change
  FROM admin_users au
  WHERE au.id = p_admin_id
  AND au.is_active = true;
END;
$$;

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
  AND expires_at > now();
  
  RETURN COALESCE(session_count, 0);
END;
$$;

GRANT EXECUTE ON FUNCTION get_admin_profile(uuid) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION get_admin_sessions_count(uuid) TO authenticated, anon;

/*
  # Create Admin Preferences Access Functions
*/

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
    ap.theme_preference, ap.notification_email, ap.notification_browser,
    ap.dashboard_layout, ap.language_preference, ap.timezone, ap.items_per_page
  FROM admin_preferences ap
  WHERE ap.admin_id = p_admin_id;
END;
$$;

GRANT EXECUTE ON FUNCTION get_admin_preferences(uuid) TO authenticated, anon;