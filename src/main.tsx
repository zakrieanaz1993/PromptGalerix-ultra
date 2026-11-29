import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { BrowserRouter, Routes, Route, Navigate } from 'react-router-dom';
import App from './App.tsx';
import { ProtectedRoute } from './components/ProtectedRoute.tsx';
import { RoleProtectedRoute } from './components/RoleProtectedRoute.tsx';
import { AuthProvider } from './contexts/AuthContext.tsx';
import { AdminLogin } from './pages/AdminLogin.tsx';
import { AdminDashboard } from './pages/AdminDashboard.tsx';
import { AdminProfile } from './pages/AdminProfile.tsx';
import { AdminSettings } from './pages/AdminSettings.tsx';
import { ContentManagement } from './pages/ContentManagement.tsx';
import { LearningManagement } from './pages/LearningManagement.tsx';
import { EventManagement } from './pages/EventManagement.tsx';
import { UserAnalytics } from './pages/UserAnalytics.tsx';
import { UserManagement } from './pages/UserManagement.tsx';
import { RoleManagement } from './pages/RoleManagement.tsx';
import AdminAffiliateMonitor from './pages/AdminAffiliateMonitor.tsx';
import AdminContributorMonitor from './pages/AdminContributorMonitor.tsx';
import AdminWithdrawalManagement from './pages/AdminWithdrawalManagement.tsx';
import { ProToolsManagement } from './pages/ProToolsManagement.tsx';
import { AdminTokenMonitor } from './pages/AdminTokenMonitor.tsx';
import { ProTools } from './pages/ProTools.tsx';
import { Login } from './pages/Login.tsx';
import { Register } from './pages/Register.tsx';
import { CheckoutSuccess } from './pages/CheckoutSuccess.tsx';
import { AccountSettings } from './pages/AccountSettings.tsx';
import { PromptDetail } from './pages/PromptDetail.tsx';
import { PromptQRView } from './pages/PromptQRView.tsx';
import Membership from './pages/Membership.tsx';
import AffiliateProgram from './pages/AffiliateProgram.tsx';
import MyFavorites from './pages/MyFavorites.tsx';
import MyVideoCourses from './pages/MyVideoCourses.tsx';
import ContributorHub from './pages/ContributorHub.tsx';
import { ContributorDashboard } from './pages/ContributorDashboard.tsx';
import { ContributorSubmissions } from './pages/ContributorSubmissions.tsx';
import { ContributorEarnings } from './pages/ContributorEarnings.tsx';
import { AffiliateDashboard } from './pages/AffiliateDashboard.tsx';
import { AffiliateReferrals } from './pages/AffiliateReferrals.tsx';
import { AffiliateEarnings } from './pages/AffiliateEarnings.tsx';
import './index.css';
import '@fontsource/caveat/700.css';
import { initTheme } from './lib/theme';
import { captureReferralFromUrl } from './lib/referral';
import { finishLangSwitch } from './lib/i18n';

initTheme();
captureReferralFromUrl();

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AuthProvider>
      <BrowserRouter>
        <Routes>
            <Route element={<App />}>
              <Route path="/" element={null} />
              <Route path="/prompt/:id" element={<PromptDetail />} />
              <Route path="/p/:id" element={<PromptQRView />} />
              <Route path="/login" element={<Login />} />
              <Route path="/register" element={<Register />} />
              <Route path="/settings" element={<AccountSettings />} />
              <Route path="/membership" element={<Membership />} />
              <Route path="/affiliate" element={<AffiliateProgram />} />
              <Route path="/my-gallerix" element={<MyFavorites />} />
              <Route path="/my-favorites" element={<MyFavorites />} />
              <Route path="/my-video-courses" element={<MyVideoCourses />} />
              <Route path="/contributor" element={<ContributorHub />} />
              <Route path="/pro-tools" element={<ProTools />} />
            </Route>

            <Route path="/checkout-success" element={<CheckoutSuccess />} />
            <Route path="/admin/login" element={<AdminLogin />} />
            <Route path="/admin/register" element={<Navigate to="/admin/login" replace />} />
            <Route
              path="/admin/dashboard"
              element={
                <ProtectedRoute>
                  <AdminDashboard />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/learning"
              element={
                <ProtectedRoute>
                  <LearningManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/content"
              element={
                <ProtectedRoute>
                  <ContentManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/events"
              element={
                <ProtectedRoute>
                  <EventManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/analytics"
              element={
                <ProtectedRoute>
                  <UserAnalytics />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/users"
              element={
                <ProtectedRoute>
                  <UserManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/roles"
              element={
                <ProtectedRoute>
                  <RoleManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/profile"
              element={
                <ProtectedRoute>
                  <AdminProfile />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/settings"
              element={
                <ProtectedRoute>
                  <AdminSettings />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/affiliate-monitor"
              element={
                <ProtectedRoute>
                  <AdminAffiliateMonitor />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/contributor-monitor"
              element={
                <ProtectedRoute>
                  <AdminContributorMonitor />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/withdrawals"
              element={
                <ProtectedRoute>
                  <AdminWithdrawalManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/pro-tools"
              element={
                <ProtectedRoute>
                  <ProToolsManagement />
                </ProtectedRoute>
              }
            />
            <Route
              path="/admin/tokens"
              element={
                <ProtectedRoute>
                  <AdminTokenMonitor />
                </ProtectedRoute>
              }
            />
            {/* Categories are now added from the prompt editor */}
            <Route path="/admin/categories" element={<Navigate to="/admin/content" replace />} />
            <Route path="/admin" element={<Navigate to="/admin/dashboard" replace />} />

            {/* Contributor Routes */}
            <Route
              path="/contributor/dashboard"
              element={
                <RoleProtectedRoute requiredRole="contributor">
                  <ContributorDashboard />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/contributor/submissions"
              element={
                <RoleProtectedRoute requiredRole="contributor">
                  <ContributorSubmissions />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/contributor/earnings"
              element={
                <RoleProtectedRoute requiredRole="contributor">
                  <ContributorEarnings />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/contributor/profile"
              element={
                <RoleProtectedRoute requiredRole="contributor">
                  <ContributorDashboard />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/contributor/settings"
              element={
                <RoleProtectedRoute requiredRole="contributor">
                  <ContributorDashboard />
                </RoleProtectedRoute>
              }
            />

            {/* Affiliate Routes */}
            <Route
              path="/affiliate/dashboard"
              element={
                <RoleProtectedRoute requiredRole="affiliate">
                  <AffiliateDashboard />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/affiliate/referrals"
              element={
                <RoleProtectedRoute requiredRole="affiliate">
                  <AffiliateReferrals />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/affiliate/earnings"
              element={
                <RoleProtectedRoute requiredRole="affiliate">
                  <AffiliateEarnings />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/affiliate/marketing"
              element={
                <RoleProtectedRoute requiredRole="affiliate">
                  <AffiliateDashboard />
                </RoleProtectedRoute>
              }
            />
            <Route
              path="/affiliate/settings"
              element={
                <RoleProtectedRoute requiredRole="affiliate">
                  <AffiliateDashboard />
                </RoleProtectedRoute>
              }
            />
        </Routes>
      </BrowserRouter>
    </AuthProvider>
  </StrictMode>
);

finishLangSwitch();
