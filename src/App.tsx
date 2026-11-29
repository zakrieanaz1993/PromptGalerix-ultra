import { useState, useEffect, useRef } from 'react';
import { useNavigate, useSearchParams, Outlet, useLocation } from 'react-router-dom';
import { BottomNavBar } from './components/BottomNavBar';
import { Home } from './pages/Home';
import { Learning } from './pages/Learning';
import { SearchPage } from './pages/SearchPage';
import { Events } from './pages/Events';
import { ProTools } from './pages/ProTools';
import { Profile } from './pages/Profile';
import { InstallPrompt } from './components/InstallPrompt';
import { DesktopSidebar, useSidebarCollapsed } from './components/DesktopSidebar';
import { SearchModal } from './components/SearchModal';
import { ThemeAutoToast } from './components/ThemeAutoToast';
import { useAuth } from './contexts/AuthContext';
import { langSwitch } from './lib/i18n';

type TabType = 'learning' | 'search' | 'home' | 'events' | 'pro' | 'profile';

function App() {
  const [activeTab, setActiveTab] = useState<TabType>(() => (langSwitch?.tab as TabType) || 'home');
  useEffect(() => { try { sessionStorage.setItem('pg_tab', activeTab); } catch { /* ignore */ } }, [activeTab]);
  const navigate = useNavigate();
  const location = useLocation();
  const [searchParams] = useSearchParams();
  const { user } = useAuth();
  const mainRef = useRef<HTMLElement>(null);
  const [sidebarCollapsed, setSidebarCollapsed] = useSidebarCollapsed();

  const isSubPage = location.pathname !== '/';
  // Full-screen pages without the desktop sidebar
  const isAuthPage = /^\/(login|register)\/?$/.test(location.pathname);
  // Guests on Home see the full-width sales page
  const isLanding = !user && !isSubPage && activeTab === 'home';
  const hideChrome = isAuthPage || isLanding;

  useEffect(() => {
    const promptId = searchParams.get('prompt');
    if (promptId) {
      navigate(`/prompt/${promptId}`, { replace: true });
    }
  }, [searchParams, navigate]);

  const handleTabChange = (tab: TabType) => {
    if ((tab === 'profile' || tab === 'learning' || tab === 'events') && !user) {
      navigate('/login');
      return;
    }
    if (isSubPage) {
      navigate('/');
    }
    setActiveTab(tab);
    // scroll to top so nav reappears on tab switch
    setTimeout(() => {
      mainRef.current?.scrollTo({ top: 0, behavior: 'smooth' });
    }, 0);
  };

  const isDark = true;

  return (
    <div className={`h-screen overflow-hidden flex !bg-gray-50 ${isDark ? 'bg-gray-950' : 'bg-gradient-to-br from-gray-50 via-blue-50 to-cyan-50'}`}>
      {!hideChrome && (
        <DesktopSidebar
          activeTab={activeTab}
          onTabChange={handleTabChange}
          collapsed={sidebarCollapsed}
          onCollapsedChange={setSidebarCollapsed}
        />
      )}

      <div className="flex-1 min-w-0 flex flex-col h-screen overflow-hidden">
        {isSubPage && (
          <main className="flex-1 overflow-y-auto overflow-x-hidden">
            <Outlet />
          </main>
        )}

        <main
          ref={mainRef}
          className={`flex-1 overflow-y-auto overflow-x-hidden ${isLanding ? '' : 'pb-28 lg:pb-8'}`}
          style={isSubPage ? { display: 'none' } : undefined}
        >
          {activeTab === 'home' && <Home />}
          {activeTab === 'learning' && <Learning />}
          {activeTab === 'search' && <SearchPage />}
          {activeTab === 'events' && <Events />}
          {activeTab === 'pro' && <ProTools />}
          {activeTab === 'profile' && <Profile />}
        </main>
      </div>

      {(!isSubPage || location.pathname.startsWith('/my-favorites')) && !isLanding && (
        <div className="lg:hidden">
          <BottomNavBar activeTab={activeTab} onTabChange={handleTabChange} scrollContainerRef={mainRef} />
        </div>
      )}

      <SearchModal onGoHome={() => { if (isSubPage) navigate('/'); setActiveTab('home'); }} />

      <ThemeAutoToast />
      <InstallPrompt />
    </div>
  );
}

export default App;
