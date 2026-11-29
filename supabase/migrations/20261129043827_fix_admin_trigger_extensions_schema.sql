DROP TRIGGER IF EXISTS on_admin_user_created ON admin_users;
DROP FUNCTION IF EXISTS sync_new_admin_to_auth() CASCADE;
DROP FUNCTION IF EXISTS create_auth_user_for_admin(uuid, text) CASCADE;

CREATE OR REPLACE FUNCTION public.create_auth_user_for_admin(admin_uuid uuid, admin_username text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, extensions
AS $$
DECLARE
  auth_user_email text;
  temp_password text;
BEGIN
  auth_user_email := 'admin-' || admin_uuid::text || '@system.local';
  temp_password := md5(random()::text || clock_timestamp()::text);

  IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = admin_uuid) THEN
    INSERT INTO auth.users (
      id, instance_id, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at, role, aud
    ) VALUES (
      admin_uuid, '00000000-0000-0000-0000-000000000000',
      auth_user_email, extensions.crypt(temp_password, extensions.gen_salt('bf')), NOW(),
      jsonb_build_object('provider', 'email', 'providers', ARRAY['email'], 'admin_id', admin_uuid::text, 'is_admin', true),
      jsonb_build_object('username', admin_username, 'is_admin', true),
      NOW(), NOW(), 'authenticated', 'authenticated'
    );

    INSERT INTO auth.identities (
      provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at
    ) VALUES (
      admin_uuid::text, admin_uuid,
      jsonb_build_object('sub', admin_uuid::text, 'email', auth_user_email, 'email_verified', true),
      'email', NOW(), NOW(), NOW()
    );
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.sync_new_admin_to_auth()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth, extensions
AS $$
BEGIN
  PERFORM public.create_auth_user_for_admin(NEW.id, NEW.username);
  RETURN NEW;
END;
$$;

CREATE TRIGGER on_admin_user_created
  AFTER INSERT ON admin_users
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_new_admin_to_auth();
