import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import Stripe from 'npm:stripe@17.7.0';
import { createClient } from 'npm:@supabase/supabase-js@2.49.1';

const headers = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization, X-Client-Info, Apikey',
};
const respond = (body: object, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...headers, 'Content-Type': 'application/json' },
});

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { headers });
  if (req.method !== 'POST') return respond({ error: 'Method not allowed' }, 405);
  try {
    const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const token = req.headers.get('Authorization')?.replace(/^Bearer /i, '');
    if (!token) return respond({ error: 'Authentication required' }, 401);
    const { data: { user }, error } = await db.auth.getUser(token);
    if (error || !user) return respond({ error: 'Authentication required' }, 401);
    const { session_id } = await req.json();
    if (typeof session_id !== 'string' || !session_id.startsWith('cs_')) return respond({ error: 'Invalid payment' }, 400);
    const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY')!);
    const checkout = await stripe.checkout.sessions.retrieve(session_id);
    if (checkout.metadata?.user_id !== user.id || !checkout.metadata?.tier_id) return respond({ error: 'Invalid payment' }, 403);
    if (checkout.status !== 'complete' || checkout.payment_status !== 'paid') return respond({ confirmed: false });
    const customerId = typeof checkout.customer === 'string' ? checkout.customer : checkout.customer?.id;
    const { data: customer, error: customerError } = await db.from('stripe_customers').select('user_id').eq('customer_id', customerId).eq('user_id', user.id).is('deleted_at', null).maybeSingle();
    if (customerError) throw customerError;
    if (!customer) return respond({ error: 'Invalid payment' }, 403);
    const items = await stripe.checkout.sessions.listLineItems(session_id, { limit: 1 });
    const priceId = items.data[0]?.price?.id;
    if (!priceId) throw new Error('Missing price');
    let syncError;
    if (checkout.mode === 'subscription') {
      const subscriptionId = typeof checkout.subscription === 'string' ? checkout.subscription : checkout.subscription?.id;
      if (!subscriptionId) throw new Error('Missing subscription');
      const subscription = await stripe.subscriptions.retrieve(subscriptionId);
      if (subscription.status !== 'active') return respond({ confirmed: false });
      ({ error: syncError } = await db.rpc('sync_subscription_to_membership', {
        p_customer_id: customerId, p_price_id: priceId, p_status: subscription.status,
        p_current_period_end: subscription.current_period_end,
      }));
    } else {
      ({ error: syncError } = await db.rpc('sync_one_time_payment_to_membership', { p_customer_id: customerId, p_price_id: priceId }));
    }
    if (syncError) throw syncError;
    const { data: membership, error: membershipError } = await db.from('user_subscriptions').select('tier_id,status').eq('user_id', user.id).eq('tier_id', checkout.metadata.tier_id).eq('status', 'active').limit(1);
    if (membershipError) throw membershipError;
    if (!membership?.length) return respond({ confirmed: false });
    const { error: approveError } = await db.rpc('approve_paid_customer', { p_customer_id: customerId });
    if (approveError) throw approveError;
    return respond({ confirmed: true, tier_slug: checkout.metadata.tier_slug });
  } catch (error) {
    console.error('Payment confirmation failed', error);
    return respond({ error: 'Unable to confirm payment' }, 500);
  }
});

