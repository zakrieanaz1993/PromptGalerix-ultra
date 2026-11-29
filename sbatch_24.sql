/*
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
