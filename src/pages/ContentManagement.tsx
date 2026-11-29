import { useEffect, useState, useMemo, useCallback, useRef } from 'react';
import { Search, Pencil as Edit, Trash2, ArrowUpDown, Plus, Lock, Unlock, LayoutGrid, List, Upload, Download } from 'lucide-react';
import { PromptImportModal, PROMPT_CSV_HEADERS } from '../components/PromptImportModal';
import { toCsv, downloadCsv } from '../lib/csv';
import { invalidatePromptsCache } from '../lib/promptsCache';
import { supabase, Prompt } from '../lib/supabase';
import { AdminLayout } from '../components/AdminLayout';
import { EditPromptModal } from '../components/EditPromptModal';
import { DeleteConfirmModal } from '../components/DeleteConfirmModal';
import { UploadModal } from '../components/UploadModal';
import { ContentLockConfirmModal } from '../components/ContentLockConfirmModal';
import { AdminGalleryCard } from '../components/AdminGalleryCard';
import { AdminGallerySkeleton } from '../components/AdminGallerySkeleton';

type SortField = 'created_at' | 'copy_count' | 'title';
type SortOrder = 'asc' | 'desc';
type ViewMode = 'table' | 'gallery';

export function ContentManagement() {
  const [prompts, setPrompts] = useState<Prompt[]>([]);
  const [searchQuery, setSearchQuery] = useState('');
  const [selectedCategory, setSelectedCategory] = useState('All');
  const [lockFilter, setLockFilter] = useState<'all' | 'locked' | 'unlocked'>('all');
  const [loading, setLoading] = useState(true);
  const [sortField, setSortField] = useState<SortField>('created_at');
  const [sortOrder, setSortOrder] = useState<SortOrder>('desc');
  const [viewMode, setViewMode] = useState<ViewMode>(() => {
    const saved = localStorage.getItem('admin_content_view_mode');
    return (saved as ViewMode) || 'gallery';
  });

  const [editingPrompt, setEditingPrompt] = useState<Prompt | null>(null);
  const [deletingPrompt, setDeletingPrompt] = useState<Prompt | null>(null);
  const [deleteLoading, setDeleteLoading] = useState(false);
  const [isUploadModalOpen, setIsUploadModalOpen] = useState(false);
  const [notification, setNotification] = useState<{ message: string; type: 'success' | 'error' } | null>(null);
  const [lockingPrompt, setLockingPrompt] = useState<Prompt | null>(null);
  const [lockLoading, setLockLoading] = useState(false);
  const [togglingLockId, setTogglingLockId] = useState<string | null>(null);
  const [selectedPrompts, setSelectedPrompts] = useState<Set<string>>(new Set());
  const [importOpen, setImportOpen] = useState(false);
  const [bulkDeleteOpen, setBulkDeleteOpen] = useState(false);
  const [bulkDeleting, setBulkDeleting] = useState(false);
  const [bulkProgress, setBulkProgress] = useState('');

  // Delete every selected prompt: 500 per call through admin_delete_prompts,
  // falling back to one-by-one deletes if that function is not installed yet.
  async function handleBulkDelete() {
    const token = localStorage.getItem('admin_session_token');
    if (!token) { setNotification({ message: 'Sesi admin tamat. Sila log masuk semula.', type: 'error' }); return; }
    const ids = [...selectedPrompts];
    const paths = prompts.filter((p) => selectedPrompts.has(p.id) && p.image_path).map((p) => p.image_path as string);
    setBulkDeleting(true);
    const deleted = new Set<string>();
    try {
      let useBulk = true;
      for (let i = 0; i < ids.length; i += 500) {
        const chunk = ids.slice(i, i + 500);
        if (useBulk) {
          const { data, error } = await supabase.rpc('admin_delete_prompts', { p_session_token: token, p_prompt_ids: chunk });
          if (error && /function|not find|does not exist|PGRST202/i.test(`${error.message} ${error.code}`)) {
            useBulk = false;
          } else if (error) {
            throw error;
          } else if (data === -1) {
            throw new Error('Sesi admin tamat. Sila log masuk semula.');
          } else {
            chunk.forEach((id) => deleted.add(id));
          }
        }
        if (!useBulk) {
          for (let j = 0; j < chunk.length; j += 10) {
            const part = chunk.slice(j, j + 10);
            const res = await Promise.all(part.map((id) => supabase.rpc('admin_delete_prompt', { p_session_token: token, p_prompt_id: id })));
            res.forEach((r, k) => { if (!r.error && r.data) deleted.add(part[k]); });
            setBulkProgress(`Memadam ${deleted.size} / ${ids.length}...`);
          }
        }
        setBulkProgress(`Memadam ${deleted.size} / ${ids.length}...`);
      }
      // Remove their images from storage (best effort)
      for (let i = 0; i < paths.length; i += 100) {
        await supabase.storage.from('prompt-images').remove(paths.slice(i, i + 100)).catch(() => undefined);
      }
    } catch (e) {
      setNotification({ message: (e as Error).message || 'Gagal memadam', type: 'error' });
    } finally {
      setPrompts((prev) => prev.filter((p) => !deleted.has(p.id)));
      setSelectedPrompts(new Set());
      setBulkDeleting(false);
      setBulkDeleteOpen(false);
      setBulkProgress('');
      if (deleted.size) setNotification({ message: `${deleted.size} prompt dipadam`, type: 'success' });
      setTimeout(() => setNotification(null), 3500);
    }
  }
  const [allCategories, setAllCategories] = useState<string[]>([]);

  useEffect(() => {
    if (!importOpen) return;
    supabase.from('prompt_categories').select('name').then(({ data }) => setAllCategories(((data as { name: string }[]) || []).map((c) => c.name)));
  }, [importOpen]);

  // Download: selected prompts if any are ticked, otherwise the current filtered list
  function exportPrompts() {
    const list = selectedPrompts.size ? filteredPrompts.filter((p) => selectedPrompts.has(p.id)) : filteredPrompts;
    const csv = toCsv([...PROMPT_CSV_HEADERS, 'copy_count', 'created_at'], list.map((p) => [
      p.id, p.title, p.subtitle || '', p.content, p.category, (p.tags || []).join('|'), p.ai_model || '',
      p.created_by || '', p.is_locked ? 'yes' : 'no', p.image_url || '', p.copy_count || 0, (p.created_at || '').slice(0, 10),
    ]));
    downloadCsv(`prompt-${new Date().toISOString().slice(0, 10)}.csv`, csv);
    setNotification({ message: `${list.length} prompt dimuat turun`, type: 'success' });
    setTimeout(() => setNotification(null), 3000);
  }

  useEffect(() => {
    localStorage.setItem('admin_content_view_mode', viewMode);
  }, [viewMode]);

  useEffect(() => {
    fetchPrompts();
  }, []);

  // Any change to the admin list (add, edit, lock, delete, import) means the
  // gallery's cached copy is out of date. Skip the first load.
  const promptsLoadedOnce = useRef(false);
  useEffect(() => {
    if (!prompts.length && !promptsLoadedOnce.current) return;
    if (!promptsLoadedOnce.current) { promptsLoadedOnce.current = true; return; }
    invalidatePromptsCache();
  }, [prompts]);

  async function fetchPrompts() {
    setLoading(true);

    const request = supabase
      .from('prompts')
      .select('id, title, subtitle, content, category, tags, created_at, created_by, copy_count, image_url, image_path, is_locked, locked_at, locked_by, lock_reason, ai_model')
      .order('created_at', { ascending: false });
    const timeout = new Promise<{ data: null; error: Error }>((resolve) => {
      window.setTimeout(() => resolve({ data: null, error: new Error('Permintaan mengambil prompt mengambil masa terlalu lama.') }), 10000);
    });
    const { data, error } = await Promise.race([request, timeout]);

    if (error) {
      console.error('Error fetching prompts:', error);
      showNotification(error.message, 'error');
    } else if (data) {
      setPrompts(data as Prompt[]);
    }

    setLoading(false);
  }

  const categories = useMemo(() => {
    return Array.from(new Set(prompts.map((p) => p.category)));
  }, [prompts]);

  const stats = useMemo(() => {
    const totalPrompts = prompts.length;
    const lockedPrompts = prompts.filter(p => p.is_locked).length;
    const unlockedPrompts = totalPrompts - lockedPrompts;
    const lockedPercentage = totalPrompts > 0 ? Math.round((lockedPrompts / totalPrompts) * 100) : 0;
    return { totalPrompts, lockedPrompts, unlockedPrompts, lockedPercentage };
  }, [prompts]);

  const filteredPrompts = useMemo(() => {
    let filtered = [...prompts];

    if (selectedCategory !== 'All') {
      filtered = filtered.filter((p) => p.category === selectedCategory);
    }

    if (lockFilter !== 'all') {
      filtered = filtered.filter((p) =>
        lockFilter === 'locked' ? p.is_locked : !p.is_locked
      );
    }

    if (searchQuery) {
      const query = searchQuery.toLowerCase();
      filtered = filtered.filter(
        (p) =>
          p.title.toLowerCase().includes(query) ||
          p.content.toLowerCase().includes(query) ||
          p.category.toLowerCase().includes(query) ||
          p.tags.some((tag) => tag.toLowerCase().includes(query))
      );
    }

    filtered.sort((a, b) => {
      let aVal: any = a[sortField];
      let bVal: any = b[sortField];

      if (sortField === 'title') {
        aVal = aVal.toLowerCase();
        bVal = bVal.toLowerCase();
      }

      if (sortOrder === 'asc') {
        return aVal > bVal ? 1 : -1;
      } else {
        return aVal < bVal ? 1 : -1;
      }
    });

    return filtered;
  }, [prompts, searchQuery, selectedCategory, lockFilter, sortField, sortOrder]);

  const toggleSort = useCallback((field: SortField) => {
    setSortField((prevField) => {
      if (prevField === field) {
        setSortOrder((prevOrder) => (prevOrder === 'asc' ? 'desc' : 'asc'));
        return field;
      } else {
        setSortOrder('desc');
        return field;
      }
    });
  }, []);

  async function handleSavePrompt(id: string, updates: Partial<Prompt>) {
    const adminSessionToken = localStorage.getItem('admin_session_token');

    if (adminSessionToken) {
      const { data, error } = await supabase.rpc('admin_update_prompt', {
        p_session_token: adminSessionToken,
        p_prompt_id: id,
        p_updates: updates,
      });

      if (error) throw new Error(error.message);
      if (data?.error) throw new Error(data.error);
    } else {
      const { error } = await supabase
        .from('prompts')
        .update(updates)
        .eq('id', id);

      if (error) throw new Error(error.message);
    }

    setPrompts((prev) =>
      prev.map((p) => (p.id === id ? { ...p, ...updates } : p))
    );
  }

  async function handleDeletePrompt() {
    if (!deletingPrompt) return;

    setDeleteLoading(true);
    const promptId = deletingPrompt.id;
    const promptTitle = deletingPrompt.title;

    try {
      console.log('Starting delete process for prompt:', promptId);

      // Check admin session
      const adminSessionToken = localStorage.getItem('admin_session_token');
      const adminId = localStorage.getItem('admin_id');

      console.log('Admin session check:');
      console.log('  Has session token:', !!adminSessionToken);
      console.log('  Admin ID:', adminId);

      if (!adminSessionToken || !adminId) {
        showNotification('Not authenticated as admin', 'error');
        return;
      }

      // Delete image from storage if exists
      if (deletingPrompt.image_path) {
        console.log('Deleting image from storage:', deletingPrompt.image_path);
        const { error: storageError } = await supabase.storage
          .from('prompt-images')
          .remove([deletingPrompt.image_path]);

        if (storageError) {
          console.error('Error deleting image from storage:', storageError);
        } else {
          console.log('Image deleted successfully');
        }
      }

      // Use admin function to delete prompt
      console.log('Calling admin_delete_prompt RPC...');
      const { data, error } = await supabase.rpc('admin_delete_prompt', {
        p_session_token: adminSessionToken,
        p_prompt_id: promptId
      });

      console.log('RPC response:', { data, error });

      if (error) {
        console.error('Delete error:', error);
        throw error;
      }

      if (!data) {
        console.warn('Delete failed - admin session may be invalid');
        showNotification('Delete failed - please login again', 'error');
        return;
      }

      console.log('Delete successful');

      // Update local state
      setPrompts((prev) => {
        const updated = prev.filter((p) => p.id !== promptId);
        console.log('State updated. Prompts before:', prev.length, 'after:', updated.length);
        return updated;
      });

      showNotification(`Prompt "${promptTitle}" deleted successfully`, 'success');
      setDeletingPrompt(null);
    } catch (error: any) {
      console.error('Error deleting prompt:', error);
      showNotification(error.message || 'Failed to delete prompt', 'error');
    } finally {
      setDeleteLoading(false);
    }
  }

  async function handleQuickToggleLock(prompt: Prompt) {
    console.log('🔄 handleQuickToggleLock called');
    console.log('   Prompt ID:', prompt.id);
    console.log('   Current is_locked:', prompt.is_locked);
    console.log('   Will set to:', !prompt.is_locked);

    // Check if admin session exists
    const adminSessionToken = localStorage.getItem('admin_session_token');
    const adminId = localStorage.getItem('admin_id');

    console.log('👤 Admin session check:');
    console.log('   Has session token:', !!adminSessionToken);
    console.log('   Admin ID:', adminId);

    if (!adminSessionToken || !adminId) {
      alert('❌ Admin session not found! Please login again.');
      showNotification('Not authenticated', 'error');
      return;
    }

    setTogglingLockId(prompt.id);
    const newLockStatus = !prompt.is_locked;

    try {
      console.log('📤 Calling admin_update_prompt RPC...');

      // Use admin RPC function to bypass RLS
      const { data, error: updateError } = await supabase.rpc('admin_update_prompt', {
        p_session_token: adminSessionToken,
        p_prompt_id: prompt.id,
        p_updates: {
          is_locked: newLockStatus
        }
      });

      console.log('📥 RPC response received');
      console.log('   Data:', data);
      console.log('   Error:', updateError);

      if (updateError) {
        console.error('❌ RPC error details:', {
          message: updateError.message,
          details: updateError.details,
          hint: updateError.hint,
          code: updateError.code
        });
        throw updateError;
      }

      console.log('✅ Update successful!');

      // Update UI with returned data
      if (data) {
        setPrompts(prev => prev.map(p =>
          p.id === prompt.id ? { ...p, ...data } : p
        ));
      } else {
        // Fallback: optimistic update
        setPrompts(prev => prev.map(p =>
          p.id === prompt.id ? { ...p, is_locked: newLockStatus } : p
        ));
      }

      showNotification(
        `"${prompt.title}" ${newLockStatus ? 'locked' : 'unlocked'}`,
        'success'
      );
    } catch (error: any) {
      console.error('❌ Error:', error);
      showNotification(`Failed: ${error.message}`, 'error');
    } finally {
      console.log('🏁 Clearing loading state');
      setTogglingLockId(null);
    }
  }

  async function handleToggleLock(reason?: string) {
    if (!lockingPrompt) return;

    const adminSessionToken = localStorage.getItem('admin_session_token');
    if (!adminSessionToken) {
      showNotification('Not authenticated', 'error');
      return;
    }

    setLockLoading(true);
    const promptId = lockingPrompt.id;
    const newLockStatus = !lockingPrompt.is_locked;
    const promptTitle = lockingPrompt.title;

    try {
      const updates: any = { is_locked: newLockStatus };
      if (newLockStatus && reason) {
        updates.lock_reason = reason;
      }

      // Use admin RPC function to bypass RLS
      const { data, error: updateError } = await supabase.rpc('admin_update_prompt', {
        p_session_token: adminSessionToken,
        p_prompt_id: promptId,
        p_updates: updates
      });

      if (updateError) throw updateError;

      setLockingPrompt(null);
      await fetchPrompts();

      showNotification(
        `Content "${promptTitle}" ${newLockStatus ? 'locked' : 'unlocked'} successfully`,
        'success'
      );
    } catch (error: any) {
      console.error('Error toggling lock:', error);
      showNotification(error.message || 'Failed to update lock status', 'error');
    } finally {
      setLockLoading(false);
    }
  }

  async function handleBulkLock(lock: boolean, reason?: string) {
    if (selectedPrompts.size === 0) return;

    try {
      const ids = Array.from(selectedPrompts);

      const { data, error } = await supabase.rpc(
        lock ? 'bulk_lock_content' : 'bulk_unlock_content',
        {
          content_type: 'prompt',
          content_ids: ids,
          reason: reason || null
        }
      );

      if (error) throw error;

      await fetchPrompts();
      setSelectedPrompts(new Set());
      showNotification(
        data.message || `${ids.length} content(s) ${lock ? 'locked' : 'unlocked'} successfully`,
        'success'
      );
    } catch (error: any) {
      showNotification(error.message || 'Failed to update content', 'error');
    }
  }

  function toggleSelectPrompt(id: string) {
    setSelectedPrompts(prev => {
      const newSet = new Set(prev);
      if (newSet.has(id)) {
        newSet.delete(id);
      } else {
        newSet.add(id);
      }
      return newSet;
    });
  }

  function toggleSelectAll() {
    if (selectedPrompts.size === filteredPrompts.length) {
      setSelectedPrompts(new Set());
    } else {
      setSelectedPrompts(new Set(filteredPrompts.map(p => p.id)));
    }
  }

  function showNotification(message: string, type: 'success' | 'error') {
    setNotification({ message, type });
    setTimeout(() => setNotification(null), 4000);
  }

  function formatDate(dateString: string) {
    return new Date(dateString).toLocaleDateString('en-US', {
      year: 'numeric',
      month: 'short',
      day: 'numeric',
    });
  }

  const sortValue = `${sortField}:${sortOrder}`;
  const SORTS = [
    { v: 'created_at:desc', label: 'Terbaru' },
    { v: 'created_at:asc', label: 'Terlama' },
    { v: 'copy_count:desc', label: 'Paling disalin' },
    { v: 'title:asc', label: 'Tajuk A–Z' },
  ];
  const selectClass =
    'h-10 pl-3 pr-8 bg-white border border-gray-200 rounded-xl text-sm text-gray-700 outline-none focus:border-gray-400 focus:ring-4 focus:ring-gray-100 transition-shadow';

  return (
    <AdminLayout title="Prompt" breadcrumb="Kandungan" onRefresh={fetchPrompts} refreshing={loading}>
      <div className="max-w-6xl mx-auto">
        {/* Header */}
        <div className="flex flex-col sm:flex-row sm:items-end sm:justify-between gap-3 mb-5">
          <div>
            <h1 className="text-2xl font-semibold text-gray-900 tracking-tight">Prompt</h1>
            <p className="text-sm text-gray-500 mt-0.5">Tambah, edit, kunci atau padam prompt dalam galeri.</p>
          </div>
          <div className="flex items-center gap-2 self-start sm:self-auto">
            <button onClick={() => setImportOpen(true)} className="inline-flex items-center gap-2 h-10 px-3.5 rounded-xl border border-gray-200 bg-white text-sm font-medium text-gray-700 hover:bg-gray-50">
              <Upload size={16} /> <span className="hidden sm:inline">Import CSV</span>
            </button>
            <button onClick={exportPrompts} disabled={!filteredPrompts.length} title="Muat turun prompt dipilih, atau senarai yang sedang ditapis" className="inline-flex items-center gap-2 h-10 px-3.5 rounded-xl border border-gray-200 bg-white text-sm font-medium text-gray-700 hover:bg-gray-50 disabled:opacity-40">
              <Download size={16} /> <span className="hidden sm:inline">{selectedPrompts.size ? `Muat turun (${selectedPrompts.size})` : 'Muat turun CSV'}</span>
            </button>
            <button
              onClick={() => setIsUploadModalOpen(true)}
              className="inline-flex items-center justify-center gap-2 h-10 px-4 rounded-xl bg-gray-900 text-white text-sm font-medium hover:bg-gray-800 transition-colors"
            >
              <Plus size={16} strokeWidth={2.25} /> Tambah prompt
            </button>
          </div>
        </div>

        {notification && (
          <div
            className={`fixed top-4 right-4 z-[60] rounded-xl px-4 py-2.5 text-sm font-medium shadow-lg ${
              notification.type === 'success' ? 'bg-gray-900 text-white' : 'bg-red-600 text-white'
            }`}
          >
            {notification.message}
          </div>
        )}

        {/* Stats (click to filter) */}
        <div className="grid grid-cols-3 gap-3 mb-5">
          {[
            { key: 'all' as const, label: 'Jumlah', value: stats.totalPrompts, icon: LayoutGrid },
            { key: 'unlocked' as const, label: 'Terbuka', value: stats.unlockedPrompts, icon: Unlock },
            { key: 'locked' as const, label: 'Dikunci', value: stats.lockedPrompts, icon: Lock },
          ].map((c) => {
            const Icon = c.icon;
            const active = lockFilter === c.key;
            return (
              <button
                key={c.key}
                onClick={() => setLockFilter(c.key)}
                className={`text-left rounded-2xl bg-white border p-4 transition-colors ${active ? 'border-gray-900' : 'border-gray-100 hover:border-gray-200'}`}
              >
                <div className="flex items-center justify-between mb-2">
                  <span className="text-[13px] text-gray-500">{c.label}</span>
                  <Icon size={15} strokeWidth={1.75} className={c.key === 'locked' ? 'text-amber-500' : 'text-gray-300'} />
                </div>
                <p className="text-2xl font-semibold text-gray-900 tabular-nums">{c.value}</p>
                <div className={`mt-2 h-1 rounded-full overflow-hidden ${c.key === 'locked' ? 'bg-gray-100' : ''}`}>
                  {c.key === 'locked' && <div className="h-full bg-amber-500 rounded-full" style={{ width: `${stats.lockedPercentage}%` }} />}
                </div>
              </button>
            );
          })}
        </div>

        {/* Toolbar: one row of filters */}
        <div className="flex flex-col lg:flex-row gap-2 mb-4">
          <div className="relative flex-1">
            <Search className="absolute left-3.5 top-1/2 -translate-y-1/2 text-gray-400 pointer-events-none" size={16} />
            <input
              type="text"
              placeholder="Cari tajuk, kandungan atau tag..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              className="w-full h-10 pl-10 pr-3 bg-white border border-gray-200 rounded-xl text-sm text-gray-900 placeholder-gray-400 outline-none focus:border-gray-400 focus:ring-4 focus:ring-gray-100 transition-shadow"
            />
          </div>
          <div className="flex gap-2 min-w-0">
            <select value={selectedCategory} onChange={(e) => setSelectedCategory(e.target.value)} className={`${selectClass} flex-1 min-w-0 lg:flex-none`}>
              <option value="All">Semua kategori</option>
              {categories.map((cat) => (
                <option key={cat} value={cat}>{cat}</option>
              ))}
            </select>
            <select
              value={sortValue}
              onChange={(e) => {
                const [f, o] = e.target.value.split(':');
                setSortField(f as SortField);
                setSortOrder(o as SortOrder);
              }}
              className={`${selectClass} flex-1 min-w-0 lg:flex-none`}
            >
              {SORTS.map((o) => (
                <option key={o.v} value={o.v}>{o.label}</option>
              ))}
            </select>
            <div className="inline-flex p-1 rounded-xl bg-gray-100 shrink-0">
              {[
                { v: 'gallery' as const, icon: LayoutGrid, label: 'Galeri' },
                { v: 'table' as const, icon: List, label: 'Senarai' },
              ].map((o) => {
                const Icon = o.icon;
                return (
                  <button
                    key={o.v}
                    onClick={() => setViewMode(o.v)}
                    title={o.label}
                    aria-label={o.label}
                    className={`w-9 h-8 rounded-lg flex items-center justify-center transition-colors ${
                      viewMode === o.v ? 'bg-white text-gray-900 shadow-sm' : 'text-gray-500 hover:text-gray-900'
                    }`}
                  >
                    <Icon size={16} />
                  </button>
                );
              })}
            </div>
          </div>
        </div>

        <div className="flex items-center justify-between mb-3 text-xs text-gray-500">
          <span>
            {filteredPrompts.length === prompts.length
              ? `${prompts.length} prompt`
              : `${filteredPrompts.length} daripada ${prompts.length} prompt`}
          </span>
          {filteredPrompts.length > 0 && (
            <button onClick={toggleSelectAll} className="hover:text-gray-900">
              {selectedPrompts.size === filteredPrompts.length ? 'Nyahpilih semua' : 'Pilih semua'}
            </button>
          )}
        </div>

        {loading ? (
          viewMode === 'gallery' ? (
            <div className="grid grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 gap-3 sm:gap-4">
              {Array.from({ length: 8 }).map((_, i) => <AdminGallerySkeleton key={i} />)}
            </div>
          ) : (
            <div className="h-80 rounded-2xl img-skeleton" />
          )
        ) : filteredPrompts.length === 0 ? (
          <div className="rounded-2xl bg-white border border-gray-100 py-16 text-center">
            <Search size={22} className="mx-auto text-gray-300 mb-2" />
            <p className="text-sm text-gray-500">Tiada prompt dijumpai</p>
            {(searchQuery || selectedCategory !== 'All' || lockFilter !== 'all') && (
              <button
                onClick={() => { setSearchQuery(''); setSelectedCategory('All'); setLockFilter('all'); }}
                className="mt-3 text-sm font-medium text-gray-900 hover:underline underline-offset-4"
              >
                Kosongkan penapis
              </button>
            )}
          </div>
        ) : viewMode === 'gallery' ? (
          <div className="grid grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 gap-3 sm:gap-4">
            {filteredPrompts.map((prompt) => (
              <AdminGalleryCard
                key={prompt.id}
                prompt={prompt}
                isSelected={selectedPrompts.has(prompt.id)}
                isToggling={togglingLockId === prompt.id}
                onSelect={() => toggleSelectPrompt(prompt.id)}
                onEdit={() => setEditingPrompt(prompt)}
                onDelete={() => setDeletingPrompt(prompt)}
                onToggleLock={() => handleQuickToggleLock(prompt)}
                formatDate={formatDate}
              />
            ))}
          </div>
        ) : (
          <div className="rounded-2xl bg-white border border-gray-100 overflow-hidden">
            <div className="overflow-x-auto">
              <table className="w-full text-sm">
                <thead>
                  <tr className="border-b border-gray-100 text-left text-xs text-gray-500">
                    <th className="pl-4 pr-2 py-3 w-10">
                      <input
                        type="checkbox"
                        checked={selectedPrompts.size === filteredPrompts.length && filteredPrompts.length > 0}
                        onChange={toggleSelectAll}
                        className="w-4 h-4 rounded border-gray-300 accent-gray-900 cursor-pointer"
                      />
                    </th>
                    <th className="px-2 py-3 font-medium">
                      <button onClick={() => toggleSort('title')} className="inline-flex items-center gap-1 hover:text-gray-900">
                        Prompt <ArrowUpDown size={12} />
                      </button>
                    </th>
                    <th className="px-3 py-3 font-medium hidden sm:table-cell">Kategori</th>
                    <th className="px-3 py-3 font-medium">
                      <button onClick={() => toggleSort('copy_count')} className="inline-flex items-center gap-1 hover:text-gray-900">
                        Salinan <ArrowUpDown size={12} />
                      </button>
                    </th>
                    <th className="px-3 py-3 font-medium hidden md:table-cell">
                      <button onClick={() => toggleSort('created_at')} className="inline-flex items-center gap-1 hover:text-gray-900">
                        Tarikh <ArrowUpDown size={12} />
                      </button>
                    </th>
                    <th className="px-3 py-3 font-medium text-center">Kunci</th>
                    <th className="pl-3 pr-4 py-3 w-20" />
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-100">
                  {filteredPrompts.map((prompt) => (
                    <tr key={prompt.id} className={`group transition-colors ${selectedPrompts.has(prompt.id) ? 'bg-gray-50' : 'hover:bg-gray-50'}`}>
                      <td className="pl-4 pr-2 py-2.5">
                        <input
                          type="checkbox"
                          checked={selectedPrompts.has(prompt.id)}
                          onChange={() => toggleSelectPrompt(prompt.id)}
                          className="w-4 h-4 rounded border-gray-300 accent-gray-900 cursor-pointer"
                        />
                      </td>
                      <td className="px-2 py-2.5">
                        <button onClick={() => setEditingPrompt(prompt)} className="flex items-center gap-3 text-left min-w-0">
                          <span className="relative w-10 h-10 rounded-lg overflow-hidden bg-gray-100 shrink-0">
                            {prompt.image_url && <img src={prompt.image_url} alt="" loading="lazy" className="absolute inset-0 w-full h-full object-cover" />}
                          </span>
                          <span className="min-w-0 max-w-[260px]">
                            <span className="block font-medium text-gray-900 truncate">{prompt.title}</span>
                            <span className="block text-xs text-gray-400 truncate">{prompt.content}</span>
                          </span>
                        </button>
                      </td>
                      <td className="px-3 py-2.5 hidden sm:table-cell">
                        <span className="inline-flex h-6 px-2 items-center rounded-md bg-gray-100 text-xs text-gray-700">{prompt.category}</span>
                      </td>
                      <td className="px-3 py-2.5 text-gray-700 tabular-nums">{(prompt.copy_count || 0).toLocaleString('en-US')}</td>
                      <td className="px-3 py-2.5 text-gray-500 text-xs hidden md:table-cell whitespace-nowrap">{formatDate(prompt.created_at)}</td>
                      <td className="px-3 py-2.5">
                        <div className="flex justify-center">
                          <button
                            onClick={() => handleQuickToggleLock(prompt)}
                            disabled={togglingLockId === prompt.id}
                            title={prompt.is_locked ? 'Klik untuk buka' : 'Klik untuk kunci'}
                            className={`relative inline-flex h-5 w-9 items-center rounded-full transition-colors disabled:opacity-50 ${prompt.is_locked ? 'bg-amber-500' : 'bg-gray-200'}`}
                          >
                            <span className={`inline-block h-4 w-4 rounded-full bg-white shadow transition-transform ${prompt.is_locked ? 'translate-x-[18px]' : 'translate-x-0.5'}`} />
                          </button>
                        </div>
                      </td>
                      <td className="pl-3 pr-4 py-2.5">
                        <div className="flex items-center justify-end gap-1">
                          <button onClick={() => setEditingPrompt(prompt)} className="w-8 h-8 rounded-lg flex items-center justify-center text-gray-500 hover:bg-gray-100 hover:text-gray-900" title="Edit" aria-label="Edit">
                            <Edit size={15} />
                          </button>
                          <button onClick={() => setDeletingPrompt(prompt)} className="w-8 h-8 rounded-lg flex items-center justify-center text-gray-500 hover:bg-red-50 hover:text-red-600" title="Padam" aria-label="Padam">
                            <Trash2 size={15} />
                          </button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        )}
      </div>

      {/* Bulk actions */}
      {selectedPrompts.size > 0 && (
        <div className="fixed bottom-20 lg:bottom-6 left-1/2 lg:left-[calc(50%+120px)] -translate-x-1/2 z-40">
          <div className="flex items-center gap-1 rounded-2xl bg-gray-900 text-white shadow-2xl pl-4 pr-1.5 py-1.5">
            <span className="text-sm font-medium mr-2 whitespace-nowrap">{selectedPrompts.size} dipilih</span>
            <button onClick={() => handleBulkLock(false)} className="inline-flex items-center gap-1.5 h-9 px-3 rounded-xl text-sm hover:bg-white/10">
              <Unlock size={14} /> Buka
            </button>
            <button onClick={() => handleBulkLock(true)} className="inline-flex items-center gap-1.5 h-9 px-3 rounded-xl text-sm hover:bg-white/10">
              <Lock size={14} /> Kunci
            </button>
            <button onClick={() => setBulkDeleteOpen(true)} className="inline-flex items-center gap-1.5 h-9 px-3 rounded-xl text-sm font-medium text-red-500 hover:bg-red-500/15">
              <Trash2 size={14} /> Padam
            </button>
            <span className="w-px h-5 bg-gray-500/40 mx-1" />
            <button onClick={() => setSelectedPrompts(new Set())} className="h-9 px-3 rounded-xl text-sm text-gray-400 hover:bg-gray-500/15">
              Batal
            </button>
          </div>
        </div>
      )}

      <EditPromptModal
        prompt={editingPrompt}
        isOpen={!!editingPrompt}
        onClose={() => setEditingPrompt(null)}
        onSave={handleSavePrompt}
      />

      <DeleteConfirmModal
        isOpen={!!deletingPrompt}
        title="Padam prompt"
        message={`Padam "${deletingPrompt?.title}"? Tindakan ini tidak boleh dibatalkan.`}
        onConfirm={handleDeletePrompt}
        onCancel={() => setDeletingPrompt(null)}
        loading={deleteLoading}
      />

      <DeleteConfirmModal
        isOpen={bulkDeleteOpen}
        title={selectedPrompts.size === prompts.length ? 'Padam semua prompt' : `Padam ${selectedPrompts.size} prompt`}
        message={`${selectedPrompts.size.toLocaleString('en-US')} prompt yang dipilih akan dipadam terus dari galeri, termasuk gambarnya. Tindakan ini tidak boleh dibatalkan.`}
        confirmLabel={`Padam ${selectedPrompts.size.toLocaleString('en-US')} prompt`}
        requireText={selectedPrompts.size >= 10 ? 'PADAM' : undefined}
        loading={bulkDeleting}
        progress={bulkProgress}
        onConfirm={handleBulkDelete}
        onCancel={() => !bulkDeleting && setBulkDeleteOpen(false)}
      />

      <UploadModal
        isOpen={isUploadModalOpen}
        onClose={() => setIsUploadModalOpen(false)}
        onSuccess={fetchPrompts}
      />

      <ContentLockConfirmModal
        isOpen={!!lockingPrompt}
        contentTitle={lockingPrompt?.title || ''}
        currentlyLocked={lockingPrompt?.is_locked || false}
        onConfirm={handleToggleLock}
        onCancel={() => setLockingPrompt(null)}
        loading={lockLoading}
        showReasonInput={true}
      />
      <PromptImportModal
        open={importOpen}
        onClose={() => setImportOpen(false)}
        existing={prompts.map((p) => ({ id: p.id, title: p.title }))}
        categories={allCategories}
        onDone={() => { invalidatePromptsCache(); fetchPrompts(); setNotification({ message: 'Import prompt selesai', type: 'success' }); setTimeout(() => setNotification(null), 3000); }}
      />
    </AdminLayout>
  );
}
