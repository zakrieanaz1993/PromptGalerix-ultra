/*
  # Fix Event Banners Storage Policies for Admin Access
*/

-- Drop existing policies that require auth.uid()
DROP POLICY IF EXISTS "Admins can upload event banners" ON storage.objects;
DROP POLICY IF EXISTS "Admins can update event banners" ON storage.objects;
DROP POLICY IF EXISTS "Admins can delete event banners" ON storage.objects;

-- Allow anon role to upload event banners
CREATE POLICY "Allow uploads to event banners"
  ON storage.objects FOR INSERT
  TO anon, authenticated
  WITH CHECK (bucket_id = 'event-banners');

-- Allow anon role to update event banners
CREATE POLICY "Allow updates to event banners"
  ON storage.objects FOR UPDATE
  TO anon, authenticated
  USING (bucket_id = 'event-banners');

-- Allow anon role to delete event banners
CREATE POLICY "Allow deletes from event banners"
  ON storage.objects FOR DELETE
  TO anon, authenticated
  USING (bucket_id = 'event-banners');

/*
  # Fix Events Table RLS Policies for Admin Access
*/

-- Drop existing policies that don't work with admin session system
DROP POLICY IF EXISTS "Admins can view all events" ON events;
DROP POLICY IF EXISTS "Admins can create events" ON events;
DROP POLICY IF EXISTS "Admins can update events" ON events;
DROP POLICY IF EXISTS "Admins can delete events" ON events;

-- Allow anon/authenticated to view all events (needed for admin panel)
CREATE POLICY "Allow authenticated to view all events"
  ON events FOR SELECT
  TO anon, authenticated
  USING (true);

-- Allow anon/authenticated to create events
CREATE POLICY "Allow authenticated to create events"
  ON events FOR INSERT
  TO anon, authenticated
  WITH CHECK (true);

-- Allow anon/authenticated to update events
CREATE POLICY "Allow authenticated to update events"
  ON events FOR UPDATE
  TO anon, authenticated
  USING (true);

-- Allow anon/authenticated to delete events
CREATE POLICY "Allow authenticated to delete events"
  ON events FOR DELETE
  TO anon, authenticated
  USING (true);

/*
  # Create Learning Content Notification Triggers
*/

-- Function to notify users when new learning content is added
CREATE OR REPLACE FUNCTION notify_users_new_learning()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
  SELECT 
    id,
    'learning_update',
    'New Learning Content! 📚',
    'New course available: "' || NEW.title || '". Start learning now!',
    NEW.id,
    false,
    now()
  FROM auth.users;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to notify users when new course series is created
CREATE OR REPLACE FUNCTION notify_users_new_series()
RETURNS TRIGGER AS $$
BEGIN
  IF NEW.is_published = true THEN
    INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
    SELECT 
      id,
      'learning_update',
      'New Course Series Available! 🎓',
      'New series: "' || NEW.title || '". Explore the courses now!',
      NEW.id,
      false,
      now()
    FROM auth.users;
  END IF;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to notify users when learning content is updated
CREATE OR REPLACE FUNCTION notify_users_learning_update()
RETURNS TRIGGER AS $$
BEGIN
  IF OLD.title != NEW.title OR OLD.description != NEW.description OR OLD.content != NEW.content THEN
    INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
    SELECT 
      id,
      'learning_update',
      'Learning Content Updated 📖',
      'Course "' || NEW.title || '" has been updated with new content.',
      NEW.id,
      false,
      now()
    FROM auth.users;
  END IF;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Drop existing triggers if they exist
DROP TRIGGER IF EXISTS notify_new_learning_content ON learning_content;
DROP TRIGGER IF EXISTS notify_new_course_series ON course_series;
DROP TRIGGER IF EXISTS notify_update_learning_content ON learning_content;

-- Create trigger for new learning content
CREATE TRIGGER notify_new_learning_content
  AFTER INSERT ON learning_content
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_new_learning();

-- Create trigger for new course series
CREATE TRIGGER notify_new_course_series
  AFTER INSERT ON course_series
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_new_series();

-- Create trigger for learning content updates
CREATE TRIGGER notify_update_learning_content
  AFTER UPDATE ON learning_content
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_learning_update();

/*
  # Create Prompt Notification Triggers
*/

-- Function to notify users when new prompt is added
CREATE OR REPLACE FUNCTION notify_users_new_prompt()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
  SELECT 
    id,
    'new_prompt',
    'New Prompt Available! 🎨',
    'A new prompt "' || NEW.title || '" has been added to the gallery. Check it out!',
    NEW.id,
    false,
    now()
  FROM auth.users;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Drop existing trigger if it exists
DROP TRIGGER IF EXISTS notify_new_prompt ON prompts;

-- Create trigger for new prompts
CREATE TRIGGER notify_new_prompt
  AFTER INSERT ON prompts
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_new_prompt();

/*
  # Add UPDATE Notification Triggers for Prompts and Course Series
*/

-- Function to notify users when prompt is updated
CREATE OR REPLACE FUNCTION notify_users_prompt_update()
RETURNS TRIGGER AS $$
BEGIN
  IF OLD.title != NEW.title OR OLD.content != NEW.content THEN
    INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
    SELECT 
      id,
      'new_prompt',
      'Prompt Updated! ✨',
      'The prompt "' || NEW.title || '" has been updated with new content.',
      NEW.id,
      false,
      now()
    FROM auth.users;
  END IF;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Function to notify users when course series is updated
CREATE OR REPLACE FUNCTION notify_users_series_update()
RETURNS TRIGGER AS $$
BEGIN
  IF (OLD.title != NEW.title OR OLD.description != NEW.description) AND NEW.is_published = true THEN
    INSERT INTO notifications (user_id, type, title, message, related_id, is_read, created_at)
    SELECT 
      id,
      'learning_update',
      'Course Series Updated! 📚',
      'The series "' || NEW.title || '" has been updated with new information.',
      NEW.id,
      false,
      now()
    FROM auth.users;
  END IF;
  
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Drop existing triggers if they exist
DROP TRIGGER IF EXISTS notify_update_prompt ON prompts;
DROP TRIGGER IF EXISTS notify_update_course_series ON course_series;

-- Create trigger for prompt updates
CREATE TRIGGER notify_update_prompt
  AFTER UPDATE ON prompts
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_prompt_update();

-- Create trigger for course series updates
CREATE TRIGGER notify_update_course_series
  AFTER UPDATE ON course_series
  FOR EACH ROW
  EXECUTE FUNCTION notify_users_series_update();

/*
  # Create Events Management System
*/

-- Create events table
CREATE TABLE IF NOT EXISTS events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  description text NOT NULL,
  event_date date NOT NULL,
  event_time time,
  location text,
  banner_url text,
  category text DEFAULT 'general',
  status text DEFAULT 'published' CHECK (status IN ('draft', 'published', 'cancelled', 'completed')),
  max_attendees integer,
  created_by uuid,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- Create event_attendances table
CREATE TABLE IF NOT EXISTS event_attendances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  event_id uuid NOT NULL REFERENCES events(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  attendance_status text NOT NULL DEFAULT 'going' CHECK (attendance_status IN ('going', 'maybe', 'not_going')),
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(event_id, user_id)
);

-- Create indexes for better performance
CREATE INDEX IF NOT EXISTS idx_events_date ON events(event_date);
CREATE INDEX IF NOT EXISTS idx_events_status ON events(status);
CREATE INDEX IF NOT EXISTS idx_events_category ON events(category);
CREATE INDEX IF NOT EXISTS idx_event_attendances_event_id ON event_attendances(event_id);
CREATE INDEX IF NOT EXISTS idx_event_attendances_user_id ON event_attendances(user_id);

-- Enable Row Level Security
ALTER TABLE events ENABLE ROW LEVEL SECURITY;
ALTER TABLE event_attendances ENABLE ROW LEVEL SECURITY;

-- RLS Policies for events table
-- Drop existing policies first to avoid conflicts on re-run
DROP POLICY IF EXISTS "Anyone can view published events" ON events;
DROP POLICY IF EXISTS "Admins can view all events" ON events;
DROP POLICY IF EXISTS "Admins can create events" ON events;
DROP POLICY IF EXISTS "Admins can update events" ON events;
DROP POLICY IF EXISTS "Admins can delete events" ON events;
DROP POLICY IF EXISTS "Allow authenticated to view all events" ON events;
DROP POLICY IF EXISTS "Allow authenticated to create events" ON events;
DROP POLICY IF EXISTS "Allow authenticated to update events" ON events;
DROP POLICY IF EXISTS "Allow authenticated to delete events" ON events;

-- Anyone can view published events
CREATE POLICY "Anyone can view published events"
  ON events FOR SELECT
  USING (status = 'published' OR status = 'completed');

-- Admins can view all events (including drafts)
CREATE POLICY "Admins can view all events"
  ON events FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- Admins can insert events
CREATE POLICY "Admins can create events"
  ON events FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- Admins can update events
CREATE POLICY "Admins can update events"
  ON events FOR UPDATE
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

-- Admins can delete events
CREATE POLICY "Admins can delete events"
  ON events FOR DELETE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

-- RLS Policies for event_attendances table
DROP POLICY IF EXISTS "Anyone can view attendance for published events" ON event_attendances;
DROP POLICY IF EXISTS "Users can mark their own attendance" ON event_attendances;
DROP POLICY IF EXISTS "Users can update their own attendance" ON event_attendances;
DROP POLICY IF EXISTS "Users can delete their own attendance" ON event_attendances;

-- Anyone can view attendance records for published events
CREATE POLICY "Anyone can view attendance for published events"
  ON event_attendances FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM events
      WHERE events.id = event_attendances.event_id
      AND (events.status = 'published' OR events.status = 'completed')
    )
  );

-- Authenticated users can mark their attendance
CREATE POLICY "Users can mark their own attendance"
  ON event_attendances FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

-- Users can update their own attendance
CREATE POLICY "Users can update their own attendance"
  ON event_attendances FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

-- Users can delete their own attendance
CREATE POLICY "Users can delete their own attendance"
  ON event_attendances FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

-- Create function to update updated_at timestamp
CREATE OR REPLACE FUNCTION update_events_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Create trigger for events
DROP TRIGGER IF EXISTS trigger_update_events_updated_at ON events;
CREATE TRIGGER trigger_update_events_updated_at
  BEFORE UPDATE ON events
  FOR EACH ROW
  EXECUTE FUNCTION update_events_updated_at();

-- Create trigger for event_attendances
DROP TRIGGER IF EXISTS trigger_update_event_attendances_updated_at ON event_attendances;
CREATE TRIGGER trigger_update_event_attendances_updated_at
  BEFORE UPDATE ON event_attendances
  FOR EACH ROW
  EXECUTE FUNCTION update_events_updated_at();

-- Create storage bucket for event banners
INSERT INTO storage.buckets (id, name, public)
VALUES ('event-banners', 'event-banners', true)
ON CONFLICT (id) DO NOTHING;

-- Storage policies for event banners
DROP POLICY IF EXISTS "Anyone can view event banners" ON storage.objects;
DROP POLICY IF EXISTS "Admins can upload event banners" ON storage.objects;
DROP POLICY IF EXISTS "Admins can update event banners" ON storage.objects;
DROP POLICY IF EXISTS "Admins can delete event banners" ON storage.objects;
DROP POLICY IF EXISTS "Allow uploads to event banners" ON storage.objects;
DROP POLICY IF EXISTS "Allow updates to event banners" ON storage.objects;
DROP POLICY IF EXISTS "Allow deletes from event banners" ON storage.objects;

CREATE POLICY "Anyone can view event banners"
  ON storage.objects FOR SELECT
  USING (bucket_id = 'event-banners');

CREATE POLICY "Admins can upload event banners"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'event-banners' AND
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

CREATE POLICY "Admins can update event banners"
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'event-banners' AND
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

CREATE POLICY "Admins can delete event banners"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'event-banners' AND
    EXISTS (
      SELECT 1 FROM admin_users
      WHERE admin_users.id = auth.uid()
    )
  );

/*
  # Fix User Profiles Schema - Add Email Column
*/

-- Add email column if it doesn't exist
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'email'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN email text UNIQUE;
  END IF;
END $$;

-- Make full_name NOT NULL with a default for existing records
UPDATE user_profiles SET full_name = 'User' WHERE full_name IS NULL;
ALTER TABLE user_profiles ALTER COLUMN full_name SET NOT NULL;
ALTER TABLE user_profiles ALTER COLUMN full_name SET DEFAULT 'User';

-- Populate email from auth.users for existing profiles
UPDATE user_profiles up
SET email = au.email
FROM auth.users au
WHERE up.id = au.id AND up.email IS NULL;

-- Make email NOT NULL after populating
ALTER TABLE user_profiles ALTER COLUMN email SET NOT NULL;

-- Create or replace the trigger function for new users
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
  
  INSERT INTO public.user_profiles (id, email, full_name)
  VALUES (NEW.id, v_email, v_full_name)
  ON CONFLICT (id) DO UPDATE
  SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;
  
  -- Insert into user_preferences if it doesn't exist
  INSERT INTO public.user_preferences (user_id)
  VALUES (NEW.id)
  ON CONFLICT (user_id) DO NOTHING;
  
  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RAISE LOG 'Error in handle_new_user for user %: %', NEW.id, SQLERRM;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Ensure the trigger exists
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION handle_new_user();

-- Update RLS policies to ensure proper access
DROP POLICY IF EXISTS "Users can view all profiles" ON user_profiles;
DROP POLICY IF EXISTS "Users can view their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Allow profile creation during signup" ON user_profiles;
DROP POLICY IF EXISTS "Users can insert their own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update their own profile" ON user_profiles;

-- Allow viewing all profiles (public)
CREATE POLICY "Users can view all profiles"
  ON user_profiles
  FOR SELECT
  USING (true);

-- Allow profile creation (for trigger)
CREATE POLICY "Allow profile creation during signup"
  ON user_profiles
  FOR INSERT
  WITH CHECK (true);

-- Users can only update their own profile
CREATE POLICY "Users can update own profile"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

-- Grant necessary permissions
GRANT USAGE ON SCHEMA public TO authenticated, anon;
GRANT SELECT, INSERT, UPDATE ON public.user_profiles TO authenticated, anon;

/*
  # Create Profiles for Existing Users (v2)
*/

-- Create profiles for existing users who don't have them
INSERT INTO public.user_profiles (id, email, full_name)
SELECT 
  au.id,
  au.email,
  COALESCE(au.raw_user_meta_data->>'full_name', 'User')
FROM auth.users au
LEFT JOIN public.user_profiles up ON au.id = up.id
WHERE up.id IS NULL
ON CONFLICT (id) DO NOTHING;

-- Create a function to manually create or repair user profiles
CREATE OR REPLACE FUNCTION create_user_profile_if_missing(p_user_id uuid)
RETURNS void AS $$
DECLARE
  v_email text;
  v_full_name text;
BEGIN
  IF EXISTS (SELECT 1 FROM public.user_profiles WHERE id = p_user_id) THEN
    RAISE NOTICE 'Profile already exists for user %', p_user_id;
    RETURN;
  END IF;
  
  SELECT email, COALESCE(raw_user_meta_data->>'full_name', 'User')
  INTO v_email, v_full_name
  FROM auth.users
  WHERE id = p_user_id;
  
  IF v_email IS NULL THEN
    RAISE EXCEPTION 'User % not found in auth.users', p_user_id;
  END IF;
  
  INSERT INTO public.user_profiles (id, email, full_name)
  VALUES (p_user_id, v_email, v_full_name)
  ON CONFLICT (id) DO UPDATE
  SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;
  
  RAISE NOTICE 'Successfully created profile for user %', p_user_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Grant execute permission to authenticated users
GRANT EXECUTE ON FUNCTION create_user_profile_if_missing(uuid) TO authenticated, anon;

/*
  # Fix handle_new_user Trigger - Remove User Preferences
*/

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
  
  INSERT INTO public.user_profiles (id, email, full_name)
  VALUES (NEW.id, v_email, v_full_name)
  ON CONFLICT (id) DO UPDATE
  SET email = EXCLUDED.email, full_name = EXCLUDED.full_name;
  
  RAISE LOG 'Successfully created user_profile for user: %', NEW.id;
  
  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RAISE LOG 'Error in handle_new_user for user %: %', NEW.id, SQLERRM;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Ensure the trigger exists
DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW
  EXECUTE FUNCTION handle_new_user();

/*
  # Add Event Pricing Fields
*/

-- Add pricing columns to events table
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'events' AND column_name = 'is_free'
  ) THEN
    ALTER TABLE events ADD COLUMN is_free boolean DEFAULT true;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'events' AND column_name = 'price'
  ) THEN
    ALTER TABLE events ADD COLUMN price decimal(10,2) DEFAULT 0.00;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'events' AND column_name = 'discount_percentage'
  ) THEN
    ALTER TABLE events ADD COLUMN discount_percentage integer DEFAULT 0 CHECK (discount_percentage >= 0 AND discount_percentage <= 100);
  END IF;
END $$;

-- Add check constraint for price (must be non-negative)
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint 
    WHERE conname = 'events_price_check'
  ) THEN
    ALTER TABLE events ADD CONSTRAINT events_price_check CHECK (price >= 0);
  END IF;
END $$;

-- Add comments for documentation
COMMENT ON COLUMN events.is_free IS 'Whether the event is free (true) or requires payment (false)';
COMMENT ON COLUMN events.price IS 'Event price in RM (Malaysian Ringgit). Ignored if is_free = true';
COMMENT ON COLUMN events.discount_percentage IS 'Discount percentage to apply to price (0-100)';
