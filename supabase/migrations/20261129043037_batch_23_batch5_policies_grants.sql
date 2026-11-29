-- Batch 23 part 3: Batch 5 policies and grants (tables already exist with different column names)
-- Existing schema differences:
--   contributor_submissions uses contributor_id (not user_id)
--   contributor_withdrawal_requests uses contributor_id (not user_id)
--   affiliate_withdrawal_requests uses affiliate_id (not user_id)
--   custom_profile_buttons has no user_id column (admin only)
--   affiliate_referrals uses referrer_id (not affiliate_id)
--   affiliate_commissions uses referrer_id (not affiliate_id)

-- Contributor profiles policies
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

-- Affiliate profiles policies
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

-- Role applications policies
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

-- Contributor submissions policies (uses contributor_id)
DROP POLICY IF EXISTS "Users can view their own submissions" ON contributor_submissions;
CREATE POLICY "Users can view their own submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (auth.uid() = contributor_id);
DROP POLICY IF EXISTS "Users can create submissions" ON contributor_submissions;
CREATE POLICY "Users can create submissions"
  ON contributor_submissions FOR INSERT TO authenticated WITH CHECK (auth.uid() = contributor_id);
DROP POLICY IF EXISTS "Admins can view all submissions" ON contributor_submissions;
CREATE POLICY "Admins can view all submissions"
  ON contributor_submissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Admins can update all submissions" ON contributor_submissions;
CREATE POLICY "Admins can update all submissions"
  ON contributor_submissions FOR UPDATE TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- Affiliate referrals policies (uses referrer_id)
DROP POLICY IF EXISTS "Users can view own referrals" ON affiliate_referrals;
CREATE POLICY "Users can view own referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (auth.uid() = referrer_id);
DROP POLICY IF EXISTS "Admins can view all referrals" ON affiliate_referrals;
CREATE POLICY "Admins can view all referrals"
  ON affiliate_referrals FOR SELECT TO authenticated USING (check_admin_session_from_headers());

-- Affiliate commissions policies (uses referrer_id)
DROP POLICY IF EXISTS "Users can view own commissions" ON affiliate_commissions;
CREATE POLICY "Users can view own commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (auth.uid() = referrer_id);
DROP POLICY IF EXISTS "Admins can view all commissions" ON affiliate_commissions;
CREATE POLICY "Admins can view all commissions"
  ON affiliate_commissions FOR SELECT TO authenticated USING (check_admin_session_from_headers());

-- Contributor withdrawal requests policies (uses contributor_id)
DROP POLICY IF EXISTS "Users can view own withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can view own withdrawal requests"
  ON contributor_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = contributor_id);
DROP POLICY IF EXISTS "Users can create withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Users can create withdrawal requests"
  ON contributor_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = contributor_id);
DROP POLICY IF EXISTS "Admins can manage withdrawal requests" ON contributor_withdrawal_requests;
CREATE POLICY "Admins can manage withdrawal requests"
  ON contributor_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- Affiliate withdrawal requests policies (uses affiliate_id)
DROP POLICY IF EXISTS "Users can view own affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can view own affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR SELECT TO authenticated USING (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Users can create affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Users can create affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR INSERT TO authenticated WITH CHECK (auth.uid() = affiliate_id);
DROP POLICY IF EXISTS "Admins can manage affiliate withdrawal requests" ON affiliate_withdrawal_requests;
CREATE POLICY "Admins can manage affiliate withdrawal requests"
  ON affiliate_withdrawal_requests FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- User roles policies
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

-- Custom profile buttons policies (no user_id column - admin only)
DROP POLICY IF EXISTS "Users can view own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can view own buttons"
  ON custom_profile_buttons FOR SELECT TO authenticated USING (check_admin_session_from_headers());
DROP POLICY IF EXISTS "Users can manage own buttons" ON custom_profile_buttons;
CREATE POLICY "Users can manage own buttons"
  ON custom_profile_buttons FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

-- Learning categories policies
DROP POLICY IF EXISTS "Anyone can view learning categories" ON learning_categories;
CREATE POLICY "Anyone can view learning categories"
  ON learning_categories FOR SELECT TO public USING (is_active = true);
DROP POLICY IF EXISTS "Admins can manage learning categories" ON learning_categories;
CREATE POLICY "Admins can manage learning categories"
  ON learning_categories FOR ALL TO authenticated
  USING (check_admin_session_from_headers()) WITH CHECK (check_admin_session_from_headers());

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