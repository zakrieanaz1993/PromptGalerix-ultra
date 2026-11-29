import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import Stripe from 'npm:stripe@17.7.0';
import { createClient } from 'npm:@supabase/supabase-js@2.49.1';

const stripeSecret = Deno.env.get('STRIPE_SECRET_KEY')!;
const stripeWebhookSecret = Deno.env.get('STRIPE_WEBHOOK_SECRET')!;
const stripe = new Stripe(stripeSecret, {
  appInfo: {
    name: 'Bolt Integration',
    version: '1.0.0',
  },
});

const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

Deno.serve(async (req) => {
  try {
    if (req.method === 'OPTIONS') {
      return new Response(null, { status: 204 });
    }

    if (req.method !== 'POST') {
      return new Response('Method not allowed', { status: 405 });
    }

    const signature = req.headers.get('stripe-signature');

    if (!signature) {
      return new Response('No signature found', { status: 400 });
    }

    const body = await req.text();

    let event: Stripe.Event;

    try {
      event = await stripe.webhooks.constructEventAsync(body, signature, stripeWebhookSecret);
    } catch (error: any) {
      console.error(`Webhook signature verification failed: ${error.message}`);
      return new Response(`Webhook signature verification failed: ${error.message}`, { status: 400 });
    }

    await handleEvent(event);

    return Response.json({ received: true });
  } catch (error: any) {
    console.error('Error processing webhook:', error);
    return Response.json({ error: error.message }, { status: 500 });
  }
});

async function handleEvent(event: Stripe.Event) {
  const stripeData = event?.data?.object ?? {};

  if (!stripeData) {
    return;
  }

  if (!('customer' in stripeData)) {
    return;
  }

  // For one-time payments not linked to a checkout session, skip
  if (event.type === 'payment_intent.succeeded' && event.data.object.invoice === null) {
    return;
  }

  const { customer: customerId } = stripeData;

  if (!customerId || typeof customerId !== 'string') {
    console.error(`No customer received on event: ${JSON.stringify(event)}`);
    return;
  }

  if (event.type === 'checkout.session.completed') {
    const session = stripeData as Stripe.Checkout.Session;
    const { mode, payment_status } = session;

    if (mode === 'subscription') {
      console.info(`Processing subscription checkout for customer: ${customerId}`);
      await syncCustomerFromStripe(customerId);
    } else if (mode === 'payment' && payment_status === 'paid') {
      // Check if this is a token purchase
      const isTokenPurchase = await handleTokenPurchase(customerId, session);
      if (!isTokenPurchase) {
        console.info(`Processing one-time payment for customer: ${customerId}`);
        await handleOneTimePayment(customerId, session);
      }
    }
    return;
  }

  // Handle subscription lifecycle events
  if (
    event.type === 'customer.subscription.updated' ||
    event.type === 'customer.subscription.deleted' ||
    event.type === 'invoice.payment_succeeded' ||
    event.type === 'invoice.payment_failed'
  ) {
    console.info(`Processing ${event.type} for customer: ${customerId}`);
    await syncCustomerFromStripe(customerId);

    // Affiliate: commission on every paid subscription invoice (first payment and renewals)
    if (event.type === 'invoice.payment_succeeded') {
      const invoice = stripeData as Stripe.Invoice;
      if (invoice.subscription && invoice.amount_paid > 0) {
        await creditAffiliateCommission(customerId, invoice.amount_paid / 100, invoice.id);
      }
    }

    // Handle payment failure - downgrade to free
    if (event.type === 'invoice.payment_failed') {
      console.info(`Payment failed for customer: ${customerId}, downgrading to free`);
      await supabase.rpc('handle_subscription_payment_failure', {
        p_customer_id: customerId,
      });
    }
  }
}

// Credits the referring affiliate (percentage set in site_settings, default 20%).
// sourceId (Stripe invoice or checkout session id) makes this safe to retry.
// New accounts start "pending"; a paid customer is approved straight away.
async function approvePaidCustomer(customerId: string) {
  const { error } = await supabase.rpc('approve_paid_customer', { p_customer_id: customerId });
  if (error) console.error('Error approving paid customer:', error);
}

async function creditAffiliateCommission(customerId: string, amount: number, sourceId: string) {
  try {
    const { data: customerData } = await supabase
      .from('stripe_customers')
      .select('user_id')
      .eq('customer_id', customerId)
      .maybeSingle();

    if (!customerData?.user_id) return;

    const { data, error } = await supabase.rpc('record_affiliate_commission', {
      p_referred_user_id: customerData.user_id,
      p_amount: amount,
      p_source_id: sourceId,
    });

    if (error) {
      console.error('Error recording affiliate commission:', error);
    } else {
      console.info(`Affiliate commission for ${sourceId}:`, data);
    }
  } catch (err) {
    console.error('Failed to record affiliate commission:', err);
  }
}

async function handleTokenPurchase(customerId: string, session: Stripe.Checkout.Session): Promise<boolean> {
  try {
    // Check if there's a pending token_purchase for this session
    const { data: purchase, error: purchaseError } = await supabase
      .from('token_purchases')
      .select('id, user_id, package_id, tokens_credited')
      .eq('stripe_session_id', session.id)
      .eq('status', 'pending')
      .maybeSingle();

    if (purchaseError || !purchase) {
      return false;
    }

    console.info(`Processing token purchase for session: ${session.id}`);

    // Credit tokens to user
    const { error: tokenError } = await supabase.rpc('add_user_tokens', {
      p_user_id: purchase.user_id,
      p_amount: purchase.tokens_credited,
      p_description: `Token top-up via Stripe (${purchase.tokens_credited} tokens)`,
      p_reference_id: purchase.id,
    });

    if (tokenError) {
      console.error('Error crediting tokens:', tokenError);
      await supabase
        .from('token_purchases')
        .update({ status: 'failed' })
        .eq('id', purchase.id);
      return true;
    }

    // Mark purchase as completed
    await supabase
      .from('token_purchases')
      .update({
        status: 'completed',
        completed_at: new Date().toISOString(),
        stripe_payment_intent_id: session.payment_intent as string,
      })
      .eq('id', purchase.id);

    console.info(`Successfully credited ${purchase.tokens_credited} tokens to user ${purchase.user_id}`);
    return true;
  } catch (error) {
    console.error('Error in handleTokenPurchase:', error);
    return false;
  }
}

async function handleOneTimePayment(customerId: string, session: Stripe.Checkout.Session) {
  try {
    const {
      id: checkout_session_id,
      payment_intent,
      amount_subtotal,
      amount_total,
      currency,
      payment_status,
    } = session;

    // Insert the order record
    const { error: orderError } = await supabase.from('stripe_orders').insert({
      checkout_session_id,
      payment_intent_id: payment_intent,
      customer_id: customerId,
      amount_subtotal,
      amount_total,
      currency,
      payment_status,
      status: 'completed',
    });

    if (orderError) {
      console.error('Error inserting order:', orderError);
    }

    // Retrieve line items to get the price_id
    let priceId: string | null = null;

    try {
      const lineItems = await stripe.checkout.sessions.listLineItems(checkout_session_id, { limit: 1 });
      if (lineItems.data.length > 0 && lineItems.data[0].price) {
        priceId = lineItems.data[0].price.id;
      }
    } catch (lineItemError) {
      console.error('Error fetching line items:', lineItemError);
    }

    if (!priceId) {
      console.error('Could not determine price_id for one-time payment');
      return;
    }

    // Sync membership
    const { error: membershipError } = await supabase.rpc('sync_one_time_payment_to_membership', {
      p_customer_id: customerId,
      p_price_id: priceId,
    });

    if (membershipError) {
      console.error('Error syncing one-time payment to membership:', membershipError);
    } else {
      console.info(`Successfully synced one-time payment membership for customer: ${customerId}`);
      await approvePaidCustomer(customerId);
    }

    // Affiliate commission on one-time membership purchases (e.g. lifetime)
    if (amount_total && amount_total > 0) {
      await creditAffiliateCommission(customerId, amount_total / 100, checkout_session_id);
    }

    console.info(`Successfully processed one-time payment for session: ${checkout_session_id}`);
  } catch (error) {
    console.error('Error processing one-time payment:', error);
  }
}

async function syncCustomerFromStripe(customerId: string) {
  try {
    const subscriptions = await stripe.subscriptions.list({
      customer: customerId,
      limit: 1,
      status: 'all',
      expand: ['data.default_payment_method'],
    });

    if (subscriptions.data.length === 0) {
      console.info(`No active subscriptions found for customer: ${customerId}`);
      const { error: noSubError } = await supabase.from('stripe_subscriptions').upsert(
        {
          customer_id: customerId,
          status: 'not_started',
        },
        {
          onConflict: 'customer_id',
        },
      );

      if (noSubError) {
        console.error('Error updating subscription status:', noSubError);
      }
      return;
    }

    const subscription = subscriptions.data[0];

    const { error: subError } = await supabase.from('stripe_subscriptions').upsert(
      {
        customer_id: customerId,
        subscription_id: subscription.id,
        price_id: subscription.items.data[0].price.id,
        current_period_start: subscription.current_period_start,
        current_period_end: subscription.current_period_end,
        cancel_at_period_end: subscription.cancel_at_period_end,
        ...(subscription.default_payment_method && typeof subscription.default_payment_method !== 'string'
          ? {
              payment_method_brand: subscription.default_payment_method.card?.brand ?? null,
              payment_method_last4: subscription.default_payment_method.card?.last4 ?? null,
            }
          : {}),
        status: subscription.status,
      },
      {
        onConflict: 'customer_id',
      },
    );

    if (subError) {
      console.error('Error syncing subscription:', subError);
      throw new Error('Failed to sync subscription in database');
    }
    console.info(`Successfully synced subscription for customer: ${customerId}`);

    // Sync to membership system
    try {
      const { error: membershipError } = await supabase.rpc('sync_subscription_to_membership', {
        p_customer_id: customerId,
        p_price_id: subscription.items.data[0].price.id,
        p_status: subscription.status,
        p_current_period_end: subscription.current_period_end,
      });

      if (membershipError) {
        console.error('Error syncing to membership system:', membershipError);
      } else {
        console.info(`Successfully synced membership for customer: ${customerId}`);
        if (subscription.status === 'active' || subscription.status === 'trialing') {
          await approvePaidCustomer(customerId);
        }
      }
    } catch (membershipSyncError) {
      console.error('Failed to sync membership:', membershipSyncError);
    }

    // Track affiliate commission for new active subscriptions
    if (subscription.status === 'active') {
      // Credit bonus tokens based on tier
      try {
        const { data: customerData } = await supabase
          .from('stripe_customers')
          .select('user_id')
          .eq('customer_id', customerId)
          .maybeSingle();

        if (customerData?.user_id) {
          const priceId = subscription.items.data[0].price.id;
          // Determine tier slug from price
          const { data: tierMapping } = await supabase
            .from('stripe_price_to_tier')
            .select('tier_id')
            .eq('stripe_price_id', priceId)
            .maybeSingle();

          let tierSlug: string | null = null;
          const tierId = tierMapping?.tier_id;
          if (tierId) {
            const { data: tierData } = await supabase
              .from('membership_tiers')
              .select('slug')
              .eq('id', tierId)
              .maybeSingle();
            tierSlug = tierData?.slug ?? null;
          }

          if (tierSlug === 'basic' || tierSlug === 'yearly') {
            const periodId = `${subscription.id}_${subscription.current_period_start}`;
            const { error: bonusError } = await supabase.rpc('credit_subscription_bonus_tokens', {
              p_user_id: customerData.user_id,
              p_tier_slug: tierSlug,
              p_period_identifier: periodId,
            });

            if (bonusError) {
              console.error('Error crediting bonus tokens:', bonusError);
            } else {
              console.info(`Credited bonus tokens for ${tierSlug} subscriber: ${customerData.user_id}`);
            }
          }
        }
      } catch (bonusTokenError) {
        console.error('Failed to credit bonus tokens:', bonusTokenError);
      }

      try {
        const { error: affiliateError } = await supabase.rpc('sync_affiliate_commission_from_stripe', {
          p_customer_id: customerId,
          p_price_id: subscription.items.data[0].price.id,
        });

        if (affiliateError) {
          console.error('Error tracking affiliate commission:', affiliateError);
        }
      } catch (affiliateTrackError) {
        console.error('Failed to track affiliate commission:', affiliateTrackError);
      }
    }
  } catch (error) {
    console.error(`Failed to sync subscription for customer ${customerId}:`, error);
    throw error;
  }
}


