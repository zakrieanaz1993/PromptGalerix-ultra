import { Link, Navigate } from 'react-router-dom';
import { useAuth } from '../hooks/useAuth';
import { useSubscription } from '../hooks/useSubscription';
import styles from './DashboardPage.module.css';

export default function DashboardPage() {
  const { user, loading: authLoading } = useAuth();
  const { subscription, activePlan, loading: subLoading } = useSubscription(user?.id);

  if (!authLoading && !user) return <Navigate to="/auth" replace />;

  const loading = authLoading || subLoading;

  const periodEnd = subscription?.current_period_end
    ? new Date(subscription.current_period_end * 1000).toLocaleDateString('en-MY', {
        year: 'numeric', month: 'long', day: 'numeric',
      })
    : null;

  return (
    <div className={styles.page}>
      <div className={styles.inner}>
        <div className={styles.headerRow}>
          <div>
            <h1 className={styles.title}>Dashboard</h1>
            <p className={styles.subtitle}>{user?.email}</p>
          </div>
          {activePlan && (
            <span className={styles.planBadge}>{activePlan.name}</span>
          )}
        </div>

        <div className={styles.section}>
          <h2 className={styles.sectionTitle}>Subscription</h2>

          {loading ? (
            <div className={styles.skeletonCard} />
          ) : activePlan && subscription ? (
            <div className={styles.subCard}>
              <div className={styles.subCardTop}>
                <div>
                  <p className={styles.subLabel}>Current Plan</p>
                  <p className={styles.subName}>{activePlan.name}</p>
                </div>
                <div className={styles.statusPill}>
                  <span className={styles.statusDot} />
                  {subscription.status.charAt(0).toUpperCase() + subscription.status.slice(1)}
                </div>
              </div>

              <div className={styles.subDetails}>
                <div className={styles.detail}>
                  <span className={styles.detailLabel}>Billing</span>
                  <span className={styles.detailValue}>
                    {activePlan.currencySymbol} {activePlan.price.toFixed(2)}/month
                  </span>
                </div>
                {periodEnd && (
                  <div className={styles.detail}>
                    <span className={styles.detailLabel}>Renews</span>
                    <span className={styles.detailValue}>{periodEnd}</span>
                  </div>
                )}
              </div>

              <ul className={styles.featureList}>
                {activePlan.features.map(f => (
                  <li key={f} className={styles.featureItem}>
                    <span className={styles.featureCheck}>✓</span> {f}
                  </li>
                ))}
              </ul>
            </div>
          ) : (
            <div className={styles.noSubCard}>
              <p className={styles.noSubText}>You don't have an active subscription.</p>
              <Link to="/pricing" className={styles.upgradeBtn}>View Plans</Link>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}