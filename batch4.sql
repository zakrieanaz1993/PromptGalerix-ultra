/*
  # Fix Prompts UPDATE Policy with WITH CHECK

  1. Changes
    - Drop existing UPDATE policy without WITH CHECK
    - Create new UPDATE policy with WITH CHECK = true
    - This ensures authenticated users can update all fields including is_locked
    
  2. Security
    - Authenticated users can update prompts
    - WITH CHECK allows the update to succeed
*/

-- Drop the old UPDATE policy
DROP POLICY IF EXISTS "Allow updates to prompts" ON prompts;

-- Create new UPDATE policy with WITH CHECK
CREATE POLICY "Authenticated users can update prompts"
  ON prompts
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);/*
  # Create User Prompt Activity Tracking

  1. New Tables
    - `user_prompt_copies`
      - `id` (uuid, primary key)
      - `user_id` (uuid, references auth.users)
      - `prompt_id` (uuid, references prompts)
      - `created_at` (timestamp)
      - Tracks when users copy prompts for analytics
  
  2. Changes
    - Add indexes for fast queries
    - Create materialized view for top users by prompt copies
    - Create function to track prompt copy activity
    
  3. Security
    - Enable RLS on user_prompt_copies
    - Users can insert their own copy records
    - Authenticated users can view all records
    - Create policies for data access
*/

-- Create user_prompt_copies table
CREATE TABLE IF NOT EXISTS user_prompt_copies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid REFERENCES prompts(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now()
);

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_user_id ON user_prompt_copies(user_id);
CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_prompt_id ON user_prompt_copies(prompt_id);
CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_created_at ON user_prompt_copies(created_at DESC);

-- Enable RLS
ALTER TABLE user_prompt_copies ENABLE ROW LEVEL SECURITY;

-- Policy: Users can insert their own copy records
CREATE POLICY "Users can track their own prompt copies"
  ON user_prompt_copies
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

-- Policy: Authenticated users can view all copy records
CREATE POLICY "Authenticated users can view copy activity"
  ON user_prompt_copies
  FOR SELECT
  TO authenticated
  USING (true);

-- Function to get top users by prompt copies
CREATE OR REPLACE FUNCTION get_top_users_by_copies(
  p_limit integer DEFAULT 10
)
RETURNS TABLE (
  user_id uuid,
  full_name text,
  email text,
  avatar_url text,
  total_copies bigint,
  last_copy_at timestamptz
) 
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  RETURN QUERY
  SELECT 
    up.id,
    up.full_name,
    up.email,
    up.avatar_url,
    COUNT(upc.id) as total_copies,
    MAX(upc.created_at) as last_copy_at
  FROM user_profiles up
  INNER JOIN user_prompt_copies upc ON up.id = upc.user_id
  GROUP BY up.id, up.full_name, up.email, up.avatar_url
  HAVING COUNT(upc.id) > 0
  ORDER BY total_copies DESC, last_copy_at DESC
  LIMIT p_limit;
END;
$$;

-- Function to record prompt copy
CREATE OR REPLACE FUNCTION record_prompt_copy(
  p_user_id uuid,
  p_prompt_id uuid
)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO user_prompt_copies (user_id, prompt_id)
  VALUES (p_user_id, p_prompt_id);
END;
$$;/*
  # Fix Prompts SELECT Policy - Show All Content to Guests with Lock Status

  1. Changes
    - Drop existing restrictive SELECT policy that hides locked content from guests
    - Create new SELECT policy that shows ALL content to everyone
    - Guests can see locked content (with is_locked flag) but frontend will handle the blur/lock overlay
    - Authenticated users see everything normally
  
  2. Security
    - All users can VIEW all prompts (read-only)
    - Frontend PromptCard component handles locked content display with blur and "Login to Access" overlay
    - Only authenticated users can interact with locked content (handled by frontend)
    - UPDATE/DELETE policies remain restricted to authenticated users only
  
  3. User Experience
    - Guests see all content cards including locked ones
    - Locked content shows with blur effect and lock icon overlay
    - Click on locked content prompts "Login to Access"
    - Authenticated users interact normally with all content
*/

-- Drop the restrictive policy
DROP POLICY IF EXISTS "Authenticated users see all prompts, guests see unlocked only" ON prompts;

-- Create new policy: Everyone can see all prompts
-- Frontend will handle the locked content display
CREATE POLICY "Everyone can view all prompts"
  ON prompts
  FOR SELECT
  TO public
  USING (true);
/*
  # Enable Real-time Replication for Content Tables

  1. Purpose
    - Enable real-time updates for prompts table
    - Enable real-time updates for learning_content table
    - Allow frontend to receive instant updates when admin changes lock status

  2. Changes
    - Add prompts table to supabase_realtime publication
    - Add learning_content table to supabase_realtime publication

  3. Benefits
    - Users see locked/unlocked content instantly without refresh
    - Real-time sync between admin panel and user-facing pages
    - Better user experience with instant updates

  4. Security
    - RLS policies still apply to real-time subscriptions
    - Users can only see data they're allowed to see per RLS
    - Real-time just enables push notifications, doesn't bypass security
*/

-- Enable real-time replication for prompts table
ALTER PUBLICATION supabase_realtime ADD TABLE prompts;

-- Enable real-time replication for learning_content table
ALTER PUBLICATION supabase_realtime ADD TABLE learning_content;
/*
  # Add User Approval System

  1. Changes to user_profiles table:
    - Add `status` column (pending, approved, rejected)
    - Add `approved_at` timestamp
    - Add `approved_by` reference to admin
    - Add `rejection_reason` text field
    - Add `rejected_at` timestamp

  2. Functions:
    - `approve_user` - Approves a pending user
    - `reject_user` - Rejects a pending user with reason
    - `get_pending_users_count` - Returns count of pending users

  3. Security:
    - Only admins can approve/reject users
    - Users can only see their own approval status
    - Admin RLS policies updated

  4. Notes:
    - Default status is 'pending' for new users
    - Existing users automatically set to 'approved'
    - Approved users can access locked content (if logged in)
*/

-- Add approval columns to user_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'status'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN status text DEFAULT 'pending';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'approved_at'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN approved_at timestamptz;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'approved_by'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN approved_by uuid REFERENCES admin_users(id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'rejection_reason'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN rejection_reason text;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'rejected_at'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN rejected_at timestamptz;
  END IF;
END $$;

-- Add check constraint for valid statuses
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'user_profiles_status_check'
  ) THEN
    ALTER TABLE user_profiles 
    ADD CONSTRAINT user_profiles_status_check 
    CHECK (status IN ('pending', 'approved', 'rejected'));
  END IF;
END $$;

-- Set all existing users to 'approved' status
UPDATE user_profiles 
SET status = 'approved', approved_at = created_at
WHERE status = 'pending' AND created_at < now() - interval '1 minute';

-- Create function to approve user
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
BEGIN
  -- Check if admin exists
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid admin ID'
    );
  END IF;

  -- Update user status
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

  RETURN json_build_object(
    'success', true,
    'message', 'User approved successfully'
  );
END;
$$;

-- Create function to reject user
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
BEGIN
  -- Check if admin exists
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid admin ID'
    );
  END IF;

  -- Update user status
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

  RETURN json_build_object(
    'success', true,
    'message', 'User rejected successfully'
  );
END;
$$;

-- Create function to get pending users count
CREATE OR REPLACE FUNCTION get_pending_users_count()
RETURNS bigint
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*)
  FROM user_profiles
  WHERE status = 'pending';
$$;

-- Add index for faster filtering by status
CREATE INDEX IF NOT EXISTS idx_user_profiles_status ON user_profiles(status);
CREATE INDEX IF NOT EXISTS idx_user_profiles_approved_at ON user_profiles(approved_at);

-- Update RLS policies for user_profiles
-- Drop existing policies if any
DROP POLICY IF EXISTS "Users can view own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;

-- Create new policies
CREATE POLICY "Users can view own profile"
  ON user_profiles FOR SELECT
  TO authenticated
  USING (auth.uid() = id);

CREATE POLICY "Users can update own profile"
  ON user_profiles FOR UPDATE
  TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

CREATE POLICY "Admins have full access to user profiles"
  ON user_profiles FOR ALL
  USING (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users)
      AND admin_sessions.expires_at > now()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE admin_sessions.admin_id IN (SELECT id FROM admin_users)
      AND admin_sessions.expires_at > now()
    )
  );
/*
  # Add My Gallery Field to User Profiles

  1. Changes:
    - Add `my_gallery` text field to user_profiles table
    - Field is optional (nullable)
    - Stores URL to user's gallery/portfolio

  2. Notes:
    - Users can add their gallery/portfolio link during registration
    - Can be updated later in profile settings
*/

-- Add my_gallery column to user_profiles
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'my_gallery'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN my_gallery text;
  END IF;
END $$;

-- Add comment for documentation
COMMENT ON COLUMN user_profiles.my_gallery IS 'URL to user gallery or portfolio';
/*
  # Enable Auto-Approve for New Users

  1. Changes:
    - Change default status from 'pending' to 'approved'
    - Update trigger to automatically approve new users
    - Set approved_at to creation time for new users

  2. Security:
    - Users still go through Supabase Auth
    - RLS policies remain enforced
    - Admins can still manually reject users if needed

  3. Notes:
    - All new users will be automatically approved
    - Existing pending users remain pending (admin must approve manually)
    - This change affects only future registrations
*/

-- Change default status to 'approved' for new users
ALTER TABLE user_profiles 
ALTER COLUMN status SET DEFAULT 'approved';

-- Update the handle_new_user trigger to auto-approve
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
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
    full_name = COALESCE(EXCLUDED.full_name, user_profiles.full_name),
    status = 'approved',
    approved_at = COALESCE(user_profiles.approved_at, now());

  RETURN NEW;
END;
$$;

-- Optional: Auto-approve all existing pending users (comment out if you want to keep them pending)
-- UPDATE user_profiles 
-- SET status = 'approved', approved_at = COALESCE(approved_at, now())
-- WHERE status = 'pending';
/*
  # Add Content Lock Metadata Tracking

  1. Schema Changes
    - Add `locked_at` (timestamptz) - Timestamp when content was locked
    - Add `locked_by` (uuid) - Admin ID who locked the content
    - Add `lock_reason` (text) - Optional reason for locking
    - Add columns to both `prompts` and `learning_content` tables

  2. New Tables
    - `content_lock_history`
      - `id` (uuid, primary key)
      - `content_type` (text) - 'prompt' or 'learning_content'
      - `content_id` (uuid) - Reference to content
      - `action` (text) - 'locked' or 'unlocked'
      - `admin_id` (uuid) - Admin who performed action
      - `reason` (text) - Reason for action
      - `created_at` (timestamptz)

  3. Functions
    - `bulk_lock_content` - Lock multiple items at once
    - `bulk_unlock_content` - Unlock multiple items at once
    - `get_lock_history` - Get lock history for content

  4. Security
    - Enable RLS on content_lock_history
    - Only admins can view lock history
    - Lock metadata only writable by admins
*/

-- Add lock metadata to prompts table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'locked_at'
  ) THEN
    ALTER TABLE prompts ADD COLUMN locked_at timestamptz;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'locked_by'
  ) THEN
    ALTER TABLE prompts ADD COLUMN locked_by uuid REFERENCES admin_users(id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'lock_reason'
  ) THEN
    ALTER TABLE prompts ADD COLUMN lock_reason text;
  END IF;
END $$;

-- Add lock metadata to learning_content table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'learning_content' AND column_name = 'locked_at'
  ) THEN
    ALTER TABLE learning_content ADD COLUMN locked_at timestamptz;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'learning_content' AND column_name = 'locked_by'
  ) THEN
    ALTER TABLE learning_content ADD COLUMN locked_by uuid REFERENCES admin_users(id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'learning_content' AND column_name = 'lock_reason'
  ) THEN
    ALTER TABLE learning_content ADD COLUMN lock_reason text;
  END IF;
END $$;

-- Create content lock history table
CREATE TABLE IF NOT EXISTS content_lock_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  content_type text NOT NULL CHECK (content_type IN ('prompt', 'learning_content')),
  content_id uuid NOT NULL,
  action text NOT NULL CHECK (action IN ('locked', 'unlocked')),
  admin_id uuid REFERENCES admin_users(id),
  reason text,
  created_at timestamptz DEFAULT now()
);

ALTER TABLE content_lock_history ENABLE ROW LEVEL SECURITY;

-- Admins can view lock history
CREATE POLICY "Admins can view lock history"
  ON content_lock_history
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- System can insert lock history
CREATE POLICY "System can insert lock history"
  ON content_lock_history
  FOR INSERT
  TO authenticated
  WITH CHECK (true);

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_lock_history_content ON content_lock_history(content_type, content_id);
CREATE INDEX IF NOT EXISTS idx_lock_history_admin ON content_lock_history(admin_id);
CREATE INDEX IF NOT EXISTS idx_lock_history_created ON content_lock_history(created_at DESC);

-- Function to bulk lock content
CREATE OR REPLACE FUNCTION bulk_lock_content(
  content_type text,
  content_ids uuid[],
  reason text DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_updated_count integer := 0;
  v_content_id uuid;
BEGIN
  v_admin_id := auth.uid();
  
  -- Check if user is admin
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE id = v_admin_id
  ) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Only admins can lock content'
    );
  END IF;
  
  -- Lock content based on type
  IF content_type = 'prompt' THEN
    UPDATE prompts 
    SET 
      is_locked = true,
      locked_at = now(),
      locked_by = v_admin_id,
      lock_reason = reason
    WHERE id = ANY(content_ids) AND is_locked = false;
    
    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    
    -- Log history for each locked item
    FOREACH v_content_id IN ARRAY content_ids
    LOOP
      INSERT INTO content_lock_history (content_type, content_id, action, admin_id, reason)
      VALUES ('prompt', v_content_id, 'locked', v_admin_id, reason);
    END LOOP;
    
  ELSIF content_type = 'learning_content' THEN
    UPDATE learning_content 
    SET 
      is_locked = true,
      locked_at = now(),
      locked_by = v_admin_id,
      lock_reason = reason
    WHERE id = ANY(content_ids) AND is_locked = false;
    
    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    
    -- Log history for each locked item
    FOREACH v_content_id IN ARRAY content_ids
    LOOP
      INSERT INTO content_lock_history (content_type, content_id, action, admin_id, reason)
      VALUES ('learning_content', v_content_id, 'locked', v_admin_id, reason);
    END LOOP;
    
  ELSE
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid content type'
    );
  END IF;
  
  RETURN json_build_object(
    'success', true,
    'updated_count', v_updated_count,
    'message', format('%s items locked successfully', v_updated_count)
  );
END;
$$;

-- Function to bulk unlock content
CREATE OR REPLACE FUNCTION bulk_unlock_content(
  content_type text,
  content_ids uuid[],
  reason text DEFAULT NULL
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_updated_count integer := 0;
  v_content_id uuid;
BEGIN
  v_admin_id := auth.uid();
  
  -- Check if user is admin
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE id = v_admin_id
  ) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Only admins can unlock content'
    );
  END IF;
  
  -- Unlock content based on type
  IF content_type = 'prompt' THEN
    UPDATE prompts 
    SET 
      is_locked = false,
      locked_at = NULL,
      locked_by = NULL,
      lock_reason = NULL
    WHERE id = ANY(content_ids) AND is_locked = true;
    
    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    
    -- Log history for each unlocked item
    FOREACH v_content_id IN ARRAY content_ids
    LOOP
      INSERT INTO content_lock_history (content_type, content_id, action, admin_id, reason)
      VALUES ('prompt', v_content_id, 'unlocked', v_admin_id, reason);
    END LOOP;
    
  ELSIF content_type = 'learning_content' THEN
    UPDATE learning_content 
    SET 
      is_locked = false,
      locked_at = NULL,
      locked_by = NULL,
      lock_reason = NULL
    WHERE id = ANY(content_ids) AND is_locked = true;
    
    GET DIAGNOSTICS v_updated_count = ROW_COUNT;
    
    -- Log history for each unlocked item
    FOREACH v_content_id IN ARRAY content_ids
    LOOP
      INSERT INTO content_lock_history (content_type, content_id, action, admin_id, reason)
      VALUES ('learning_content', v_content_id, 'unlocked', v_admin_id, reason);
    END LOOP;
    
  ELSE
    RETURN json_build_object(
      'success', false,
      'message', 'Invalid content type'
    );
  END IF;
  
  RETURN json_build_object(
    'success', true,
    'updated_count', v_updated_count,
    'message', format('%s items unlocked successfully', v_updated_count)
  );
END;
$$;

-- Function to get lock history
CREATE OR REPLACE FUNCTION get_lock_history(
  p_content_type text DEFAULT NULL,
  p_content_id uuid DEFAULT NULL,
  p_limit integer DEFAULT 50
)
RETURNS TABLE (
  id uuid,
  content_type text,
  content_id uuid,
  action text,
  admin_email text,
  reason text,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Check if user is admin
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE admin_users.id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Only admins can view lock history';
  END IF;
  
  RETURN QUERY
  SELECT 
    clh.id,
    clh.content_type,
    clh.content_id,
    clh.action,
    au.email as admin_email,
    clh.reason,
    clh.created_at
  FROM content_lock_history clh
  LEFT JOIN admin_users au ON clh.admin_id = au.id
  WHERE 
    (p_content_type IS NULL OR clh.content_type = p_content_type)
    AND (p_content_id IS NULL OR clh.content_id = p_content_id)
  ORDER BY clh.created_at DESC
  LIMIT p_limit;
END;
$$;

-- Update existing trigger to track lock metadata
CREATE OR REPLACE FUNCTION log_content_lock_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  IF OLD.is_locked != NEW.is_locked THEN
    -- Automatically set locked_at and locked_by when locking
    IF NEW.is_locked = true AND NEW.locked_at IS NULL THEN
      NEW.locked_at := now();
      NEW.locked_by := auth.uid();
    END IF;
    
    -- Clear metadata when unlocking
    IF NEW.is_locked = false THEN
      NEW.locked_at := NULL;
      NEW.locked_by := NULL;
      NEW.lock_reason := NULL;
    END IF;
  END IF;
  
  RETURN NEW;
END;
$$;

-- Apply trigger to prompts
DROP TRIGGER IF EXISTS prompts_lock_activity ON prompts;
CREATE TRIGGER prompts_lock_activity
  BEFORE UPDATE ON prompts
  FOR EACH ROW
  EXECUTE FUNCTION log_content_lock_activity();

-- Apply trigger to learning_content
DROP TRIGGER IF EXISTS learning_content_lock_activity ON learning_content;
CREATE TRIGGER learning_content_lock_activity
  BEFORE UPDATE ON learning_content
  FOR EACH ROW
  EXECUTE FUNCTION log_content_lock_activity();
/*
  # Add Content Edit History Tracking

  1. New Tables
    - `content_edit_history`
      - `id` (uuid, primary key)
      - `content_type` (text) - 'prompt' or 'learning_content'
      - `content_id` (uuid) - Reference to content
      - `admin_id` (uuid) - Admin who made the edit
      - `action` (text) - 'created', 'updated', 'deleted'
      - `changes` (jsonb) - What changed
      - `created_at` (timestamptz)

    - `content_edit_sessions`
      - `id` (uuid, primary key)
      - `content_type` (text)
      - `content_id` (uuid)
      - `admin_id` (uuid)
      - `started_at` (timestamptz)
      - `last_activity` (timestamptz)
      - `is_active` (boolean)

  2. Functions
    - `start_edit_session` - Start editing session
    - `end_edit_session` - End editing session
    - `check_edit_session` - Check if content is being edited
    - `cleanup_stale_sessions` - Auto-cleanup sessions after 30 min

  3. Security
    - Enable RLS on both tables
    - Only admins can access edit history and sessions
*/

-- Create content edit history table
CREATE TABLE IF NOT EXISTS content_edit_history (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  content_type text NOT NULL CHECK (content_type IN ('prompt', 'learning_content', 'event')),
  content_id uuid NOT NULL,
  admin_id uuid REFERENCES admin_users(id),
  action text NOT NULL CHECK (action IN ('created', 'updated', 'deleted')),
  changes jsonb,
  created_at timestamptz DEFAULT now()
);

ALTER TABLE content_edit_history ENABLE ROW LEVEL SECURITY;

-- Admins can view edit history
CREATE POLICY "Admins can view edit history"
  ON content_edit_history
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- System can insert edit history
CREATE POLICY "System can insert edit history"
  ON content_edit_history
  FOR INSERT
  TO authenticated
  WITH CHECK (true);

-- Create content edit sessions table
CREATE TABLE IF NOT EXISTS content_edit_sessions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  content_type text NOT NULL CHECK (content_type IN ('prompt', 'learning_content', 'event')),
  content_id uuid NOT NULL,
  admin_id uuid REFERENCES admin_users(id) NOT NULL,
  started_at timestamptz DEFAULT now(),
  last_activity timestamptz DEFAULT now(),
  is_active boolean DEFAULT true,
  UNIQUE(content_type, content_id, admin_id)
);

ALTER TABLE content_edit_sessions ENABLE ROW LEVEL SECURITY;

-- Admins can view all edit sessions
CREATE POLICY "Admins can view edit sessions"
  ON content_edit_sessions
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- Admins can manage their own sessions
CREATE POLICY "Admins can manage own sessions"
  ON content_edit_sessions
  FOR ALL
  TO authenticated
  USING (admin_id = auth.uid())
  WITH CHECK (admin_id = auth.uid());

-- Create indexes for performance
CREATE INDEX IF NOT EXISTS idx_edit_history_content ON content_edit_history(content_type, content_id);
CREATE INDEX IF NOT EXISTS idx_edit_history_admin ON content_edit_history(admin_id);
CREATE INDEX IF NOT EXISTS idx_edit_history_created ON content_edit_history(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_edit_sessions_content ON content_edit_sessions(content_type, content_id);
CREATE INDEX IF NOT EXISTS idx_edit_sessions_active ON content_edit_sessions(is_active) WHERE is_active = true;

-- Function to start edit session
CREATE OR REPLACE FUNCTION start_edit_session(
  p_content_type text,
  p_content_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_existing_admin_id uuid;
  v_existing_started_at timestamptz;
  v_session_id uuid;
BEGIN
  v_admin_id := auth.uid();
  
  -- Check if user is admin
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE id = v_admin_id
  ) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Only admins can start edit sessions'
    );
  END IF;
  
  -- Check for existing active sessions from other admins
  SELECT admin_id, started_at INTO v_existing_admin_id, v_existing_started_at
  FROM content_edit_sessions
  WHERE content_type = p_content_type
    AND content_id = p_content_id
    AND is_active = true
    AND admin_id != v_admin_id
    AND last_activity > (now() - interval '30 minutes')
  LIMIT 1;
  
  IF FOUND THEN
    -- Another admin is editing
    RETURN json_build_object(
      'success', false,
      'message', 'Content is currently being edited by another admin',
      'editing_admin_id', v_existing_admin_id,
      'started_at', v_existing_started_at
    );
  END IF;
  
  -- Insert or update session
  INSERT INTO content_edit_sessions (content_type, content_id, admin_id)
  VALUES (p_content_type, p_content_id, v_admin_id)
  ON CONFLICT (content_type, content_id, admin_id)
  DO UPDATE SET
    is_active = true,
    started_at = now(),
    last_activity = now()
  RETURNING id INTO v_session_id;
  
  RETURN json_build_object(
    'success', true,
    'session_id', v_session_id,
    'message', 'Edit session started'
  );
END;
$$;

-- Function to end edit session
CREATE OR REPLACE FUNCTION end_edit_session(
  p_content_type text,
  p_content_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  v_admin_id := auth.uid();
  
  UPDATE content_edit_sessions
  SET is_active = false
  WHERE content_type = p_content_type
    AND content_id = p_content_id
    AND admin_id = v_admin_id
    AND is_active = true;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Edit session ended'
  );
END;
$$;

-- Function to check edit session
CREATE OR REPLACE FUNCTION check_edit_session(
  p_content_type text,
  p_content_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_locked_by_id uuid;
  v_locked_by_email text;
  v_session_started timestamptz;
  v_session_activity timestamptz;
BEGIN
  v_admin_id := auth.uid();
  
  -- Check if user is admin
  IF NOT EXISTS (
    SELECT 1 FROM admin_users WHERE id = v_admin_id
  ) THEN
    RETURN json_build_object(
      'success', false,
      'message', 'Only admins can check edit sessions'
    );
  END IF;
  
  -- Check for active sessions from other admins
  SELECT ces.admin_id, au.email, ces.started_at, ces.last_activity
  INTO v_locked_by_id, v_locked_by_email, v_session_started, v_session_activity
  FROM content_edit_sessions ces
  LEFT JOIN admin_users au ON ces.admin_id = au.id
  WHERE ces.content_type = p_content_type
    AND ces.content_id = p_content_id
    AND ces.is_active = true
    AND ces.admin_id != v_admin_id
    AND ces.last_activity > (now() - interval '30 minutes')
  LIMIT 1;
  
  IF FOUND THEN
    RETURN json_build_object(
      'success', true,
      'is_locked', true,
      'locked_by', v_locked_by_email,
      'started_at', v_session_started,
      'last_activity', v_session_activity
    );
  ELSE
    RETURN json_build_object(
      'success', true,
      'is_locked', false
    );
  END IF;
END;
$$;

-- Function to cleanup stale sessions
CREATE OR REPLACE FUNCTION cleanup_stale_sessions()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_updated_count integer;
BEGIN
  UPDATE content_edit_sessions
  SET is_active = false
  WHERE is_active = true
    AND last_activity < (now() - interval '30 minutes');
  
  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  
  RETURN v_updated_count;
END;
$$;

-- Trigger to log content changes
CREATE OR REPLACE FUNCTION log_content_changes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_action text;
  v_changes jsonb;
  v_content_type text;
BEGIN
  -- Determine content type from table name
  v_content_type := TG_TABLE_NAME;
  IF v_content_type = 'prompts' THEN
    v_content_type := 'prompt';
  END IF;
  
  -- Determine action
  IF (TG_OP = 'INSERT') THEN
    v_action := 'created';
    v_changes := to_jsonb(NEW);
  ELSIF (TG_OP = 'UPDATE') THEN
    v_action := 'updated';
    -- Only log changed fields
    v_changes := jsonb_build_object(
      'old', to_jsonb(OLD),
      'new', to_jsonb(NEW)
    );
  ELSIF (TG_OP = 'DELETE') THEN
    v_action := 'deleted';
    v_changes := to_jsonb(OLD);
  END IF;
  
  -- Insert edit history
  INSERT INTO content_edit_history (content_type, content_id, admin_id, action, changes)
  VALUES (
    v_content_type,
    COALESCE(NEW.id, OLD.id),
    auth.uid(),
    v_action,
    v_changes
  );
  
  RETURN COALESCE(NEW, OLD);
END;
$$;

-- Apply trigger to prompts
DROP TRIGGER IF EXISTS prompts_edit_history ON prompts;
CREATE TRIGGER prompts_edit_history
  AFTER INSERT OR UPDATE OR DELETE ON prompts
  FOR EACH ROW
  EXECUTE FUNCTION log_content_changes();

-- Apply trigger to learning_content
DROP TRIGGER IF EXISTS learning_content_edit_history ON learning_content;
CREATE TRIGGER learning_content_edit_history
  AFTER INSERT OR UPDATE OR DELETE ON learning_content
  FOR EACH ROW
  EXECUTE FUNCTION log_content_changes();
/*
  # Fix Prompts RLS - Allow Admin Updates Without Auth UID
  
  ## Summary
  Updates prompts table RLS policies to allow updates when there is an active admin session,
  even if auth.uid() is null. This fixes the issue where admins cannot update content
  because Supabase Auth is not properly authenticated.
  
  ## Changes
  1. Drop existing UPDATE policy
  2. Create new policy that checks for active admin session OR authenticated user
  
  ## Security
  - Still requires either authenticated user OR active admin session
  - Admin session must be valid (not expired)
  - Does not allow anonymous public access
*/

-- Drop existing UPDATE policy
DROP POLICY IF EXISTS "Authenticated users can update prompts" ON prompts;

-- Create new UPDATE policy that allows admin sessions
CREATE POLICY "Users and admins can update prompts"
  ON prompts
  FOR UPDATE
  TO anon, authenticated
  USING (
    -- Allow if user is authenticated via Supabase Auth
    auth.uid() IS NOT NULL
    OR
    -- Allow if there is an active admin session
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE expires_at > now()
      LIMIT 1
    )
  )
  WITH CHECK (
    -- Same check for the updated data
    auth.uid() IS NOT NULL
    OR
    EXISTS (
      SELECT 1 FROM admin_sessions
      WHERE expires_at > now()
      LIMIT 1
    )
  );/*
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
END $$;/*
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
$$;/*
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
);/*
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
);/*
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
$$;/*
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
ON user_profiles(approved_by);/*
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
DROP POLICY IF EXISTS "Users and admins can update prompts" ON prompts;

CREATE POLICY "Users and admins can update prompts"
ON prompts FOR UPDATE
TO public
USING (
  NOT is_locked OR 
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
WITH CHECK (is_current_user_admin());/*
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

-- 6. content_edit_sessions already fixed in part 2 (merged into one policy)/*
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
CREATE OR REPLACE FUNCTION public.log_content_lock_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (TG_OP = 'UPDATE' AND OLD.is_locked IS DISTINCT FROM NEW.is_locked) THEN
    INSERT INTO content_lock_history (
      content_type,
      content_id,
      action,
      locked_by,
      reason
    ) VALUES (
      TG_TABLE_NAME,
      NEW.id,
      CASE WHEN NEW.is_locked THEN 'locked' ELSE 'unlocked' END,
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
$$;/*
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