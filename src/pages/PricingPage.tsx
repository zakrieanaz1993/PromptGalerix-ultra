import { useNavigate } from 'react-router-dom';
import { stripeProducts } from '../stripe-config';
import { PricingCard } from '../components/PricingCard';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';
import { useCheckout } from '../hooks/useCheckout';

export function PricingPage() {
  const { user } = useAuth();
  const { subscription } = useSubscription(user?.id);
  const { initiateCheckout, loadingPriceId, error } = useCheckout();
  const navigate = useNavigate();

  const handleSubscribe = (priceId: string, mode: 'subscription' | 'payment') => {
    if (!user) {
      navigate('/auth');
      return;
    }
    initiateCheckout({ priceId, mode });
  };

  return (
    <main className="min-h-[calc(100vh-4rem)] py-20 px-6">
      <div className="max-w-5xl mx-auto">
        {/* Header */}
        <div className="text-center mb-16">
          <h1 className="text-4xl sm:text-5xl font-bold text-white mb-4 tracking-tight">
            Simple,{' '}
            <span className="gradient-text">transparent</span> pricing
          </h1>
          <p className="text-gray-400 max-w-xl mx-auto leading-relaxed">
            Choose the plan that fits your workflow. Upgrade or cancel anytime.
          </p>
        </div>

        {/* Error */}
        {error && (
          <div className="max-w-md mx-auto mb-8 p-4 rounded-xl border border-red-500/30 bg-red-500/10 text-red-300 text-sm text-center">
            {error}
          </div>
        )}

        {/* Cards */}
        <div className="grid grid-cols-1 md:grid-cols-2 gap-8 max-w-3xl mx-auto">
          {stripeProducts.map((product) => (
            <PricingCard
              key={product.id}
              product={product}
              isLoading={loadingPriceId === product.priceId}
              isCurrentPlan={subscription?.priceId === product.priceId}
              isAuthenticated={!!user}
              onSubscribe={() => handleSubscribe(product.priceId, product.mode)}
            />
          ))}
        </div>

        {/* Footer note */}
        <p className="text-center text-xs text-gray-600 mt-12">
          All prices in Malaysian Ringgit (MYR). Subscriptions renew monthly. Cancel anytime.
        </p>
      </div>
    </main>
  );
}