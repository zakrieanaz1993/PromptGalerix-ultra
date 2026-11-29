export type StripeProduct = {
  id: string;
  priceId: string;
  name: string;
  description: string;
  price: number;
  currency: string;
  currencySymbol: string;
  mode: 'subscription' | 'payment';
  features: string[];
  highlight?: boolean;
};

export const STRIPE_PRODUCTS: StripeProduct[] = [
  {
    id: 'prod_Vi5sv8ugrFFPUl',
    priceId: 'price_1UgfgNFAVpvw1YXS9I5KTVqG',
    name: 'Basic PromptGalerix',
    description: 'Everything you need to explore and use AI prompts effectively.',
    price: 15.00,
    currency: 'myr',
    currencySymbol: 'MYR',
    mode: 'subscription',
    features: [
      'Access to curated prompt library',
      'Save up to 50 prompts',
      'Basic AI model support',
      'Community access',
      'Monthly prompt updates',
    ],
  },
  {
    id: 'prod_Vi5sDRZ0TYpVP9',
    priceId: 'price_1UgfgoFAVpvw1YXShxQGRXWM',
    name: 'Premium PromptGalerix',
    description: 'Unlock the full power of AI prompts with unlimited access and exclusive features.',
    price: 29.00,
    currency: 'myr',
    currencySymbol: 'MYR',
    mode: 'subscription',
    highlight: true,
    features: [
      'Unlimited prompt saves',
      'All AI models supported',
      'Priority prompt uploads',
      'Contributor program access',
      'Advanced analytics',
      'Early access to new features',
      'Dedicated support',
    ],
  },
];

export function getProductByPriceId(priceId: string): StripeProduct | undefined {
  return STRIPE_PRODUCTS.find((p) => p.priceId === priceId);
}