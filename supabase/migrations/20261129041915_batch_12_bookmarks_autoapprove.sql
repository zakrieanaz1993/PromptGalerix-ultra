/*
  # Fix Content Edit History - Remove Admin Constraint
*/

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

ALTER TABLE content_edit_history ALTER COLUMN admin_id DROP NOT NULL;

/*
  # Fix unsave trigger to use OLD.user_id
  Only apply if user_saved_prompts exists.
*/

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_name = 'user_saved_prompts'
  ) THEN
    DROP TRIGGER IF EXISTS trigger_on_save_prompt ON user_saved_prompts;
    DROP TRIGGER IF EXISTS trigger_on_unsave_prompt ON user_saved_prompts;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION trigger_update_save_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_user_id uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_user_id := NEW.user_id;
  ELSIF TG_OP = 'DELETE' THEN
    v_user_id := OLD.user_id;
  END IF;

  IF v_user_id IS NOT NULL THEN
    PERFORM update_save_count(v_user_id);
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  ELSE
    RETURN NEW;
  END IF;
END;
$$;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_name = 'user_saved_prompts'
  ) THEN
    CREATE TRIGGER trigger_on_save_prompt
      AFTER INSERT ON user_saved_prompts
      FOR EACH ROW
      EXECUTE FUNCTION trigger_update_save_count();

    CREATE TRIGGER trigger_on_unsave_prompt
      AFTER DELETE ON user_saved_prompts
      FOR EACH ROW
      EXECUTE FUNCTION trigger_update_save_count();
  END IF;
END $$;

/*
  # Create User Bookmarks Table for Learning Content
  Table already exists; add bookmarked_at column and policies/indexes.
*/

CREATE TABLE IF NOT EXISTS user_bookmarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  learning_content_id uuid NOT NULL REFERENCES learning_content(id) ON DELETE CASCADE,
  bookmarked_at timestamptz DEFAULT now(),
  UNIQUE(user_id, learning_content_id)
);

-- Add bookmarked_at column to existing table if missing
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_bookmarks' AND column_name = 'bookmarked_at'
  ) THEN
    ALTER TABLE user_bookmarks ADD COLUMN bookmarked_at timestamptz DEFAULT now();
  END IF;
END $$;

ALTER TABLE user_bookmarks ENABLE ROW LEVEL SECURITY;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'user_bookmarks' AND policyname = 'Users can view their own bookmarks'
  ) THEN
    CREATE POLICY "Users can view their own bookmarks"
      ON user_bookmarks
      FOR SELECT
      TO authenticated
      USING (auth.uid() = user_id);
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'user_bookmarks' AND policyname = 'Users can insert their own bookmarks'
  ) THEN
    CREATE POLICY "Users can insert their own bookmarks"
      ON user_bookmarks
      FOR INSERT
      TO authenticated
      WITH CHECK (auth.uid() = user_id);
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'user_bookmarks' AND policyname = 'Users can delete their own bookmarks'
  ) THEN
    CREATE POLICY "Users can delete their own bookmarks"
      ON user_bookmarks
      FOR DELETE
      TO authenticated
      USING (auth.uid() = user_id);
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_user_bookmarks_user_id ON user_bookmarks(user_id);
CREATE INDEX IF NOT EXISTS idx_user_bookmarks_content_id ON user_bookmarks(learning_content_id);
CREATE INDEX IF NOT EXISTS idx_user_bookmarks_bookmarked_at ON user_bookmarks(bookmarked_at DESC);

/*
  # Auto Approve Free Users on Signup
*/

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

ALTER TABLE user_profiles 
ALTER COLUMN status SET DEFAULT 'approved';

/*
  # Add Admin Visibility Control
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'admin_users' AND column_name = 'is_public'
  ) THEN
    ALTER TABLE admin_users ADD COLUMN is_public boolean DEFAULT false;
  END IF;
END $$;

COMMENT ON COLUMN admin_users.is_public IS 'Controls whether admin account is visible in public listings. False = hidden from public view.';

CREATE INDEX IF NOT EXISTS idx_admin_users_is_public ON admin_users(is_public) WHERE is_public = true;

DROP POLICY IF EXISTS "Admins can view all admin users" ON admin_users;
DROP POLICY IF EXISTS "Public can view active admins" ON admin_users;
DROP POLICY IF EXISTS "Admin sessions can view all admins" ON admin_users;
DROP POLICY IF EXISTS "Public can only view public admins" ON admin_users;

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

GRANT SELECT ON admin_users TO anon, authenticated;

/*
  # Update Admin Registration to Hide New Admins from Public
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
*/

DROP FUNCTION IF EXISTS update_admin_visibility(uuid, boolean, text);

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
  SELECT admin_id INTO v_performing_admin_id
  FROM admin_sessions
  WHERE token = p_admin_session_token
  AND expires_at > now();

  IF v_performing_admin_id IS NULL THEN
    RETURN QUERY SELECT false, 'Invalid or expired admin session'::text;
    RETURN;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = p_target_admin_id) THEN
    RETURN QUERY SELECT false, 'Target admin not found'::text;
    RETURN;
  END IF;

  SELECT username INTO v_target_username
  FROM admin_users
  WHERE id = p_target_admin_id;

  UPDATE admin_users
  SET is_public = p_is_public,
      updated_at = now()
  WHERE id = p_target_admin_id;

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

GRANT EXECUTE ON FUNCTION update_admin_visibility(uuid, boolean, text) TO authenticated, anon;

/*
  # Create Optimized User Profiles View for Admin
  Note: user_profiles has no username column; omitted from view.
*/

DROP VIEW IF EXISTS admin_user_profiles_with_membership;

CREATE VIEW admin_user_profiles_with_membership AS
SELECT 
  up.id,
  up.email,
  up.full_name,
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

GRANT SELECT ON admin_user_profiles_with_membership TO authenticated;

COMMENT ON VIEW admin_user_profiles_with_membership IS 'Optimized view for admin user management - combines user profiles with membership data to eliminate N+1 queries';

/*
  # Add Performance Indexes for Faster Queries
*/

CREATE INDEX IF NOT EXISTS idx_prompts_created_at 
  ON prompts(created_at DESC);

CREATE INDEX IF NOT EXISTS idx_prompts_category 
  ON prompts(category);

CREATE INDEX IF NOT EXISTS idx_prompts_is_locked 
  ON prompts(is_locked);

CREATE INDEX IF NOT EXISTS idx_prompts_locked_created 
  ON prompts(is_locked, created_at DESC);

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_name = 'user_saved_prompts'
  ) THEN
    CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_user_id 
      ON user_saved_prompts(user_id);
    CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_prompt_id 
      ON user_saved_prompts(prompt_id);
    CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_composite 
      ON user_saved_prompts(user_id, prompt_id);
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_user_galleries_user_id 
  ON user_galleries(user_id);

CREATE INDEX IF NOT EXISTS idx_user_galleries_created_at 
  ON user_galleries(created_at DESC);

CREATE INDEX IF NOT EXISTS idx_learning_content_created_at 
  ON learning_content(created_at DESC);

CREATE INDEX IF NOT EXISTS idx_user_profiles_email 
  ON user_profiles(email);

CREATE INDEX IF NOT EXISTS idx_user_profiles_status 
  ON user_profiles(status);

/*
  # Add Profile Image Support
*/

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'hero_image_url'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN hero_image_url text;
  END IF;
END $$;

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'profile-images',
  'profile-images',
  true,
  10485760,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO NOTHING;

DO $$
BEGIN
  DROP POLICY IF EXISTS "Public read access for profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can upload own profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can update own profile images" ON storage.objects;
  DROP POLICY IF EXISTS "Users can delete own profile images" ON storage.objects;
END $$;

CREATE POLICY "Public read access for profile images"
ON storage.objects FOR SELECT
TO public
USING (bucket_id = 'profile-images');

CREATE POLICY "Users can upload own profile images"
ON storage.objects FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
);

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

CREATE POLICY "Users can delete own profile images"
ON storage.objects FOR DELETE
TO authenticated
USING (
  bucket_id = 'profile-images' AND
  (storage.foldername(name))[1] = auth.uid()::text
);
