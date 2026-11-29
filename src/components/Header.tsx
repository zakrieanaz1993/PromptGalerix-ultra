import { Link, useNavigate } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';

export function Header() {
  const { user, signOut } = useAuth();
  const { subscription } = useSubscription(user?.id);
  const navigate = useNavigate();

  const handleSignOut = async () => {
    await signOut();
    navigate('/');
  };

  return (
    <header className="sticky top-0 z-50 border-b border-white/[0.06] glass">
      <div className="max-w-6xl mx-auto px-6 h-16 flex items-center justify-between">
        <Link to="/" className="flex items-center gap-2 group">
          <div className="w-8 h-8 rounded-lg bg-gradient-to-br from-brand-500 to-blue-500 flex items-center justify-center text-white text-sm font-bold shadow-lg shadow-brand-500/25">
            PG
          </div>
          <span className="font-semibold text-white">PromptGalerix</span>
        </Link>

        <nav className="flex items-center gap-4">
          {user && subscription && (
            <span className="hidden sm:flex items-center gap-1.5 text-xs font-medium px-3 py-1.5 rounded-full bg-brand-500/15 border border-brand-500/25 text-brand-300">
              <span className="w-1.5 h-1.5 rounded-full bg-brand-400 animate-pulse" />
              {subscription.planName}
            </span>
          )}

          <Link
            to="/pricing"
            className="text-sm text-gray-400 hover:text-white transition-colors"
          >
            Pricing
          </Link>

          {user ? (
            <button
              onClick={handleSignOut}
              className="text-sm px-4 py-2 rounded-lg border border-white/10 text-gray-300 hover:text-white hover:border-white/20 transition-all"
            >
              Sign out
            </button>
          ) : (
            <Link
              to="/auth"
              className="text-sm px-4 py-2 rounded-lg bg-brand-600 hover:bg-brand-500 text-white font-medium transition-colors shadow-lg shadow-brand-600/25"
            >
              Sign in
            </Link>
          )}
        </nav>
      </div>
    </header>
  );
}