import { StripeProduct } from '../stripe-config';

interface PricingCardProps {
  product: StripeProduct;
  isLoading: boolean;
  isCurrentPlan: boolean;
  isAuthenticated: boolean;
  onSubscribe: () => void;
}

export function PricingCard({
  product,
  isLoading,
  isCurrentPlan,
  isAuthenticated,
  onSubscribe,
}: PricingCardProps) {
  return (
    <div
      className={`relative rounded-2xl p-8 glass glass-hover flex flex-col ${
        product.popular
          ? 'ring-2 ring-brand-500/50 shadow-2xl shadow-brand-500/10'
          : ''
      }`}
    >
      {product.popular && (
        <div className="absolute -top-3.5 left-1/2 -translate-x-1/2">
          <span className="px-4 py-1.5 rounded-full text-xs font-semibold bg-gradient-to-r from-brand-500 to-blue-500 text-white shadow-lg">
            Most Popular
          </span>
        </div>
      )}

      <div className="mb-6">
        <h3 className="text-lg font-semibold text-white mb-1">{product.name}</h3>
        <p className="text-sm text-gray-400 leading-relaxed">{product.description}</p>
      </div>

      <div className="mb-8">
        <div className="flex items-baseline gap-2">
          <span className="text-sm text-gray-500 font-medium">MYR</span>
          <span className="text-5xl font-bold text-white">{product.price}</span>
          <span className="text-gray-400 text-sm">/month</span>
        </div>
      </div>

      <ul className="space-y-3 mb-8 flex-1">
        {product.features.map((feature) => (
          <li key={feature} className="flex items-start gap-3">
            <svg className="w-5 h-5 text-brand-400 flex-shrink-0 mt-0.5" fill="none" viewBox="0 0 24 24" stroke="currentColor">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M5 13l4 4L19 7" />
            </svg>
            <span className="text-sm text-gray-300">{feature}</span>
          </li>
        ))}
      </ul>

      {isCurrentPlan ? (
        <div className="w-full py-3 rounded-xl text-center text-sm font-medium border border-brand-500/40 text-brand-300 bg-brand-500/10">
          Current Plan
        </div>
      ) : (
        <button
          onClick={onSubscribe}
          disabled={isLoading}
          className={`w-full py-3 rounded-xl text-sm font-semibold transition-all duration-200 flex items-center justify-center gap-2 ${
            product.popular
              ? 'bg-gradient-to-r from-brand-600 to-blue-600 hover:from-brand-500 hover:to-blue-500 text-white shadow-lg shadow-brand-600/25 hover:shadow-brand-500/40 disabled:opacity-60'
              : 'bg-white/[0.07] hover:bg-white/[0.12] text-white border border-white/10 hover:border-white/20 disabled:opacity-60'
          }`}
        >
          {isLoading ? (
            <>
              <svg className="w-4 h-4 animate-spin" fill="none" viewBox="0 0 24 24">
                <circle className="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" strokeWidth="4" />
                <path className="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z" />
              </svg>
              Processing…
            </>
          ) : (
            isAuthenticated ? 'Get started' : 'Sign in to subscribe'
          )}
        </button>
      )}
    </div>
  );
}