export interface StripeProduct {
  id: string;
  priceId: string;
  name: string;
  description: string;
  price: number;
  currency: string;
  mode: 'subscription' | 'payment';
  features: string[];
  popular?: boolean;
}

export const stripeProducts: StripeProduct[] = [
  {
    id: 'prod_Vi5sv8ugrFFPUl',
    priceId: 'price_1UgfgNFAVpvw1YXS9I5KTVqG',
    name: 'Basic PromptGalerix',
    description: 'Essential tools for AI prompt enthusiasts getting started.',
    price: 15,
    currency: 'MYR',
    mode: 'subscription',
    features: [
      '100 prompts per month',
      'Curated prompt templates',
      'Standard analytics dashboard',
      'Community access',
      'Email support',
    ],
  },
  {
    id: 'prod_Vi5sDRZ0TYpVP9',
    priceId: 'price_1UgfgoFAVpvw1YXShxQGRXWM',
    name: 'Premium PromptGalerix',
    description: 'Unlimited power for professional prompt engineers.',
    price: 29,
    currency: 'MYR',
    mode: 'subscription',
    features: [
      'Unlimited prompts',
      'All premium templates',
      'Advanced analytics & insights',
      'Custom prompt builder',
      'API access',
      'Team collaboration',
      'Priority support',
    ],
    popular: true,
  },
];