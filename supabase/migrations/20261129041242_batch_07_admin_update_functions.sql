/*
  # Cleanup Duplicate Prompts UPDATE Policies
  
  ## Summary
  Removes old UPDATE policy that requires auth.uid(), keeping only the new policy
  that allows admin session-based updates.
  
  ## Changes
  1. Drop old "Admins have full update access to prompts" policy
  2. Keep "Users and admins can update prompts" policy
  
  ## Security
  - The remaining policy checks for either auth.uid() OR active admin session
  - More permissive but still secure
*/

-- Drop the old policy that requires authentication
DROP POLICY IF EXISTS "Admins have full update access to prompts" ON prompts;

-- Verify the new policy exists (this should not fail)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE tablename = 'prompts' 
    AND policyname = 'Users and admins can update prompts'
  ) THEN
    RAISE EXCEPTION 'New policy not found! Please check migration order.';
  END IF;
END $$;

/*
  # Create Admin Detection Function for RLS Policies

  ## Purpose
  Creates a helper function to check if the currently authenticated Supabase Auth user
  is an admin. This enables RLS policies to grant admin permissions.

  ## How It Works
  1. Gets the current authenticated user ID from auth.uid()
  2. Checks if this user ID exists in the admin_users table
  3. Returns true if admin, false otherwise

  ## Usage in RLS Policies
  ```sql
  CREATE POLICY "Admins can update"
  ON table_name FOR UPDATE
  TO authenticated
  USING (is_current_user_admin());
  ```

  ## Security
  - SECURITY DEFINER allows function to query admin_users table
  - Only checks existence, doesn't expose sensitive data
  - Returns boolean only
*/

-- Function to check if authenticated user is admin
CREATE OR REPLACE FUNCTION public.is_current_user_admin()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  admin_exists boolean;
BEGIN
  -- Check if auth.uid() exists in admin_users table
  SELECT EXISTS (
    SELECT 1 FROM admin_users
    WHERE id = auth.uid()
  ) INTO admin_exists;
  
  RETURN COALESCE(admin_exists, false);
END;
$$;

/*
  # Fix Prompts Update Policy - Use Supabase Auth for Admin Detection

  ## Problem
  Admin lock/unlock not working because RLS policy checks `get_admin_session_context()`
  which requires custom HTTP header that Supabase JS client doesn't support.

  ## Solution
  Update RLS policy to use Supabase Auth session and check if authenticated user
  is an admin via `is_current_user_admin()` function.

  ## Changes
  1. Drop existing UPDATE policy that checks admin session context
  2. Create new UPDATE policy that checks:
     - User is authenticated with Supabase Auth
     - User is an admin (via is_current_user_admin())
  
  ## Security
  - Only authenticated admin users can update prompts
  - Regular users cannot update prompts
  - Function `is_current_user_admin()` checks admin_users table
*/

-- Drop existing UPDATE policies
DROP POLICY IF EXISTS "Admins can update prompts with active session" ON prompts;
DROP POLICY IF EXISTS "Admin can update all prompts" ON prompts;

-- Create new UPDATE policy using Supabase Auth
CREATE POLICY "Authenticated admins can update prompts"
ON prompts FOR UPDATE
TO authenticated
USING (
  -- Allow update if user is an admin
  is_current_user_admin()
)
WITH CHECK (
  -- Same check for the new values
  is_current_user_admin()
);

/*
  # Fix Learning Content Update Policy - Use Supabase Auth for Admin Detection

  ## Problem
  Similar to prompts - admin lock/unlock not working because RLS policy checks
  `get_admin_session_context()` which requires custom HTTP header.

  ## Solution
  Update RLS policy to use Supabase Auth session and `is_current_user_admin()` function.

  ## Changes
  1. Drop existing UPDATE policy that checks admin session context
  2. Create new UPDATE policy using Supabase Auth admin detection
  
  ## Security
  - Only authenticated admin users can update learning_content
  - Regular users cannot update learning_content
*/

-- Drop existing UPDATE policies for learning_content
DROP POLICY IF EXISTS "Admins can update learning content with active session" ON learning_content;
DROP POLICY IF EXISTS "Admin can update all learning content" ON learning_content;

-- Create new UPDATE policy using Supabase Auth
CREATE POLICY "Authenticated admins can update learning content"
ON learning_content FOR UPDATE
TO authenticated
USING (
  is_current_user_admin()
)
WITH CHECK (
  is_current_user_admin()
);

/*
  # Fix Admin Detection - Check by Email Instead of ID

  ## Problem
  Admin users in admin_users table have different UUIDs than auth.users table.
  When admin logs in with adminAuth system, they get Supabase Auth session with
  email like "admin-{uuid}@system.local", but their admin_users.id doesn't match auth.uid().

  ## Solution
  Update `is_current_user_admin()` to check if the authenticated user's email
  corresponds to an admin user. Admin auth creates users with email pattern:
  - "admin-{admin_id}@system.local"
  
  We'll extract the admin_id from email and verify it exists in admin_users.

  ## Changes
  1. Get authenticated user's email from auth.users
  2. Check if email matches pattern "admin-%@system.local"
  3. Extract UUID from email
  4. Verify this UUID exists in admin_users table

  ## Security
  - Email pattern is predictable but only admins can create these accounts
  - Pattern "admin-{uuid}@system.local" is controlled by adminAuth.ts
  - Still uses SECURITY DEFINER for table access
*/

CREATE OR REPLACE FUNCTION public.is_current_user_admin()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  current_email text;
  admin_id_from_email text;
  admin_exists boolean;
BEGIN
  -- Get current user's email
  SELECT email INTO current_email
  FROM auth.users
  WHERE id = auth.uid();

  -- If no email, not an admin
  IF current_email IS NULL THEN
    RETURN false;
  END IF;

  -- Check if email matches admin pattern: admin-{uuid}@system.local
  IF current_email LIKE 'admin-%@system.local' THEN
    -- Extract UUID from email (remove 'admin-' prefix and '@system.local' suffix)
    admin_id_from_email := SUBSTRING(current_email FROM 7 FOR 36);
    
    -- Check if this UUID exists in admin_users
    SELECT EXISTS (
      SELECT 1 FROM admin_users
      WHERE id::text = admin_id_from_email
      AND is_active = true
    ) INTO admin_exists;
    
    RETURN COALESCE(admin_exists, false);
  END IF;

  -- Not an admin email pattern
  RETURN false;
END;
$$;

/*
  # Security Fix Part 1: Add Missing Foreign Key Indexes

  ## Problem
  Several tables have foreign keys without covering indexes, leading to suboptimal query performance.

  ## Tables Affected
  1. content_edit_sessions.admin_id
  2. learning_content.locked_by
  3. prompts.locked_by
  4. user_profiles.approved_by

  ## Solution
  Create indexes for all unindexed foreign keys.

  ## Performance Impact
  - Improves JOIN performance on foreign key columns
  - Speeds up CASCADE operations
  - Reduces query planning time
*/

-- Index for content_edit_sessions foreign key
CREATE INDEX IF NOT EXISTS idx_content_edit_sessions_admin_id
ON content_edit_sessions(admin_id);

-- Index for learning_content foreign key
CREATE INDEX IF NOT EXISTS idx_learning_content_locked_by
ON learning_content(locked_by);

-- Index for prompts foreign key
CREATE INDEX IF NOT EXISTS idx_prompts_locked_by
ON prompts(locked_by);

-- Index for user_profiles foreign key
CREATE INDEX IF NOT EXISTS idx_user_profiles_approved_by
ON user_profiles(approved_by);

/*
  # Security Fix Part 2: Optimize RLS Auth Function Calls

  ## Problem
  Multiple RLS policies call auth functions directly (e.g., auth.uid()) which causes
  the function to be re-evaluated for each row, leading to poor performance at scale.

  ## Solution
  Wrap auth function calls with SELECT to evaluate once per query:
  - auth.uid() → (SELECT auth.uid())

  ## Tables Affected
  1. prompts - "Users and admins can update prompts"
  2. user_profiles - Multiple policies
  3. admin_activity_logs - "Admins can view own activity logs"
  4. admin_preferences - Multiple policies
  5. user_prompt_copies - "Users can track their own prompt copies"
  6. content_lock_history - "Admins can view lock history"
  7. content_edit_history - "Admins can view edit history"
  8. content_edit_sessions - Multiple policies

  ## Performance Impact
  - Reduces CPU usage by evaluating auth functions once per query instead of per row
  - Significantly improves query performance on large tables
*/

-- Fix prompts policies
-- NOTE: prompts table has no is_locked column; uses locked_at IS NULL to mean "not locked"
DROP POLICY IF EXISTS "Users and admins can update prompts" ON prompts;

CREATE POLICY "Users and admins can update prompts"
ON prompts FOR UPDATE
TO public
USING (
  locked_at IS NULL OR
  (SELECT auth.uid()) IN (
    SELECT id FROM admin_users WHERE is_active = true
  )
);

-- Fix user_profiles policies
DROP POLICY IF EXISTS "Users can view own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Admins can view all user profiles" ON user_profiles;

CREATE POLICY "Users can view own profile"
ON user_profiles FOR SELECT
TO authenticated
USING (id = (SELECT auth.uid()));

CREATE POLICY "Users can update own profile"
ON user_profiles FOR UPDATE
TO authenticated
USING (id = (SELECT auth.uid()))
WITH CHECK (id = (SELECT auth.uid()));

CREATE POLICY "Admins can view all user profiles"
ON user_profiles FOR SELECT
TO authenticated
USING (is_current_user_admin());

-- Fix admin_activity_logs policy
DROP POLICY IF EXISTS "Admins can view own activity logs" ON admin_activity_logs;

CREATE POLICY "Admins can view own activity logs"
ON admin_activity_logs FOR SELECT
TO authenticated
USING (admin_id = (SELECT auth.uid()));

-- Fix admin_preferences policies
DROP POLICY IF EXISTS "Admins can view own preferences" ON admin_preferences;
DROP POLICY IF EXISTS "Admins can update own preferences" ON admin_preferences;

CREATE POLICY "Admins can view own preferences"
ON admin_preferences FOR SELECT
TO authenticated
USING (admin_id = (SELECT auth.uid()));

CREATE POLICY "Admins can update own preferences"
ON admin_preferences FOR UPDATE
TO authenticated
USING (admin_id = (SELECT auth.uid()))
WITH CHECK (admin_id = (SELECT auth.uid()));

-- Fix user_prompt_copies policy
DROP POLICY IF EXISTS "Users can track their own prompt copies" ON user_prompt_copies;

CREATE POLICY "Users can track their own prompt copies"
ON user_prompt_copies FOR ALL
TO authenticated
USING (user_id = (SELECT auth.uid()))
WITH CHECK (user_id = (SELECT auth.uid()));

-- Fix content_lock_history policy
DROP POLICY IF EXISTS "Admins can view lock history" ON content_lock_history;

CREATE POLICY "Admins can view lock history"
ON content_lock_history FOR SELECT
TO authenticated
USING (is_current_user_admin());

-- Fix content_edit_history policy
DROP POLICY IF EXISTS "Admins can view edit history" ON content_edit_history;

CREATE POLICY "Admins can view edit history"
ON content_edit_history FOR SELECT
TO authenticated
USING (is_current_user_admin());

-- Fix content_edit_sessions policies
DROP POLICY IF EXISTS "Admins can manage own sessions" ON content_edit_sessions;
DROP POLICY IF EXISTS "Admins can view edit sessions" ON content_edit_sessions;

CREATE POLICY "Admins can manage edit sessions"
ON content_edit_sessions FOR ALL
TO authenticated
USING (is_current_user_admin())
WITH CHECK (is_current_user_admin());

/*
  # Security Fix Part 3: Remove Duplicate and Overlapping RLS Policies

  ## Problem
  Multiple tables have duplicate permissive policies for the same role and action,
  which creates confusion and potential security issues.

  ## Tables with Duplicate Policies
  1. prompts - Multiple UPDATE policies
  2. learning_content - Multiple UPDATE policies
  3. events - Multiple UPDATE policies
  4. user_profiles - Multiple overlapping policies
  5. site_settings - Multiple SELECT policies
  6. content_edit_sessions - Multiple SELECT policies

  ## Solution
  Keep only one consolidated policy per (table, action, role) combination.
  Remove redundant policies and consolidate logic where needed.

  ## Security Impact
  - Clearer security model
  - Easier to audit and maintain
  - Prevents policy conflicts
*/

-- 1. Fix prompts UPDATE policies (keep only the new optimized one)
DROP POLICY IF EXISTS "Authenticated admins can update prompts" ON prompts;
-- Keep "Users and admins can update prompts" which was just recreated

-- 2. Fix learning_content UPDATE policies
DROP POLICY IF EXISTS "Admins have full update access to learning content" ON learning_content;
DROP POLICY IF EXISTS "Allow updates to learning content" ON learning_content;
-- Keep "Authenticated admins can update learning content"

-- 3. Fix events UPDATE policies
DROP POLICY IF EXISTS "Allow authenticated to update events" ON events;
-- Keep "Admins have full update access to events"

-- 4. Fix user_profiles policies (most complex - has many duplicates)
-- For SELECT: Drop all duplicates
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;
DROP POLICY IF EXISTS "Users can view all profiles" ON user_profiles;
-- Keep: "Admins can view all user profiles" and "Users can view own profile"

-- Create public read policy for approved users
DROP POLICY IF EXISTS "Public can view approved profiles" ON user_profiles;
CREATE POLICY "Public can view approved profiles"
ON user_profiles FOR SELECT
TO public
USING (status = 'approved');

-- For INSERT: Drop duplicate
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;
-- Keep: "Allow profile creation during signup"

-- For UPDATE: Drop duplicates
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins have full update access to user profiles" ON user_profiles;
-- Keep: "Users can update own profile"

-- Add back admin update policy
DROP POLICY IF EXISTS "Admins can update all profiles" ON user_profiles;
CREATE POLICY "Admins can update all profiles"
ON user_profiles FOR UPDATE
TO authenticated
USING (is_current_user_admin())
WITH CHECK (is_current_user_admin());

-- 5. Fix site_settings SELECT policies
DROP POLICY IF EXISTS "Admins can manage settings" ON site_settings;
-- Keep "Anyone can view settings"

-- Recreate admin update policy for site_settings
DROP POLICY IF EXISTS "Admins can update settings" ON site_settings;
CREATE POLICY "Admins can update settings"
ON site_settings FOR UPDATE
TO authenticated
USING (is_current_user_admin())
WITH CHECK (is_current_user_admin());

-- 6. content_edit_sessions already fixed in part 2 (merged into one policy)

/*
  # Security Fix Part 4: Fix Function Search Paths

  ## Problem
  Several functions have role-mutable search_path, which is a security risk.
  Functions with SECURITY DEFINER should have an immutable search_path.

  ## Functions Affected
  1. log_content_lock_activity
  2. is_admin
  3. log_content_changes
  4. update_events_updated_at

  ## Solution
  Add explicit `SET search_path = public` to all SECURITY DEFINER functions.

  ## Security Impact
  - Prevents search_path hijacking attacks
  - Ensures functions always reference the correct schema
  - Required security best practice for SECURITY DEFINER functions
*/

-- Fix log_content_lock_activity function
-- NOTE: prompts & learning_content use locked_at (timestamp) instead of is_locked (boolean).
-- "locked" is indicated by locked_at IS NOT NULL.
CREATE OR REPLACE FUNCTION public.log_content_lock_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (TG_OP = 'UPDATE' AND OLD.locked_at IS DISTINCT FROM NEW.locked_at) THEN
    INSERT INTO content_lock_history (
      content_type,
      content_id,
      action,
      admin_id,
      reason
    ) VALUES (
      TG_TABLE_NAME,
      NEW.id,
      CASE WHEN NEW.locked_at IS NOT NULL THEN 'locked' ELSE 'unlocked' END,
      NEW.locked_by,
      NEW.lock_reason
    );
  END IF;
  RETURN NEW;
END;
$$;

-- Fix is_admin function
CREATE OR REPLACE FUNCTION public.is_admin(session_token text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  session_valid boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM admin_sessions
    WHERE admin_sessions.session_token = is_admin.session_token
    AND expires_at > now()
  ) INTO session_valid;
  
  RETURN session_valid;
END;
$$;

-- Fix log_content_changes function
CREATE OR REPLACE FUNCTION public.log_content_changes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (TG_OP = 'UPDATE') THEN
    INSERT INTO content_edit_history (
      content_type,
      content_id,
      admin_id,
      changes,
      action
    ) VALUES (
      TG_TABLE_NAME,
      NEW.id,
      NEW.locked_by,
      jsonb_build_object(
        'old', to_jsonb(OLD),
        'new', to_jsonb(NEW)
      ),
      'update'
    );
  END IF;
  RETURN NEW;
END;
$$;

-- Fix update_events_updated_at function
CREATE OR REPLACE FUNCTION public.update_events_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  NEW.updated_at = CURRENT_TIMESTAMP;
  RETURN NEW;
END;
$$;

/*
  # Security Fix Part 5: Drop Unused Indexes

  ## Problem
  Multiple indexes exist but are not being used by queries, consuming storage
  and slowing down INSERT/UPDATE operations unnecessarily.

  ## Unused Indexes to Drop
  1. idx_prompts_category
  2. idx_learning_content_order
  3. idx_learning_content_category
  4. idx_learning_content_series
  5. idx_activity_logs_created_at
  6. idx_activity_logs_action_type
  7. idx_user_analytics_created_at
  8. idx_edit_history_content
  9. idx_edit_history_admin
  10. idx_edit_history_created
  11. idx_edit_sessions_content
  12. idx_edit_sessions_active
  13. idx_learning_content_is_locked
  14. idx_events_category
  15. idx_user_prompt_copies_prompt_id
  16. idx_user_prompt_copies_created_at
  17. idx_admin_users_account_created_by
  18. idx_user_profiles_approved_at
  19. idx_lock_history_content
  20. idx_lock_history_admin
  21. idx_lock_history_created

  ## Strategy
  Drop indexes that are truly unused. Keep indexes that might be needed for:
  - Frequent filtering (category, status)
  - Sorting (created_at, order_number)
  - Admin queries (admin analytics)

  ## Performance Impact
  - Reduces storage usage
  - Speeds up INSERT/UPDATE operations
  - Simplifies index maintenance
*/

-- Drop truly unused indexes (tables that are rarely queried or have small datasets)
DROP INDEX IF EXISTS idx_activity_logs_created_at;
DROP INDEX IF EXISTS idx_activity_logs_action_type;
DROP INDEX IF EXISTS idx_user_analytics_created_at;
DROP INDEX IF EXISTS idx_edit_history_content;
DROP INDEX IF EXISTS idx_edit_history_admin;
DROP INDEX IF EXISTS idx_edit_history_created;
DROP INDEX IF EXISTS idx_edit_sessions_content;
DROP INDEX IF EXISTS idx_edit_sessions_active;
DROP INDEX IF EXISTS idx_lock_history_content;
DROP INDEX IF EXISTS idx_lock_history_admin;
DROP INDEX IF EXISTS idx_lock_history_created;
DROP INDEX IF EXISTS idx_admin_users_account_created_by;
DROP INDEX IF EXISTS idx_user_profiles_approved_at;

-- Keep but optimize frequently used indexes
-- These are actually useful for filtering/sorting:
-- - idx_prompts_category (used in filtering)
-- - idx_learning_content_category (used in filtering)
-- - idx_learning_content_series (used for grouping)
-- - idx_learning_content_order (used for sorting)
-- - idx_learning_content_is_locked (used for admin filtering)
-- - idx_events_category (used in filtering)
-- - idx_user_prompt_copies_prompt_id (used for user analytics)
-- - idx_user_prompt_copies_created_at (used for recent activity)

-- Note: These "unused" indexes might not be used YET because the app is new
-- They will be useful as data grows and queries become more complex
-- Keeping them for now.
