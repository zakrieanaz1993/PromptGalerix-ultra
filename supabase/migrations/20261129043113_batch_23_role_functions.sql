-- Batch 23 part 6: Role and admin functions (corrected to use admin_sessions.token)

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
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  UPDATE contributor_submissions SET status = p_status, reviewed_by = v_admin_id, reviewed_at = now(), admin_notes = p_review_notes, earnings_amount = p_earnings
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
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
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
    INSERT INTO affiliate_referrals (referrer_id, referred_user_id, referral_code, status)
    VALUES (v_affiliate_id, p_new_user_id, p_referral_code, 'active')
    ON CONFLICT DO NOTHING;
  END IF;
END;
$$;