-- ============================================================================
-- Fraud Detection & Security Analytics
-- ============================================================================
-- Queries for identifying suspicious activity, velocity anomalies,
-- account takeover patterns, and summarising flagged transactions.
-- Relies on: transactions, accounts, security_events, customers
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Suspicious Transactions (Statistical Outliers)
-- ----------------------------------------------------------------------------
-- Flag transactions whose amount exceeds 3 standard deviations above the
-- account's historical mean. This is a classic z-score approach: any single
-- transaction that is statistically improbable relative to the account's
-- normal behaviour warrants investigation.
-- ----------------------------------------------------------------------------

WITH account_stats AS (
    SELECT
        account_id,
        AVG(amount)                        AS mean_amount,
        STDDEV(amount)                     AS stddev_amount,
        COUNT(*)                           AS total_txns
    FROM transactions
    GROUP BY account_id
    HAVING COUNT(*) >= 10                  -- need enough history for meaningful stats
)
SELECT
    t.id              AS transaction_id,
    t.account_id,
    c.first_name || ' ' || c.last_name    AS customer_name,
    t.amount,
    t.transaction_type,
    t.category,
    t.merchant,
    t.transaction_date,
    ROUND(s.mean_amount, 2)               AS account_mean,
    ROUND(s.stddev_amount, 2)             AS account_stddev,
    ROUND((t.amount - s.mean_amount) / NULLIF(s.stddev_amount, 0), 2) AS z_score,
    t.is_flagged
FROM transactions t
JOIN account_stats s  ON s.account_id = t.account_id
JOIN accounts a       ON a.id = t.account_id
JOIN customers c      ON c.id = a.customer_id
WHERE (t.amount - s.mean_amount) / NULLIF(s.stddev_amount, 0) > 3
ORDER BY z_score DESC;


-- ----------------------------------------------------------------------------
-- 2. Velocity Check: 5+ Transactions Within a 1-Hour Window
-- ----------------------------------------------------------------------------
-- Rapid-fire transactions on the same account often indicate card testing,
-- bot-driven fraud, or compromised credentials.  We use a window function
-- that counts preceding transactions in the prior 60 minutes.
-- ----------------------------------------------------------------------------

WITH txn_velocity AS (
    SELECT
        t.id              AS transaction_id,
        t.account_id,
        t.amount,
        t.transaction_type,
        t.transaction_date,
        COUNT(*) OVER (
            PARTITION BY t.account_id
            ORDER BY t.transaction_date
            RANGE BETWEEN INTERVAL '1' HOUR PRECEDING AND CURRENT ROW
        ) AS txns_in_last_hour
    FROM transactions t
)
SELECT
    v.transaction_id,
    v.account_id,
    c.first_name || ' ' || c.last_name    AS customer_name,
    c.segment,
    v.amount,
    v.transaction_type,
    v.transaction_date,
    v.txns_in_last_hour
FROM txn_velocity v
JOIN accounts a  ON a.id = v.account_id
JOIN customers c ON c.id = a.customer_id
WHERE v.txns_in_last_hour >= 5
ORDER BY v.account_id, v.transaction_date;


-- ----------------------------------------------------------------------------
-- 3. Account Takeover Indicators
-- ----------------------------------------------------------------------------
-- Pattern: one or more failed logins on an account followed by a financial
-- transaction within 30 minutes of the last failure. This is a classic
-- "credential stuffing then cash out" sequence.
--
-- Approach:
--   (a) Gather the most recent failed login per account.
--   (b) Find the earliest transaction on that account after the failure.
--   (c) If the gap is <= 30 minutes, surface as a potential takeover.
-- ----------------------------------------------------------------------------

WITH failed_logins AS (
    -- Most recent failed login per account
    SELECT
        account_id,
        event_timestamp   AS fail_time,
        ip_address        AS fail_ip,
        ROW_NUMBER() OVER (
            PARTITION BY account_id
            ORDER BY event_timestamp DESC
        ) AS rn
    FROM security_events
    WHERE event_type = 'login_failed'
),
latest_failures AS (
    SELECT account_id, fail_time, fail_ip
    FROM failed_logins
    WHERE rn = 1
),
post_fail_txns AS (
    -- First transaction on the same account after the failed login
    SELECT
        t.id              AS transaction_id,
        t.account_id,
        t.amount,
        t.transaction_type,
        t.transaction_date,
        lf.fail_time,
        lf.fail_ip,
        t.transaction_date - lf.fail_time AS time_gap,
        ROW_NUMBER() OVER (
            PARTITION BY t.account_id
            ORDER BY t.transaction_date ASC
        ) AS rn
    FROM transactions t
    JOIN latest_failures lf ON lf.account_id = t.account_id
    WHERE t.transaction_date > lf.fail_time
      AND t.transaction_date <= lf.fail_time + INTERVAL '30' MINUTE
)
SELECT
    pft.transaction_id,
    pft.account_id,
    c.first_name || ' ' || c.last_name    AS customer_name,
    pft.amount,
    pft.transaction_type,
    pft.fail_time,
    pft.transaction_date                   AS txn_after_fail,
    pft.time_gap,
    pft.fail_ip,
    CASE
        WHEN pft.amount > 1000 THEN 'CRITICAL'
        WHEN pft.amount > 500  THEN 'HIGH'
        ELSE 'MEDIUM'
    END AS risk_level
FROM post_fail_txns pft
JOIN accounts a  ON a.id = pft.account_id
JOIN customers c ON c.id = a.customer_id
WHERE pft.rn = 1                           -- only the very first post-failure txn
ORDER BY pft.amount DESC;


-- ----------------------------------------------------------------------------
-- 4. Flagged Transaction Summary by Severity
-- ----------------------------------------------------------------------------
-- Aggregate view of all flagged transactions correlated with security events,
-- bucketed by severity for operations dashboards.  Uses ROLLUP to include
-- subtotals per severity level and a grand total row.
-- ----------------------------------------------------------------------------

WITH flagged_txns AS (
    SELECT
        t.id              AS transaction_id,
        t.account_id,
        t.amount,
        t.transaction_date,
        -- Derive severity from the amount relative to account history
        CASE
            WHEN t.amount > 10000 THEN 'critical'
            WHEN t.amount > 5000  THEN 'high'
            WHEN t.amount > 1000  THEN 'medium'
            ELSE                       'low'
        END AS derived_severity
    FROM transactions t
    WHERE t.is_flagged = TRUE
),
security_correlation AS (
    -- Check if there is a matching security event within +/- 1 hour
    SELECT DISTINCT
        ft.transaction_id,
        ft.account_id,
        ft.amount,
        ft.derived_severity,
        ft.transaction_date,
        se.event_type,
        se.severity     AS event_severity,
        se.resolved
    FROM flagged_txns ft
    LEFT JOIN security_events se
        ON  se.account_id = ft.account_id
        AND se.event_timestamp BETWEEN ft.transaction_date - INTERVAL '1' HOUR
                                    AND ft.transaction_date + INTERVAL '1' HOUR
)
SELECT
    COALESCE(derived_severity, 'ALL')       AS severity_bucket,
    COUNT(*)                                AS flagged_count,
    ROUND(SUM(amount), 2)                   AS total_flagged_amount,
    ROUND(AVG(amount), 2)                   AS avg_flagged_amount,
    COUNT(DISTINCT account_id)              AS affected_accounts,
    SUM(CASE WHEN event_type IS NOT NULL
             THEN 1 ELSE 0 END)             AS with_security_event,
    SUM(CASE WHEN resolved = TRUE
             THEN 1 ELSE 0 END)             AS resolved_events
FROM security_correlation
GROUP BY ROLLUP(derived_severity)
ORDER BY
    CASE derived_severity
        WHEN 'critical' THEN 1
        WHEN 'high'     THEN 2
        WHEN 'medium'   THEN 3
        WHEN 'low'      THEN 4
        ELSE                  5
    END;
