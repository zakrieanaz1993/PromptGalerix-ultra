import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import { getProductByPriceId, type StripeProduct } from '../stripe-config';

export type SubscriptionStatus = {
  isActive: boolean;
  product: StripeProduct | null;
  status: string | null;
  loading: boolean;
  error: string | null;
};

export function useSubscription(): SubscriptionStatus {
  const [state, setState] = useState<SubscriptionStatus>({
    isActive: false,
    product: null,
    status: null,
    loading: true,
    error: null,
  });

  useEffect(() => {
    let mounted = true;

    async function fetchSubscription() {
      try {
        const { data: { user } } = await supabase.auth.getUser();
        if (!user) {
          if (mounted) setState({ isActive: false, product: null, status: null, loading: false, error: null });
          return;
        }

        const { data, error } = await supabase
          .from('stripe_user_subscriptions')
          .select('subscription_status, price_id')
          .maybeSingle();

        if (error) throw error;

        const isActive =
          data?.subscription_status === 'active' ||
          data?.subscription_status === 'trialing';

        const product = data?.price_id ? getProductByPriceId(data.price_id) ?? null : null;

        if (mounted) {
          setState({
            isActive,
            product,
            status: data?.subscription_status ?? null,
            loading: false,
            error: null,
          });
        }
      } catch (err) {
        if (mounted) {
          setState((prev) => ({ ...prev, loading: false, error: (err as Error).message }));
        }
      }
    }

    fetchSubscription();
    return () => { mounted = false; };
  }, []);

  return state;
}