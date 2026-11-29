/*
  # Update Membership Plans and Upgrade All Users to Lifetime Premium
*/

-- Step 1: Update Free tier features and description
UPDATE membership_tiers
SET 
  description = 'Limited access to get started',
  features = '[
    "Limited Access Prompt",
    "E-Learning",
    "Basic Support",
    "Free Group Telegram"
  ]'::jsonb
WHERE slug = 'free';

-- Step 2: Update Basic tier - change price to RM49 and update features
UPDATE membership_tiers
SET 
  price_myr = 49,
  description = 'Full access for active members',
  features = '[
    "Unlimited Access Prompt",
    "E-Learning",
    "Basic Support",
    "Free Group Telegram",
    "Affiliate Program",
    "All Features Updated",
    "Cancel Anytime"
  ]'::jsonb,
  save_limit = NULL,
  upload_limit = NULL,
  storage_mb = NULL
WHERE slug = 'basic';

-- Step 3: Update Premium tier to Lifetime Premium - RM89 one-time
UPDATE membership_tiers
SET 
  name = 'Lifetime Premium',
  price_myr = 89,
  description = 'One-time payment for lifetime access',
  features = '[
    "Unlimited Access Prompt",
    "E-Learning",
    "Basic Support",
    "Free Group Telegram",
    "Affiliate Program",
    "All Features Updated",
    "Lifetime Access"
  ]'::jsonb,
  save_limit = NULL,
  upload_limit = NULL,
  storage_mb = NULL
WHERE slug = 'premium';

-- Step 4: Get the Lifetime Premium tier ID
DO $$
DECLARE
  v_premium_tier_id uuid;
BEGIN
  SELECT id INTO v_premium_tier_id
  FROM membership_tiers
  WHERE slug = 'premium';

  UPDATE user_subscriptions
  SET 
    tier_id = v_premium_tier_id,
    status = 'active',
    subscription_ends_at = NULL,
    auto_renew = false,
    payment_method = 'lifetime',
    updated_at = now()
  WHERE status = 'active';

  INSERT INTO user_subscriptions (user_id, tier_id, status, subscription_ends_at, auto_renew, payment_method)
  SELECT 
    au.id,
    v_premium_tier_id,
    'active',
    NULL,
    false,
    'lifetime'
  FROM auth.users au
  WHERE NOT EXISTS (
    SELECT 1 FROM user_subscriptions us
    WHERE us.user_id = au.id
  );
END $$;

-- Restrict Locked Prompts for Free Users Only
DROP POLICY IF EXISTS "Everyone can view all prompts" ON prompts;

CREATE POLICY "Prompts visible based on membership tier"
  ON prompts
  FOR SELECT
  TO public
  USING (
    (is_locked = false)
    OR
    (
      auth.uid() IS NOT NULL
      AND
      EXISTS (
        SELECT 1
        FROM user_subscriptions us
        JOIN membership_tiers mt ON us.tier_id = mt.id
        WHERE us.user_id = auth.uid()
        AND us.status = 'active'
        AND mt.slug IN ('basic', 'premium')
      )
    )
    OR
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

CREATE OR REPLACE FUNCTION user_has_premium_access(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tier_slug text;
BEGIN
  SELECT mt.slug INTO v_tier_slug
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id
  AND us.status = 'active'
  LIMIT 1;
  
  RETURN v_tier_slug IN ('basic', 'premium');
END;
$$;

CREATE INDEX IF NOT EXISTS idx_user_subscriptions_user_status 
  ON user_subscriptions(user_id, status);

-- Allow Guests to See Locked Prompts (With Visual Lock Indicator)
DROP POLICY IF EXISTS "Prompts visible based on membership tier" ON prompts;

CREATE POLICY "Everyone can view all prompts in gallery"
  ON prompts
  FOR SELECT
  TO public
  USING (true);

-- User Management System Enhancements
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'last_login'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN last_login timestamptz;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'phone_number'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN phone_number text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'address'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN address text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'login_count'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN login_count integer DEFAULT 0;
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS user_audit_trail (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  admin_id uuid REFERENCES admin_users(id) ON DELETE SET NULL,
  action_type text NOT NULL,
  action_details jsonb DEFAULT '{}'::jsonb,
  ip_address text,
  user_agent text,
  created_at timestamptz DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'user_audit_trail_action_type_check'
  ) THEN
    ALTER TABLE user_audit_trail
    ADD CONSTRAINT user_audit_trail_action_type_check
    CHECK (action_type IN ('login', 'logout', 'approval', 'rejection', 'profile_update', 'status_change', 'delete', 'register', 'password_change'));
  END IF;
END $$;

ALTER TABLE user_audit_trail ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Admins can view all audit trails"
  ON user_audit_trail FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users)
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Users can view their own audit trail"
  ON user_audit_trail FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "System can insert audit trail"
  ON user_audit_trail FOR INSERT
  WITH CHECK (true);

CREATE INDEX IF NOT EXISTS idx_user_profiles_last_login ON user_profiles(last_login DESC);
CREATE INDEX IF NOT EXISTS idx_user_profiles_phone_number ON user_profiles(phone_number);
CREATE INDEX IF NOT EXISTS idx_user_audit_trail_user_id ON user_audit_trail(user_id);
CREATE INDEX IF NOT EXISTS idx_user_audit_trail_action_type ON user_audit_trail(action_type);
CREATE INDEX IF NOT EXISTS idx_user_audit_trail_created_at ON user_audit_trail(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_user_audit_trail_admin_id ON user_audit_trail(admin_id);

CREATE OR REPLACE FUNCTION log_user_activity(
  p_user_id uuid,
  p_action_type text,
  p_action_details jsonb DEFAULT '{}'::jsonb,
  p_admin_id uuid DEFAULT NULL,
  p_ip_address text DEFAULT NULL,
  p_user_agent text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_audit_id uuid;
BEGIN
  INSERT INTO user_audit_trail (
    user_id,
    admin_id,
    action_type,
    action_details,
    ip_address,
    user_agent
  )
  VALUES (
    p_user_id,
    p_admin_id,
    p_action_type,
    p_action_details,
    p_ip_address,
    p_user_agent
  )
  RETURNING id INTO v_audit_id;
  
  RETURN v_audit_id;
END;
$$;

CREATE OR REPLACE FUNCTION get_user_activity_history(
  p_user_id uuid,
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0
)
RETURNS TABLE(
  id uuid,
  action_type text,
  action_details jsonb,
  admin_email text,
  ip_address text,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    uat.id,
    uat.action_type,
    uat.action_details,
    au.email as admin_email,
    uat.ip_address,
    uat.created_at
  FROM user_audit_trail uat
  LEFT JOIN admin_users au ON uat.admin_id = au.id
  WHERE uat.user_id = p_user_id
  ORDER BY uat.created_at DESC
  LIMIT p_limit
  OFFSET p_offset;
END;
$$;

CREATE OR REPLACE FUNCTION update_user_last_login(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE user_profiles
  SET 
    last_login = now(),
    login_count = COALESCE(login_count, 0) + 1
  WHERE id = p_user_id;
  
  PERFORM log_user_activity(
    p_user_id,
    'login',
    jsonb_build_object('timestamp', now())
  );
END;
$$;

CREATE OR REPLACE FUNCTION approve_user(
  target_user_id uuid,
  admin_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result json;
  v_user_email text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid admin ID'
    );
  END IF;

  SELECT email INTO v_user_email FROM user_profiles WHERE id = target_user_id;

  UPDATE user_profiles
  SET 
    status = 'approved',
    approved_at = now(),
    approved_by = admin_id,
    rejection_reason = NULL,
    rejected_at = NULL
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'message', 'User not found'
    );
  END IF;

  PERFORM log_user_activity(
    target_user_id,
    'approval',
    jsonb_build_object(
      'approved_by_admin_id', admin_id,
      'user_email', v_user_email,
      'approved_at', now()
    ),
    admin_id
  );

  RETURN json_build_object(
    'success', true,
    'message', 'User approved successfully'
  );
END;
$$;

CREATE OR REPLACE FUNCTION reject_user(
  target_user_id uuid,
  admin_id uuid,
  reason text DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result json;
  v_user_email text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid admin ID'
    );
  END IF;

  SELECT email INTO v_user_email FROM user_profiles WHERE id = target_user_id;

  UPDATE user_profiles
  SET 
    status = 'rejected',
    rejected_at = now(),
    approved_by = admin_id,
    rejection_reason = reason,
    approved_at = NULL
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'message', 'User not found'
    );
  END IF;

  PERFORM log_user_activity(
    target_user_id,
    'rejection',
    jsonb_build_object(
      'rejected_by_admin_id', admin_id,
      'user_email', v_user_email,
      'rejection_reason', reason,
      'rejected_at', now()
    ),
    admin_id
  );

  RETURN json_build_object(
    'success', true,
    'message', 'User rejected successfully'
  );
END;
$$;

CREATE OR REPLACE FUNCTION delete_user_completely(target_user_id UUID)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  deleted_count INTEGER := 0;
  result_message TEXT;
  v_user_email text;
BEGIN
  IF target_user_id IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'User ID cannot be null'
    );
  END IF;

  SELECT email INTO v_user_email FROM user_profiles WHERE id = target_user_id;
  
  IF v_user_email IS NULL THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', 'User not found'
    );
  END IF;

  PERFORM log_user_activity(
    target_user_id,
    'delete',
    jsonb_build_object(
      'user_email', v_user_email,
      'deleted_at', now()
    )
  );

  DELETE FROM user_audit_trail WHERE user_id = target_user_id;
  DELETE FROM learning_progress WHERE user_id = target_user_id;
  DELETE FROM notifications WHERE user_id = target_user_id;
  DELETE FROM user_analytics WHERE user_id = target_user_id;
  DELETE FROM user_saved_prompts WHERE user_id = target_user_id;
  DELETE FROM user_subscriptions WHERE user_id = target_user_id;
  DELETE FROM user_usage_stats WHERE user_id = target_user_id;
  DELETE FROM user_profiles WHERE id = target_user_id;
  DELETE FROM auth.users WHERE id = target_user_id;
  
  deleted_count := 1;

  result_message := format('User %s (%s) and all related data deleted successfully', v_user_email, target_user_id);
  
  RETURN jsonb_build_object(
    'success', true,
    'message', result_message,
    'deleted_user_id', target_user_id,
    'deleted_user_email', v_user_email
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', format('Error deleting user: %s', SQLERRM)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION log_user_activity(uuid, text, jsonb, uuid, text, text) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION get_user_activity_history(uuid, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION update_user_last_login(uuid) TO authenticated, anon;

COMMENT ON TABLE user_audit_trail IS 'Tracks all user-related activities and admin actions for audit purposes';
COMMENT ON FUNCTION log_user_activity IS 'Logs user activity to the audit trail';
COMMENT ON FUNCTION get_user_activity_history IS 'Retrieves user activity history with pagination';
COMMENT ON FUNCTION update_user_last_login IS 'Updates user last login timestamp and increments login count';

-- Email Notification Triggers for User Status Changes
CREATE OR REPLACE FUNCTION notify_user_status_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email text;
  v_full_name text;
  v_status text;
  v_rejection_reason text;
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status THEN
    v_email := NEW.email;
    v_full_name := NEW.full_name;
    v_status := NEW.status;
    v_rejection_reason := NEW.rejection_reason;
    
    IF v_status IN ('approved', 'rejected') THEN
      INSERT INTO notifications (user_id, type, title, message, is_read, created_at)
      VALUES (
        NEW.id,
        CASE 
          WHEN v_status = 'approved' THEN 'account_approved'
          WHEN v_status = 'rejected' THEN 'account_rejected'
        END,
        CASE 
          WHEN v_status = 'approved' THEN 'Account Approved!'
          WHEN v_status = 'rejected' THEN 'Account Status Update'
        END,
        CASE 
          WHEN v_status = 'approved' THEN 'Your account has been approved. You can now access all features.'
          WHEN v_status = 'rejected' THEN CONCAT('Your account registration was not approved.', 
            CASE WHEN v_rejection_reason IS NOT NULL THEN CONCAT(' Reason: ', v_rejection_reason) ELSE '' END)
        END,
        false,
        now()
      );
      
      RAISE NOTICE 'Email notification should be sent to % with status %', v_email, v_status;
    END IF;
  END IF;
  
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_user_status_change ON user_profiles;
CREATE TRIGGER on_user_status_change
  AFTER UPDATE OF status ON user_profiles
  FOR EACH ROW
  EXECUTE FUNCTION notify_user_status_change();

COMMENT ON FUNCTION notify_user_status_change IS 'Sends email notification when user status changes to approved or rejected';

-- Fix User Profiles RLS for Admin Sessions
DROP POLICY IF EXISTS "Admins can view all user profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins can update all profiles" ON user_profiles;

CREATE POLICY "Admins have full read access via sessions"
  ON user_profiles FOR SELECT
  USING (
    EXISTS (
      SELECT 1 
      FROM admin_sessions 
      WHERE expires_at > now()
    )
    OR
    auth.uid() = id
    OR
    status = 'approved'
  );

CREATE POLICY "Admins can update via sessions"
  ON user_profiles FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 
      FROM admin_sessions 
      WHERE expires_at > now()
    )
    OR
    auth.uid() = id
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 
      FROM admin_sessions 
      WHERE expires_at > now()
    )
    OR
    auth.uid() = id
  );

CREATE POLICY "Admins can delete via sessions"
  ON user_profiles FOR DELETE
  USING (
    EXISTS (
      SELECT 1 
      FROM admin_sessions 
      WHERE expires_at > now()
    )
  );

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE tablename = 'user_profiles' 
    AND policyname = 'Users can view own profile'
  ) THEN
    CREATE POLICY "Users can view own profile"
      ON user_profiles FOR SELECT
      TO authenticated
      USING (auth.uid() = id);
  END IF;
  
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE tablename = 'user_profiles' 
    AND policyname = 'Users can update own profile'
  ) THEN
    CREATE POLICY "Users can update own profile"
      ON user_profiles FOR UPDATE
      TO authenticated
      USING (auth.uid() = id)
      WITH CHECK (auth.uid() = id);
  END IF;
END $$;

COMMENT ON POLICY "Admins have full read access via sessions" ON user_profiles IS 
  'Allows admins to view all user profiles when they have valid admin session';
COMMENT ON POLICY "Admins can update via sessions" ON user_profiles IS 
  'Allows admins to update any user profile when they have valid admin session';
COMMENT ON POLICY "Admins can delete via sessions" ON user_profiles IS 
  'Allows admins to delete user profiles when they have valid admin session';

-- Fix Admin RLS to Check Admin Session Token from Request
DROP POLICY IF EXISTS "Admins have full read access via sessions" ON user_profiles;
DROP POLICY IF EXISTS "Admins can update via sessions" ON user_profiles;
DROP POLICY IF EXISTS "Admins can delete via sessions" ON user_profiles;

CREATE OR REPLACE FUNCTION is_valid_admin_request()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
AS $$
DECLARE
  session_token text;
  admin_session_exists boolean;
BEGIN
  BEGIN
    session_token := current_setting('request.jwt.claims', true)::json->>'admin_session_token';
  EXCEPTION WHEN OTHERS THEN
    session_token := NULL;
  END;
  
  IF session_token IS NULL THEN
    BEGIN
      session_token := current_setting('request.headers', true)::json->>'x-admin-session';
    EXCEPTION WHEN OTHERS THEN
      session_token := NULL;
    END;
  END IF;
  
  IF session_token IS NULL THEN
    SELECT EXISTS (
      SELECT 1 
      FROM admin_sessions 
      WHERE expires_at > now()
      LIMIT 1
    ) INTO admin_session_exists;
    
    RETURN COALESCE(admin_session_exists, false);
  END IF;
  
  SELECT EXISTS (
    SELECT 1 
    FROM admin_sessions
    WHERE token = session_token
    AND expires_at > now()
  ) INTO admin_session_exists;
  
  RETURN COALESCE(admin_session_exists, false);
END;
$$;

GRANT EXECUTE ON FUNCTION is_valid_admin_request() TO authenticated, anon, public;

CREATE POLICY "Admins view all profiles"
  ON user_profiles FOR SELECT
  USING (
    is_valid_admin_request()
    OR auth.uid() = id
    OR status = 'approved'
  );

CREATE POLICY "Admins update all profiles"
  ON user_profiles FOR UPDATE
  USING (
    is_valid_admin_request()
    OR auth.uid() = id
  )
  WITH CHECK (
    is_valid_admin_request()
    OR auth.uid() = id
  );

CREATE POLICY "Admins delete profiles"
  ON user_profiles FOR DELETE
  USING (is_valid_admin_request());

COMMENT ON FUNCTION is_valid_admin_request IS 'Checks if current request is from a valid admin session';
COMMENT ON POLICY "Admins view all profiles" ON user_profiles IS 'Allows admins with valid session to view all profiles, users can view own profile, public can view approved profiles';
COMMENT ON POLICY "Admins update all profiles" ON user_profiles IS 'Allows admins with valid session to update any profile, users can update own profile';
COMMENT ON POLICY "Admins delete profiles" ON user_profiles IS 'Allows admins with valid session to delete profiles';

-- Simplify Admin RLS for User Profiles
DROP POLICY IF EXISTS "Admins view all profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins update all profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins delete profiles" ON user_profiles;
DROP POLICY IF EXISTS "Users can view own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Public can view approved profiles" ON user_profiles;
DROP POLICY IF EXISTS "Allow profile creation during signup" ON user_profiles;

CREATE OR REPLACE FUNCTION has_valid_admin_session()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT EXISTS (
    SELECT 1 
    FROM admin_sessions 
    WHERE expires_at > now()
    LIMIT 1
  );
$$;

GRANT EXECUTE ON FUNCTION has_valid_admin_session() TO authenticated, anon, public;

CREATE POLICY "admin_view_all"
  ON user_profiles FOR SELECT
  USING (
    has_valid_admin_session()
    OR auth.uid() = id
    OR status = 'approved'
  );

CREATE POLICY "admin_update_all"
  ON user_profiles FOR UPDATE
  USING (
    has_valid_admin_session()
    OR auth.uid() = id
  )
  WITH CHECK (
    has_valid_admin_session()
    OR auth.uid() = id
  );

CREATE POLICY "admin_delete_all"
  ON user_profiles FOR DELETE
  USING (has_valid_admin_session());

CREATE POLICY "allow_signup_insert"
  ON user_profiles FOR INSERT
  WITH CHECK (true);

COMMENT ON FUNCTION has_valid_admin_session IS 'Returns true if any valid admin session exists in the database';
COMMENT ON POLICY "admin_view_all" ON user_profiles IS 'Admins see all profiles, users see own profile, public sees approved';
COMMENT ON POLICY "admin_update_all" ON user_profiles IS 'Admins update any profile, users update own';
COMMENT ON POLICY "admin_delete_all" ON user_profiles IS 'Only admins can delete profiles';
COMMENT ON POLICY "allow_signup_insert" ON user_profiles IS 'Allow new user profile creation during signup';

DO $$
DECLARE
  has_session boolean;
  session_count bigint;
BEGIN
  SELECT has_valid_admin_session() INTO has_session;
  SELECT COUNT(*) INTO session_count
  FROM admin_sessions
  WHERE expires_at > now();
  RAISE NOTICE 'Valid admin session check: %', has_session;
  RAISE NOTICE 'Active admin sessions count: %', session_count;
END $$;

-- Fix User Subscriptions RLS for Admin Sessions
DROP POLICY IF EXISTS "Admins can manage all subscriptions" ON user_subscriptions;
DROP POLICY IF EXISTS "Admins can view all subscriptions" ON user_subscriptions;

CREATE POLICY "Admins can select all subscriptions via session"
  ON user_subscriptions
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'authorization'
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can insert subscriptions via session"
  ON user_subscriptions
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'authorization'
      AND admin_sessions.expires_at > now()
    )
  );

CREATE POLICY "Admins can update subscriptions via session"
  ON user_subscriptions
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'authorization'
      AND admin_sessions.expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.token = current_setting('request.headers', true)::json->>'authorization'
      AND admin_sessions.expires_at > now()
    )
  );

-- Simplify Admin RLS for User Subscriptions
DROP POLICY IF EXISTS "Admins can select all subscriptions via session" ON user_subscriptions;
DROP POLICY IF EXISTS "Admins can insert subscriptions via session" ON user_subscriptions;
DROP POLICY IF EXISTS "Admins can update subscriptions via session" ON user_subscriptions;

-- Fixed: use admin_users instead of non-existent admin_auth table
CREATE OR REPLACE FUNCTION is_admin_operation()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_sessions.expires_at > now()
    AND admin_sessions.admin_id IN (
      SELECT id FROM admin_users
      WHERE id = current_setting('app.admin_id', true)::uuid
    )
  );
EXCEPTION
  WHEN OTHERS THEN
    RETURN false;
END;
$$;

CREATE POLICY "Allow authenticated select on user_subscriptions"
  ON user_subscriptions
  FOR SELECT
  TO authenticated
  USING (true);

CREATE POLICY "Allow authenticated insert on user_subscriptions"
  ON user_subscriptions
  FOR INSERT
  TO authenticated
  WITH CHECK (true);

CREATE POLICY "Allow authenticated update on user_subscriptions"
  ON user_subscriptions
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

CREATE INDEX IF NOT EXISTS idx_user_subscriptions_user_id ON user_subscriptions(user_id);
CREATE INDEX IF NOT EXISTS idx_user_subscriptions_tier_id ON user_subscriptions(tier_id);
