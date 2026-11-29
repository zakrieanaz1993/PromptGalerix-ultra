/*
  # Create User Galleries and Saved Prompts System

  1. Schema Changes to Prompts Table
    - Add `user_id` (uuid) - Creator of the prompt
    - Add `is_public` (boolean) - Visibility setting
    - Add `save_count` (integer) - Number of saves
    - Add `share_count` (integer) - Number of shares
    - Add `view_count` (integer) - Number of views
    - Add `share_enabled` (boolean) - Can be shared

  2. New Tables
    - `user_saved_prompts`
      - `id` (uuid, primary key)
      - `user_id` (uuid, foreign key) - User who saved
      - `prompt_id` (uuid, foreign key) - Prompt being saved
      - `notes` (text, nullable) - Personal notes
      - `saved_at` (timestamptz) - When saved
      - UNIQUE(user_id, prompt_id) - Can't save same prompt twice

    - `saved_collections`
      - `id` (uuid, primary key)
      - `user_id` (uuid, foreign key)
      - `name` (text) - Collection name
      - `description` (text, nullable)
      - `icon` (text, nullable) - Icon name
      - `is_public` (boolean) - Public visibility
      - `created_at` (timestamptz)
      - `updated_at` (timestamptz)

    - `collection_items`
      - `id` (uuid, primary key)
      - `collection_id` (uuid, foreign key)
      - `prompt_id` (uuid, foreign key)
      - `order_index` (integer) - Display order
      - `added_at` (timestamptz)
      - UNIQUE(collection_id, prompt_id)

  3. Security
    - Enable RLS on all tables
    - Users can only see their own saved prompts
    - Users can only manage their own collections
    - Public prompts visible to all

  4. Notes
    - Default "Favorites" collection created for each user
    - Save count incremented via trigger
    - Share count tracked for analytics
*/

-- Add new columns to prompts table
DO $$ 
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'user_id'
  ) THEN
    ALTER TABLE prompts ADD COLUMN user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'is_public'
  ) THEN
    ALTER TABLE prompts ADD COLUMN is_public boolean DEFAULT true;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'save_count'
  ) THEN
    ALTER TABLE prompts ADD COLUMN save_count integer DEFAULT 0;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'share_count'
  ) THEN
    ALTER TABLE prompts ADD COLUMN share_count integer DEFAULT 0;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'view_count'
  ) THEN
    ALTER TABLE prompts ADD COLUMN view_count integer DEFAULT 0;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns 
    WHERE table_name = 'prompts' AND column_name = 'share_enabled'
  ) THEN
    ALTER TABLE prompts ADD COLUMN share_enabled boolean DEFAULT true;
  END IF;
END $$;

-- Create user_saved_prompts table
CREATE TABLE IF NOT EXISTS user_saved_prompts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  notes text,
  saved_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);

-- Create saved_collections table
CREATE TABLE IF NOT EXISTS saved_collections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  name text NOT NULL,
  description text,
  icon text DEFAULT 'bookmark',
  is_public boolean DEFAULT false,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create collection_items table
CREATE TABLE IF NOT EXISTS collection_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  collection_id uuid NOT NULL REFERENCES saved_collections(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  order_index integer DEFAULT 0,
  added_at timestamptz DEFAULT now(),
  UNIQUE(collection_id, prompt_id)
);

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_prompts_user_id ON prompts(user_id);
CREATE INDEX IF NOT EXISTS idx_prompts_is_public ON prompts(is_public);
CREATE INDEX IF NOT EXISTS idx_prompts_save_count ON prompts(save_count DESC);
CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_user_id ON user_saved_prompts(user_id);
CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_prompt_id ON user_saved_prompts(prompt_id);
CREATE INDEX IF NOT EXISTS idx_saved_collections_user_id ON saved_collections(user_id);
CREATE INDEX IF NOT EXISTS idx_collection_items_collection_id ON collection_items(collection_id);
CREATE INDEX IF NOT EXISTS idx_collection_items_prompt_id ON collection_items(prompt_id);

-- Enable RLS
ALTER TABLE user_saved_prompts ENABLE ROW LEVEL SECURITY;
ALTER TABLE saved_collections ENABLE ROW LEVEL SECURITY;
ALTER TABLE collection_items ENABLE ROW LEVEL SECURITY;

-- RLS Policies for user_saved_prompts
CREATE POLICY "Users can view their own saved prompts"
  ON user_saved_prompts
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can save prompts"
  ON user_saved_prompts
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own saved prompts"
  ON user_saved_prompts
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can update their saved prompt notes"
  ON user_saved_prompts
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

-- RLS Policies for saved_collections
CREATE POLICY "Users can view their own collections"
  ON saved_collections
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Anyone can view public collections"
  ON saved_collections
  FOR SELECT
  USING (is_public = true);

CREATE POLICY "Users can create their own collections"
  ON saved_collections
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own collections"
  ON saved_collections
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can delete their own collections"
  ON saved_collections
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

-- RLS Policies for collection_items
CREATE POLICY "Users can view items in their collections"
  ON collection_items
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.user_id = auth.uid()
    )
  );

CREATE POLICY "Anyone can view items in public collections"
  ON collection_items
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.is_public = true
    )
  );

CREATE POLICY "Users can add items to their collections"
  ON collection_items
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.user_id = auth.uid()
    )
  );

CREATE POLICY "Users can remove items from their collections"
  ON collection_items
  FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.user_id = auth.uid()
    )
  );

CREATE POLICY "Users can update items in their collections"
  ON collection_items
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.user_id = auth.uid()
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM saved_collections
      WHERE saved_collections.id = collection_items.collection_id
      AND saved_collections.user_id = auth.uid()
    )
  );

-- Trigger to increment save_count when prompt is saved
CREATE OR REPLACE FUNCTION increment_save_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE prompts
  SET save_count = save_count + 1
  WHERE id = NEW.prompt_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_increment_save_count
  AFTER INSERT ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION increment_save_count();

-- Trigger to decrement save_count when prompt is unsaved
CREATE OR REPLACE FUNCTION decrement_save_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE prompts
  SET save_count = GREATEST(0, save_count - 1)
  WHERE id = OLD.prompt_id;
  RETURN OLD;
END;
$$;

CREATE TRIGGER trigger_decrement_save_count
  AFTER DELETE ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION decrement_save_count();

-- Function to create default Favorites collection for new users
CREATE OR REPLACE FUNCTION create_default_collection()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  INSERT INTO saved_collections (user_id, name, description, icon)
  VALUES (NEW.id, 'Favorites', 'My favorite prompts', 'heart');
  RETURN NEW;
END;
$$;

-- Create trigger on user_profiles to create default collection
DO $$ 
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger 
    WHERE tgname = 'trigger_create_default_collection'
  ) THEN
    CREATE TRIGGER trigger_create_default_collection
      AFTER INSERT ON user_profiles
      FOR EACH ROW
      EXECUTE FUNCTION create_default_collection();
  END IF;
END $$;/*
  # Create Usage Tracking and Quota System

  1. New Tables
    - `user_usage_stats`
      - `id` (uuid, primary key)
      - `user_id` (uuid, foreign key)
      - `month` (integer) - Month number (1-12)
      - `year` (integer) - Year
      - `uploads_count` (integer) - Uploads this month
      - `saves_count_total` (integer) - Total saves (all time)
      - `storage_used_mb` (numeric) - Storage used in MB
      - `last_upload_at` (timestamptz)
      - `last_save_at` (timestamptz)
      - `created_at` (timestamptz)
      - `updated_at` (timestamptz)
      - UNIQUE(user_id, month, year)

    - `prompt_shares`
      - `id` (uuid, primary key)
      - `prompt_id` (uuid, foreign key)
      - `user_id` (uuid, foreign key, nullable) - Who shared
      - `platform` (text) - whatsapp, telegram, twitter, etc
      - `shared_at` (timestamptz)

  2. Security
    - Enable RLS on all tables
    - Users can view their own stats
    - Admins can view all stats

  3. Notes
    - Monthly quotas reset on 1st of each month
    - Storage is cumulative
    - Share tracking for analytics
*/

-- Create user_usage_stats table
CREATE TABLE IF NOT EXISTS user_usage_stats (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  month integer NOT NULL,
  year integer NOT NULL,
  uploads_count integer DEFAULT 0,
  saves_count_total integer DEFAULT 0,
  storage_used_mb numeric DEFAULT 0,
  last_upload_at timestamptz,
  last_save_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(user_id, month, year)
);

-- Create prompt_shares table
CREATE TABLE IF NOT EXISTS prompt_shares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  platform text NOT NULL,
  shared_at timestamptz DEFAULT now()
);

-- Create indexes
CREATE INDEX IF NOT EXISTS idx_user_usage_stats_user_id ON user_usage_stats(user_id);
CREATE INDEX IF NOT EXISTS idx_user_usage_stats_month_year ON user_usage_stats(month, year);
CREATE INDEX IF NOT EXISTS idx_prompt_shares_prompt_id ON prompt_shares(prompt_id);
CREATE INDEX IF NOT EXISTS idx_prompt_shares_user_id ON prompt_shares(user_id);
CREATE INDEX IF NOT EXISTS idx_prompt_shares_platform ON prompt_shares(platform);

-- Enable RLS
ALTER TABLE user_usage_stats ENABLE ROW LEVEL SECURITY;
ALTER TABLE prompt_shares ENABLE ROW LEVEL SECURITY;

-- RLS Policies for user_usage_stats
CREATE POLICY "Users can view their own usage stats"
  ON user_usage_stats
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Users can insert their own usage stats"
  ON user_usage_stats
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users can update their own usage stats"
  ON user_usage_stats
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Admins can view all usage stats"
  ON user_usage_stats
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- RLS Policies for prompt_shares
CREATE POLICY "Users can view their own shares"
  ON prompt_shares
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

CREATE POLICY "Anyone can insert shares"
  ON prompt_shares
  FOR INSERT
  TO authenticated
  WITH CHECK (true);

CREATE POLICY "Admins can view all shares"
  ON prompt_shares
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- Function to get or create current month usage stats
CREATE OR REPLACE FUNCTION get_or_create_usage_stats(p_user_id uuid)
RETURNS user_usage_stats
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_month integer;
  v_year integer;
  v_stats user_usage_stats;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  
  SELECT * INTO v_stats
  FROM user_usage_stats
  WHERE user_id = p_user_id
    AND month = v_month
    AND year = v_year;
  
  IF NOT FOUND THEN
    INSERT INTO user_usage_stats (user_id, month, year)
    VALUES (p_user_id, v_month, v_year)
    RETURNING * INTO v_stats;
  END IF;
  
  RETURN v_stats;
END;
$$;

-- Function to increment upload count
CREATE OR REPLACE FUNCTION increment_upload_count(p_user_id uuid)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_month integer;
  v_year integer;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  
  INSERT INTO user_usage_stats (user_id, month, year, uploads_count, last_upload_at)
  VALUES (p_user_id, v_month, v_year, 1, now())
  ON CONFLICT (user_id, month, year)
  DO UPDATE SET
    uploads_count = user_usage_stats.uploads_count + 1,
    last_upload_at = now(),
    updated_at = now();
END;
$$;

-- Function to update save count
CREATE OR REPLACE FUNCTION update_save_count(p_user_id uuid)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_month integer;
  v_year integer;
  v_total_saves integer;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  
  SELECT COUNT(*) INTO v_total_saves
  FROM user_saved_prompts
  WHERE user_id = p_user_id;
  
  INSERT INTO user_usage_stats (user_id, month, year, saves_count_total, last_save_at)
  VALUES (p_user_id, v_month, v_year, v_total_saves, now())
  ON CONFLICT (user_id, month, year)
  DO UPDATE SET
    saves_count_total = v_total_saves,
    last_save_at = now(),
    updated_at = now();
END;
$$;

-- Trigger to update saves count when user saves prompt
CREATE OR REPLACE FUNCTION trigger_update_save_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM update_save_count(NEW.user_id);
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_on_save_prompt
  AFTER INSERT ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION trigger_update_save_count();

-- Trigger to update saves count when user unsaves prompt
CREATE TRIGGER trigger_on_unsave_prompt
  AFTER DELETE ON user_saved_prompts
  FOR EACH ROW
  EXECUTE FUNCTION trigger_update_save_count();

-- Trigger to increment share count
CREATE OR REPLACE FUNCTION increment_share_count()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
BEGIN
  UPDATE prompts
  SET share_count = share_count + 1
  WHERE id = NEW.prompt_id;
  RETURN NEW;
END;
$$;

CREATE TRIGGER trigger_increment_share_count
  AFTER INSERT ON prompt_shares
  FOR EACH ROW
  EXECUTE FUNCTION increment_share_count();/*
  # Create Quota Check Functions and Auto-Assign Free Tier

  1. Functions
    - `check_can_save()` - Check if user can save more prompts
    - `check_can_upload()` - Check if user can upload more prompts
    - `get_user_quota_status()` - Get current quota usage
    - `assign_free_tier()` - Auto-assign free tier to new users

  2. Triggers
    - Auto-assign free tier when user profile created

  3. Security
    - All functions use SECURITY DEFINER
    - Proper search_path set

  4. Notes
    - Free tier assigned automatically
    - Quota checks return boolean + message
*/

-- Function to assign free tier to new user
CREATE OR REPLACE FUNCTION assign_free_tier()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_free_tier_id uuid;
BEGIN
  -- Get the Free tier ID
  SELECT id INTO v_free_tier_id
  FROM membership_tiers
  WHERE slug = 'free'
  LIMIT 1;
  
  -- Create subscription for new user
  IF v_free_tier_id IS NOT NULL THEN
    INSERT INTO user_subscriptions (user_id, tier_id, status)
    VALUES (NEW.id, v_free_tier_id, 'active')
    ON CONFLICT (user_id) DO NOTHING;
  END IF;
  
  RETURN NEW;
END;
$$;

-- Create trigger to auto-assign free tier
DO $$ 
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger 
    WHERE tgname = 'trigger_assign_free_tier'
  ) THEN
    CREATE TRIGGER trigger_assign_free_tier
      AFTER INSERT ON user_profiles
      FOR EACH ROW
      EXECUTE FUNCTION assign_free_tier();
  END IF;
END $$;

-- Function to check if user can save more prompts
CREATE OR REPLACE FUNCTION check_can_save(p_user_id uuid)
RETURNS TABLE(
  can_save boolean,
  current_saves integer,
  save_limit integer,
  message text
)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_current_saves integer;
  v_save_limit integer;
  v_tier_slug text;
BEGIN
  -- Get user's current tier and limits
  SELECT 
    mt.save_limit,
    mt.slug
  INTO v_save_limit, v_tier_slug
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id
    AND us.status = 'active';
  
  -- If no tier found, deny
  IF v_tier_slug IS NULL THEN
    RETURN QUERY SELECT 
      false, 
      0::integer, 
      0::integer, 
      'No active subscription found'::text;
    RETURN;
  END IF;
  
  -- Count current saves
  SELECT COUNT(*) INTO v_current_saves
  FROM user_saved_prompts
  WHERE user_id = p_user_id;
  
  -- If unlimited (NULL limit), allow
  IF v_save_limit IS NULL THEN
    RETURN QUERY SELECT 
      true, 
      v_current_saves, 
      NULL::integer, 
      'Unlimited saves available'::text;
    RETURN;
  END IF;
  
  -- Check if under limit
  IF v_current_saves < v_save_limit THEN
    RETURN QUERY SELECT 
      true, 
      v_current_saves, 
      v_save_limit, 
      'Can save more prompts'::text;
  ELSE
    RETURN QUERY SELECT 
      false, 
      v_current_saves, 
      v_save_limit, 
      'Save limit reached. Upgrade to save more!'::text;
  END IF;
END;
$$;

-- Function to check if user can upload more prompts this month
CREATE OR REPLACE FUNCTION check_can_upload(p_user_id uuid)
RETURNS TABLE(
  can_upload boolean,
  current_uploads integer,
  upload_limit integer,
  tier_slug text,
  message text
)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_current_uploads integer;
  v_upload_limit integer;
  v_tier_slug text;
  v_month integer;
  v_year integer;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  
  -- Get user's current tier and limits
  SELECT 
    mt.upload_limit,
    mt.slug
  INTO v_upload_limit, v_tier_slug
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id
    AND us.status = 'active';
  
  -- If no tier found, deny
  IF v_tier_slug IS NULL THEN
    RETURN QUERY SELECT 
      false, 
      0::integer, 
      0::integer, 
      'none'::text,
      'No active subscription found'::text;
    RETURN;
  END IF;
  
  -- Only Basic and Premium can upload
  IF v_tier_slug = 'free' THEN
    RETURN QUERY SELECT 
      false, 
      0::integer, 
      v_upload_limit, 
      v_tier_slug,
      'Upgrade to Basic or Premium to upload prompts'::text;
    RETURN;
  END IF;
  
  -- Get current month's upload count
  SELECT COALESCE(uploads_count, 0) INTO v_current_uploads
  FROM user_usage_stats
  WHERE user_id = p_user_id
    AND month = v_month
    AND year = v_year;
  
  IF NOT FOUND THEN
    v_current_uploads := 0;
  END IF;
  
  -- If unlimited (NULL limit), allow
  IF v_upload_limit IS NULL THEN
    RETURN QUERY SELECT 
      true, 
      v_current_uploads, 
      NULL::integer, 
      v_tier_slug,
      'Unlimited uploads available'::text;
    RETURN;
  END IF;
  
  -- Check if under limit
  IF v_current_uploads < v_upload_limit THEN
    RETURN QUERY SELECT 
      true, 
      v_current_uploads, 
      v_upload_limit, 
      v_tier_slug,
      'Can upload more prompts'::text;
  ELSE
    RETURN QUERY SELECT 
      false, 
      v_current_uploads, 
      v_upload_limit, 
      v_tier_slug,
      'Monthly upload limit reached. Upgrade for more!'::text;
  END IF;
END;
$$;

-- Function to get user's full quota status
CREATE OR REPLACE FUNCTION get_user_quota_status(p_user_id uuid)
RETURNS TABLE(
  tier_name text,
  tier_slug text,
  price_myr numeric,
  current_saves integer,
  save_limit integer,
  current_uploads integer,
  upload_limit integer,
  storage_used_mb numeric,
  storage_limit_mb integer,
  can_save boolean,
  can_upload boolean
)
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_month integer;
  v_year integer;
  v_current_saves integer;
  v_current_uploads integer;
  v_storage_used numeric;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  
  -- Get current saves count
  SELECT COUNT(*) INTO v_current_saves
  FROM user_saved_prompts
  WHERE user_id = p_user_id;
  
  -- Get current uploads count
  SELECT COALESCE(uploads_count, 0) INTO v_current_uploads
  FROM user_usage_stats
  WHERE user_id = p_user_id
    AND month = v_month
    AND year = v_year;
  
  IF NOT FOUND THEN
    v_current_uploads := 0;
  END IF;
  
  -- Get storage used
  SELECT COALESCE(storage_used_mb, 0) INTO v_storage_used
  FROM user_usage_stats
  WHERE user_id = p_user_id
    AND month = v_month
    AND year = v_year;
  
  IF NOT FOUND THEN
    v_storage_used := 0;
  END IF;
  
  -- Get tier info and calculate permissions
  RETURN QUERY
  SELECT 
    mt.name,
    mt.slug,
    mt.price_myr,
    v_current_saves,
    mt.save_limit,
    v_current_uploads,
    mt.upload_limit,
    v_storage_used,
    mt.storage_mb,
    CASE 
      WHEN mt.save_limit IS NULL THEN true
      WHEN v_current_saves < mt.save_limit THEN true
      ELSE false
    END as can_save,
    CASE 
      WHEN mt.slug = 'free' THEN false
      WHEN mt.upload_limit IS NULL THEN true
      WHEN v_current_uploads < mt.upload_limit THEN true
      ELSE false
    END as can_upload
  FROM user_subscriptions us
  JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id
    AND us.status = 'active';
END;
$$;/*
  # Add Prompt View Tracking

  1. Changes
    - Add `view_count` column to prompts table to track how many times a prompt has been viewed
    - Create function `increment_prompt_views` to safely increment view count
    - Add index on view_count for analytics queries

  2. Security
    - Function is accessible to all users (no RLS restriction needed for viewing)
    - Uses atomic increment to prevent race conditions
*/

-- Add view_count column to prompts table if it doesn't exist
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'prompts' AND column_name = 'view_count'
  ) THEN
    ALTER TABLE prompts ADD COLUMN view_count integer DEFAULT 0 NOT NULL;
  END IF;
END $$;

-- Create index on view_count for analytics
CREATE INDEX IF NOT EXISTS idx_prompts_view_count ON prompts(view_count DESC);

-- Create function to increment prompt views
CREATE OR REPLACE FUNCTION increment_prompt_views(prompt_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE prompts
  SET view_count = view_count + 1
  WHERE id = prompt_id;
END;
$$;
/*
  # Create Admin Delete Prompt Function

  1. New Functions
    - `admin_delete_prompt` - Allows admin to delete prompts using session token
    - Validates admin session before allowing deletion
    - Returns success boolean

  2. Security
    - Function validates admin session token
    - Only executes if valid admin session exists
    - Uses SECURITY DEFINER to bypass RLS
    - Sets search_path for security

  3. Important Notes
    - This function allows admin to delete any prompt
    - Validates session before deletion
    - Returns true on success, false on failure
*/

-- Create function to delete prompt as admin
CREATE OR REPLACE FUNCTION admin_delete_prompt(
  p_session_token text,
  p_prompt_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  -- Validate admin session
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE session_token = p_session_token
    AND expires_at > now()
    AND is_valid = true;

  -- If no valid session found, return false
  IF v_admin_id IS NULL THEN
    RETURN false;
  END IF;

  -- Delete the prompt
  DELETE FROM prompts
  WHERE id = p_prompt_id;

  -- Return true if deletion was successful
  RETURN FOUND;
END;
$$;

-- Grant execute permission to authenticated and anon users
GRANT EXECUTE ON FUNCTION admin_delete_prompt(text, uuid) TO authenticated, anon;
/*
  # Fix Admin Delete Prompt Function - Use Correct Column Names

  1. Changes
    - Update admin_delete_prompt to use correct column names
    - Column is 'token' not 'session_token'
    - Remove 'is_valid' check (column doesn't exist)
    - Only check if session exists and not expired

  2. Security
    - Validates admin session by checking token
    - Checks expiry time
    - Uses SECURITY DEFINER to bypass RLS
*/

-- Drop and recreate function with correct column names
DROP FUNCTION IF EXISTS admin_delete_prompt(text, uuid);

CREATE OR REPLACE FUNCTION admin_delete_prompt(
  p_session_token text,
  p_prompt_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
BEGIN
  -- Validate admin session using correct column name 'token'
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > now();

  -- If no valid session found, return false
  IF v_admin_id IS NULL THEN
    RETURN false;
  END IF;

  -- Delete the prompt (CASCADE will handle related records)
  DELETE FROM prompts
  WHERE id = p_prompt_id;

  -- Return true if deletion was successful
  RETURN FOUND;
END;
$$;

-- Grant execute permission
GRANT EXECUTE ON FUNCTION admin_delete_prompt(text, uuid) TO authenticated, anon;
-- Stripe Integration Schema already applied via initial migration, skipping duplicate
/*
  # Auto Create Free Subscription on User Signup

  1. New Functions
    - `handle_new_user_subscription` - Automatically creates free tier subscription
    - Triggered when new user profile is created
    - Assigns default "Free" tier to all new users

  2. Changes
    - Add trigger to auto-assign free tier on signup
    - Ensures all users start with free membership
    - No manual intervention needed

  3. Security
    - Function runs as SECURITY DEFINER
    - Only triggered by system, not by users
    - Safe search_path set
*/

-- Function to auto-create free subscription for new users
CREATE OR REPLACE FUNCTION handle_new_user_subscription()
RETURNS TRIGGER
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_free_tier_id uuid;
BEGIN
  -- Get the free tier ID
  SELECT id INTO v_free_tier_id
  FROM membership_tiers
  WHERE slug = 'free'
  LIMIT 1;

  -- Create free subscription for new user
  IF v_free_tier_id IS NOT NULL THEN
    INSERT INTO user_subscriptions (
      user_id,
      tier_id,
      status,
      subscription_starts_at,
      subscription_ends_at,
      auto_renew
    ) VALUES (
      NEW.id,
      v_free_tier_id,
      'active',
      now(),
      NULL,  -- Free tier never expires
      false
    )
    ON CONFLICT (user_id) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$;

-- Create trigger on auth.users table
DROP TRIGGER IF EXISTS on_auth_user_created_subscription ON auth.users;

CREATE TRIGGER on_auth_user_created_subscription
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION handle_new_user_subscription();

-- Grant necessary permissions
GRANT EXECUTE ON FUNCTION handle_new_user_subscription() TO service_role;
/*
  # Link Stripe Integration to Membership System

  1. New Tables
    - `stripe_price_to_tier` - Maps Stripe price IDs to membership tiers
    - Links Stripe products with internal membership tiers

  2. New Functions
    - `sync_subscription_to_membership` - Updates user_subscriptions from Stripe data
    - Triggered when Stripe subscription changes
    - Updates membership tier based on Stripe subscription

  3. Changes
    - Add Stripe price ID to membership tiers mapping
    - Auto-update user tier when Stripe subscription changes

  4. Security
    - Only service role can sync subscriptions
    - RLS policies ensure data integrity
*/

-- Create mapping table for Stripe prices to membership tiers
CREATE TABLE IF NOT EXISTS stripe_price_to_tier (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stripe_price_id text UNIQUE NOT NULL,
  tier_id uuid NOT NULL REFERENCES membership_tiers(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now()
);

-- Enable RLS
ALTER TABLE stripe_price_to_tier ENABLE ROW LEVEL SECURITY;

-- Anyone can read price mappings
CREATE POLICY "Anyone can view price to tier mappings"
  ON stripe_price_to_tier
  FOR SELECT
  USING (true);

-- Only service role can manage mappings
CREATE POLICY "Service role can manage price mappings"
  ON stripe_price_to_tier
  FOR ALL
  USING (auth.role() = 'service_role');

-- Function to sync Stripe subscription to membership
CREATE OR REPLACE FUNCTION sync_subscription_to_membership(
  p_customer_id text,
  p_price_id text,
  p_status text,
  p_current_period_end bigint
)
RETURNS void
SECURITY DEFINER
SET search_path = public
LANGUAGE plpgsql
AS $$
DECLARE
  v_user_id uuid;
  v_tier_id uuid;
  v_subscription_ends_at timestamptz;
BEGIN
  -- Get user_id from stripe_customers
  SELECT user_id INTO v_user_id
  FROM stripe_customers
  WHERE customer_id = p_customer_id
  LIMIT 1;

  IF v_user_id IS NULL THEN
    RAISE NOTICE 'No user found for customer_id: %', p_customer_id;
    RETURN;
  END IF;

  -- Get tier_id from price mapping
  SELECT tier_id INTO v_tier_id
  FROM stripe_price_to_tier
  WHERE stripe_price_id = p_price_id
  LIMIT 1;

  IF v_tier_id IS NULL THEN
    RAISE NOTICE 'No tier mapping found for price_id: %', p_price_id;
    RETURN;
  END IF;

  -- Convert Unix timestamp to timestamptz
  v_subscription_ends_at := to_timestamp(p_current_period_end);

  -- Update or insert user subscription
  INSERT INTO user_subscriptions (
    user_id,
    tier_id,
    status,
    subscription_starts_at,
    subscription_ends_at,
    auto_renew,
    payment_method,
    updated_at
  ) VALUES (
    v_user_id,
    v_tier_id,
    CASE 
      WHEN p_status = 'active' THEN 'active'
      WHEN p_status = 'canceled' THEN 'cancelled'
      WHEN p_status = 'past_due' THEN 'expired'
      ELSE 'expired'
    END,
    now(),
    v_subscription_ends_at,
    p_status = 'active',
    'stripe',
    now()
  )
  ON CONFLICT (user_id) 
  DO UPDATE SET
    tier_id = EXCLUDED.tier_id,
    status = EXCLUDED.status,
    subscription_ends_at = EXCLUDED.subscription_ends_at,
    auto_renew = EXCLUDED.auto_renew,
    payment_method = EXCLUDED.payment_method,
    updated_at = now();

  RAISE NOTICE 'Successfully synced subscription for user: %', v_user_id;
END;
$$;

-- Grant execute to service role
GRANT EXECUTE ON FUNCTION sync_subscription_to_membership(text, text, text, bigint) TO service_role;

-- Add comment
COMMENT ON FUNCTION sync_subscription_to_membership IS 'Syncs Stripe subscription data to user_subscriptions table. Called by stripe-webhook edge function.';
