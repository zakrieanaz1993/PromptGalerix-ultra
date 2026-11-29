import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { createClient } from 'npm:@supabase/supabase-js@2.49.1';

/*
  Bulk-import users from a CSV (parsed in the admin panel).
  Auth: a valid admin session token (admin_sessions), checked with the service role.

  Body: {
    admin_token: string,
    rows: { full_name?, email, phone?, plan?, status?, password? }[],   // max 200 per call
    update_existing?: boolean,     // update name/phone/plan/status of users that already exist
    default_status?: 'approved' | 'pending'
  }
  Returns: { results: { row, email, result: 'created'|'updated'|'skipped'|'error', message? }[] }
*/

const supabase = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
}

type Row = { row?: number; full_name?: string; email?: string; phone?: string; plan?: string; status?: string; password?: string };
type Result = { row: number; email: string; result: 'created' | 'updated' | 'skipped' | 'error'; message?: string };

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const STATUSES = new Set(['approved', 'pending', 'rejected']);

function randomPassword() {
  const bytes = new Uint8Array(18);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes)).replace(/[^A-Za-z0-9]/g, '').slice(0, 20) + 'a1!';
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405);

  try {
    const body = await req.json();
    const token = String(body?.admin_token || '');
    const rows: Row[] = Array.isArray(body?.rows) ? body.rows : [];
    const updateExisting = Boolean(body?.update_existing);
    const defaultStatus = body?.default_status === 'pending' ? 'pending' : 'approved';

    // Admin session check
    if (!token) return json({ error: 'Missing admin token' }, 401);
    const { data: session } = await supabase
      .from('admin_sessions')
      .select('admin_id')
      .eq('token', token)
      .gt('expires_at', new Date().toISOString())
      .maybeSingle();
    if (!session) return json({ error: 'Invalid or expired admin session' }, 401);

    if (rows.length === 0) return json({ results: [] });
    if (rows.length > 200) return json({ error: 'Max 200 rows per request' }, 400);

    // Plans by slug or name (case-insensitive)
    const { data: tiers } = await supabase.from('membership_tiers').select('id, slug, name');
    const tierByKey = new Map<string, { id: string; slug: string }>();
    for (const t of tiers || []) {
      tierByKey.set(String(t.slug).toLowerCase(), t);
      tierByKey.set(String(t.name).toLowerCase(), t);
    }

    const results: Result[] = [];

    for (let i = 0; i < rows.length; i++) {
      const r = rows[i];
      const rowNo = Number(r.row) || i + 1;
      const email = String(r.email || '').trim().toLowerCase();
      const fullName = String(r.full_name || '').trim();
      const phone = String(r.phone || '').trim();
      const planKey = String(r.plan || '').trim().toLowerCase();
      const status = STATUSES.has(String(r.status || '').trim().toLowerCase()) ? String(r.status).trim().toLowerCase() : defaultStatus;

      try {
        if (!EMAIL_RE.test(email)) { results.push({ row: rowNo, email, result: 'error', message: 'Emel tidak sah' }); continue; }
        const tier = planKey ? tierByKey.get(planKey) : undefined;
        if (planKey && !tier) { results.push({ row: rowNo, email, result: 'error', message: `Pakej "${r.plan}" tidak wujud` }); continue; }

        const { data: existing } = await supabase.from('user_profiles').select('id').ilike('email', email).maybeSingle();

        let userId: string;
        let outcome: Result['result'];

        if (existing) {
          if (!updateExisting) { results.push({ row: rowNo, email, result: 'skipped', message: 'Sudah wujud' }); continue; }
          userId = existing.id;
          const patch: Record<string, unknown> = {};
          if (fullName) patch.full_name = fullName;
          if (phone) patch.phone_number = phone;
          if (r.status) {
            patch.status = status;
            if (status === 'approved') patch.approved_at = new Date().toISOString();
          }
          if (Object.keys(patch).length) await supabase.from('user_profiles').update(patch).eq('id', userId);
          outcome = 'updated';
        } else {
          const password = String(r.password || '').trim();
          if (password && password.length < 6) { results.push({ row: rowNo, email, result: 'error', message: 'Kata laluan kurang 6 aksara' }); continue; }
          const { data: created, error: createErr } = await supabase.auth.admin.createUser({
            email,
            password: password || randomPassword(),
            email_confirm: true,
            user_metadata: { full_name: fullName || email.split('@')[0], phone_number: phone },
          });
          if (createErr || !created.user) {
            results.push({ row: rowNo, email, result: 'error', message: createErr?.message || 'Gagal cipta akaun' });
            continue;
          }
          userId = created.user.id;

          // Profile row is created by the signup trigger; make sure it has our values.
          const profile: Record<string, unknown> = {
            id: userId,
            email,
            full_name: fullName || email.split('@')[0],
            status,
            ...(phone ? { phone_number: phone } : {}),
            ...(status === 'approved' ? { approved_at: new Date().toISOString() } : {}),
          };
          const { error: profErr } = await supabase.from('user_profiles').upsert(profile, { onConflict: 'id' });
          if (profErr) console.error('profile upsert', email, profErr.message);
          outcome = 'created';
        }

        if (tier) {
          const lifetime = tier.slug === 'lifetime';
          const { data: sub } = await supabase.from('user_subscriptions').select('id').eq('user_id', userId).maybeSingle();
          const values = {
            tier_id: tier.id,
            status: 'active',
            updated_at: new Date().toISOString(),
            ...(lifetime ? { subscription_ends_at: null, auto_renew: false, payment_method: 'admin' } : {}),
          };
          const { error: subErr } = sub
            ? await supabase.from('user_subscriptions').update(values).eq('id', sub.id)
            : await supabase.from('user_subscriptions').insert({ user_id: userId, subscription_starts_at: new Date().toISOString(), ...values });
          if (subErr) {
            results.push({ row: rowNo, email, result: outcome, message: `Pakej tidak ditetapkan: ${subErr.message}` });
            continue;
          }
        }

        results.push({ row: rowNo, email, result: outcome });
      } catch (e) {
        results.push({ row: rowNo, email, result: 'error', message: (e as Error).message });
      }
    }

    return json({ results });
  } catch (e) {
    console.error('admin-import-users', e);
    return json({ error: (e as Error).message }, 500);
  }
});


