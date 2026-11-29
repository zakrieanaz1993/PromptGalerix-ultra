-- Batch 23 part 7: Custom profile button update function
-- Note: custom_profile_buttons has no user_id column, uses title not label
CREATE OR REPLACE FUNCTION update_custom_profile_button(
  p_button_id uuid, p_label text DEFAULT NULL, p_url text DEFAULT NULL, p_icon text DEFAULT NULL, p_display_order integer DEFAULT NULL, p_is_active boolean DEFAULT NULL
)
RETURNS void
SECURITY DEFINER SET search_path = public LANGUAGE plpgsql AS $$
BEGIN
  UPDATE custom_profile_buttons SET
    title = COALESCE(p_label, title),
    url = COALESCE(p_url, url),
    icon_name = COALESCE(p_icon, icon_name),
    display_order = COALESCE(p_display_order, display_order),
    is_active = COALESCE(p_is_active, is_active),
    updated_at = now()
  WHERE id = p_button_id;
END;
$$;