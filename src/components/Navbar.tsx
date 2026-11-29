import { useState } from 'react';
import { Link, useNavigate, useLocation } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';
import { supabase } from '../lib/supabase';
import styles from './Navbar.module.css';

export default function Navbar() {
  const { user } = useAuth();
  const { activePlan } = useSubscription(user?.id);
  const navigate = useNavigate();
  const location = useLocation();
  const [signingOut, setSigningOut] = useState(false);

  async function handleSignOut() {
    setSigningOut(true);
    await supabase.auth.signOut();
    navigate('/');
    setSigningOut(false);
  }

  return (
    <nav className={styles.navbar}>
      <div className={styles.inner}>
        <Link to="/" className={styles.logo}>
          <span className={styles.logoIcon}>✦</span>
          PromptGalerix
        </Link>

        <div className={styles.links}>
          <Link to="/pricing" className={`${styles.link} ${location.pathname === '/pricing' ? styles.active : ''}`}>
            Pricing
          </Link>
          {user && (
            <Link to="/dashboard" className={`${styles.link} ${location.pathname === '/dashboard' ? styles.active : ''}`}>
              Dashboard
            </Link>
          )}
        </div>

        <div className={styles.actions}>
          {activePlan && (
            <span className={styles.planBadge}>{activePlan.name}</span>
          )}
          {user ? (
            <button className={styles.signOutBtn} onClick={handleSignOut} disabled={signingOut}>
              {signingOut ? 'Signing out…' : 'Sign Out'}
            </button>
          ) : (
            <Link to="/auth" className={styles.signInBtn}>Sign In</Link>
          )}
        </div>
      </div>
    </nav>
  );
}