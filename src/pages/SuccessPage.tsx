import { useEffect, useState } from 'react';
import { Link, useSearchParams } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';

export function SuccessPage() {
  const [searchParams] = useSearchParams();
  const { user } = useAuth();
  const { subscription, loading } = useSubscription(user?.id);
  const [dots, setDots] = useState('');

  const sessionId = searchParams.get('session_id');

  useEffect(() => {
    if (loading) {
      const interval = setInterval(() => {
        setDots(d => d.length >= 3 ? '' : d + '.');
      }, 500);
      return () => clearInterval(interval);
    }
  }, [loading]);

  return (
    <main className="min-h-[calc(100vh-4rem)] flex items-center justify-center px-6 py-20">
      <div className="max-w-lg w-full text-center">
        {/* Glow */}
        <div className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-[400px] h-[400px] rounded-full bg-brand-600/10 blur-[120px] pointer-events-none" />

        <div className="relative glass rounded-3xl p-10">
          {/* Icon */}
          <div className="w-20 h-20 mx-auto mb-6 rounded-full bg-gradient-to-br from-brand-500 to-blue-500 flex items-center justify-center shadow-2xl shadow-brand-500/30">
            <svg className="w-10 h-10 text-white" fill="none" viewBox="0 0 24 24" stroke="currentColor">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M5 13l4 4L19 7" />
            </svg>
          </div>

          <h1 className="text-3xl font-bold text-white mb-3">You're all set!</h1>

          {loading ? (
            <p className="text-gray-400 mb-8">
              Activating your subscription{dots}
            </p>
          ) : subscription ? (
            <>
              <p className="text-gray-400 mb-2">
                Welcome to <span className="text-white font-medium">{subscription.planName}</span>.
              </p>
              <p className="text-sm text-gray-500 mb-8">
                Your subscription is now active. Start exploring all your features.
              </p>
            </>
          ) : (
            <>
              <p className="text-gray-400 mb-2">Your payment was successful.</p>
              <p className="text-sm text-gray-500 mb-8">
                Your subscription will be active shortly.
              </p>
            </>
          )}

          <div className="flex flex-col sm:flex-row gap-3">
            <Link
              to="/"
              className="flex-1 py-3 rounded-xl bg-gradient-to-r from-brand-600 to-blue-600 hover:from-brand-500 hover:to-blue-500 text-white font-semibold text-sm transition-all duration-200 shadow-lg shadow-brand-600/25"
            >
              Go to dashboard
            </Link>
            <Link
              to="/pricing"
              className="flex-1 py-3 rounded-xl border border-white/10 hover:border-white/20 text-gray-300 hover:text-white text-sm font-medium transition-all duration-200"
            >
              View pricing
            </Link>
          </div>

          {sessionId && (
            <p className="text-xs text-gray-700 mt-6 font-mono">
              {sessionId.slice(0, 24)}…
            </p>
          )}
        </div>
      </div>
    </main>
  );
}