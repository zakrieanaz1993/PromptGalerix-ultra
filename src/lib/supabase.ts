import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;

export const isSupabaseConfigured = Boolean(supabaseUrl && supabaseAnonKey);

export const supabase = createClient(
  supabaseUrl || 'https://placeholder.supabase.co',
  supabaseAnonKey || 'placeholder-anon-key',
);

export type Prompt = {
  id: string;
  title: string;
  subtitle?: string | null;
  content?: string | null;
  prompt?: string | null;
  category: string;
  tags?: string[] | null;
  image_url?: string | null;
  copy_count: number;
  created_at: string;
};