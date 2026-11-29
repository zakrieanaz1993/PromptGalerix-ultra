-- Batch 23 part 4: Token functions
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