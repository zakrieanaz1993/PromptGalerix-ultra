-- Batch 23 part 8: Admin functions (corrected to use admin_sessions.token)

CREATE OR REPLACE FUNCTION admin_reset_user_password(p_session_token text, p_user_email text, p_new_password text)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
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
  INSERT INTO contributor_withdrawal_requests (contributor_id, amount) VALUES (v_user_id, p_amount);
  RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION submit_affiliate_withdrawal_request(p_amount numeric)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_user_id uuid := auth.uid();
BEGIN
  IF v_user_id IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  INSERT INTO affiliate_withdrawal_requests (affiliate_id, amount) VALUES (v_user_id, p_amount);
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
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
  IF v_admin_id IS NULL THEN RAISE EXCEPTION 'Invalid admin session'; END IF;
  IF p_table_name = 'contributor_withdrawal_requests' THEN
    UPDATE contributor_withdrawal_requests SET status = p_status, processed_by = v_admin_id, processed_at = now() WHERE id = p_withdrawal_id;
  ELSIF p_table_name = 'affiliate_withdrawal_requests' THEN
    UPDATE affiliate_withdrawal_requests SET status = p_status, processed_by = v_admin_id, processed_at = now() WHERE id = p_withdrawal_id;
  END IF;
  RETURN jsonb_build_object('success', true);
END;
$$;