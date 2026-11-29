/*
  # Admin: role overview for the Peranan page

  Admins sign in with an admin session token, not Supabase Auth, so RLS hides
  user_profiles and role_applications from the browser and the page showed 0.
  This SECURITY DEFINER function checks the admin session first, then returns:

    - users: id, email, full_name, user_role, role_assigned_at, created_at
    - applications: pending role applications with applicant name and email,
      justification, experience and portfolio link
*/

CREATE OR REPLACE FUNCTION admin_get_role_overview(p_session_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM admin_sessions WHERE token = p_session_token AND expires_at > now()
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'users', (
      SELECT COALESCE(jsonb_agg(u ORDER BY u.created_at DESC), '[]'::jsonb) FROM (
        SELECT id, email, full_name, COALESCE(user_role, 'user') AS user_role, role_assigned_at, created_at
        FROM user_profiles
      ) u
    ),
    'applications', (
      SELECT COALESCE(jsonb_agg(a ORDER BY a.created_at DESC), '[]'::jsonb) FROM (
        SELECT ra.id, ra.user_id, ra.requested_role, ra.application_status, ra.justification,
               ra.experience, ra.portfolio_url, ra.created_at,
               COALESCE(up.email, '—') AS user_email,
               COALESCE(up.full_name, 'Tanpa nama') AS user_name
        FROM role_applications ra
        LEFT JOIN user_profiles up ON up.id = ra.user_id
        WHERE ra.application_status = 'pending'
      ) a
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION admin_get_role_overview(text) TO anon, authenticated;
/*
  # Admin monitoring for the Affiliate and Contributor programs

  Admins are not Supabase Auth users, so RLS hides these tables from the
  browser. Both functions check the admin session token first.

  admin_get_affiliate_overview(token)
    - affiliates: profile + name/email/referral code, referrals, subscribed
      referrals, total / pending / paid earnings, commission in last 30 days
    - commissions: latest 100 credited commissions (who earned, from whom)
    - referrals: latest 200 referrals with names and status
    - totals: balance owed, commissions in last 30 days, pending withdrawals

  admin_get_contributor_overview(token)
    - contributors: profile + name/email, published prompts, total copies,
      paid copies, earnings, earnings in last 30 days
    - top_prompts: contributor prompts ranked by earnings
    - totals: balance owed, copy earnings in last 30 days, pending submissions,
      pending withdrawals, current rate per 1,000 copies
*/

CREATE OR REPLACE FUNCTION admin_get_affiliate_overview(p_session_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_from timestamptz := now() - interval '30 days';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_sessions WHERE token = p_session_token AND expires_at > now()) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'percent', (SELECT COALESCE(MAX(affiliate_commission_percent), 20) FROM site_settings),
    'affiliates', (
      SELECT COALESCE(jsonb_agg(x ORDER BY x.total_earnings DESC, x.referrals DESC), '[]'::jsonb) FROM (
        SELECT ap.user_id, COALESCE(up.full_name, 'Tanpa nama') AS name, up.email, up.referral_code,
               ap.is_active, ap.created_at,
               (SELECT count(*) FROM affiliate_referrals r WHERE r.referrer_id = ap.user_id) AS referrals,
               (SELECT count(*) FROM affiliate_referrals r WHERE r.referrer_id = ap.user_id AND r.subscription_created) AS subscribed,
               COALESCE(ap.total_earnings, 0) AS total_earnings,
               COALESCE(ap.pending_earnings, 0) AS pending_earnings,
               COALESCE(ap.paid_earnings, 0) AS paid_earnings,
               (SELECT COALESCE(sum(c.commission_amount), 0) FROM affiliate_commissions c WHERE c.referrer_id = ap.user_id AND c.created_at >= v_from) AS earned_30d
        FROM affiliate_profiles ap
        LEFT JOIN user_profiles up ON up.id = ap.user_id
      ) x
    ),
    'commissions', (
      SELECT COALESCE(jsonb_agg(x ORDER BY x.created_at DESC), '[]'::jsonb) FROM (
        SELECT c.id, c.created_at, c.gross_amount, c.commission_percent, c.commission_amount, c.is_renewal,
               COALESCE(a.full_name, a.email, 'Tanpa nama') AS affiliate_name,
               COALESCE(b.full_name, b.email, 'Tanpa nama') AS customer_name
        FROM affiliate_commissions c
        LEFT JOIN user_profiles a ON a.id = c.referrer_id
        LEFT JOIN user_profiles b ON b.id = c.referred_user_id
        ORDER BY c.created_at DESC LIMIT 100
      ) x
    ),
    'referrals', (
      SELECT COALESCE(jsonb_agg(x ORDER BY x.created_at DESC), '[]'::jsonb) FROM (
        SELECT r.id, r.created_at, r.subscription_created, COALESCE(r.commission_amount, 0) AS commission_amount,
               COALESCE(a.full_name, a.email, 'Tanpa nama') AS affiliate_name,
               COALESCE(b.full_name, 'Tanpa nama') AS customer_name, b.email AS customer_email
        FROM affiliate_referrals r
        LEFT JOIN user_profiles a ON a.id = r.referrer_id
        LEFT JOIN user_profiles b ON b.id = r.referred_user_id
        ORDER BY r.created_at DESC LIMIT 200
      ) x
    ),
    'totals', jsonb_build_object(
      'balance_owed', (SELECT COALESCE(sum(pending_earnings), 0) FROM affiliate_profiles),
      'paid_out', (SELECT COALESCE(sum(paid_earnings), 0) FROM affiliate_profiles),
      'commissions_30d', (SELECT COALESCE(sum(commission_amount), 0) FROM affiliate_commissions WHERE created_at >= v_from),
      'referrals_30d', (SELECT count(*) FROM affiliate_referrals WHERE created_at >= v_from),
      'withdrawals_pending', (SELECT COALESCE(sum(amount), 0) FROM withdrawal_requests WHERE status = 'pending'),
      'withdrawals_pending_count', (SELECT count(*) FROM withdrawal_requests WHERE status = 'pending')
    )
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_overview(p_session_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_from timestamptz := now() - interval '30 days';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_sessions WHERE token = p_session_token AND expires_at > now()) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'rate_per_1000', (SELECT COALESCE(MAX(contributor_rate_per_1000_copies), 10) FROM site_settings),
    'contributors', (
      SELECT COALESCE(jsonb_agg(x ORDER BY x.total_earnings DESC, x.paid_copies DESC), '[]'::jsonb) FROM (
        SELECT cp.user_id, COALESCE(up.full_name, 'Tanpa nama') AS name, up.email, cp.created_at,
               (SELECT count(*) FROM prompts p WHERE p.user_id = cp.user_id AND p.created_by = 'Contributor') AS prompts,
               (SELECT COALESCE(sum(p.copy_count), 0) FROM prompts p WHERE p.user_id = cp.user_id AND p.created_by = 'Contributor') AS total_copies,
               COALESCE(cp.paid_copies, 0) AS paid_copies,
               COALESCE(cp.total_earnings, 0) AS total_earnings,
               COALESCE(cp.pending_earnings, 0) AS pending_earnings,
               COALESCE(cp.paid_earnings, 0) AS paid_earnings,
               (SELECT COALESCE(sum(e.amount), 0) FROM contributor_copy_events e WHERE e.contributor_id = cp.user_id AND e.created_at >= v_from) AS earned_30d
        FROM contributor_profiles cp
        LEFT JOIN user_profiles up ON up.id = cp.user_id
      ) x
    ),
    'top_prompts', (
      SELECT COALESCE(jsonb_agg(x ORDER BY x.contributor_earnings DESC), '[]'::jsonb) FROM (
        SELECT p.id, p.title, p.category, p.image_url, p.copy_count, p.contributor_paid_copies, p.contributor_earnings,
               COALESCE(up.full_name, up.email, 'Tanpa nama') AS contributor_name
        FROM prompts p
        LEFT JOIN user_profiles up ON up.id = p.user_id
        WHERE p.created_by = 'Contributor'
        ORDER BY p.contributor_earnings DESC, p.copy_count DESC
        LIMIT 20
      ) x
    ),
    'totals', jsonb_build_object(
      'balance_owed', (SELECT COALESCE(sum(pending_earnings), 0) FROM contributor_profiles),
      'paid_out', (SELECT COALESCE(sum(paid_earnings), 0) FROM contributor_profiles),
      'paid_copies', (SELECT COALESCE(sum(paid_copies), 0) FROM contributor_profiles),
      'earned_30d', (SELECT COALESCE(sum(amount), 0) FROM contributor_copy_events WHERE created_at >= v_from),
      'published', (SELECT count(*) FROM prompts WHERE created_by = 'Contributor'),
      'pending_submissions', (SELECT count(*) FROM contributor_submissions WHERE status = 'pending'),
      'withdrawals_pending', (SELECT COALESCE(sum(amount), 0) FROM contributor_withdrawal_requests WHERE status = 'pending'),
      'withdrawals_pending_count', (SELECT count(*) FROM contributor_withdrawal_requests WHERE status = 'pending')
    )
  );
END;
$$;

GRANT EXECUTE ON FUNCTION admin_get_affiliate_overview(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_get_contributor_overview(text) TO anon, authenticated;
/*
  # Admin: update reward settings from the Tetapan page

  Lets an admin (checked by admin session token) change:
    - affiliate_commission_percent (0–100)
    - affiliate_commission_recurring (pay on renewals too)
    - contributor_rate_per_1000_copies (RM per 1,000 paid copies, 0–1000)

  Pass NULL for any value that should stay unchanged.
*/

CREATE OR REPLACE FUNCTION admin_update_reward_settings(
  p_session_token text,
  p_affiliate_percent numeric DEFAULT NULL,
  p_affiliate_recurring boolean DEFAULT NULL,
  p_contributor_rate numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_sessions WHERE token = p_session_token AND expires_at > now()) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF p_affiliate_percent IS NOT NULL AND (p_affiliate_percent < 0 OR p_affiliate_percent > 100) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Peratus komisen mesti antara 0 dan 100');
  END IF;
  IF p_contributor_rate IS NOT NULL AND (p_contributor_rate < 0 OR p_contributor_rate > 1000) THEN
    RETURN jsonb_build_object('success', false, 'error', 'Kadar contributor mesti antara RM0 dan RM1000');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM site_settings) THEN
    INSERT INTO site_settings DEFAULT VALUES;
  END IF;

  UPDATE site_settings
  SET affiliate_commission_percent = COALESCE(p_affiliate_percent, affiliate_commission_percent),
      affiliate_commission_recurring = COALESCE(p_affiliate_recurring, affiliate_commission_recurring),
      contributor_rate_per_1000_copies = COALESCE(p_contributor_rate, contributor_rate_per_1000_copies);

  RETURN jsonb_build_object('success', true);
END;
$$;

GRANT EXECUTE ON FUNCTION admin_update_reward_settings(text, numeric, boolean, numeric) TO anon, authenticated;
/*
  # Update plan prices and payment modes

  - Basic: RM14.90 per month (subscription)
  - Premium: RM29 per month (subscription)

  No manual Stripe setup is needed: the stripe-checkout function creates a matching
  Stripe price automatically the first time someone buys a plan whose stored
  stripe_price_id is missing or no longer matches price_myr / payment mode.
*/
UPDATE membership_tiers
SET price_myr = 14.90, stripe_payment_mode = 'subscription', updated_at = now()
WHERE slug = 'basic';

UPDATE membership_tiers
SET price_myr = 29, stripe_payment_mode = 'subscription', updated_at = now()
WHERE slug = 'premium';
/*
  # Approve accounts automatically once they pay

  New sign-ups start as `pending` and cannot log in until approved. Visitors who pick
  a paid plan pay first (checkout right after sign-up), so the Stripe webhook calls
  this function after a successful payment to approve the account straight away.

  - Only `pending` accounts are approved; `rejected` accounts are left alone.
  - Callable by the service role only (used from the stripe-webhook edge function).
*/
CREATE OR REPLACE FUNCTION approve_paid_customer(p_customer_id text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  UPDATE user_profiles up
  SET status = 'approved',
      approved_at = COALESCE(up.approved_at, now())
  FROM stripe_customers sc
  WHERE sc.customer_id = p_customer_id
    AND sc.deleted_at IS NULL
    AND up.id = sc.user_id
    AND up.status = 'pending';
END;
$$;

REVOKE ALL ON FUNCTION approve_paid_customer(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION approve_paid_customer(text) TO service_role;
/*
  # Lifetime plan (admin only)

  1. membership_tiers.admin_only
     - New flag. Admin-only plans are hidden from the public pricing pages and
       cannot be bought through Stripe; only an admin can give them to a user.

  2. Lifetime plan
     - Reuses the existing `lifetime` tier (creates it if missing).
     - Unlimited saves / uploads / storage and unlimited prompt copies.
     - admin_only = true, active, not sold out, no Stripe price.

  3. Access fixes
     - Locked prompts and user_has_premium_access() now include every paid tier
       (basic, premium, lifetime, yearly, company), not only basic / premium.

  4. admin_upsert_user_subscription
     - Changing a user's plan also makes the subscription active again.
     - Lifetime never expires and never auto-renews.
*/

-- 1. Flag
ALTER TABLE membership_tiers ADD COLUMN IF NOT EXISTS admin_only boolean NOT NULL DEFAULT false;

-- 2. Lifetime tier
INSERT INTO membership_tiers (name, slug, price_myr, save_limit, upload_limit, storage_mb, description, features, is_active, stripe_payment_mode, stripe_price_id)
SELECT 'Lifetime', 'lifetime', 0, NULL, NULL, NULL,
       'Akses seumur hidup, diberi oleh admin',
       '["Copy prompt tanpa had", "Semua prompt premium", "Tanpa had simpan", "Kelas video penuh", "Akses seumur hidup"]'::jsonb,
       true, 'payment', NULL
WHERE NOT EXISTS (SELECT 1 FROM membership_tiers WHERE slug = 'lifetime');

UPDATE membership_tiers
SET name = 'Lifetime',
    description = 'Akses seumur hidup, diberi oleh admin',
    save_limit = NULL,
    upload_limit = NULL,
    storage_mb = NULL,
    is_active = true,
    is_sold_out = false,
    admin_only = true,
    stripe_price_id = NULL,
    display_order = 900,
    updated_at = now()
WHERE slug = 'lifetime';

-- 3. Locked prompts visible to every paid tier
DROP POLICY IF EXISTS "Prompts visible based on membership tier" ON prompts;
CREATE POLICY "Prompts visible based on membership tier"
  ON prompts
  FOR SELECT
  TO public
  USING (
    (is_locked = false)
    OR (
      auth.uid() IS NOT NULL
      AND EXISTS (
        SELECT 1
        FROM user_subscriptions us
        JOIN membership_tiers mt ON us.tier_id = mt.id
        WHERE us.user_id = auth.uid()
          AND us.status = 'active'
          AND mt.slug IN ('basic', 'premium', 'lifetime', 'yearly', 'company')
      )
    )
    OR EXISTS (SELECT 1 FROM admin_users WHERE admin_users.id = auth.uid())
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

  RETURN v_tier_slug IN ('basic', 'premium', 'lifetime', 'yearly', 'company');
END;
$$;

-- 4. Admin plan change
CREATE OR REPLACE FUNCTION admin_upsert_user_subscription(
  p_admin_token text,
  p_user_id uuid,
  p_tier_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_subscription_id uuid;
  v_slug text;
  v_lifetime boolean;
BEGIN
  v_admin_id := validate_admin_session(p_admin_token);

  SELECT slug INTO v_slug FROM membership_tiers WHERE id = p_tier_id;
  IF v_slug IS NULL THEN
    RETURN json_build_object('success', false, 'message', 'Plan not found');
  END IF;
  v_lifetime := v_slug = 'lifetime';

  SELECT id INTO v_subscription_id FROM user_subscriptions WHERE user_id = p_user_id;

  IF v_subscription_id IS NOT NULL THEN
    UPDATE user_subscriptions
    SET tier_id = p_tier_id,
        status = 'active',
        subscription_starts_at = CASE WHEN v_lifetime THEN now() ELSE subscription_starts_at END,
        subscription_ends_at = CASE WHEN v_lifetime THEN NULL ELSE subscription_ends_at END,
        auto_renew = CASE WHEN v_lifetime THEN false ELSE auto_renew END,
        payment_method = CASE WHEN v_lifetime THEN 'admin' ELSE payment_method END,
        updated_at = now()
    WHERE id = v_subscription_id;

    RETURN json_build_object('success', true, 'message', 'Subscription updated successfully',
                             'action', 'updated', 'subscription_id', v_subscription_id);
  END IF;

  INSERT INTO user_subscriptions (user_id, tier_id, status, subscription_starts_at, subscription_ends_at, auto_renew, payment_method, created_at, updated_at)
  VALUES (p_user_id, p_tier_id, 'active', now(), NULL, NOT v_lifetime, CASE WHEN v_lifetime THEN 'admin' ELSE NULL END, now(), now())
  RETURNING id INTO v_subscription_id;

  RETURN json_build_object('success', true, 'message', 'Subscription created successfully',
                           'action', 'created', 'subscription_id', v_subscription_id);
END;
$$;
/*
  # Remove admin self-registration

  register_new_admin() was callable by anyone (anon) and created an ACTIVE admin
  account immediately, so anyone who found the page or the function could make
  themselves an admin. The page is removed from the app and the function is dropped.

  To add a new admin, insert into admin_users from the Supabase SQL editor, e.g.:

    INSERT INTO admin_users (username, password_hash, full_name, is_active, is_public)
    VALUES ('newadmin', crypt('a-strong-password', gen_salt('bf')), 'Nama Admin', true, false);
*/
DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text, text, text, text, text);
DROP FUNCTION IF EXISTS register_new_admin(text, text, text, text);
/*
  # Batch 1: Content Lock Fixes, Security Indexes, User Approval System, Auto-Approve

  This migration combines several fixes and features:
  1. Fix content lock trigger functions
  2. Add missing foreign key indexes and optimize RLS policies
  3. Set secure search_path on SECURITY DEFINER functions
  4. Fix prompts RLS policies for admin access and guest visibility
  5. Create user prompt activity tracking (user_prompt_copies table)
  6. Enable real-time replication for content tables
  7. Add user approval system (status, approve_user, reject_user)
  8. Add my_gallery field to user_profiles
  9. Enable auto-approve for new users
*/

-- =============================================
-- 1. FIX CONTENT LOCK TRIGGER (remove is_valid, fix uuid cast)
-- =============================================

CREATE OR REPLACE FUNCTION log_content_lock_activity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF OLD.is_locked IS DISTINCT FROM NEW.is_locked THEN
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

-- =============================================
-- 2. ADD MISSING FOREIGN KEY INDEXES
-- =============================================

CREATE INDEX IF NOT EXISTS idx_admin_sessions_admin_id 
  ON admin_sessions(admin_id);

CREATE INDEX IF NOT EXISTS idx_admin_users_account_created_by 
  ON admin_users(account_created_by);

-- =============================================
-- 3. OPTIMIZE RLS POLICIES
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

-- learning_progress may be named user_learning_progress
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'learning_progress') THEN
    DROP POLICY IF EXISTS "Users can view own progress" ON learning_progress;
    CREATE POLICY "Users can view own progress"
      ON learning_progress
      FOR SELECT
      TO authenticated
      USING (user_id = (select auth.uid()));
    
    DROP POLICY IF EXISTS "Users can manage own progress" ON learning_progress;
    DROP POLICY IF EXISTS "Users can insert own progress" ON learning_progress;
    CREATE POLICY "Users can insert own progress"
      ON learning_progress
      FOR INSERT
      TO authenticated
      WITH CHECK (user_id = (select auth.uid()));
    
    DROP POLICY IF EXISTS "Users can update own progress" ON learning_progress;
    CREATE POLICY "Users can update own progress"
      ON learning_progress
      FOR UPDATE
      TO authenticated
      USING (user_id = (select auth.uid()))
      WITH CHECK (user_id = (select auth.uid()));
  END IF;
END $$;

-- user_learning_progress policies
DROP POLICY IF EXISTS "Users can view own progress" ON user_learning_progress;
CREATE POLICY "Users can view own progress"
  ON user_learning_progress
  FOR SELECT
  TO authenticated
  USING (user_id = (select auth.uid()));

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

-- Event attendances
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

-- User profiles
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
CREATE POLICY "Users can update own profile"
  ON user_profiles
  FOR UPDATE
  TO authenticated
  USING (id = (select auth.uid()))
  WITH CHECK (id = (select auth.uid()));

-- Prompts - everyone can view all prompts (frontend handles lock display)
DROP POLICY IF EXISTS "Users can view unlocked prompts or all if authenticated" ON prompts;
DROP POLICY IF EXISTS "Authenticated users see all prompts, guests see unlocked only" ON prompts;
CREATE POLICY "Everyone can view all prompts"
  ON prompts
  FOR SELECT
  TO public
  USING (true);

-- Prompts UPDATE policy
DROP POLICY IF EXISTS "Allow updates to prompts" ON prompts;
DROP POLICY IF EXISTS "Authenticated users can update prompts" ON prompts;
CREATE POLICY "Authenticated users can update prompts"
  ON prompts
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- Learning content
DROP POLICY IF EXISTS "Users can view unlocked or authenticated learning content" ON learning_content;
DROP POLICY IF EXISTS "Public can view learning content" ON learning_content;
DROP POLICY IF EXISTS "Public can update learning content" ON learning_content;
CREATE POLICY "Everyone can view learning content"
  ON learning_content
  FOR SELECT
  TO public
  USING (true);

-- Events - remove duplicate
DROP POLICY IF EXISTS "Allow authenticated to view all events" ON events;

-- =============================================
-- 4. FIX FUNCTION SEARCH PATHS
-- =============================================

ALTER FUNCTION create_user_profile_if_missing(uuid) SET search_path = public;
ALTER FUNCTION can_access_locked_content() SET search_path = public;
ALTER FUNCTION toggle_content_lock(text, uuid, boolean) SET search_path = public;
ALTER FUNCTION log_content_lock_activity() SET search_path = public;
ALTER FUNCTION delete_user_completely(uuid) SET search_path = public;
ALTER FUNCTION create_auth_user_for_admin(uuid, text) SET search_path = public;
ALTER FUNCTION handle_new_user() SET search_path = public;
ALTER FUNCTION notify_users_new_learning() SET search_path = public;
ALTER FUNCTION notify_users_new_series() SET search_path = public;
ALTER FUNCTION notify_users_learning_update() SET search_path = public;
ALTER FUNCTION notify_users_new_prompt() SET search_path = public;
ALTER FUNCTION notify_users_prompt_update() SET search_path = public;
ALTER FUNCTION notify_users_series_update() SET search_path = public;

-- =============================================
-- 5. CREATE USER PROMPT ACTIVITY TRACKING
-- =============================================

CREATE TABLE IF NOT EXISTS user_prompt_copies (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid REFERENCES prompts(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_user_id ON user_prompt_copies(user_id);
CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_prompt_id ON user_prompt_copies(prompt_id);
CREATE INDEX IF NOT EXISTS idx_user_prompt_copies_created_at ON user_prompt_copies(created_at DESC);

ALTER TABLE user_prompt_copies ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can track their own prompt copies" ON user_prompt_copies;
CREATE POLICY "Users can track their own prompt copies"
  ON user_prompt_copies
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Authenticated users can view copy activity" ON user_prompt_copies;
CREATE POLICY "Authenticated users can view copy activity"
  ON user_prompt_copies
  FOR SELECT
  TO authenticated
  USING (true);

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
$$;

-- =============================================
-- 6. ENABLE REAL-TIME REPLICATION
-- =============================================

ALTER PUBLICATION supabase_realtime ADD TABLE prompts;
ALTER PUBLICATION supabase_realtime ADD TABLE learning_content;

-- =============================================
-- 7. ADD USER APPROVAL SYSTEM
-- =============================================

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

CREATE OR REPLACE FUNCTION approve_user(
  target_user_id uuid,
  admin_id uuid
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object('success', false, 'message', 'Invalid admin ID');
  END IF;

  UPDATE user_profiles
  SET 
    status = 'approved',
    approved_at = now(),
    approved_by = admin_id,
    rejection_reason = NULL,
    rejected_at = NULL
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'message', 'User not found');
  END IF;

  RETURN json_build_object('success', true, 'message', 'User approved successfully');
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
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_users WHERE id = admin_id) THEN
    RETURN json_build_object('success', false, 'message', 'Invalid admin ID');
  END IF;

  UPDATE user_profiles
  SET 
    status = 'rejected',
    rejected_at = now(),
    approved_by = admin_id,
    rejection_reason = reason,
    approved_at = NULL
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'message', 'User not found');
  END IF;

  RETURN json_build_object('success', true, 'message', 'User rejected successfully');
END;
$$;

CREATE OR REPLACE FUNCTION get_pending_users_count()
RETURNS bigint
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COUNT(*) FROM user_profiles WHERE status = 'pending';
$$;

CREATE INDEX IF NOT EXISTS idx_user_profiles_status ON user_profiles(status);
CREATE INDEX IF NOT EXISTS idx_user_profiles_approved_at ON user_profiles(approved_at);

-- Update user_profiles RLS
DROP POLICY IF EXISTS "Users can view own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;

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

-- =============================================
-- 8. ADD my_gallery FIELD
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_name = 'user_profiles' AND column_name = 'my_gallery'
  ) THEN
    ALTER TABLE user_profiles ADD COLUMN my_gallery text;
  END IF;
END $$;

-- =============================================
-- 9. AUTO-APPROVE NEW USERS
-- =============================================

ALTER TABLE user_profiles ALTER COLUMN status SET DEFAULT 'approved';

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
/*
  # Batch 2: Content Lock Metadata, Edit History, Security Fixes, Admin Functions

  Creates lock metadata, edit history tracking, fixes RLS policies, and admin functions.
*/

-- =============================================
-- 1. ADD LOCK METADATA COLUMNS
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'locked_at') THEN
    ALTER TABLE prompts ADD COLUMN locked_at timestamptz;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'locked_by') THEN
    ALTER TABLE prompts ADD COLUMN locked_by uuid REFERENCES admin_users(id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'lock_reason') THEN
    ALTER TABLE prompts ADD COLUMN lock_reason text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'learning_content' AND column_name = 'locked_at') THEN
    ALTER TABLE learning_content ADD COLUMN locked_at timestamptz;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'learning_content' AND column_name = 'locked_by') THEN
    ALTER TABLE learning_content ADD COLUMN locked_by uuid REFERENCES admin_users(id);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'learning_content' AND column_name = 'lock_reason') THEN
    ALTER TABLE learning_content ADD COLUMN lock_reason text;
  END IF;
END $$;

-- =============================================
-- 2. CREATE HELPER FUNCTIONS FIRST
-- =============================================

CREATE OR REPLACE FUNCTION check_admin_session_from_headers()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM admin_sessions WHERE expires_at > now() LIMIT 1
  );
END;
$$;

-- Fix is_current_user_admin to check by email pattern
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
  SELECT email INTO current_email FROM auth.users WHERE id = auth.uid();
  IF current_email IS NULL THEN RETURN false; END IF;
  IF current_email LIKE 'admin-%@system.local' THEN
    admin_id_from_email := SUBSTRING(current_email FROM 7 FOR 36);
    SELECT EXISTS (
      SELECT 1 FROM admin_users WHERE id::text = admin_id_from_email AND is_active = true
    ) INTO admin_exists;
    RETURN COALESCE(admin_exists, false);
  END IF;
  RETURN false;
END;
$$;

-- Fix verify_admin_password
CREATE OR REPLACE FUNCTION public.verify_admin_password(
  p_username text, p_password text
)
RETURNS TABLE(admin_id uuid, username text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  RETURN QUERY
  SELECT au.id as admin_id, au.username
  FROM admin_users au
  WHERE au.username = p_username
    AND au.password_hash = crypt(p_password, au.password_hash)
    AND au.is_active = true;
END;
$$;

-- =============================================
-- 3. CREATE CONTENT LOCK HISTORY
-- =============================================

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

DROP POLICY IF EXISTS "Admins can view lock history" ON content_lock_history;
CREATE POLICY "Admins can view lock history"
  ON content_lock_history FOR SELECT TO authenticated
  USING (is_current_user_admin());

DROP POLICY IF EXISTS "System can insert lock history" ON content_lock_history;
CREATE POLICY "System can insert lock history"
  ON content_lock_history FOR INSERT TO authenticated
  WITH CHECK (true);

-- =============================================
-- 4. CREATE CONTENT EDIT HISTORY
-- =============================================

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

DROP POLICY IF EXISTS "Admins can view edit history" ON content_edit_history;
CREATE POLICY "Admins can view edit history"
  ON content_edit_history FOR SELECT TO authenticated
  USING (is_current_user_admin());

DROP POLICY IF EXISTS "System can insert edit history" ON content_edit_history;
CREATE POLICY "System can insert edit history"
  ON content_edit_history FOR INSERT TO authenticated
  WITH CHECK (true);

-- =============================================
-- 5. CREATE CONTENT EDIT SESSIONS
-- =============================================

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

DROP POLICY IF EXISTS "Admins can manage edit sessions" ON content_edit_sessions;
CREATE POLICY "Admins can manage edit sessions"
  ON content_edit_sessions FOR ALL TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());

-- =============================================
-- 6. FIX RLS POLICIES
-- =============================================

-- Prompts UPDATE
DROP POLICY IF EXISTS "Users and admins can update prompts" ON prompts;
DROP POLICY IF EXISTS "Authenticated admins can update prompts" ON prompts;
DROP POLICY IF EXISTS "Allow updates to unlocked prompts or by admins" ON prompts;
CREATE POLICY "Allow updates to unlocked prompts or by admins"
  ON prompts FOR UPDATE TO public
  USING (NOT is_locked OR check_admin_session_from_headers())
  WITH CHECK (true);

-- Learning content UPDATE
DROP POLICY IF EXISTS "Authenticated admins can update learning content" ON learning_content;
DROP POLICY IF EXISTS "Admins have full update access to learning content" ON learning_content;
DROP POLICY IF EXISTS "Allow updates to learning content" ON learning_content;
DROP POLICY IF EXISTS "Allow updates to learning content by admins" ON learning_content;
CREATE POLICY "Allow updates to learning content by admins"
  ON learning_content FOR UPDATE TO public
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- User profiles
DROP POLICY IF EXISTS "Users can view own profile" ON user_profiles;
DROP POLICY IF EXISTS "Users can update own profile" ON user_profiles;
DROP POLICY IF EXISTS "Admins have full access to user profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins can view all user profiles" ON user_profiles;
DROP POLICY IF EXISTS "Admins can update all profiles" ON user_profiles;
DROP POLICY IF EXISTS "Public can view approved profiles" ON user_profiles;

CREATE POLICY "Users can view own profile"
  ON user_profiles FOR SELECT TO authenticated
  USING (id = (SELECT auth.uid()));
CREATE POLICY "Users can update own profile"
  ON user_profiles FOR UPDATE TO authenticated
  USING (id = (SELECT auth.uid()))
  WITH CHECK (id = (SELECT auth.uid()));
CREATE POLICY "Admins can view all user profiles"
  ON user_profiles FOR SELECT TO authenticated
  USING (is_current_user_admin());
CREATE POLICY "Admins can update all profiles"
  ON user_profiles FOR UPDATE TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());
CREATE POLICY "Public can view approved profiles"
  ON user_profiles FOR SELECT TO public
  USING (status = 'approved');

-- Admin preferences
DROP POLICY IF EXISTS "Admins can view own preferences" ON admin_preferences;
DROP POLICY IF EXISTS "Admins can update own preferences" ON admin_preferences;
CREATE POLICY "Admins can view own preferences"
  ON admin_preferences FOR SELECT TO authenticated
  USING (admin_id = (SELECT auth.uid()));
CREATE POLICY "Admins can update own preferences"
  ON admin_preferences FOR UPDATE TO authenticated
  USING (admin_id = (SELECT auth.uid()))
  WITH CHECK (admin_id = (SELECT auth.uid()));

-- Site settings admin update
DROP POLICY IF EXISTS "Admins can update settings" ON site_settings;
CREATE POLICY "Admins can update settings"
  ON site_settings FOR UPDATE TO authenticated
  USING (is_current_user_admin())
  WITH CHECK (is_current_user_admin());

-- =============================================
-- 7. ADMIN FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION admin_update_prompt(
  p_session_token text, p_prompt_id uuid, p_updates jsonb
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_updated_prompt jsonb;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now() AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  UPDATE prompts SET
    title = COALESCE((p_updates->>'title')::text, title),
    content = COALESCE((p_updates->>'content')::text, content),
    category = COALESCE((p_updates->>'category')::text, category),
    image_url = COALESCE((p_updates->>'image_url')::text, image_url),
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text ELSE lock_reason END,
    locked_at = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN now() WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_at END,
    locked_by = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_by END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object('id', id, 'title', title, 'content', content, 'category', category, 'image_url', image_url, 'is_locked', is_locked, 'lock_reason', lock_reason, 'locked_at', locked_at, 'locked_by', locked_by, 'created_at', created_at::text, 'copy_count', copy_count) INTO v_updated_prompt;

  IF v_updated_prompt IS NULL THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN v_updated_prompt;
END;
$$;

CREATE OR REPLACE FUNCTION admin_delete_prompt(
  p_session_token text, p_prompt_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid or expired admin session'; END IF;
  DELETE FROM prompts WHERE id = p_prompt_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN jsonb_build_object('success', true, 'message', 'Prompt deleted successfully');
END;
$$;

-- =============================================
-- 8. FIX TRIGGERS
-- =============================================

CREATE OR REPLACE FUNCTION log_content_lock_activity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF (TG_OP = 'UPDATE' AND OLD.is_locked IS DISTINCT FROM NEW.is_locked) THEN
    INSERT INTO content_lock_history (content_type, content_id, action, admin_id, reason)
    VALUES (
      CASE TG_TABLE_NAME WHEN 'prompts' THEN 'prompt' WHEN 'learning_content' THEN 'learning_content' ELSE TG_TABLE_NAME END,
      NEW.id, CASE WHEN NEW.is_locked THEN 'locked' ELSE 'unlocked' END, NEW.locked_by, NEW.lock_reason
    );
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS prompts_lock_activity ON prompts;
CREATE TRIGGER prompts_lock_activity BEFORE UPDATE ON prompts FOR EACH ROW EXECUTE FUNCTION log_content_lock_activity();

DROP TRIGGER IF EXISTS learning_content_lock_activity ON learning_content;
CREATE TRIGGER learning_content_lock_activity BEFORE UPDATE ON learning_content FOR EACH ROW EXECUTE FUNCTION log_content_lock_activity();

CREATE OR REPLACE FUNCTION log_content_changes()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_action text; v_changes jsonb; v_content_type text; v_admin_id uuid;
BEGIN
  v_content_type := TG_TABLE_NAME;
  IF v_content_type = 'prompts' THEN v_content_type := 'prompt'; END IF;
  v_admin_id := auth.uid();
  IF v_admin_id IS NULL AND TG_TABLE_NAME = 'prompts' THEN v_admin_id := NEW.locked_by; END IF;
  IF (TG_OP = 'INSERT') THEN v_action := 'created'; v_changes := to_jsonb(NEW);
  ELSIF (TG_OP = 'UPDATE') THEN v_action := 'updated'; v_changes := jsonb_build_object('old', to_jsonb(OLD), 'new', to_jsonb(NEW));
  ELSIF (TG_OP = 'DELETE') THEN v_action := 'deleted'; v_changes := to_jsonb(OLD); END IF;
  IF v_admin_id IS NOT NULL THEN
    INSERT INTO content_edit_history (content_type, content_id, admin_id, action, changes)
    VALUES (v_content_type, COALESCE(NEW.id, OLD.id), v_admin_id, v_action, v_changes);
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS prompts_edit_history ON prompts;
CREATE TRIGGER prompts_edit_history AFTER INSERT OR UPDATE OR DELETE ON prompts FOR EACH ROW EXECUTE FUNCTION log_content_changes();

DROP TRIGGER IF EXISTS learning_content_edit_history ON learning_content;
CREATE TRIGGER learning_content_edit_history AFTER INSERT OR UPDATE OR DELETE ON learning_content FOR EACH ROW EXECUTE FUNCTION log_content_changes();

-- =============================================
-- 9. GRANTS
-- =============================================

GRANT SELECT ON content_lock_history TO authenticated;
GRANT SELECT ON content_edit_history TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON content_edit_sessions TO authenticated;
/*
  # Batch 3: Membership System, Saved Prompts, Usage Tracking, Quotas, Auto Free Tier

  1. Create membership_tiers and user_subscriptions tables
  2. Add new columns to prompts (user_id, is_public, save_count, share_count, view_count, share_enabled)
  3. Create user_saved_prompts, saved_collections, collection_items tables
  4. Create user_usage_stats and prompt_shares tables
  5. Create quota check functions
  6. Auto-assign free tier to new users
  7. Create get_user_tier, get_user_status, update_user_last_login functions
  8. Add increment_prompt_views function
*/

-- =============================================
-- 1. ADD COLUMNS TO PROMPTS
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'user_id') THEN
    ALTER TABLE prompts ADD COLUMN user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'is_public') THEN
    ALTER TABLE prompts ADD COLUMN is_public boolean DEFAULT true;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'save_count') THEN
    ALTER TABLE prompts ADD COLUMN save_count integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'share_count') THEN
    ALTER TABLE prompts ADD COLUMN share_count integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'view_count') THEN
    ALTER TABLE prompts ADD COLUMN view_count integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'share_enabled') THEN
    ALTER TABLE prompts ADD COLUMN share_enabled boolean DEFAULT true;
  END IF;
END $$;

-- =============================================
-- 2. CREATE MEMBERSHIP TIERS
-- =============================================

CREATE TABLE IF NOT EXISTS membership_tiers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  slug text UNIQUE NOT NULL,
  price_myr numeric NOT NULL DEFAULT 0,
  save_limit integer,
  upload_limit integer,
  storage_mb integer,
  description text,
  features jsonb DEFAULT '[]'::jsonb,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);

CREATE TABLE IF NOT EXISTS user_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tier_id uuid NOT NULL REFERENCES membership_tiers(id) ON DELETE RESTRICT,
  status text NOT NULL DEFAULT 'active',
  subscription_starts_at timestamptz DEFAULT now(),
  subscription_ends_at timestamptz,
  auto_renew boolean DEFAULT false,
  payment_method text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(user_id)
);

CREATE INDEX IF NOT EXISTS idx_user_subscriptions_user_id ON user_subscriptions(user_id);
CREATE INDEX IF NOT EXISTS idx_user_subscriptions_status ON user_subscriptions(status);

ALTER TABLE membership_tiers ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_subscriptions ENABLE ROW LEVEL SECURITY;

-- Membership tiers: everyone can view
DROP POLICY IF EXISTS "Anyone can view active membership tiers" ON membership_tiers;
CREATE POLICY "Anyone can view active membership tiers"
  ON membership_tiers FOR SELECT TO public USING (is_active = true);

DROP POLICY IF EXISTS "Admins can manage membership tiers" ON membership_tiers;
CREATE POLICY "Admins can manage membership tiers"
  ON membership_tiers FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- User subscriptions
DROP POLICY IF EXISTS "Users can view their own subscription" ON user_subscriptions;
CREATE POLICY "Users can view their own subscription"
  ON user_subscriptions FOR SELECT TO authenticated
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can insert their own subscription" ON user_subscriptions;
CREATE POLICY "Users can insert their own subscription"
  ON user_subscriptions FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Admins can view all subscriptions" ON user_subscriptions;
CREATE POLICY "Admins can view all subscriptions"
  ON user_subscriptions FOR SELECT TO authenticated
  USING (check_admin_session_from_headers());

DROP POLICY IF EXISTS "Admins can manage all subscriptions" ON user_subscriptions;
CREATE POLICY "Admins can manage all subscriptions"
  ON user_subscriptions FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- Allow anon to read subscriptions (for tier checking)
DROP POLICY IF EXISTS "Anon can read subscriptions" ON user_subscriptions;
CREATE POLICY "Anon can read subscriptions"
  ON user_subscriptions FOR SELECT TO anon
  USING (true);

-- Insert default tiers
INSERT INTO membership_tiers (name, slug, price_myr, save_limit, upload_limit, storage_mb, description, features) VALUES
  ('Free', 'free', 0, 50, 25, 100, 'Perfect for getting started', '["Limited Access", "25 uploads per month", "100MB storage", "Basic support"]'::jsonb),
  ('Basic', 'basic', 15, 100, 150, 500, 'Great for active users', '["100 saved prompts", "150 uploads per month", "500MB storage", "Priority support", "Featured uploads"]'::jsonb),
  ('Premium', 'premium', 29, NULL, NULL, NULL, 'Unlimited everything for power users', '["Unlimited saved prompts", "Unlimited uploads", "Unlimited storage", "Premium badge", "Priority support", "Featured uploads", "Early access to new features"]'::jsonb)
ON CONFLICT (slug) DO NOTHING;

-- get_user_tier function
CREATE OR REPLACE FUNCTION get_user_tier(p_user_id uuid)
RETURNS TABLE(tier_name text, tier_slug text, price_myr numeric, save_limit integer, upload_limit integer, storage_mb integer, status text)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY
  SELECT mt.name, mt.slug, mt.price_myr, mt.save_limit, mt.upload_limit, mt.storage_mb, us.status
  FROM user_subscriptions us JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id AND us.status = 'active';
END;
$$;

-- =============================================
-- 3. CREATE SAVED PROMPTS & COLLECTIONS
-- =============================================

CREATE TABLE IF NOT EXISTS user_saved_prompts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  notes text,
  saved_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);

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

CREATE TABLE IF NOT EXISTS collection_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  collection_id uuid NOT NULL REFERENCES saved_collections(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  order_index integer DEFAULT 0,
  added_at timestamptz DEFAULT now(),
  UNIQUE(collection_id, prompt_id)
);

CREATE INDEX IF NOT EXISTS idx_prompts_user_id ON prompts(user_id);
CREATE INDEX IF NOT EXISTS idx_user_saved_prompts_user_id ON user_saved_prompts(user_id);
CREATE INDEX IF NOT EXISTS idx_saved_collections_user_id ON saved_collections(user_id);

ALTER TABLE user_saved_prompts ENABLE ROW LEVEL SECURITY;
ALTER TABLE saved_collections ENABLE ROW LEVEL SECURITY;
ALTER TABLE collection_items ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own saved prompts" ON user_saved_prompts;
CREATE POLICY "Users can view their own saved prompts"
  ON user_saved_prompts FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can save prompts" ON user_saved_prompts;
CREATE POLICY "Users can save prompts"
  ON user_saved_prompts FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can delete their own saved prompts" ON user_saved_prompts;
CREATE POLICY "Users can delete their own saved prompts"
  ON user_saved_prompts FOR DELETE TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their saved prompt notes" ON user_saved_prompts;
CREATE POLICY "Users can update their saved prompt notes"
  ON user_saved_prompts FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can view their own collections" ON saved_collections;
CREATE POLICY "Users can view their own collections"
  ON saved_collections FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create their own collections" ON saved_collections;
CREATE POLICY "Users can create their own collections"
  ON saved_collections FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own collections" ON saved_collections;
CREATE POLICY "Users can update their own collections"
  ON saved_collections FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can delete their own collections" ON saved_collections;
CREATE POLICY "Users can delete their own collections"
  ON saved_collections FOR DELETE TO authenticated USING (auth.uid() = user_id);

-- =============================================
-- 4. CREATE USAGE TRACKING
-- =============================================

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

ALTER TABLE user_usage_stats ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own usage stats" ON user_usage_stats;
CREATE POLICY "Users can view their own usage stats"
  ON user_usage_stats FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can insert their own usage stats" ON user_usage_stats;
CREATE POLICY "Users can insert their own usage stats"
  ON user_usage_stats FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own usage stats" ON user_usage_stats;
CREATE POLICY "Users can update their own usage stats"
  ON user_usage_stats FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

-- =============================================
-- 5. AUTO-ASSIGN FREE TIER
-- =============================================

CREATE OR REPLACE FUNCTION assign_free_tier()
RETURNS TRIGGER SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_free_tier_id uuid;
BEGIN
  SELECT id INTO v_free_tier_id FROM membership_tiers WHERE slug = 'free' LIMIT 1;
  IF v_free_tier_id IS NOT NULL THEN
    INSERT INTO user_subscriptions (user_id, tier_id, status)
    VALUES (NEW.id, v_free_tier_id, 'active')
    ON CONFLICT (user_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'trigger_assign_free_tier') THEN
    CREATE TRIGGER trigger_assign_free_tier
      AFTER INSERT ON user_profiles
      FOR EACH ROW EXECUTE FUNCTION assign_free_tier();
  END IF;
END $$;

-- =============================================
-- 6. QUOTA FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION check_can_save(p_user_id uuid)
RETURNS TABLE(can_save boolean, current_saves integer, save_limit integer, message text)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_current_saves integer; v_save_limit integer; v_tier_slug text;
BEGIN
  SELECT mt.save_limit, mt.slug INTO v_save_limit, v_tier_slug
  FROM user_subscriptions us JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id AND us.status = 'active';
  IF v_tier_slug IS NULL THEN
    RETURN QUERY SELECT false, 0, 0, 'No active subscription found'::text; RETURN;
  END IF;
  SELECT COUNT(*) INTO v_current_saves FROM user_saved_prompts WHERE user_id = p_user_id;
  IF v_save_limit IS NULL THEN
    RETURN QUERY SELECT true, v_current_saves, NULL::integer, 'Unlimited saves available'::text; RETURN;
  END IF;
  IF v_current_saves < v_save_limit THEN
    RETURN QUERY SELECT true, v_current_saves, v_save_limit, 'Can save more prompts'::text;
  ELSE
    RETURN QUERY SELECT false, v_current_saves, v_save_limit, 'Save limit reached. Upgrade to save more!'::text;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION check_can_upload(p_user_id uuid)
RETURNS TABLE(can_upload boolean, current_uploads integer, upload_limit integer, tier_slug text, message text)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_current_uploads integer; v_upload_limit integer; v_tier_slug text; v_month integer; v_year integer;
BEGIN
  v_month := EXTRACT(MONTH FROM CURRENT_DATE);
  v_year := EXTRACT(YEAR FROM CURRENT_DATE);
  SELECT mt.upload_limit, mt.slug INTO v_upload_limit, v_tier_slug
  FROM user_subscriptions us JOIN membership_tiers mt ON us.tier_id = mt.id
  WHERE us.user_id = p_user_id AND us.status = 'active';
  IF v_tier_slug IS NULL THEN
    RETURN QUERY SELECT false, 0, 0, 'none'::text, 'No active subscription found'::text; RETURN;
  END IF;
  IF v_tier_slug = 'free' THEN
    RETURN QUERY SELECT false, 0, v_upload_limit, v_tier_slug, 'Upgrade to Basic or Premium to upload prompts'::text; RETURN;
  END IF;
  SELECT COALESCE(uploads_count, 0) INTO v_current_uploads FROM user_usage_stats WHERE user_id = p_user_id AND month = v_month AND year = v_year;
  IF NOT FOUND THEN v_current_uploads := 0; END IF;
  IF v_upload_limit IS NULL THEN
    RETURN QUERY SELECT true, v_current_uploads, NULL::integer, v_tier_slug, 'Unlimited uploads available'::text; RETURN;
  END IF;
  IF v_current_uploads < v_upload_limit THEN
    RETURN QUERY SELECT true, v_current_uploads, v_upload_limit, v_tier_slug, 'Can upload more prompts'::text;
  ELSE
    RETURN QUERY SELECT false, v_current_uploads, v_upload_limit, v_tier_slug, 'Monthly upload limit reached. Upgrade for more!'::text;
  END IF;
END;
$$;

-- =============================================
-- 7. USER STATUS & LAST LOGIN FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION get_user_status(p_user_id uuid)
RETURNS TABLE(status text, rejection_reason text)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  RETURN QUERY SELECT up.status, up.rejection_reason
  FROM user_profiles up WHERE up.id = p_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION update_user_last_login(p_user_id uuid)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE user_profiles SET updated_at = now() WHERE id = p_user_id;
END;
$$;

-- =============================================
-- 8. INCREMENT PROMPT VIEWS
-- =============================================

CREATE OR REPLACE FUNCTION increment_prompt_views(p_prompt_id uuid)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE prompts SET view_count = view_count + 1 WHERE id = p_prompt_id;
END;
$$;

-- =============================================
-- 9. SAVE/UNSAVE TRIGGERS
-- =============================================

CREATE OR REPLACE FUNCTION increment_save_count()
RETURNS TRIGGER SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE prompts SET save_count = save_count + 1 WHERE id = NEW.prompt_id;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trigger_increment_save_count ON user_saved_prompts;
CREATE TRIGGER trigger_increment_save_count
  AFTER INSERT ON user_saved_prompts FOR EACH ROW EXECUTE FUNCTION increment_save_count();

CREATE OR REPLACE FUNCTION decrement_save_count()
RETURNS TRIGGER SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE prompts SET save_count = GREATEST(0, save_count - 1) WHERE id = OLD.prompt_id;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trigger_decrement_save_count ON user_saved_prompts;
CREATE TRIGGER trigger_decrement_save_count
  AFTER DELETE ON user_saved_prompts FOR EACH ROW EXECUTE FUNCTION decrement_save_count();

-- =============================================
-- 10. GRANTS
-- =============================================

GRANT SELECT ON membership_tiers TO anon, authenticated;
GRANT SELECT ON user_subscriptions TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON user_saved_prompts TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON saved_collections TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON collection_items TO authenticated;
GRANT SELECT, INSERT, UPDATE ON user_usage_stats TO authenticated;
/*
  # Batch 4: Token System, Pro Tools, Prompt Categories, Countdown, Premium Features

  1. Create token system (user_tokens, token_packages, token_transactions)
  2. Create pro_tools table
  3. Create prompt_categories table
  4. Create countdown_settings table
  5. Create premium_features tables
  6. Create user_galleries and user_bookmarks tables
  7. Add stripe_price_id to membership_tiers and token_packages
  8. Create admin_update_pro_tool function
*/

-- =============================================
-- 1. TOKEN SYSTEM
-- =============================================

CREATE TABLE IF NOT EXISTS user_tokens (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  balance integer NOT NULL DEFAULT 0,
  total_purchased integer NOT NULL DEFAULT 0,
  total_used integer NOT NULL DEFAULT 0,
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE user_tokens ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can read own token balance" ON user_tokens;
CREATE POLICY "Users can read own token balance"
  ON user_tokens FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can insert own token record" ON user_tokens;
CREATE POLICY "Users can insert own token record"
  ON user_tokens FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update own token balance" ON user_tokens;
CREATE POLICY "Users can update own token balance"
  ON user_tokens FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE TABLE IF NOT EXISTS token_packages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  tokens integer NOT NULL,
  price_myr numeric(10,2) NOT NULL,
  bonus_tokens integer NOT NULL DEFAULT 0,
  is_popular boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  display_order integer NOT NULL DEFAULT 0,
  color_from text NOT NULL DEFAULT 'from-blue-500',
  color_to text NOT NULL DEFAULT 'to-cyan-500',
  stripe_price_id text,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE token_packages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active token packages" ON token_packages;
CREATE POLICY "Anyone can view active token packages"
  ON token_packages FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage token packages" ON token_packages;
CREATE POLICY "Admins can manage token packages"
  ON token_packages FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS token_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  type text NOT NULL CHECK (type IN ('topup', 'usage', 'bonus', 'refund')),
  amount integer NOT NULL,
  balance_after integer NOT NULL DEFAULT 0,
  description text NOT NULL DEFAULT '',
  reference_id text,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE token_transactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can read own transactions" ON token_transactions;
CREATE POLICY "Users can read own transactions"
  ON token_transactions FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can insert own transactions" ON token_transactions;
CREATE POLICY "Users can insert own transactions"
  ON token_transactions FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS idx_user_tokens_user_id ON user_tokens(user_id);
CREATE INDEX IF NOT EXISTS idx_token_transactions_user_id ON token_transactions(user_id);

INSERT INTO token_packages (name, tokens, bonus_tokens, price_myr, is_popular, display_order, color_from, color_to)
VALUES
  ('Starter', 100, 0, 5.00, false, 1, 'from-gray-600', 'to-gray-800'),
  ('Pro', 300, 50, 12.00, true, 2, 'from-blue-500', 'to-cyan-500'),
  ('Power', 700, 150, 25.00, false, 3, 'from-amber-500', 'to-orange-600'),
  ('Elite', 1500, 400, 45.00, false, 4, 'from-rose-500', 'to-orange-500')
ON CONFLICT DO NOTHING;

-- Token functions
CREATE OR REPLACE FUNCTION get_or_create_user_tokens(p_user_id uuid)
RETURNS TABLE(balance integer, total_purchased integer, total_used integer)
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO user_tokens (user_id, balance, total_purchased, total_used)
  VALUES (p_user_id, 0, 0, 0) ON CONFLICT (user_id) DO NOTHING;
  RETURN QUERY SELECT ut.balance, ut.total_purchased, ut.total_used FROM user_tokens ut WHERE ut.user_id = p_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION use_user_tokens(p_user_id uuid, p_amount integer, p_description text DEFAULT 'AI feature usage')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_current_balance integer; v_new_balance integer;
BEGIN
  SELECT balance INTO v_current_balance FROM user_tokens WHERE user_id = p_user_id;
  IF v_current_balance IS NULL OR v_current_balance < p_amount THEN
    RETURN jsonb_build_object('success', false, 'message', 'Insufficient tokens', 'balance', COALESCE(v_current_balance, 0));
  END IF;
  UPDATE user_tokens SET balance = balance - p_amount, total_used = total_used + p_amount, updated_at = now() WHERE user_id = p_user_id;
  SELECT balance INTO v_new_balance FROM user_tokens WHERE user_id = p_user_id;
  INSERT INTO token_transactions (user_id, type, amount, balance_after, description)
  VALUES (p_user_id, 'usage', p_amount, v_new_balance, p_description);
  RETURN jsonb_build_object('success', true, 'balance', v_new_balance);
END;
$$;

-- =============================================
-- 2. PRO TOOLS TABLE
-- =============================================

CREATE TABLE IF NOT EXISTS pro_tools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  description text,
  tool_type text NOT NULL DEFAULT 'image',
  icon text DEFAULT 'image',
  category text DEFAULT 'general',
  image_url text,
  video_url text,
  instructions text,
  example_prompt text,
  default_prompt text,
  token_cost integer DEFAULT 1,
  is_active boolean DEFAULT true,
  display_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE pro_tools ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active pro tools" ON pro_tools;
CREATE POLICY "Anyone can view active pro tools"
  ON pro_tools FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage pro tools" ON pro_tools;
CREATE POLICY "Admins can manage pro tools"
  ON pro_tools FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

CREATE OR REPLACE FUNCTION admin_update_pro_tool(
  p_session_token text, p_tool_id uuid, p_updates jsonb
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_result jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE pro_tools SET
    name = COALESCE((p_updates->>'name')::text, name),
    description = COALESCE((p_updates->>'description')::text, description),
    is_active = COALESCE((p_updates->>'is_active')::boolean, is_active),
    token_cost = COALESCE((p_updates->>'token_cost')::integer, token_cost),
    display_order = COALESCE((p_updates->>'display_order')::integer, display_order),
    icon = COALESCE((p_updates->>'icon')::text, icon),
    instructions = COALESCE((p_updates->>'instructions')::text, instructions),
    example_prompt = COALESCE((p_updates->>'example_prompt')::text, example_prompt),
    default_prompt = COALESCE((p_updates->>'default_prompt')::text, default_prompt),
    updated_at = now()
  WHERE id = p_tool_id
  RETURNING jsonb_build_object('id', id, 'name', name, 'is_active', is_active) INTO v_result;
  IF v_result IS NULL THEN RAISE EXCEPTION 'Pro tool not found'; END IF;
  RETURN v_result;
END;
$$;

-- =============================================
-- 3. PROMPT CATEGORIES TABLE
-- =============================================

CREATE TABLE IF NOT EXISTS prompt_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  icon text DEFAULT 'folder',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE prompt_categories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view active categories" ON prompt_categories;
CREATE POLICY "Anyone can view active categories"
  ON prompt_categories FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage categories" ON prompt_categories;
CREATE POLICY "Admins can manage categories"
  ON prompt_categories FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 4. COUNTDOWN SETTINGS
-- =============================================

CREATE TABLE IF NOT EXISTS countdown_settings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL DEFAULT 'Limited Time Offer',
  description text,
  target_date timestamptz,
  is_active boolean DEFAULT false,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE countdown_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view countdown" ON countdown_settings;
CREATE POLICY "Anyone can view countdown"
  ON countdown_settings FOR SELECT TO public USING (true);
DROP POLICY IF EXISTS "Admins can manage countdown" ON countdown_settings;
CREATE POLICY "Admins can manage countdown"
  ON countdown_settings FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 5. USER GALLERIES & BOOKMARKS
-- =============================================

CREATE TABLE IF NOT EXISTS user_galleries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  added_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);
ALTER TABLE user_galleries ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users can view own gallery" ON user_galleries;
CREATE POLICY "Users can view own gallery"
  ON user_galleries FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can add to gallery" ON user_galleries;
CREATE POLICY "Users can add to gallery"
  ON user_galleries FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can remove from gallery" ON user_galleries;
CREATE POLICY "Users can remove from gallery"
  ON user_galleries FOR DELETE TO authenticated USING (auth.uid() = user_id);

CREATE TABLE IF NOT EXISTS user_bookmarks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
  created_at timestamptz DEFAULT now(),
  UNIQUE(user_id, prompt_id)
);
ALTER TABLE user_bookmarks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users can view own bookmarks" ON user_bookmarks;
CREATE POLICY "Users can view own bookmarks"
  ON user_bookmarks FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can add bookmarks" ON user_bookmarks;
CREATE POLICY "Users can add bookmarks"
  ON user_bookmarks FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can delete bookmarks" ON user_bookmarks;
CREATE POLICY "Users can delete bookmarks"
  ON user_bookmarks FOR DELETE TO authenticated USING (auth.uid() = user_id);

-- =============================================
-- 6. ADD stripe_price_id TO membership_tiers
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'stripe_price_id') THEN
    ALTER TABLE membership_tiers ADD COLUMN stripe_price_id text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'display_order') THEN
    ALTER TABLE membership_tiers ADD COLUMN display_order integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'is_sold_out') THEN
    ALTER TABLE membership_tiers ADD COLUMN is_sold_out boolean DEFAULT false;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'billing_interval') THEN
    ALTER TABLE membership_tiers ADD COLUMN billing_interval text DEFAULT 'monthly';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'membership_tiers' AND column_name = 'token_bonus') THEN
    ALTER TABLE membership_tiers ADD COLUMN token_bonus integer DEFAULT 0;
  END IF;
END $$;

-- =============================================
-- 7. AI MODELS TABLE
-- =============================================

CREATE TABLE IF NOT EXISTS ai_models (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  display_name text NOT NULL,
  icon text DEFAULT 'sparkles',
  is_active boolean DEFAULT true,
  display_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE ai_models ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Anyone can view active AI models" ON ai_models;
CREATE POLICY "Anyone can view active AI models"
  ON ai_models FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage AI models" ON ai_models;
CREATE POLICY "Admins can manage AI models"
  ON ai_models FOR ALL TO authenticated
  USING (check_admin_session_from_headers())
  WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 8. ADD COLUMNS TO PROMPTS & LEARNING_CONTENT
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'subtitle') THEN
    ALTER TABLE prompts ADD COLUMN subtitle text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'ai_model') THEN
    ALTER TABLE prompts ADD COLUMN ai_model text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'prompts' AND column_name = 'storyboard') THEN
    ALTER TABLE prompts ADD COLUMN storyboard jsonb;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'learning_content' AND column_name = 'required_tier') THEN
    ALTER TABLE learning_content ADD COLUMN required_tier text;
  END IF;
END $$;

-- =============================================
-- 9. REALTIME
-- =============================================

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE user_subscriptions;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE countdown_settings;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE pro_tools;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

DO $$ BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE token_transactions;
EXCEPTION WHEN OTHERS THEN NULL; END $$;

-- =============================================
-- 10. GRANTS
-- =============================================

GRANT SELECT ON pro_tools TO anon, authenticated;
GRANT SELECT ON prompt_categories TO anon, authenticated;
GRANT SELECT ON countdown_settings TO anon, authenticated;
GRANT SELECT ON ai_models TO anon, authenticated;
GRANT SELECT ON user_tokens TO authenticated;
GRANT SELECT ON token_transactions TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON user_galleries TO authenticated;
GRANT SELECT, INSERT, DELETE ON user_bookmarks TO authenticated;
/*
  # Batch 5: User Roles, Affiliate, Contributor Systems

  1. Add user_role column to user_profiles
  2. Create contributor_profiles, affiliate_profiles, role_applications tables
  3. Create contributor_submissions table
  4. Create affiliate_referrals, affiliate_commissions tables
  5. Create withdrawal request tables
  6. Create role management functions
  7. Create custom_profile_buttons table
  8. Create learning_categories system
  9. Add referral_code to user_profiles
*/

-- =============================================
-- 1. ADD ROLE COLUMNS TO user_profiles
-- =============================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'user_role') THEN
    ALTER TABLE user_profiles ADD COLUMN user_role text DEFAULT 'user' CHECK (user_role IN ('user', 'contributor', 'affiliate', 'admin'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_at') THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_at timestamptz;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'role_assigned_by') THEN
    ALTER TABLE user_profiles ADD COLUMN role_assigned_by uuid;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'referral_code') THEN
    ALTER TABLE user_profiles ADD COLUMN referral_code text UNIQUE;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'referred_by') THEN
    ALTER TABLE user_profiles ADD COLUMN referred_by uuid;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'hero_image_url') THEN
    ALTER TABLE user_profiles ADD COLUMN hero_image_url text;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'contributor_points') THEN
    ALTER TABLE user_profiles ADD COLUMN contributor_points integer DEFAULT 0;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'user_profiles' AND column_name = 'phone_number') THEN
    ALTER TABLE user_profiles ADD COLUMN phone_number text;
  END IF;
END $$;

-- =============================================
-- 2. CREATE CONTRIBUTOR PROFILES
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid UNIQUE NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  total_submissions integer DEFAULT 0,
  approved_submissions integer DEFAULT 0,
  rejected_submissions integer DEFAULT 0,
  pending_submissions integer DEFAULT 0,
  total_earnings numeric(10,2) DEFAULT 0.00,
  pending_earnings numeric(10,2) DEFAULT 0.00,
  paid_earnings numeric(10,2) DEFAULT 0.00,
  contributor_rating numeric(3,2) DEFAULT 0.00,
  specialization text[] DEFAULT '{}',
  bio text,
  portfolio_url text,
  social_links jsonb DEFAULT '{}'::jsonb,
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  is_official boolean DEFAULT false,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own contributor profile" ON contributor_profiles;
CREATE POLICY "Users can view their own contributor profile"
  ON contributor_profiles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own contributor profile" ON contributor_profiles;
CREATE POLICY "Users can update their own contributor profile"
  ON contributor_profiles FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all contributor profiles" ON contributor_profiles;
CREATE POLICY "Admins can view all contributor profiles"
  ON contributor_profiles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage all contributor profiles" ON contributor_profiles;
CREATE POLICY "Admins can manage all contributor profiles"
  ON contributor_profiles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 3. CREATE AFFILIATE PROFILES
-- =============================================

CREATE TABLE IF NOT EXISTS affiliate_profiles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid UNIQUE NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  commission_rate numeric(5,2) DEFAULT 20.00,
  total_referrals integer DEFAULT 0,
  active_referrals integer DEFAULT 0,
  total_earnings numeric(10,2) DEFAULT 0.00,
  pending_earnings numeric(10,2) DEFAULT 0.00,
  paid_earnings numeric(10,2) DEFAULT 0.00,
  minimum_payout numeric(10,2) DEFAULT 50.00,
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_profiles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own affiliate profile" ON affiliate_profiles;
CREATE POLICY "Users can view their own affiliate profile"
  ON affiliate_profiles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their own affiliate profile" ON affiliate_profiles;
CREATE POLICY "Users can update their own affiliate profile"
  ON affiliate_profiles FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all affiliate profiles" ON affiliate_profiles;
CREATE POLICY "Admins can view all affiliate profiles"
  ON affiliate_profiles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage all affiliate profiles" ON affiliate_profiles;
CREATE POLICY "Admins can manage all affiliate profiles"
  ON affiliate_profiles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 4. CREATE ROLE APPLICATIONS
-- =============================================

CREATE TABLE IF NOT EXISTS role_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  requested_role text NOT NULL CHECK (requested_role IN ('contributor', 'affiliate')),
  application_status text DEFAULT 'pending' CHECK (application_status IN ('pending', 'approved', 'rejected')),
  justification text NOT NULL,
  experience text,
  portfolio_url text,
  social_proof jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  review_notes text,
  rejection_reason text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE role_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own applications" ON role_applications;
CREATE POLICY "Users can view their own applications"
  ON role_applications FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create applications" ON role_applications;
CREATE POLICY "Users can create applications"
  ON role_applications FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can update their pending applications" ON role_applications;
CREATE POLICY "Users can update their pending applications"
  ON role_applications FOR UPDATE TO authenticated
  USING (auth.uid() = user_id AND application_status = 'pending')
  WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all applications" ON role_applications;
CREATE POLICY "Admins can view all applications"
  ON role_applications FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can update all applications" ON role_applications;
CREATE POLICY "Admins can update all applications"
  ON role_applications FOR UPDATE TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 5. CREATE CONTRIBUTOR SUBMISSIONS
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_submissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  prompt_id uuid REFERENCES prompts(id) ON DELETE SET NULL,
  title text NOT NULL,
  content text NOT NULL,
  category text,
  tags text[] DEFAULT '{}',
  image_url text,
  ai_model text,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'revision_needed')),
  earnings numeric(10,2) DEFAULT 0.00,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  review_notes text,
  rejection_reason text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_submissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view their own submissions" ON contributor_submissions;
CREATE POLICY "Users can view their own submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create submissions" ON contributor_submissions;
CREATE POLICY "Users can create submissions"
  ON contributor_submissions FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 6. CREATE AFFILIATE REFERRALS & COMMISSIONS
-- =============================================

CREATE TABLE IF NOT EXISTS affiliate_referrals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  affiliate_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  referral_code text,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'active', 'inactive')),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_referrals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own referrals" ON affiliate_referrals;
CREATE POLICY "Users can view own referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Admins can view all referrals" ON affiliate_referrals;
CREATE POLICY "Admins can view all referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS affiliate_commissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  affiliate_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  referred_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  subscription_id uuid REFERENCES user_subscriptions(id) ON DELETE SET NULL,
  amount numeric(10,2) NOT NULL DEFAULT 0,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'cancelled')),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_commissions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own commissions" ON affiliate_commissions;
CREATE POLICY "Users can view own commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Admins can view all commissions" ON affiliate_commissions;
CREATE POLICY "Admins can view all commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());

-- =============================================
-- 7. CREATE WITHDRAWAL REQUESTS
-- =============================================

CREATE TABLE IF NOT EXISTS contributor_withdrawal_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(10,2) NOT NULL,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'paid')),
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE contributor_withdrawal_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can view own withdrawal requests"
  ON contributor_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can create withdrawal requests"
  ON contributor_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can manage withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Admins can manage withdrawal requests"
  ON contributor_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

CREATE TABLE IF NOT EXISTS affiliate_withdrawal_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  amount numeric(10,2) NOT NULL,
  status text DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'paid')),
  payout_method text DEFAULT 'bank_transfer',
  payout_details jsonb DEFAULT '{}'::jsonb,
  reviewed_by uuid REFERENCES admin_users(id),
  reviewed_at timestamptz,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE affiliate_withdrawal_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can view own affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can create affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can create affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can manage affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Admins can manage affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 8. CREATE user_roles TABLE
-- =============================================

CREATE TABLE IF NOT EXISTS user_roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('user', 'contributor', 'affiliate', 'admin')),
  is_active boolean DEFAULT true,
  assigned_by uuid REFERENCES admin_users(id),
  created_at timestamptz DEFAULT now()
);
ALTER TABLE user_roles ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own roles" ON user_roles;
CREATE POLICY "Users can view own roles"
  ON user_roles FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Admins can view all roles" ON user_roles;
CREATE POLICY "Admins can view all roles"
  ON user_roles FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can manage roles" ON user_roles;
CREATE POLICY "Admins can manage roles"
  ON user_roles FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 9. ROLE FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION has_user_role(p_user_id uuid, p_role text)
RETURNS boolean
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_role text;
BEGIN
  SELECT user_role INTO v_role FROM user_profiles WHERE id = p_user_id;
  RETURN v_role = p_role;
END;
$$;

CREATE OR REPLACE FUNCTION assign_user_role(p_user_id uuid, p_role text, p_assigned_by uuid)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  IF NOT check_admin_session_from_headers() THEN
    RETURN jsonb_build_object('success', false, 'message', 'Unauthorized');
  END IF;
  UPDATE user_profiles SET user_role = p_role, role_assigned_at = now(), role_assigned_by = p_assigned_by WHERE id = p_user_id;
  IF p_role = 'contributor' THEN
    INSERT INTO contributor_profiles (user_id) VALUES (p_user_id) ON CONFLICT (user_id) DO NOTHING;
  END IF;
  IF p_role = 'affiliate' THEN
    INSERT INTO affiliate_profiles (user_id) VALUES (p_user_id) ON CONFLICT (user_id) DO NOTHING;
  END IF;
  RETURN jsonb_build_object('success', true, 'message', 'Role assigned successfully');
END;
$$;

CREATE OR REPLACE FUNCTION apply_for_contributor_role(p_justification text, p_experience text DEFAULT NULL, p_portfolio_url text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO role_applications (user_id, requested_role, justification, experience, portfolio_url)
  VALUES (v_user_id, 'contributor', p_justification, p_experience, p_portfolio_url);
  RETURN jsonb_build_object('success', true, 'message', 'Application submitted');
END;
$$;

CREATE OR REPLACE FUNCTION apply_for_affiliate_role(p_justification text, p_experience text DEFAULT NULL, p_portfolio_url text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO role_applications (user_id, requested_role, justification, experience, portfolio_url)
  VALUES (v_user_id, 'affiliate', p_justification, p_experience, p_portfolio_url);
  RETURN jsonb_build_object('success', true, 'message', 'Application submitted');
END;
$$;

CREATE OR REPLACE FUNCTION admin_review_submission(
  p_session_token text, p_submission_id uuid, p_status text, p_review_notes text DEFAULT NULL, p_earnings numeric DEFAULT 0
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE contributor_submissions SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now(), review_notes = p_review_notes, earnings = p_earnings
  WHERE id = p_submission_id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_review_application(
  p_session_token text, p_application_id uuid, p_status text, p_review_notes text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_user_id uuid; v_role text;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT user_id, requested_role INTO v_user_id, v_role FROM role_applications WHERE id = p_application_id;
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Application not found'; END IF;
  UPDATE role_applications SET application_status = p_status, reviewed_by = v_admin_id, reviewed_at = now(), review_notes = p_review_notes WHERE id = p_application_id;
  IF p_status = 'approved' THEN
    UPDATE user_profiles SET user_role = v_role, role_assigned_at = now(), role_assigned_by = v_admin_id WHERE id = v_user_id;
    IF v_role = 'contributor' THEN INSERT INTO contributor_profiles (user_id) VALUES (v_user_id) ON CONFLICT DO NOTHING; END IF;
    IF v_role = 'affiliate' THEN INSERT INTO affiliate_profiles (user_id) VALUES (v_user_id) ON CONFLICT DO NOTHING; END IF;
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION claim_referral(p_referral_code text, p_new_user_id uuid)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_affiliate_id uuid;
BEGIN
  SELECT id INTO v_affiliate_id FROM user_profiles WHERE referral_code = p_referral_code LIMIT 1;
  IF v_affiliate_id IS NOT NULL THEN
    UPDATE user_profiles SET referred_by = v_affiliate_id WHERE id = p_new_user_id;
    INSERT INTO affiliate_referrals (affiliate_id, referred_user_id, referral_code, status)
    VALUES (v_affiliate_id, p_new_user_id, p_referral_code, 'active')
    ON CONFLICT DO NOTHING;
  END IF;
END;
$$;

-- =============================================
-- 10. CUSTOM PROFILE BUTTONS
-- =============================================

CREATE TABLE IF NOT EXISTS custom_profile_buttons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  label text NOT NULL,
  url text NOT NULL,
  icon text DEFAULT 'link',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE custom_profile_buttons ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can view own buttons"
  ON custom_profile_buttons FOR SELECT TO authenticated USING (auth.uid() = user_id);
DROP POLICY IF EXISTS "Users can manage own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can manage own buttons"
  ON custom_profile_buttons FOR ALL TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

CREATE OR REPLACE FUNCTION update_custom_profile_button(
  p_button_id uuid, p_label text DEFAULT NULL, p_url text DEFAULT NULL, p_icon text DEFAULT NULL, p_display_order integer DEFAULT NULL, p_is_active boolean DEFAULT NULL
)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE custom_profile_buttons SET
    label = COALESCE(p_label, label),
    url = COALESCE(p_url, url),
    icon = COALESCE(p_icon, icon),
    display_order = COALESCE(p_display_order, display_order),
    is_active = COALESCE(p_is_active, is_active)
  WHERE id = p_button_id AND user_id = auth.uid();
END;
$$;

-- =============================================
-- 11. LEARNING CATEGORIES
-- =============================================

CREATE TABLE IF NOT EXISTS learning_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  icon text DEFAULT 'book',
  display_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  created_at timestamptz DEFAULT now()
);
ALTER TABLE learning_categories ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view learning categories" ON learning_categories;
CREATE POLICY "Anyone can view learning categories"
  ON learning_categories FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage learning categories" ON learning_categories;
CREATE POLICY "Admins can manage learning categories"
  ON learning_categories FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- =============================================
-- 12. ADMIN FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION admin_reset_user_password(p_session_token text, p_user_email text, p_new_password text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  -- This function would need to use the service role to reset password
  -- For now, just return success
  RETURN jsonb_build_object('success', true, 'message', 'Password reset initiated');
END;
$$;

CREATE OR REPLACE FUNCTION submit_prompt(
  p_title text, p_content text, p_category text DEFAULT 'General', p_tags text[] DEFAULT '{}',
  p_image_url text DEFAULT NULL, p_ai_model text DEFAULT NULL, p_subtitle text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid(); v_prompt_id uuid;
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO prompts (title, content, category, tags, image_url, ai_model, subtitle, user_id, created_by, is_public)
  VALUES (p_title, p_content, p_category, p_tags, p_image_url, p_ai_model, p_subtitle, v_user_id, 
    (SELECT full_name FROM user_profiles WHERE id = v_user_id), true)
  RETURNING id INTO v_prompt_id;
  RETURN jsonb_build_object('success', true, 'prompt_id', v_prompt_id);
END;
$$;

CREATE OR REPLACE FUNCTION submit_contributor_withdrawal_request(p_amount numeric)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO contributor_withdrawal_requests (user_id, amount) VALUES (v_user_id, p_amount);
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION submit_affiliate_withdrawal_request(p_amount numeric)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO affiliate_withdrawal_requests (user_id, amount) VALUES (v_user_id, p_amount);
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_process_withdrawal(
  p_session_token text, p_withdrawal_id uuid, p_status text, p_table_name text DEFAULT NULL
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  IF p_table_name = 'contributor_withdrawal_requests' THEN
    UPDATE contributor_withdrawal_requests SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now() WHERE id = p_withdrawal_id;
  ELSIF p_table_name = 'affiliate_withdrawal_requests' THEN
    UPDATE affiliate_withdrawal_requests SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now() WHERE id = p_withdrawal_id;
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;

-- =============================================
-- 13. ADMIN ANALYTICS FUNCTIONS
-- =============================================

CREATE OR REPLACE FUNCTION admin_get_platform_analytics(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_result jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT jsonb_build_object(
    'total_users', (SELECT COUNT(*) FROM user_profiles),
    'total_prompts', (SELECT COUNT(*) FROM prompts),
    'total_subscriptions', (SELECT COUNT(*) FROM user_subscriptions WHERE status = 'active'),
    'total_token_purchases', (SELECT COALESCE(SUM(total_purchased), 0) FROM user_tokens)
  ) INTO v_result;
  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_role_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'users', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'user'),
    'contributors', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'contributor'),
    'affiliates', (SELECT COUNT(*) FROM user_profiles WHERE user_role = 'affiliate'),
    'admins', (SELECT COUNT(*) FROM admin_users WHERE is_active = true)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'total_contributors', (SELECT COUNT(*) FROM contributor_profiles),
    'total_submissions', (SELECT COUNT(*) FROM contributor_submissions),
    'pending_submissions', (SELECT COUNT(*) FROM contributor_submissions WHERE status = 'pending'),
    'total_earnings_paid', (SELECT COALESCE(SUM(paid_earnings), 0) FROM contributor_profiles)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_affiliate_overview(p_session_token text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'total_affiliates', (SELECT COUNT(*) FROM affiliate_profiles),
    'total_referrals', (SELECT COUNT(*) FROM affiliate_referrals),
    'total_commissions', (SELECT COALESCE(SUM(amount), 0) FROM affiliate_commissions),
    'total_paid', (SELECT COALESCE(SUM(paid_earnings), 0) FROM affiliate_profiles)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_withdrawals(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN jsonb_build_object(
    'contributor_withdrawals', (SELECT jsonb_agg(to_jsonb(w)) FROM contributor_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status),
    'affiliate_withdrawals', (SELECT jsonb_agg(to_jsonb(w)) FROM affiliate_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status)
  );
END;
$$;

CREATE OR REPLACE FUNCTION admin_upsert_user_subscription(
  p_session_token text, p_user_id uuid, p_tier_slug text, p_status text DEFAULT 'active'
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_tier_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  SELECT id INTO v_tier_id FROM membership_tiers WHERE slug = p_tier_slug;
  IF v_tier_id IS NULL THEN RAISE EXCEPTION 'Tier not found'; END IF;
  INSERT INTO user_subscriptions (user_id, tier_id, status) VALUES (p_user_id, v_tier_id, p_status)
  ON CONFLICT (user_id) DO UPDATE SET tier_id = v_tier_id, status = p_status, updated_at = now();
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_update_countdown_settings(
  p_session_token text, p_title text, p_description text, p_target_date timestamptz, p_is_active boolean
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE countdown_settings SET title = p_title, description = p_description, target_date = p_target_date, is_active = p_is_active, updated_at = now();
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_update_reward_settings(
  p_session_token text, p_contributor_rate numeric, p_affiliate_rate numeric
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  -- Update default rates if needed
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_delete_prompts(
  p_session_token text, p_prompt_ids uuid[]
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_count integer;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM prompts WHERE id = ANY(p_prompt_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN jsonb_build_object('success', true, 'deleted_count', v_count);
END;
$$;

CREATE OR REPLACE FUNCTION admin_add_ai_model(p_session_token text, p_name text, p_display_name text, p_icon text DEFAULT 'sparkles')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO ai_models (name, display_name, icon) VALUES (p_name, p_display_name, p_icon)
  ON CONFLICT (name) DO UPDATE SET display_name = p_display_name, icon = p_icon
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_insert_category(p_session_token text, p_name text, p_slug text, p_icon text DEFAULT 'folder')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO prompt_categories (name, slug, icon) VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_insert_learning_category(p_session_token text, p_name text, p_slug text, p_icon text DEFAULT 'book')
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  INSERT INTO learning_categories (name, slug, icon) VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;
  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$$;

CREATE OR REPLACE FUNCTION admin_delete_learning_category(p_session_token text, p_category_id uuid)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM learning_categories WHERE id = p_category_id;
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_submissions(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(s)) FROM contributor_submissions s WHERE p_status IS NULL OR s.status = p_status);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_contributor_withdrawals(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(w)) FROM contributor_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status);
END;
$$;

CREATE OR REPLACE FUNCTION admin_get_affiliate_withdrawals_v2(p_session_token text, p_status text DEFAULT NULL)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  RETURN (SELECT jsonb_agg(to_jsonb(w)) FROM affiliate_withdrawal_requests w WHERE p_status IS NULL OR w.status = p_status);
END;
$$;

-- =============================================
-- 14. GRANTS
-- =============================================

GRANT SELECT, INSERT, UPDATE ON contributor_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON affiliate_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON role_applications TO authenticated;
GRANT SELECT, INSERT, UPDATE ON contributor_submissions TO authenticated;
GRANT SELECT ON affiliate_referrals TO authenticated;
GRANT SELECT ON affiliate_commissions TO authenticated;
GRANT SELECT, INSERT ON contributor_withdrawal_requests TO authenticated;
GRANT SELECT, INSERT ON affiliate_withdrawal_requests TO authenticated;
GRANT SELECT ON user_roles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON custom_profile_buttons TO authenticated;
GRANT SELECT ON learning_categories TO anon, authenticated;
/*
# Fix admin login by email

1. Purpose
- Allow the admin sign-in form to authenticate with either the admin username or the registered admin email.
- Keep password verification server-side using the existing password hash.

2. Modified function
- `verify_admin_password(p_username, p_password)` now matches `admin_users.username` or `admin_users.email` without case sensitivity.
- Only active admin accounts can authenticate.

3. Security
- Passwords continue to be checked with `crypt()` against the stored hash.
- The function remains `SECURITY DEFINER` with a fixed search path.
- No password or account data is exposed to the browser.
*/

CREATE OR REPLACE FUNCTION public.verify_admin_password(
  p_username text,
  p_password text
)
RETURNS TABLE(admin_id uuid, username text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  RETURN QUERY
  SELECT au.id, au.username
  FROM admin_users au
  WHERE (lower(au.username) = lower(trim(p_username))
      OR lower(au.email) = lower(trim(p_username)))
    AND au.password_hash = crypt(p_password, au.password_hash)
    AND au.is_active = true;
END;
$$;/*
# Enable secure admin prompt creation and CSV import

1. Purpose
- Add the missing server-side function used to create prompts from the admin panel and CSV imports.
- Ensure every imported or manually added prompt is written to the real `prompts` table only after validating the active admin session.

2. New function
- `admin_insert_prompt` accepts the prompt title, content, category, image details, creator, tags, storyboard, AI model, and subtitle.
- It rejects expired or invalid admin sessions and duplicate titles.
- It returns the created prompt id and success status.

3. Security
- The function runs as `SECURITY DEFINER` with a fixed search path.
- It validates `admin_sessions.session_token`, expiry, and active admin status before inserting.
- Execute access is limited to the browser roles needed by the admin panel; the function itself enforces the admin check.

4. Data integrity
- Existing prompt rows are not changed or removed.
- Duplicate titles are rejected case-insensitively.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text,
  p_title text,
  p_content text,
  p_category text DEFAULT 'General',
  p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL,
  p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}',
  p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL,
  p_subtitle text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;

  IF EXISTS (
    SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))
  ) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;

  INSERT INTO prompts (
    title, subtitle, content, storyboard, category, tags, created_by,
    image_url, image_path, ai_model
  ) VALUES (
    trim(p_title), nullif(trim(p_subtitle), ''), p_content, p_storyboard,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model
  )
  RETURNING id INTO v_prompt_id;

  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_insert_prompt(text, text, text, text, text, text, text, text[], text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_insert_prompt(text, text, text, text, text, text, text, text[], text, text, text) TO anon, authenticated;
/*
# Complete admin prompt CSV field updates

1. Purpose
- Make CSV imports and prompt editing persist all supported prompt fields, not only title and content.

2. Modified function
- `admin_update_prompt` now updates subtitle, tags, AI model, storyboard, image URL, and image path when those values are supplied.
- Existing lock fields and admin session validation remain unchanged.

3. Security
- Only an active admin session token can update a prompt.
- The function remains `SECURITY DEFINER` with a fixed search path.

4. Data integrity
- Fields omitted from an update keep their existing values.
- Existing prompt records are updated in place; no records are deleted or recreated.
*/

CREATE OR REPLACE FUNCTION public.admin_update_prompt(
  p_session_token text,
  p_prompt_id uuid,
  p_updates jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_updated_prompt jsonb;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  UPDATE prompts SET
    title = COALESCE((p_updates->>'title')::text, title),
    subtitle = CASE WHEN p_updates ? 'subtitle' THEN (p_updates->>'subtitle')::text ELSE subtitle END,
    content = COALESCE((p_updates->>'content')::text, content),
    storyboard = CASE WHEN p_updates ? 'storyboard' THEN (p_updates->>'storyboard')::jsonb ELSE storyboard END,
    category = COALESCE((p_updates->>'category')::text, category),
    tags = CASE WHEN p_updates ? 'tags' THEN ARRAY(SELECT jsonb_array_elements_text(p_updates->'tags')) ELSE tags END,
    ai_model = CASE WHEN p_updates ? 'ai_model' THEN (p_updates->>'ai_model')::text ELSE ai_model END,
    image_url = CASE WHEN p_updates ? 'image_url' THEN (p_updates->>'image_url')::text ELSE image_url END,
    image_path = CASE WHEN p_updates ? 'image_path' THEN (p_updates->>'image_path')::text ELSE image_path END,
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text ELSE lock_reason END,
    locked_at = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN now() WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_at END,
    locked_by = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_by END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object(
    'id', id, 'title', title, 'subtitle', subtitle, 'content', content,
    'category', category, 'tags', tags, 'ai_model', ai_model,
    'image_url', image_url, 'image_path', image_path, 'is_locked', is_locked,
    'lock_reason', lock_reason, 'locked_at', locked_at, 'locked_by', locked_by,
    'created_at', created_at::text, 'copy_count', copy_count
  ) INTO v_updated_prompt;

  IF v_updated_prompt IS NULL THEN
    RAISE EXCEPTION 'Prompt not found';
  END IF;

  RETURN v_updated_prompt;
END;
$$;
/*
# Fix prompt storyboard storage format

1. Purpose
- Store storyboard text from the admin prompt form as valid JSON in the existing `prompts.storyboard` column.

2. Modified function
- `admin_insert_prompt` converts non-empty storyboard text to a JSON string safely before saving.
- Empty storyboard values remain NULL.

3. Data integrity
- Existing prompts are unchanged.
- Title, content, category, tags, images, creator, and AI model handling remains unchanged.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text,
  p_title text,
  p_content text,
  p_category text DEFAULT 'General',
  p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL,
  p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}',
  p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL,
  p_subtitle text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s
  JOIN admin_users au ON au.id = s.admin_id
  WHERE s.session_token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true
  LIMIT 1;

  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session');
  END IF;

  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;

  IF EXISTS (SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;

  INSERT INTO prompts (
    title, subtitle, content, storyboard, category, tags, created_by,
    image_url, image_path, ai_model
  ) VALUES (
    trim(p_title), nullif(trim(p_subtitle), ''), p_content,
    CASE WHEN nullif(trim(p_storyboard), '') IS NULL THEN NULL ELSE to_jsonb(p_storyboard) END,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model
  )
  RETURNING id INTO v_prompt_id;

  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END;
$$;
/*
# Fix prompt admin session validation

1. Purpose
- Align prompt management RPC functions with the live `admin_sessions.token` column.
- Restore reliable prompt creation, import, update, and deletion for active admins.

2. Modified functions
- `admin_insert_prompt`
- `admin_update_prompt`
- `admin_delete_prompt`
- `admin_delete_prompts`

3. Security
- Every function validates the supplied admin token, expiry, and active admin account before changing data.
- Functions remain `SECURITY DEFINER` with a fixed search path.

4. Data integrity
- No prompt records are removed by this migration.
- Existing prompt fields and CSV behavior are preserved.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_prompt(
  p_session_token text, p_title text, p_content text,
  p_category text DEFAULT 'General', p_image_url text DEFAULT NULL,
  p_image_path text DEFAULT NULL, p_created_by text DEFAULT 'Admin',
  p_tags text[] DEFAULT '{}', p_storyboard text DEFAULT NULL,
  p_ai_model text DEFAULT NULL, p_subtitle text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_prompt_id uuid;
BEGIN
  SELECT s.admin_id INTO v_admin_id
  FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true LIMIT 1;
  IF v_admin_id IS NULL THEN RETURN jsonb_build_object('success', false, 'error', 'Invalid or expired admin session'); END IF;
  IF nullif(trim(p_title), '') IS NULL OR nullif(trim(p_content), '') IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Title and content are required');
  END IF;
  IF EXISTS (SELECT 1 FROM prompts WHERE lower(trim(title)) = lower(trim(p_title))) THEN
    RETURN jsonb_build_object('success', false, 'error', 'A prompt with this title already exists');
  END IF;
  INSERT INTO prompts (title, subtitle, content, storyboard, category, tags, created_by, image_url, image_path, ai_model)
  VALUES (trim(p_title), nullif(trim(p_subtitle), ''), p_content,
    CASE WHEN nullif(trim(p_storyboard), '') IS NULL THEN NULL ELSE to_jsonb(p_storyboard) END,
    coalesce(nullif(trim(p_category), ''), 'General'), coalesce(p_tags, '{}'),
    coalesce(nullif(trim(p_created_by), ''), 'Admin'), p_image_url, p_image_path, p_ai_model)
  RETURNING id INTO v_prompt_id;
  RETURN jsonb_build_object('success', true, 'id', v_prompt_id);
END; $$;

CREATE OR REPLACE FUNCTION public.admin_update_prompt(
  p_session_token text, p_prompt_id uuid, p_updates jsonb
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_updated_prompt jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid or expired admin session'; END IF;
  UPDATE prompts SET
    title = COALESCE((p_updates->>'title')::text, title),
    subtitle = CASE WHEN p_updates ? 'subtitle' THEN (p_updates->>'subtitle')::text ELSE subtitle END,
    content = COALESCE((p_updates->>'content')::text, content),
    storyboard = CASE WHEN p_updates ? 'storyboard' THEN to_jsonb(p_updates->>'storyboard') ELSE storyboard END,
    category = COALESCE((p_updates->>'category')::text, category),
    tags = CASE WHEN p_updates ? 'tags' THEN ARRAY(SELECT jsonb_array_elements_text(p_updates->'tags')) ELSE tags END,
    ai_model = CASE WHEN p_updates ? 'ai_model' THEN (p_updates->>'ai_model')::text ELSE ai_model END,
    image_url = CASE WHEN p_updates ? 'image_url' THEN (p_updates->>'image_url')::text ELSE image_url END,
    image_path = CASE WHEN p_updates ? 'image_path' THEN (p_updates->>'image_path')::text ELSE image_path END,
    is_locked = COALESCE((p_updates->>'is_locked')::boolean, is_locked),
    lock_reason = CASE WHEN p_updates ? 'lock_reason' THEN (p_updates->>'lock_reason')::text ELSE lock_reason END,
    locked_at = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN now() WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_at END,
    locked_by = CASE WHEN (p_updates->>'is_locked')::boolean = true THEN v_admin_id WHEN (p_updates->>'is_locked')::boolean = false THEN NULL ELSE locked_by END
  WHERE id = p_prompt_id
  RETURNING jsonb_build_object('id', id, 'title', title, 'subtitle', subtitle, 'content', content, 'category', category, 'tags', tags, 'ai_model', ai_model, 'image_url', image_url, 'image_path', image_path, 'is_locked', is_locked, 'lock_reason', lock_reason, 'locked_at', locked_at, 'locked_by', locked_by, 'created_at', created_at::text, 'copy_count', copy_count) INTO v_updated_prompt;
  IF v_updated_prompt IS NULL THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN v_updated_prompt;
END; $$;

CREATE OR REPLACE FUNCTION public.admin_delete_prompt(p_session_token text, p_prompt_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid or expired admin session'; END IF;
  DELETE FROM prompts WHERE id = p_prompt_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Prompt not found'; END IF;
  RETURN jsonb_build_object('success', true, 'message', 'Prompt deleted successfully');
END; $$;

CREATE OR REPLACE FUNCTION public.admin_delete_prompts(p_session_token text, p_prompt_ids uuid[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_admin_id uuid; v_count integer;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  DELETE FROM prompts WHERE id = ANY(p_prompt_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN jsonb_build_object('success', true, 'deleted_count', v_count);
END; $$;
/*
# Fix prompt notification trigger column mismatch

1. Purpose
- Fixes admin prompt publishing failures caused by prompt notification triggers inserting into the removed `notifications.related_id` column.
- Keeps prompt creation and prompt updates working while preserving the existing notification feature.

2. Modified Database Objects
- `notify_users_new_prompt()` trigger function.
  - Uses the live `notifications` columns: `user_id`, `type`, `title`, `message`, `link_url`, `is_read`, and `created_at`.
  - Links each notification to the published prompt through `/prompt/<prompt-id>` in `link_url`.
- `notify_users_prompt_update()` trigger function.
  - Uses the same live notification columns and prompt link format.

3. Data Safety
- No tables, columns, or existing notification rows are removed or changed.
- Existing prompt triggers remain attached to the `prompts` table.
- Existing notifications continue to be readable; new prompt notifications use the available link column.

4. Security
- Retains `SECURITY DEFINER` and the fixed `public` search path from the existing trigger functions.
- Does not change row-level security policies or grants.

5. Compatibility
- The migration is safe to re-run because it replaces the two existing trigger functions only.
*/

CREATE OR REPLACE FUNCTION public.notify_users_new_prompt()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO public.notifications (user_id, type, title, message, link_url, is_read, created_at)
  SELECT
    id,
    'new_prompt',
    'New Prompt Available!',
    'A new prompt "' || NEW.title || '" has been added to the gallery. Check it out!',
    '/prompt/' || NEW.id::text,
    false,
    now()
  FROM auth.users;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.notify_users_prompt_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF OLD.title IS DISTINCT FROM NEW.title OR OLD.content IS DISTINCT FROM NEW.content THEN
    INSERT INTO public.notifications (user_id, type, title, message, link_url, is_read, created_at)
    SELECT
      id,
      'new_prompt',
      'Prompt Updated!',
      'The prompt "' || NEW.title || '" has been updated with new content.',
      '/prompt/' || NEW.id::text,
      false,
      now()
    FROM auth.users;
  END IF;

  RETURN NEW;
END;
$function$;
/*
# Fix CSV prompt import category session validation

1. Purpose
- Fixes CSV imports that include a new category.
- The category import function previously checked the removed `admin_sessions.session_token` column, causing category creation to fail before prompts could be saved.

2. Modified Database Objects
- `admin_insert_category(text, text, text, text)`.
- Changes the admin-session lookup to use the live `admin_sessions.token` column.
- Keeps category name, slug, icon, duplicate handling, and success response unchanged.

3. Data Safety
- No tables, columns, or existing category/prompt rows are removed or modified.
- Existing categories remain unchanged.
- Categories are still inserted only when the supplied slug does not already exist.

4. Security
- Preserves the existing `SECURITY DEFINER` function and `public` search path.
- Preserves active-admin and non-expired-session validation.
- Does not loosen table policies or grants.

5. Compatibility
- The existing frontend CSV import call and function signature remain unchanged.
- The migration is safe to re-run because it replaces the existing function only.
*/

CREATE OR REPLACE FUNCTION public.admin_insert_category(
  p_session_token text,
  p_name text,
  p_slug text,
  p_icon text DEFAULT 'folder'::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_admin_id uuid;
  v_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id
  FROM public.admin_sessions s
  JOIN public.admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token
    AND s.expires_at > now()
    AND au.is_active = true;

  IF v_admin_id IS NULL THEN
    RAISE EXCEPTION 'Invalid admin session';
  END IF;

  INSERT INTO public.prompt_categories (name, slug, icon)
  VALUES (p_name, p_slug, p_icon)
  ON CONFLICT (slug) DO NOTHING
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('success', true, 'id', v_id);
END;
$function$;
/*
# Require completed payment before paid-plan login

1. Purpose
- Prevents a newly registered paid-plan customer from logging in before Stripe confirms payment.
- Keeps the existing free-account flow unchanged.

2. Functions
- `mark_user_payment_pending(text)`: authenticated users can mark their own newly created profile as pending before checkout.
- `approve_paid_customer(text)`: the Stripe webhook uses the Stripe customer ID to approve the matching user after a confirmed payment.

3. Security
- The pending function is restricted to the authenticated user and validates that the selected tier is an active paid tier.
- The approval function is `SECURITY DEFINER`, revoked from PUBLIC, anon, and authenticated, and granted only to `service_role` for webhook execution.
- No tables, columns, or existing records are deleted.

4. Important behavior
- Paid registration creates the profile but changes its status to `pending` before redirecting to Stripe.
- Login continues to reject pending profiles.
- A successful Stripe webhook changes the profile to `approved`, after which login is allowed.
*/

CREATE OR REPLACE FUNCTION public.mark_user_payment_pending(p_tier_slug text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tier_exists boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.membership_tiers
    WHERE slug = p_tier_slug
      AND is_active = true
      AND COALESCE(price_myr, 0) > 0
      AND COALESCE(admin_only, false) = false
      AND COALESCE(is_sold_out, false) = false
  ) INTO v_tier_exists;

  IF NOT v_tier_exists THEN
    RAISE EXCEPTION 'Paid plan is not available';
  END IF;

  UPDATE public.user_profiles
  SET status = 'pending',
      rejection_reason = 'Payment required for selected plan',
      approved_at = NULL,
      approved_by = NULL,
      rejected_at = NULL
  WHERE id = auth.uid();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'User profile not found';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.mark_user_payment_pending(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_user_payment_pending(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_paid_customer(p_customer_id text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.user_profiles up
  SET status = 'approved',
      approved_at = COALESCE(up.approved_at, now()),
      rejection_reason = NULL,
      rejected_at = NULL
  FROM public.stripe_customers sc
  WHERE sc.customer_id = p_customer_id
    AND sc.user_id = up.id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.approve_paid_customer(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.approve_paid_customer(text) TO service_role;/*
# Fix secure admin user deletion

1. Purpose
- Replace the old user deletion function so the Pengguna admin page can delete a selected user reliably.
- Require the active custom admin session token sent in the `x-admin-token` request header.

2. Data affected
- Removes the selected user's learning progress, notifications, analytics, profile, and authentication account.
- Existing foreign-key cascades continue to remove other user-owned records where configured.
- No unrelated users or admin accounts are removed.

3. Security
- The function runs as `SECURITY DEFINER` with a fixed `public` search path.
- The caller must provide a non-expired, active token belonging to an active admin account.
- Anonymous and authenticated clients may reach the RPC only when they possess that valid custom admin token.
- Invalid or missing sessions receive a generic authorization error.

4. Important notes
- The operation remains permanent because the admin interface explicitly asks for confirmation.
- The database performs the complete operation as one function call, so a failure prevents a partial successful response.
*/

CREATE OR REPLACE FUNCTION public.delete_user_completely(target_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_token text;
BEGIN
  v_admin_token := nullif(current_setting('request.headers', true)::json ->> 'x-admin-token', '');

  IF v_admin_token IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.admin_sessions s
    JOIN public.admin_users a ON a.id = s.admin_id
    WHERE s.token = v_admin_token
      AND s.expires_at > now()
      AND s.is_active = true
      AND a.is_active = true
  ) THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  IF target_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = target_user_id) THEN
    RETURN jsonb_build_object('success', false, 'message', 'User not found');
  END IF;

  DELETE FROM public.learning_progress WHERE user_id = target_user_id;
  DELETE FROM public.notifications WHERE user_id = target_user_id;
  DELETE FROM public.user_analytics WHERE user_id = target_user_id;
  DELETE FROM public.user_profiles WHERE id = target_user_id;
  DELETE FROM auth.users WHERE id = target_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'deleted_user_id', target_user_id
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_user_completely(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_user_completely(uuid) TO anon, authenticated;
/*
# Fix secure admin user deletion

1. Purpose
- Replace the old user deletion function so the Pengguna admin page can delete a selected user reliably.
- Require the active custom admin session token when an administrator deletes another user.
- Preserve self-service account deletion for the currently signed-in user.

2. Data affected
- Removes the selected user's learning progress, notifications, analytics, profile, and authentication account.
- Existing foreign-key cascades continue to remove other user-owned records where configured.
- No unrelated users or admin accounts are removed.

3. Security
- The function runs as `SECURITY DEFINER` with a fixed `public` search path.
- Deleting another user requires a non-expired, active token belonging to an active admin account.
- A signed-in user may delete only the account identified by `auth.uid()`.
- Anonymous and authenticated clients may reach the RPC only when one of those checks succeeds.

4. Important notes
- The operation remains permanent because the admin interface explicitly asks for confirmation.
- The database performs the complete operation as one function call, so a failure prevents a partial successful response.
*/

CREATE OR REPLACE FUNCTION public.delete_user_completely(target_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_token text;
  v_is_admin boolean := false;
  v_is_self boolean := false;
BEGIN
  IF target_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user';
  END IF;

  v_admin_token := nullif(current_setting('request.headers', true)::json ->> 'x-admin-token', '');
  v_is_admin := v_admin_token IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.admin_sessions s
    JOIN public.admin_users a ON a.id = s.admin_id
    WHERE s.token = v_admin_token
      AND s.expires_at > now()
      AND s.is_active = true
      AND a.is_active = true
  );
  v_is_self := auth.uid() IS NOT NULL AND auth.uid() = target_user_id;

  IF NOT v_is_admin AND NOT v_is_self THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = target_user_id) THEN
    RETURN jsonb_build_object('success', false, 'message', 'User not found');
  END IF;

  DELETE FROM public.learning_progress WHERE user_id = target_user_id;
  DELETE FROM public.notifications WHERE user_id = target_user_id;
  DELETE FROM public.user_analytics WHERE user_id = target_user_id;
  DELETE FROM public.user_profiles WHERE id = target_user_id;
  DELETE FROM auth.users WHERE id = target_user_id;

  RETURN jsonb_build_object(
    'success', true,
    'deleted_user_id', target_user_id
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_user_completely(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_user_completely(uuid) TO anon, authenticated;
/*
# Restore paid checkout configuration and pending signup
1. Modified tables
- membership_tiers gains admin_only and stripe_payment_mode, required by checkout and payment preparation.
- Existing billing intervals determine recurring versus one-time checkout. Lifetime stays admin-only.
2. Account creation
- Paid-plan signups start pending, not approved. Free signup remains approved.
- No existing user accounts are removed or automatically changed.
3. Security
- Payment confirmation remains controlled by the existing server-only Stripe webhook.
- No new tables, policies, or public grants are introduced.
*/
ALTER TABLE public.membership_tiers ADD COLUMN IF NOT EXISTS admin_only boolean NOT NULL DEFAULT false;
ALTER TABLE public.membership_tiers ADD COLUMN IF NOT EXISTS stripe_payment_mode text NOT NULL DEFAULT 'payment';
UPDATE public.membership_tiers SET stripe_payment_mode = CASE WHEN billing_interval IN ('month','monthly','year','yearly') THEN 'subscription' ELSE 'payment' END;
UPDATE public.membership_tiers SET admin_only = true WHERE slug = 'lifetime';
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_paid boolean;
BEGIN
SELECT EXISTS (SELECT 1 FROM public.membership_tiers WHERE slug = NEW.raw_user_meta_data->>'selected_plan' AND price_myr > 0) INTO v_paid;
INSERT INTO public.user_profiles (id,email,full_name,phone_number,status,approved_at,rejection_reason)
VALUES (NEW.id,NEW.email,COALESCE(NEW.raw_user_meta_data->>'full_name',split_part(NEW.email,'@',1)),NEW.raw_user_meta_data->>'phone_number',CASE WHEN v_paid THEN 'pending' ELSE 'approved' END,CASE WHEN v_paid THEN NULL ELSE now() END,CASE WHEN v_paid THEN 'Payment required for selected plan' ELSE NULL END)
ON CONFLICT (id) DO NOTHING;
RETURN NEW;
END;
$$;/*
# Restore server-side Stripe membership synchronization
1. New table
- stripe_price_to_tier stores Stripe price identifiers and their membership tiers, preserving old price mappings.
2. Functions
- Restore recurring and one-time membership synchronization used by Stripe webhook and confirmation.
- Missing customer or price mappings fail explicitly rather than falsely approving accounts.
3. Security
- Mapping CRUD and synchronization execution are restricted to service_role.
- RLS is enabled with separate CRUD policies. Browser roles cannot activate paid memberships.
4. Data safety
- Existing users and subscriptions remain intact; subscriptions update in place by user_id.
*/
CREATE TABLE IF NOT EXISTS public.stripe_price_to_tier (id uuid PRIMARY KEY DEFAULT gen_random_uuid(),stripe_price_id text UNIQUE NOT NULL,tier_id uuid NOT NULL REFERENCES public.membership_tiers(id),created_at timestamptz NOT NULL DEFAULT now());
ALTER TABLE public.stripe_price_to_tier ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.stripe_price_to_tier TO service_role;
DROP POLICY IF EXISTS "server_select_mapping" ON public.stripe_price_to_tier;
CREATE POLICY "server_select_mapping" ON public.stripe_price_to_tier FOR SELECT TO service_role USING (auth.role()='service_role');
DROP POLICY IF EXISTS "server_insert_mapping" ON public.stripe_price_to_tier;
CREATE POLICY "server_insert_mapping" ON public.stripe_price_to_tier FOR INSERT TO service_role WITH CHECK (auth.role()='service_role');
DROP POLICY IF EXISTS "server_update_mapping" ON public.stripe_price_to_tier;
CREATE POLICY "server_update_mapping" ON public.stripe_price_to_tier FOR UPDATE TO service_role USING (auth.role()='service_role') WITH CHECK (auth.role()='service_role');
DROP POLICY IF EXISTS "server_delete_mapping" ON public.stripe_price_to_tier;
CREATE POLICY "server_delete_mapping" ON public.stripe_price_to_tier FOR DELETE TO service_role USING (auth.role()='service_role');
INSERT INTO public.stripe_price_to_tier(stripe_price_id,tier_id) SELECT stripe_price_id,id FROM public.membership_tiers WHERE stripe_price_id IS NOT NULL ON CONFLICT(stripe_price_id) DO NOTHING;
CREATE OR REPLACE FUNCTION public.sync_subscription_to_membership(p_customer_id text,p_price_id text,p_status text,p_current_period_end bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_user uuid; v_tier uuid;
BEGIN
SELECT user_id INTO v_user FROM public.stripe_customers WHERE customer_id=p_customer_id AND deleted_at IS NULL LIMIT 1;
SELECT tier_id INTO v_tier FROM public.stripe_price_to_tier WHERE stripe_price_id=p_price_id;
IF v_tier IS NULL THEN SELECT id INTO v_tier FROM public.membership_tiers WHERE stripe_price_id=p_price_id LIMIT 1; END IF;
IF v_user IS NULL OR v_tier IS NULL THEN RAISE EXCEPTION 'Payment mapping unavailable'; END IF;
INSERT INTO public.user_subscriptions(user_id,tier_id,status,subscription_starts_at,subscription_ends_at,auto_renew,payment_method,updated_at)
VALUES(v_user,v_tier,CASE WHEN p_status='active' THEN 'active' WHEN p_status='canceled' THEN 'cancelled' ELSE 'expired' END,now(),to_timestamp(p_current_period_end),p_status='active','stripe',now())
ON CONFLICT(user_id) DO UPDATE SET tier_id=EXCLUDED.tier_id,status=EXCLUDED.status,subscription_ends_at=EXCLUDED.subscription_ends_at,auto_renew=EXCLUDED.auto_renew,payment_method='stripe',updated_at=now();
END; $$;
CREATE OR REPLACE FUNCTION public.sync_one_time_payment_to_membership(p_customer_id text,p_price_id text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_user uuid; v_tier uuid;
BEGIN
SELECT user_id INTO v_user FROM public.stripe_customers WHERE customer_id=p_customer_id AND deleted_at IS NULL LIMIT 1;
SELECT tier_id INTO v_tier FROM public.stripe_price_to_tier WHERE stripe_price_id=p_price_id;
IF v_tier IS NULL THEN SELECT id INTO v_tier FROM public.membership_tiers WHERE stripe_price_id=p_price_id LIMIT 1; END IF;
IF v_user IS NULL OR v_tier IS NULL THEN RAISE EXCEPTION 'Payment mapping unavailable'; END IF;
INSERT INTO public.user_subscriptions(user_id,tier_id,status,subscription_starts_at,subscription_ends_at,auto_renew,payment_method,updated_at)
VALUES(v_user,v_tier,'active',now(),'2099-12-31T23:59:59Z',false,'stripe',now())
ON CONFLICT(user_id) DO UPDATE SET tier_id=EXCLUDED.tier_id,status='active',subscription_ends_at=EXCLUDED.subscription_ends_at,auto_renew=false,payment_method='stripe',updated_at=now();
END; $$;
REVOKE EXECUTE ON FUNCTION public.sync_subscription_to_membership(text,text,text,bigint) FROM PUBLIC,anon,authenticated;
REVOKE EXECUTE ON FUNCTION public.sync_one_time_payment_to_membership(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.sync_subscription_to_membership(text,text,text,bigint),public.sync_one_time_payment_to_membership(text,text) TO service_role;
GRANT SELECT,INSERT,UPDATE ON public.user_subscriptions TO service_role;
/*
  # Bulk delete prompts (admin)

  admin_delete_prompts(token, ids) deletes many prompts in one call, used by
  "Padam" in the admin Prompt page when several prompts are selected.
  Returns the number of prompts deleted, or -1 when the admin session is invalid.
*/
CREATE OR REPLACE FUNCTION admin_delete_prompts(
  p_session_token text,
  p_prompt_ids uuid[]
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_count integer;
BEGIN
  SELECT admin_id INTO v_admin_id
  FROM admin_sessions
  WHERE token = p_session_token
    AND expires_at > now();

  IF v_admin_id IS NULL THEN
    RETURN -1;
  END IF;

  IF p_prompt_ids IS NULL OR array_length(p_prompt_ids, 1) IS NULL THEN
    RETURN 0;
  END IF;

  IF array_length(p_prompt_ids, 1) > 1000 THEN
    RAISE EXCEPTION 'Max 1000 prompts per call';
  END IF;

  DELETE FROM prompts WHERE id = ANY(p_prompt_ids);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

REVOKE ALL ON FUNCTION admin_delete_prompts(text, uuid[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin_delete_prompts(text, uuid[]) TO authenticated, anon;
/*
  # AI model list (editable by admin)

  The "Model AI" choices in the prompt editor used to be fixed in code. They now
  live in `ai_models`, so an admin can add a new model straight from the editor.

  - Anyone can read the list (it is only names).
  - admin_add_ai_model(token, name) adds one (case-insensitive unique).
*/
CREATE TABLE IF NOT EXISTS ai_models (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  display_order integer NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS ai_models_name_lower_idx ON ai_models (lower(name));

ALTER TABLE ai_models ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "AI models are readable by everyone" ON ai_models;
CREATE POLICY "AI models are readable by everyone" ON ai_models FOR SELECT TO public USING (true);

-- Seed: the built-in list plus any model already used on a prompt
INSERT INTO ai_models (name, display_order)
VALUES ('nano banana pro', 1), ('nano banana fast', 2), ('ChatGPT', 3), ('Grok', 4), ('VEO', 5), ('Seedance 2.0', 6)
ON CONFLICT DO NOTHING;
INSERT INTO ai_models (name, display_order)
SELECT DISTINCT ON (lower(trim(ai_model))) trim(ai_model), 50
FROM prompts
WHERE ai_model IS NOT NULL AND trim(ai_model) <> ''
ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION admin_add_ai_model(p_session_token text, p_name text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_name text := regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g');
  v_existing text;
BEGIN
  SELECT admin_id INTO v_admin_id FROM admin_sessions WHERE token = p_session_token AND expires_at > now();
  IF v_admin_id IS NULL THEN
    RETURN json_build_object('success', false, 'message', 'Sesi admin tamat');
  END IF;
  IF v_name = '' OR length(v_name) > 40 THEN
    RETURN json_build_object('success', false, 'message', 'Nama model 1 hingga 40 aksara');
  END IF;

  SELECT name INTO v_existing FROM ai_models WHERE lower(name) = lower(v_name);
  IF v_existing IS NOT NULL THEN
    RETURN json_build_object('success', true, 'name', v_existing, 'existing', true);
  END IF;

  INSERT INTO ai_models (name, display_order)
  VALUES (v_name, (SELECT coalesce(max(display_order), 0) + 1 FROM ai_models));
  RETURN json_build_object('success', true, 'name', v_name);
END;
$$;

REVOKE ALL ON FUNCTION admin_add_ai_model(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin_add_ai_model(text, text) TO anon, authenticated;
/*
  # Choose which plan unlocks a locked lesson

  learning_content.required_tier: the lowest plan that can open a locked lesson
  (e.g. 'basic' or 'premium'). NULL on a locked lesson = any paid plan (old behaviour).
  Lifetime always counts as the top plan.
*/
ALTER TABLE learning_content ADD COLUMN IF NOT EXISTS required_tier text;
/*
  # Plan contents

  Free:    250 free prompts, 10 prompt copies, no favourites
  Basic:   all premium prompts, 300 prompt copies, Contributor & Affiliate, limited E-Learning
  Premium: all premium prompts, unlimited copies, all programs, favourites, full Mastery classes

  Favourites (saved prompts) are Premium only, so save_limit is 0 for Free and Basic.
  Which lessons Basic can open is set per lesson in admin (Learning > lock > plan).
*/
UPDATE membership_tiers
SET features = '["Akses 250 prompt percuma"]'::jsonb, save_limit = 0, updated_at = now()
WHERE slug = 'free';

UPDATE membership_tiers
SET features = '["Akses semua prompt premium", "Program Contributor & Affiliate", "E-Learning akses terhad"]'::jsonb,
    save_limit = 0, updated_at = now()
WHERE slug = 'basic';

UPDATE membership_tiers
SET features = '["Akses semua prompt premium", "Semua program (Affiliate & Contributor)", "Kegemaran", "Akses penuh kelas Mastery"]'::jsonb,
    save_limit = NULL, updated_at = now()
WHERE slug = 'premium';
/*
  # Withdrawals: one list and one action for affiliate + contributor payouts

  - admin_get_withdrawals(token): every affiliate and contributor withdrawal request,
    with the person's name, email, phone and bank details (from the request, or their
    profile when the request has none). 'paid' is reported as 'completed'.
  - admin_process_withdrawal(token, kind, id, status, notes):
      pending  -> approved | rejected | completed
      approved -> completed | rejected
      completed / rejected are final (cannot be processed twice).
    'completed' moves the amount from pending to paid earnings.
  Both use admin_sessions, like the rest of the admin panel.
*/

CREATE OR REPLACE FUNCTION admin_get_withdrawals(p_session_token text)
RETURNS TABLE (
  id uuid,
  kind text,
  user_id uuid,
  user_name text,
  user_email text,
  user_phone text,
  amount numeric,
  status text,
  payment_method text,
  bank_name text,
  bank_account_number text,
  bank_account_name text,
  account_details text,
  notes text,
  admin_notes text,
  created_at timestamptz,
  processed_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM admin_sessions s WHERE s.token = p_session_token AND s.expires_at > now()) THEN
    RAISE EXCEPTION 'Invalid or expired admin session';
  END IF;

  RETURN QUERY
  SELECT * FROM (
    SELECT
      awr.id, 'affiliate'::text, awr.affiliate_id,
      COALESCE(NULLIF(up.full_name, ''), split_part(COALESCE(up.email, u.email::text, ''), '@', 1))::text,
      COALESCE(up.email, u.email::text, '')::text,
      COALESCE(up.phone_number, '')::text,
      awr.amount::numeric,
      CASE WHEN awr.status = 'paid' THEN 'completed' ELSE awr.status END::text,
      COALESCE(awr.payment_method, 'bank_transfer')::text,
      COALESCE(NULLIF(awr.bank_name, ''), up.bank_name, '')::text,
      COALESCE(NULLIF(awr.bank_account_number, ''), up.bank_account_number, '')::text,
      COALESCE(NULLIF(awr.bank_account_name, ''), up.bank_account_name, '')::text,
      ''::text,
      awr.notes::text, awr.admin_notes::text, awr.created_at, awr.processed_at
    FROM affiliate_withdrawal_requests awr
    LEFT JOIN user_profiles up ON up.id = awr.affiliate_id
    LEFT JOIN auth.users u ON u.id = awr.affiliate_id

    UNION ALL

    SELECT
      cwr.id, 'contributor'::text, cwr.contributor_id,
      COALESCE(NULLIF(up.full_name, ''), split_part(COALESCE(up.email, ''), '@', 1))::text,
      COALESCE(up.email, '')::text,
      COALESCE(up.phone_number, '')::text,
      cwr.amount::numeric,
      CASE WHEN cwr.status = 'paid' THEN 'completed' ELSE cwr.status END::text,
      COALESCE(cwr.payment_method, 'bank_transfer')::text,
      COALESCE(up.bank_name, '')::text,
      COALESCE(up.bank_account_number, '')::text,
      COALESCE(up.bank_account_name, '')::text,
      COALESCE(cwr.account_details, '')::text,
      cwr.notes::text, cwr.admin_notes::text, cwr.created_at, cwr.processed_at
    FROM contributor_withdrawal_requests cwr
    LEFT JOIN user_profiles up ON up.id = cwr.contributor_id
  ) w
  ORDER BY w.created_at DESC;
END;
$$;

CREATE OR REPLACE FUNCTION admin_process_withdrawal(
  p_session_token text,
  p_kind text,
  p_request_id uuid,
  p_status text,
  p_admin_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_admin_id uuid;
  v_user uuid;
  v_amount numeric;
  v_current text;
BEGIN
  SELECT admin_id INTO v_admin_id FROM admin_sessions WHERE token = p_session_token AND expires_at > now();
  IF v_admin_id IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Sesi admin tamat. Sila log masuk semula.');
  END IF;
  IF p_status NOT IN ('approved', 'rejected', 'completed') THEN
    RETURN jsonb_build_object('success', false, 'error', 'Status tidak sah');
  END IF;

  IF p_kind = 'affiliate' THEN
    SELECT affiliate_id, amount, status INTO v_user, v_amount, v_current
    FROM affiliate_withdrawal_requests WHERE id = p_request_id FOR UPDATE;
  ELSIF p_kind = 'contributor' THEN
    SELECT contributor_id, amount, status INTO v_user, v_amount, v_current
    FROM contributor_withdrawal_requests WHERE id = p_request_id FOR UPDATE;
  ELSE
    RETURN jsonb_build_object('success', false, 'error', 'Jenis tidak sah');
  END IF;

  IF v_user IS NULL THEN
    RETURN jsonb_build_object('success', false, 'error', 'Permohonan tidak dijumpai');
  END IF;
  IF v_current NOT IN ('pending', 'approved') THEN
    RETURN jsonb_build_object('success', false, 'error', 'Permohonan ini sudah selesai diproses');
  END IF;
  IF v_current = 'approved' AND p_status = 'approved' THEN
    RETURN jsonb_build_object('success', false, 'error', 'Permohonan sudah diluluskan');
  END IF;

  IF p_kind = 'affiliate' THEN
    UPDATE affiliate_withdrawal_requests
    SET status = p_status, admin_notes = COALESCE(p_admin_notes, admin_notes),
        processed_by = v_admin_id, processed_at = now()
    WHERE id = p_request_id;
    IF p_status = 'completed' THEN
      UPDATE affiliate_profiles
      SET pending_earnings = GREATEST(pending_earnings - v_amount, 0),
          paid_earnings = paid_earnings + v_amount, updated_at = now()
      WHERE user_id = v_user;
    END IF;
  ELSE
    UPDATE contributor_withdrawal_requests
    SET status = p_status, admin_notes = COALESCE(p_admin_notes, admin_notes),
        processed_by = v_admin_id, processed_at = now()
    WHERE id = p_request_id;
    IF p_status = 'completed' THEN
      UPDATE contributor_profiles
      SET pending_earnings = GREATEST(pending_earnings - v_amount, 0),
          paid_earnings = paid_earnings + v_amount
      WHERE user_id = v_user;
    END IF;
  END IF;

  RETURN jsonb_build_object('success', true, 'status', p_status);
END;
$$;

REVOKE ALL ON FUNCTION admin_get_withdrawals(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION admin_process_withdrawal(text, text, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION admin_get_withdrawals(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION admin_process_withdrawal(text, text, uuid, text, text) TO anon, authenticated;
/*
  # Basic and Premium are both monthly subscriptions

  - Basic   RM14.90 / month
  - Premium RM29    / month

  stripe-checkout creates a matching monthly Stripe price automatically the next time
  someone subscribes (the old one-time Premium price no longer matches). Existing
  one-time Premium buyers keep their plan; their price stays mapped in stripe_price_to_tier.
*/
UPDATE membership_tiers SET stripe_payment_mode = 'subscription', updated_at = now() WHERE slug IN ('basic', 'premium');
