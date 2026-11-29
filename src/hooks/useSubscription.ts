import { useEffect, useState } from 'react';
import { supabase } from '../lib/supabase';
import { stripeProducts } from '../stripe-config';

export interface ActiveSubscription {
  status: string;
  priceId: string | null;
  planName: string | null;
  currentPeriodEnd: number | null;
  cancelAtPeriodEnd: boolean;
}

export function useSubscription(userId: string | undefined) {
  const [subscription, setSubscription] = useState<ActiveSubscription | null>(null);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    if (!userId) {
      setSubscription(null);
      setLoading(false);
      return;
    }

    const fetchSubscription = async () => {
      setLoading(true);
      const { data, error } = await supabase
        .from('stripe_subscriptions')
        .select('*')
        .eq('user_id', userId)
        .in('status', ['active', 'trialing'])
        .maybeSingle();

      if (error) {
        console.error('Error fetching subscription:', error);
        setSubscription(null);
      } else if (data) {
        const product = stripeProducts.find(p => p.priceId === data.price_id);
        setSubscription({
          status: data.status,
          priceId: data.price_id,
          planName: product?.name ?? 'Unknown Plan',
          currentPeriodEnd: data.current_period_end,
          cancelAtPeriodEnd: data.cancel_at_period_end ?? false,
        });
      } else {
        setSubscription(null);
      }
      setLoading(false);
    };

    fetchSubscription();
  }, [userId]);

  return { subscription, loading };
}