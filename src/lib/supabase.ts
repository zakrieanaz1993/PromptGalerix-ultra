import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL || 'https://supabase.invalid';
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY || 'missing-anon-key';

// Keep the public app renderable when deployment variables are temporarily unavailable.
export const supabase = createClient(supabaseUrl, supabaseAnonKey, {
  global: {
    fetch: (url, options = {}) => {
      const token = localStorage.getItem('admin_session_token') || '';
      const headers = new Headers(options.headers);
      if (token) {
        headers.set('x-admin-token', token);
      }
      return fetch(url, { ...options, headers });
    }
  }
});

// Helper to check if current user is admin
export function isAdminSession(): boolean {
  const adminSessionToken = localStorage.getItem('admin_session_token');
  const adminId = localStorage.getItem('admin_id');
  return !!(adminSessionToken && adminId);
}

// Helper to get admin ID
export function getAdminId(): string | null {
  return localStorage.getItem('admin_id');
}

// Helper to get admin session token
export function getAdminSessionToken(): string | null {
  return localStorage.getItem('admin_session_token');
}

export const AI_MODELS = [
  'nano banana pro',
  'nano banana fast',
  'ChatGPT',
  'Grok',
  'VEO',
  'Seedance 2.0',
] as const;

export type AIModel = typeof AI_MODELS[number];

export type Prompt = {
  id: string;
  title: string;
  subtitle?: string | null;
  content: string;
  category: string;
  tags: string[];
  created_at: string;
  created_by: string;
  copy_count: number;
  image_url?: string;
  image_path?: string;
  is_locked: boolean;
  locked_at?: string | null;
  locked_by?: string | null;
  lock_reason?: string | null;
  ai_model?: string | null;
};

export type SiteSettings = {
  id: string;
  upload_button_locked: boolean;
  elearning_button_locked: boolean;
  updated_at: string;
  updated_by: string;
  created_at: string;
};
