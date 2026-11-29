import { Link } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';

export function HomePage() {
  const { user } = useAuth();
  const { subscription } = useSubscription(user?.id);

  return (
    <main className="min-h-[calc(100vh-4rem)]">
      {/* Hero */}
      <section className="relative overflow-hidden pt-24 pb-32 px-6">
        <div className="absolute inset-0 bg-grid-pattern bg-grid opacity-100 pointer-events-none" />
        <div className="absolute top-0 left-1/2 -translate-x-1/2 w-[600px] h-[300px] rounded-full bg-brand-600/10 blur-[100px] pointer-events-none" />

        <div className="relative max-w-4xl mx-auto text-center">
          <div className="inline-flex items-center gap-2 px-4 py-2 rounded-full text-xs font-medium border border-brand-500/30 bg-brand-500/10 text-brand-300 mb-8">
            <span className="w-1.5 h-1.5 rounded-full bg-brand-400 animate-pulse" />
            AI-powered prompt engineering
          </div>

          <h1 className="text-5xl sm:text-6xl lg:text-7xl font-bold tracking-tight text-white leading-[1.1] mb-6">
            Craft perfect prompts
            <span className="block gradient-text">effortlessly</span>
          </h1>

          <p className="text-lg text-gray-400 max-w-2xl mx-auto leading-relaxed mb-10">
            PromptGalerix gives you a curated galaxy of AI prompt templates and
            tools — from beginner essentials to advanced engineering workflows.
          </p>

          <div className="flex flex-col sm:flex-row gap-4 justify-center">
            {subscription ? (
              <div className="flex items-center gap-2 px-6 py-3 rounded-xl border border-brand-500/40 text-brand-300 bg-brand-500/10 font-medium">
                <svg className="w-5 h-5" fill="none" viewBox="0 0 24 24" stroke="currentColor">
                  <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M9 12l2 2 4-4m6 2a9 9 0 11-18 0 9 9 0 0118 0z" />
                </svg>
                Active: {subscription.planName}
              </div>
            ) : (
              <Link
                to="/pricing"
                className="px-8 py-3.5 rounded-xl bg-gradient-to-r from-brand-600 to-blue-600 hover:from-brand-500 hover:to-blue-500 text-white font-semibold shadow-lg shadow-brand-600/30 hover:shadow-brand-500/40 transition-all duration-200"
              >
                View pricing
              </Link>
            )}
            {!user && (
              <Link
                to="/auth"
                className="px-8 py-3.5 rounded-xl border border-white/10 hover:border-white/20 text-gray-300 hover:text-white font-medium glass transition-all duration-200"
              >
                Sign in
              </Link>
            )}
          </div>
        </div>
      </section>

      {/* Features */}
      <section className="py-20 px-6">
        <div className="max-w-6xl mx-auto grid grid-cols-1 sm:grid-cols-3 gap-6">
          {[
            { icon: '⚡', title: 'Lightning Fast', desc: 'Generate optimized prompts in seconds with battle-tested templates.' },
            { icon: '🎯', title: 'Precision Tuned', desc: 'Templates crafted for every major AI model and use case.' },
            { icon: '🛸', title: 'Always Evolving', desc: 'New prompts and features added regularly as AI evolves.' },
          ].map((f) => (
            <div key={f.title} className="glass rounded-2xl p-6 glass-hover">
              <div className="text-3xl mb-4">{f.icon}</div>
              <h3 className="font-semibold text-white mb-2">{f.title}</h3>
              <p className="text-sm text-gray-400 leading-relaxed">{f.desc}</p>
            </div>
          ))}
        </div>
      </section>
    </main>
  );
}