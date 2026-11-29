-- Batch 23 part 5: admin_update_pro_tool (corrected to use admin_sessions.token)
CREATE OR REPLACE FUNCTION admin_update_pro_tool(
  p_session_token text, p_tool_id uuid, p_updates jsonb
)
RETURNS jsonb
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
DECLARE v_admin_id uuid; v_result jsonb;
BEGIN
  SELECT au.id INTO v_admin_id FROM admin_sessions s JOIN admin_users au ON au.id = s.admin_id
  WHERE s.token = p_session_token AND s.expires_at > now() AND au.is_active = true;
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