import { useEffect, useState } from 'react';
import { useNavigate } from 'react-router-dom';
import {
  FileText,
  Copy,
  Users,
  Clock,
  Save,
  DollarSign,
  Sparkles,
  Wallet,
  GraduationCap,
  UserCog,
  Settings,
  BarChart3,
  ChevronRight,
  CheckCircle2,
  UserCheck,
  Inbox,
  Pencil,
  X,
} from 'lucide-react';
import { supabase, Prompt } from '../lib/supabase';
import { AdminLayout } from '../components/AdminLayout';
import { getStoredSessionToken } from '../lib/adminAuth';

type TopUser = {
  user_id: string;
  full_name: string;
  email: string;
  avatar_url: string | null;
  total_copies: number;
  last_copy_at: string | null;
};

type DashboardStats = {
  totalPrompts: number;
  totalCopies: number;
  recentPrompts: number;
  categoryCounts: { [key: string]: number };
  totalEvents: number;
  upcomingEvents: number;
  totalUsers: number;
};

type Pending = {
  users: number;
  submissions: number;
  applications: number;
  withdrawals: number;
};

type CountdownSettings = {
  id: string;
  target_date: string;
  is_active: boolean;
  title: string;
  description: string;
  button_text: string;
  button_url: string;
};

const num = (v: unknown) => {
  const n = typeof v === 'number' ? v : parseInt(String(v ?? 0), 10);
  return Number.isFinite(n) ? n : 0;
};

// Accepts "2026-12-06T02:10:00+00" (short offset) as well as full ISO strings
const parseDate = (v: string) => new Date(v.replace(' ', 'T').replace(/([+-]\d{2})$/, '$1:00'));

const inputClass =
  'w-full h-10 px-3 bg-white border border-gray-200 rounded-xl text-sm text-gray-900 outline-none transition-shadow focus:border-gray-400 focus:ring-4 focus:ring-gray-100';

export function AdminDashboard() {
  const navigate = useNavigate();
  const [stats, setStats] = useState<DashboardStats>({
    totalPrompts: 0,
    totalCopies: 0,
    recentPrompts: 0,
    categoryCounts: {},
    totalEvents: 0,
    upcomingEvents: 0,
    totalUsers: 0,
  });
  const [pending, setPending] = useState<Pending>({ users: 0, submissions: 0, applications: 0, withdrawals: 0 });
  const [topPrompts, setTopPrompts] = useState<Prompt[]>([]);
  const [topUsers, setTopUsers] = useState<TopUser[]>([]);
  const [loading, setLoading] = useState(true);
  const [countdown, setCountdown] = useState<CountdownSettings | null>(null);
  const [editingCountdown, setEditingCountdown] = useState(false);
  const [saving, setSaving] = useState(false);
  const [toast, setToast] = useState<{ text: string; ok: boolean } | null>(null);

  useEffect(() => {
    loadDashboardData();
    loadCountdownSettings();
  }, []);

  async function loadDashboardData() {
    setLoading(true);
    const token = getStoredSessionToken();

    const [promptsRes, eventsRes, usersRes, topUsersRes, pendingUsersRes, submissionsRes, applicationsRes, affWdRes, conWdRes] =
      await Promise.all([
        supabase.from('prompts').select('*').order('created_at', { ascending: false }),
        supabase.from('learning_content').select('id'),
        supabase.rpc('get_total_users_count'),
        supabase.rpc('get_top_users_by_copies', { p_limit: 5 }),
        supabase.rpc('get_pending_users_count'),
        token
          ? supabase.rpc('admin_get_contributor_submissions', { p_session_token: token, p_status: null })
          : Promise.resolve({ data: [] as any[] }),
        supabase.from('role_applications').select('id, application_status').eq('application_status', 'pending'),
        token ? supabase.rpc('admin_get_affiliate_withdrawals_v2', { p_session_token: token, p_status: null }) : Promise.resolve({ data: [] as any[] }),
        token ? supabase.rpc('admin_get_contributor_withdrawals', { p_session_token: token }) : Promise.resolve({ data: [] as any[] }),
      ]);

    const prompts = (promptsRes.data || []) as Prompt[];
    const events = eventsRes.data || [];
    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const sevenDaysAgo = new Date();
    sevenDaysAgo.setDate(sevenDaysAgo.getDate() - 7);

    const categoryCounts: { [key: string]: number } = {};
    prompts.forEach((p) => {
      categoryCounts[p.category] = (categoryCounts[p.category] || 0) + 1;
    });

    setStats({
      totalPrompts: prompts.length,
      totalCopies: prompts.reduce((sum, p) => sum + (p.copy_count || 0), 0),
      recentPrompts: prompts.filter((p) => new Date(p.created_at) >= sevenDaysAgo).length,
      categoryCounts,
      totalEvents: events.length,
      upcomingEvents: events.filter((e: any) => new Date(e.event_date) >= today).length,
      totalUsers: num(usersRes.data),
    });

    setTopPrompts([...prompts].sort((a, b) => (b.copy_count || 0) - (a.copy_count || 0)).slice(0, 5));
    setTopUsers((topUsersRes.data as TopUser[]) || []);

    const isPending = (r: any) => r?.status === 'pending';
    setPending({
      users: num(pendingUsersRes.data),
      submissions: ((submissionsRes.data as any[]) || []).filter(isPending).length,
      applications: (applicationsRes.data || []).length,
      withdrawals: [...((affWdRes.data as any[]) || []), ...((conWdRes.data as any[]) || [])].filter(isPending).length,
    });

    setLoading(false);
  }

  async function loadCountdownSettings() {
    const { data } = await supabase
      .from('countdown_settings')
      .select('*')
      .order('created_at', { ascending: false })
      .limit(1)
      .maybeSingle();
    if (data) setCountdown(data);
  }

  function showToast(text: string, ok = true) {
    setToast({ text, ok });
    window.setTimeout(() => setToast(null), 2600);
  }

  async function handleCountdownUpdate() {
    if (!countdown) return;
    setSaving(true);
    try {
      const adminToken = localStorage.getItem('admin_session_token');
      if (!adminToken) throw new Error('Admin session not found');

      const { data, error } = await supabase.rpc('admin_update_countdown_settings', {
        p_admin_token: adminToken,
        p_countdown_id: countdown.id,
        p_target_date: countdown.target_date,
        p_is_active: countdown.is_active,
        p_title: countdown.title,
        p_description: countdown.description,
        p_button_text: countdown.button_text,
        p_button_url: countdown.button_url,
      });

      if (error) throw error;
      if (!data?.success) throw new Error(data?.message || 'Failed to update countdown');

      showToast('Kiraan detik disimpan');
      setEditingCountdown(false);
    } catch {
      showToast('Gagal simpan kiraan detik', false);
    } finally {
      setSaving(false);
    }
  }

  function shiftCountdown(days: number, months = 0) {
    if (!countdown) return;
    const date = new Date();
    date.setDate(date.getDate() + days);
    date.setMonth(date.getMonth() + months);
    setCountdown({ ...countdown, target_date: date.toISOString().slice(0, 16) + ':00+00' });
  }

  const dateStr = new Date().toLocaleDateString('ms-MY', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
  const hour = new Date().getHours();
  const greeting = hour < 12 ? 'Selamat pagi' : hour < 15 ? 'Selamat tengah hari' : hour < 19 ? 'Selamat petang' : 'Selamat malam';

  const tasks = [
    { key: 'users', label: 'Pengguna menunggu kelulusan', count: pending.users, icon: UserCheck, path: '/admin/users', action: 'Semak' },
    { key: 'submissions', label: 'Prompt contributor baru', count: pending.submissions, icon: Sparkles, path: '/admin/contributor-monitor', action: 'Semak' },
    { key: 'applications', label: 'Permohonan peranan baru', count: pending.applications, icon: UserCog, path: '/admin/roles', action: 'Semak' },
    { key: 'withdrawals', label: 'Pengeluaran wang', count: pending.withdrawals, icon: Wallet, path: '/admin/withdrawals', action: 'Proses' },
  ];
  const openTasks = tasks.filter((t) => t.count > 0);

  const statCards = [
    { label: 'Prompt', value: stats.totalPrompts.toLocaleString('en-US'), hint: `+${stats.recentPrompts} minggu ini`, icon: FileText },
    { label: 'Pengguna', value: stats.totalUsers.toLocaleString('en-US'), hint: 'berdaftar', icon: Users },
    { label: 'Salinan', value: stats.totalCopies.toLocaleString('en-US'), hint: 'semua masa', icon: Copy },
    { label: 'Kursus', value: String(stats.totalEvents), hint: 'dalam Learning', icon: GraduationCap },
  ];

  const manageGroups = [
    {
      title: 'Kandungan',
      items: [
        { label: 'Prompt', desc: 'Prompt & kategori', icon: FileText, path: '/admin/content' },
        { label: 'Learning', desc: 'Video & laluan belajar', icon: GraduationCap, path: '/admin/learning' },
      ],
    },
    {
      title: 'Pengguna & program',
      items: [
        { label: 'Pengguna', desc: 'Lulus, langganan & akaun', icon: Users, path: '/admin/users' },
        { label: 'Peranan', desc: 'Permohonan peranan', icon: UserCog, path: '/admin/roles' },
        { label: 'Affiliate', desc: 'Rujukan & komisen 20%', icon: DollarSign, path: '/admin/affiliate-monitor' },
        { label: 'Contributor', desc: 'Semak & terbit prompt', icon: Sparkles, path: '/admin/contributor-monitor' },
      ],
    },
    {
      title: 'Kewangan & sistem',
      items: [
        { label: 'Pengeluaran wang', desc: 'Bayar affiliate & contributor', icon: Wallet, path: '/admin/withdrawals' },
        { label: 'Analitik', desc: 'Trend pengguna & salinan', icon: BarChart3, path: '/admin/analytics' },
        { label: 'Tetapan', desc: 'Gambar, butang & kadar', icon: Settings, path: '/admin/settings' },
      ],
    },
  ];

  const categoryEntries = Object.entries(stats.categoryCounts).sort(([, a], [, b]) => b - a);

  const countdownStatus = (() => {
    if (!countdown) return null;
    const diff = parseDate(countdown.target_date).getTime() - Date.now();
    if (Number.isNaN(diff)) return null;
    if (!countdown.is_active) return { text: 'Tidak aktif', tone: 'bg-gray-100 text-gray-600' };
    if (diff <= 0) return { text: 'Tamat', tone: 'bg-red-50 text-red-600' };
    const days = Math.floor(diff / 86400000);
    const hours = Math.floor((diff % 86400000) / 3600000);
    return { text: `${days} hari ${hours} jam lagi`, tone: 'bg-emerald-50 text-emerald-700' };
  })();

  return (
    <AdminLayout title="Dashboard" breadcrumb="Operasi" onRefresh={loadDashboardData} refreshing={loading}>
      {toast && (
        <div
          className={`fixed top-4 right-4 z-[60] rounded-xl px-4 py-2.5 text-sm font-medium shadow-lg ${
            toast.ok ? 'bg-gray-900 text-white' : 'bg-red-600 text-white'
          }`}
        >
          {toast.text}
        </div>
      )}

      {loading ? (
        <div className="max-w-6xl mx-auto space-y-5">
          <div className="h-8 w-64 rounded-lg img-skeleton" />
          <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
            {[0, 1, 2, 3].map((i) => <div key={i} className="h-24 rounded-2xl img-skeleton" />)}
          </div>
          <div className="h-48 rounded-2xl img-skeleton" />
        </div>
      ) : (
        <div className="max-w-6xl mx-auto space-y-6">
          {/* Greeting */}
          <div>
            <h1 className="text-2xl font-semibold text-gray-900 tracking-tight">{greeting}, admin</h1>
            <p className="text-sm text-gray-500 mt-0.5">{dateStr}</p>
          </div>

          {/* Needs attention */}
          <section className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
            <div className="flex items-center justify-between px-5 py-4 border-b border-gray-100">
              <div className="flex items-center gap-2">
                <Inbox size={16} className="text-gray-400" />
                <h2 className="text-[15px] font-semibold text-gray-900">Perlu tindakan</h2>
                {openTasks.length > 0 && (
                  <span className="h-5 min-w-5 px-1.5 rounded-full bg-gray-900 text-white text-[11px] font-semibold inline-flex items-center justify-center">
                    {openTasks.reduce((s, t) => s + t.count, 0)}
                  </span>
                )}
              </div>
            </div>
            {openTasks.length === 0 ? (
              <div className="flex items-center gap-3 px-5 py-5 text-sm text-gray-600">
                <CheckCircle2 size={18} className="text-emerald-500" /> Semua dah beres. Tiada apa perlu disemak sekarang.
              </div>
            ) : (
              <ul className="divide-y divide-gray-100">
                {tasks.map((t) => {
                  const Icon = t.icon;
                  const done = t.count === 0;
                  return (
                    <li key={t.key}>
                      <button
                        onClick={() => navigate(t.path)}
                        className="w-full flex items-center gap-3 px-5 py-3.5 text-left hover:bg-gray-50 transition-colors"
                      >
                        <span className={`w-9 h-9 rounded-xl flex items-center justify-center shrink-0 ${done ? 'bg-gray-50 text-gray-300' : 'bg-amber-50 text-amber-600'}`}>
                          <Icon size={16} strokeWidth={1.9} />
                        </span>
                        <span className={`flex-1 min-w-0 text-sm truncate ${done ? 'text-gray-400' : 'text-gray-900'}`}>{t.label}</span>
                        {done ? (
                          <span className="text-xs text-gray-400">Tiada</span>
                        ) : (
                          <>
                            <span className="text-sm font-semibold text-gray-900 tabular-nums">{t.count}</span>
                            <span className="hidden sm:inline-flex items-center gap-1 h-8 px-3 rounded-lg bg-gray-900 text-white text-xs font-medium">
                              {t.action} <ChevronRight size={13} />
                            </span>
                            <ChevronRight size={16} className="sm:hidden text-gray-300" />
                          </>
                        )}
                      </button>
                    </li>
                  );
                })}
              </ul>
            )}
          </section>

          {/* Stats */}
          <section className="grid grid-cols-2 lg:grid-cols-4 gap-3">
            {statCards.map((c) => {
              const Icon = c.icon;
              return (
                <div key={c.label} className="rounded-2xl bg-white border border-gray-100 p-4">
                  <div className="flex items-center justify-between mb-3">
                    <span className="text-[13px] text-gray-500">{c.label}</span>
                    <Icon size={15} strokeWidth={1.75} className="text-gray-300" />
                  </div>
                  <p className="text-2xl font-semibold text-gray-900 tabular-nums tracking-tight">{c.value}</p>
                  <p className="text-xs text-gray-400 mt-0.5">{c.hint}</p>
                </div>
              );
            })}
          </section>

          {/* Manage each part */}
          <section>
            <h2 className="text-[15px] font-semibold text-gray-900 mb-3">Urus</h2>
            <div className="grid lg:grid-cols-3 gap-3">
              {manageGroups.map((g) => (
                <div key={g.title} className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
                  <p className="px-4 pt-3.5 pb-2 text-[11px] font-medium text-gray-400">{g.title}</p>
                  <ul className="pb-1.5">
                    {g.items.map((it) => {
                      const Icon = it.icon;
                      return (
                        <li key={it.path}>
                          <button
                            onClick={() => navigate(it.path)}
                            className="group w-full flex items-center gap-3 px-4 py-2.5 text-left hover:bg-gray-50 transition-colors"
                          >
                            <span className="w-8 h-8 rounded-lg bg-gray-50 border border-gray-100 flex items-center justify-center shrink-0">
                              <Icon size={15} strokeWidth={1.75} className="text-gray-700" />
                            </span>
                            <span className="flex-1 min-w-0">
                              <span className="block text-sm font-medium text-gray-900">{it.label}</span>
                              <span className="block text-xs text-gray-400 truncate">{it.desc}</span>
                            </span>
                            <ChevronRight size={15} className="text-gray-300 group-hover:text-gray-500 group-hover:translate-x-0.5 transition" />
                          </button>
                        </li>
                      );
                    })}
                  </ul>
                </div>
              ))}
            </div>
          </section>

          {/* Countdown */}
          {countdown && (
            <section className="rounded-2xl bg-white border border-gray-100">
              <div className="flex items-center gap-3 px-5 py-4">
                <span className="w-9 h-9 rounded-xl bg-gray-50 border border-gray-100 flex items-center justify-center shrink-0">
                  <Clock size={16} strokeWidth={1.75} className="text-gray-700" />
                </span>
                <div className="flex-1 min-w-0">
                  <p className="text-[15px] font-semibold text-gray-900">Kiraan detik promosi</p>
                  <p className="text-xs text-gray-500 truncate">{countdown.title || 'Tiada tajuk'}</p>
                </div>
                {countdownStatus && (
                  <span className={`hidden sm:inline-flex h-6 px-2.5 items-center rounded-full text-xs font-medium ${countdownStatus.tone}`}>
                    {countdownStatus.text}
                  </span>
                )}
                <button
                  onClick={() => setEditingCountdown((v) => !v)}
                  className="inline-flex items-center gap-1.5 h-9 px-3 rounded-lg border border-gray-200 text-sm text-gray-700 hover:bg-gray-50 transition-colors"
                >
                  {editingCountdown ? <><X size={14} /> Tutup</> : <><Pencil size={14} /> Edit</>}
                </button>
              </div>

              {editingCountdown && (
                <div className="px-5 pb-5 pt-1 border-t border-gray-100">
                  <div className="grid md:grid-cols-2 gap-4 pt-4">
                    <div className="md:col-span-2">
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Tarikh & masa tamat</label>
                      <input
                        type="datetime-local"
                        value={countdown.target_date.slice(0, 16)}
                        onChange={(e) => setCountdown({ ...countdown, target_date: e.target.value + ':00+00' })}
                        className={inputClass}
                      />
                      <div className="flex flex-wrap gap-1.5 mt-2">
                        {[
                          { label: '+3 hari', d: 3, m: 0 },
                          { label: '+7 hari', d: 7, m: 0 },
                          { label: '+14 hari', d: 14, m: 0 },
                          { label: '+1 bulan', d: 0, m: 1 },
                        ].map((p) => (
                          <button
                            key={p.label}
                            type="button"
                            onClick={() => shiftCountdown(p.d, p.m)}
                            className="h-7 px-2.5 rounded-lg bg-gray-100 text-xs text-gray-700 hover:bg-gray-200 transition-colors"
                          >
                            {p.label}
                          </button>
                        ))}
                      </div>
                    </div>
                    <div>
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Status</label>
                      <select
                        value={countdown.is_active ? 'active' : 'inactive'}
                        onChange={(e) => setCountdown({ ...countdown, is_active: e.target.value === 'active' })}
                        className={inputClass}
                      >
                        <option value="active">Aktif</option>
                        <option value="inactive">Tidak aktif</option>
                      </select>
                    </div>
                    <div>
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Tajuk</label>
                      <input value={countdown.title} onChange={(e) => setCountdown({ ...countdown, title: e.target.value })} className={inputClass} />
                    </div>
                    <div>
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Teks butang</label>
                      <input value={countdown.button_text} onChange={(e) => setCountdown({ ...countdown, button_text: e.target.value })} className={inputClass} />
                    </div>
                    <div>
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Pautan butang</label>
                      <input value={countdown.button_url} onChange={(e) => setCountdown({ ...countdown, button_url: e.target.value })} className={inputClass} />
                    </div>
                    <div className="md:col-span-2">
                      <label className="block text-[13px] font-medium text-gray-700 mb-1.5">Penerangan</label>
                      <textarea
                        value={countdown.description}
                        onChange={(e) => setCountdown({ ...countdown, description: e.target.value })}
                        rows={2}
                        className={`${inputClass} h-auto py-2 resize-none`}
                      />
                    </div>
                  </div>
                  <div className="flex justify-end mt-4">
                    <button
                      onClick={handleCountdownUpdate}
                      disabled={saving}
                      className="inline-flex items-center gap-2 h-10 px-4 rounded-xl bg-gray-900 text-white text-sm font-medium hover:bg-gray-800 transition-colors disabled:opacity-50"
                    >
                      <Save size={15} /> {saving ? 'Menyimpan...' : 'Simpan'}
                    </button>
                  </div>
                </div>
              )}
            </section>
          )}

          {/* Activity */}
          <section className="grid lg:grid-cols-3 gap-3">
            <div className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
              <div className="px-5 py-4 border-b border-gray-100 flex items-center justify-between">
                <h2 className="text-[15px] font-semibold text-gray-900">Prompt paling disalin</h2>
                <button onClick={() => navigate('/admin/content')} className="text-xs text-gray-500 hover:text-gray-900">Urus</button>
              </div>
              <ol className="divide-y divide-gray-100">
                {topPrompts.map((p, i) => (
                  <li key={p.id} className="flex items-center gap-3 px-5 py-3">
                    <span className="w-5 text-xs font-semibold text-gray-400 tabular-nums">{i + 1}</span>
                    <span className="flex-1 min-w-0">
                      <span className="block text-sm text-gray-900 truncate">{p.title}</span>
                      <span className="block text-xs text-gray-400">{p.category}</span>
                    </span>
                    <span className="inline-flex items-center gap-1 text-xs text-gray-500 tabular-nums">
                      <Copy size={12} /> {(p.copy_count || 0).toLocaleString('en-US')}
                    </span>
                  </li>
                ))}
                {topPrompts.length === 0 && <li className="px-5 py-8 text-center text-sm text-gray-400">Belum ada prompt</li>}
              </ol>
            </div>

            <div className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
              <div className="px-5 py-4 border-b border-gray-100 flex items-center justify-between">
                <h2 className="text-[15px] font-semibold text-gray-900">Pengguna paling aktif</h2>
                <button onClick={() => navigate('/admin/users')} className="text-xs text-gray-500 hover:text-gray-900">Urus</button>
              </div>
              {topUsers.length === 0 ? (
                <div className="px-5 py-10 text-center">
                  <Users size={20} className="mx-auto text-gray-300 mb-2" />
                  <p className="text-sm text-gray-400">Belum ada aktiviti salinan</p>
                </div>
              ) : (
                <ol className="divide-y divide-gray-100">
                  {topUsers.map((u) => (
                    <li key={u.user_id} className="flex items-center gap-3 px-5 py-3">
                      {u.avatar_url ? (
                        <img src={u.avatar_url} alt="" className="w-8 h-8 rounded-full object-cover" />
                      ) : (
                        <span className="w-8 h-8 rounded-full bg-gray-100 text-gray-600 text-xs font-semibold flex items-center justify-center">
                          {(u.full_name || u.email || '?').charAt(0).toUpperCase()}
                        </span>
                      )}
                      <span className="flex-1 min-w-0">
                        <span className="block text-sm text-gray-900 truncate">{u.full_name || u.email}</span>
                        <span className="block text-xs text-gray-400 truncate">{u.email}</span>
                      </span>
                      <span className="text-xs text-gray-500 tabular-nums">{num(u.total_copies).toLocaleString('en-US')} salinan</span>
                    </li>
                  ))}
                </ol>
              )}
            </div>

            <div className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
              <div className="px-5 py-4 border-b border-gray-100 flex items-center justify-between">
                <h2 className="text-[15px] font-semibold text-gray-900">Ikut kategori</h2>
              </div>
              <div className="px-5 py-4 space-y-3">
                {categoryEntries.map(([cat, count]) => {
                  const pct = stats.totalPrompts ? Math.round((count / stats.totalPrompts) * 100) : 0;
                  return (
                    <div key={cat}>
                      <div className="flex items-center justify-between text-[13px] mb-1">
                        <span className="text-gray-700">{cat}</span>
                        <span className="text-gray-400 tabular-nums">{count} · {pct}%</span>
                      </div>
                      <div className="h-1.5 rounded-full bg-gray-100 overflow-hidden">
                        <div className="h-full rounded-full bg-gray-900" style={{ width: `${Math.max(pct, 3)}%` }} />
                      </div>
                    </div>
                  );
                })}
                {categoryEntries.length === 0 && <p className="text-sm text-gray-400 text-center py-4">Tiada data</p>}
              </div>
            </div>
          </section>
        </div>
      )}
    </AdminLayout>
  );
}
