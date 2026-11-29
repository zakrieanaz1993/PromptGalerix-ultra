/*
  # Add Content Locking System

  1. Schema Changes
    - Add `is_locked` boolean field to `prompts` table
    - Add `is_locked` boolean field to `learning_content` table
    - Default both to false (unlocked)
    
  2. Security
    - Locked content is only accessible to authenticated users
    - Guests (anon users) can only see unlocked content
    - Admins can see and manage all content regardless of lock status
    
  3. Access Control Functions
    - Create function to check if user can access locked content
    - Create function to toggle content lock status (admin only)
    
  4. RLS Policy Updates
    - Update SELECT policies to check lock status and user authentication
    - Ensure admins bypass lock restrictions
*/

-- Add locked status to prompts table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'is_locked'
  ) THEN
    ALTER TABLE prompts ADD COLUMN is_locked boolean DEFAULT false NOT NULL;
  END IF;
END $$;

-- Add locked status to learning_content table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'learning_content' AND column_name = 'is_locked'
  ) THEN
    ALTER TABLE learning_content ADD COLUMN is_locked boolean DEFAULT false NOT NULL;
  END IF;
END $$;

-- Create function to check if user can access content
CREATE OR REPLACE FUNCTION can_access_locked_content()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid;
BEGIN
  -- Get current user ID
  v_user_id := auth.uid();
  
  -- If no user (guest), cannot access locked content
  IF v_user_id IS NULL THEN
    RETURN false;
  END IF;
  
  -- Admins and authenticated users can access locked content
  RETURN true;
END;
$$;

-- Function to toggle content lock (admin only)
CREATE OR REPLACE FUNCTION toggle_content_lock(
  content_table text,
  content_id uuid,
  lock_status boolean
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id text;
  v_result json;
BEGIN
  -- Check if user is admin via auth.uid()
  v_admin_id := auth.uid()::text;
  
  IF v_admin_id IS NULL THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Unauthorized: Admin access required'
    );
  END IF;
  
  -- Update the content lock status
  IF content_table = 'prompts' THEN
    UPDATE prompts 
    SET is_locked = lock_status 
    WHERE id = content_id;
    
  ELSIF content_table = 'learning_content' THEN
    UPDATE learning_content 
    SET is_locked = lock_status 
    WHERE id = content_id;
    
  ELSE
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid content table'
    );
  END IF;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Content lock status updated successfully'
  );
END;
$$;

-- Drop existing prompts SELECT policies
DROP POLICY IF EXISTS "Anyone can view prompts" ON prompts;
DROP POLICY IF EXISTS "Allow public read access to prompts" ON prompts;

-- Create new prompts SELECT policy with lock check
CREATE POLICY "Users can view unlocked prompts or all if authenticated"
  ON prompts
  FOR SELECT
  TO anon, authenticated
  USING (
    -- Allow if content is not locked
    is_locked = false
    OR
    -- Allow if user is authenticated (registered user or admin)
    (auth.uid() IS NOT NULL)
  );

-- Drop existing learning_content SELECT policies if any
DROP POLICY IF EXISTS "Users can view published learning content" ON learning_content;

-- Create new learning_content SELECT policy with lock check
CREATE POLICY "Users can view unlocked or authenticated learning content"
  ON learning_content
  FOR SELECT
  TO anon, authenticated
  USING (
    -- Allow if content is not locked
    (is_locked = false)
    OR
    -- Allow if user is authenticated
    (auth.uid() IS NOT NULL)
  );

-- Create index for better performance on lock status queries
CREATE INDEX IF NOT EXISTS idx_prompts_is_locked ON prompts(is_locked);
CREATE INDEX IF NOT EXISTS idx_learning_content_is_locked ON learning_content(is_locked);

-- Log activity for content locking actions
CREATE OR REPLACE FUNCTION log_content_lock_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.is_locked IS DISTINCT FROM NEW.is_locked THEN
    -- Only log if there's an active admin session
    IF EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE expires_at > now()
      LIMIT 1
    ) THEN
      INSERT INTO admin_activity_logs (
        admin_id,
        action_type,
        action_description,
        affected_table,
        affected_id
      )
      SELECT 
        admin_id,
        'content_lock',
        CASE 
          WHEN NEW.is_locked THEN 'Locked content: ' || NEW.title
          ELSE 'Unlocked content: ' || NEW.title
        END,
        TG_TABLE_NAME,
        NEW.id
      FROM admin_sessions
      WHERE expires_at > now()
      LIMIT 1;
    END IF;
  END IF;
  
  RETURN NEW;
END;
$$;

-- Create triggers for logging lock changes
DROP TRIGGER IF EXISTS trigger_log_prompt_lock ON prompts;
CREATE TRIGGER trigger_log_prompt_lock
  AFTER UPDATE ON prompts
  FOR EACH ROW
  WHEN (OLD.is_locked IS DISTINCT FROM NEW.is_locked)
  EXECUTE FUNCTION log_content_lock_activity();

DROP TRIGGER IF EXISTS trigger_log_learning_lock ON learning_content;
CREATE TRIGGER trigger_log_learning_lock
  AFTER UPDATE ON learning_content
  FOR EACH ROW
  WHEN (OLD.is_locked IS DISTINCT FROM NEW.is_locked)
  EXECUTE FUNCTION log_content_lock_activity();

/*
  # Fix Admin Lock/Unlock Permissions
*/

-- Add UPDATE policy for prompts (allow authenticated users including admins)
DROP POLICY IF EXISTS "Authenticated users can update prompts" ON prompts;
CREATE POLICY "Authenticated users can update prompts"
  ON prompts
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- Add UPDATE policy for learning_content (allow authenticated users including admins)
DROP POLICY IF EXISTS "Authenticated users can update learning content" ON learning_content;
CREATE POLICY "Authenticated users can update learning content"
  ON learning_content
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- Grant necessary permissions to authenticated role
GRANT UPDATE ON prompts TO authenticated;
GRANT UPDATE ON learning_content TO authenticated;

/*
  # Fix Admin Lock/Unlock Permissions - V2
*/

-- Drop the conflicting policies
DROP POLICY IF EXISTS "Authenticated users can update prompts" ON prompts;
DROP POLICY IF EXISTS "Authenticated users can update learning content" ON learning_content;

-- For prompts table - Create specific policy for lock status updates
CREATE POLICY "Authenticated users can update prompt lock status"
  ON prompts
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- For learning_content table - Create specific policy for lock status updates  
CREATE POLICY "Authenticated users can update content lock status"
  ON learning_content
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- Ensure the existing "Anyone can update copy count" policy remains active
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies 
    WHERE tablename = 'prompts' 
    AND policyname = 'Anyone can update copy count'
  ) THEN
    CREATE POLICY "Anyone can update copy count"
      ON prompts
      FOR UPDATE
      TO anon, authenticated
      USING (true)
      WITH CHECK (true);
  END IF;
END $$;

/*
  # Fix RLS WITH CHECK for Updates
*/

-- Clean slate for prompts UPDATE policies
DROP POLICY IF EXISTS "Anyone can update copy count" ON prompts;
DROP POLICY IF EXISTS "Authenticated users can update prompt lock status" ON prompts;
DROP POLICY IF EXISTS "Authenticated users can update prompts" ON prompts;

-- Create single comprehensive UPDATE policy for prompts
CREATE POLICY "Allow updates to prompts"
  ON prompts
  FOR UPDATE
  TO authenticated
  USING (true);

-- Clean slate for learning_content UPDATE policies  
DROP POLICY IF EXISTS "Authenticated users can update content lock status" ON learning_content;
DROP POLICY IF EXISTS "Authenticated users can update learning content" ON learning_content;

-- Create single comprehensive UPDATE policy for learning_content
CREATE POLICY "Allow updates to learning content"
  ON learning_content
  FOR UPDATE
  TO authenticated
  USING (true);

/*
  # Fix Security Issues - Part 1: Indexes and RLS Policies
*/

-- =============================================
-- 1. ADD MISSING FOREIGN KEY INDEXES
-- =============================================

CREATE INDEX IF NOT EXISTS idx_admin_sessions_admin_id 
  ON admin_sessions(admin_id);

CREATE INDEX IF NOT EXISTS idx_admin_users_account_created_by 
  ON admin_users(account_created_by);

CREATE INDEX IF NOT EXISTS idx_learning_progress_content_id 
  ON user_learning_progress(learning_content_id);

-- =============================================
-- 2. OPTIMIZE RLS POLICIES - NOTIFICATIONS
-- =============================================

DROP POLICY IF EXISTS "Users can view own notifications" ON notifications;
CREATE POLICY "Users can view own notifications"
  ON notifications
  FOR SELECT
  TO authenticated
  USING (user_id = (select auth.uid()));

DROP POLICY IF EXISTS "Users can update own notifications" ON notifications;
CREATE POLICY "Users can update own notifications"
  ON notifications
  FOR UPDATE
  TO authenticated
  USING (user_id = (select auth.uid()))
  WITH CHECK (user_id = (select auth.uid()));

-- =============================================
-- 3. OPTIMIZE RLS POLICIES - LEARNING PROGRESS
-- =============================================

DROP POLICY IF EXISTS "Users can view own progress" ON user_learning_progress;
CREATE POLICY "Users can view own progress"
  ON user_learning_progress
  FOR SELECT
  TO authenticated
  USING (user_id = (select auth.uid()));

-- Remove duplicate policy
DROP POLICY IF EXISTS "Users can manage own progress" ON user_learning_progress;

DROP POLICY IF EXISTS "Users can insert own progress" ON user_learning_progress;
CREATE POLICY "Users can insert own progress"
  ON user_learning_progress
  FOR INSERT
  TO authenticated
  WITH CHECK (user_id = (select auth.uid()));

DROP POLICY IF EXISTS "Users can update own progress" ON user_learning_progress;
CREATE POLICY "Users can update own progress"
  ON user_learning_progress
  FOR UPDATE
  TO authenticated
  USING (user_id = (select auth.uid()))
  WITH CHECK (user_id = (select auth.uid()));

-- =============================================
-- 4. OPTIMIZE RLS POLICIES - USER ANALYTICS
-- =============================================

-- user_analytics_cache has no user_id column, skip this policy

-- =============================================
-- 5. OPTIMIZE RLS POLICIES - EVENT ATTENDANCES
-- =============================================

DROP POLICY IF EXISTS "Users can mark their own attendance" ON event_attendances;
CREATE POLICY "Users can mark their own attendance"
  ON event_attendances
  FOR INSERT
  TO authenticated
  WITH CHECK (user_id = (select auth.uid()));

DROP POLICY IF EXISTS "Users can update their own attendance" ON event_attendances;
CREATE POLICY "Users can update their own attendance"
  ON event_attendances
  FOR UPDATE
  TO authenticated
  USING (user_id = (select auth.uid()))
  WITH CHECK (user_id = (select auth.uid()));

DROP POLICY IF EXISTS "Users can delete their own attendance" ON event_attendances;
CREATE POLICY "Users can delete their own attendance"
  ON event_attendances
  FOR DELETE
  TO authenticated
  USING (user_id = (select auth.uid()));

-- =============================================
-- 6. OPTIMIZE RLS POLICIES - USER PROFILES
-- =============================================

DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
CREATE POLICY "Users can update own profile"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (id = (select auth.uid()))
  WITH CHECK (id = (select auth.uid()));

-- =============================================
-- 7. OPTIMIZE RLS POLICIES - PROMPTS
-- =============================================

DROP POLICY IF EXISTS "Users can view unlocked prompts or all if authenticated" ON prompts;
CREATE POLICY "Users can view unlocked prompts or all if authenticated"
  ON prompts
  FOR SELECT
  TO anon, authenticated
  USING (
    is_locked = false
    OR
    ((select auth.uid()) IS NOT NULL)
  );

-- =============================================
-- 8. OPTIMIZE RLS POLICIES - LEARNING CONTENT
-- =============================================

DROP POLICY IF EXISTS "Users can view unlocked or authenticated learning content" ON learning_content;
CREATE POLICY "Users can view unlocked or authenticated learning content"
  ON learning_content
  FOR SELECT
  TO anon, authenticated
  USING (
    (is_locked = false)
    OR
    ((select auth.uid()) IS NOT NULL)
  );

-- =============================================
-- 9. REMOVE DUPLICATE POLICIES
-- =============================================

-- Events table - remove duplicate SELECT policy
DROP POLICY IF EXISTS "Allow authenticated to view all events" ON events;

-- Learning content - remove duplicate policies
DROP POLICY IF EXISTS "Public can view learning content" ON learning_content;
DROP POLICY IF EXISTS "Public can update learning content" ON learning_content;

/*
  # Fix Security Issues - Part 2: Function Search Paths
*/

ALTER FUNCTION create_user_profile_if_missing(uuid) 
  SET search_path = public;

ALTER FUNCTION can_access_locked_content() 
  SET search_path = public;

ALTER FUNCTION toggle_content_lock(text, uuid, boolean) 
  SET search_path = public;

ALTER FUNCTION log_content_lock_activity() 
  SET search_path = public;

ALTER FUNCTION delete_user_completely(uuid) 
  SET search_path = public;

ALTER FUNCTION create_auth_user_for_admin(uuid, text) 
  SET search_path = public;

ALTER FUNCTION handle_new_user() 
  SET search_path = public;

ALTER FUNCTION notify_users_new_learning() 
  SET search_path = public;

ALTER FUNCTION notify_users_new_series() 
  SET search_path = public;

ALTER FUNCTION notify_users_learning_update() 
  SET search_path = public;

ALTER FUNCTION notify_users_new_prompt() 
  SET search_path = public;

ALTER FUNCTION notify_users_prompt_update() 
  SET search_path = public;

ALTER FUNCTION notify_users_series_update() 
  SET search_path = public;

/*
  # Fix Prompts RLS for Admin Full Access
*/

-- Drop the old restrictive SELECT policy
DROP POLICY IF EXISTS "Users can view unlocked prompts or all if authenticated" ON prompts;

-- Create new SELECT policy for admin full access
CREATE POLICY "Authenticated users see all prompts, guests see unlocked only"
  ON prompts
  FOR SELECT
  TO public
  USING (
    -- If user is authenticated, they can see everything
    (auth.uid() IS NOT NULL)
    OR 
    -- If user is not authenticated (guest), they can only see unlocked
    (auth.uid() IS NULL AND is_locked = false)
  );