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
