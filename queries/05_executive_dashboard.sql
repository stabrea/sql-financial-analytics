-- ============================================================================
-- Executive Dashboard KPIs
-- ============================================================================
-- High-level metrics designed for board decks and executive dashboards:
-- summary KPIs, monthly trends with moving averages, customer acquisition
-- curves, and risk exposure breakdown.
-- Relies on: customers, accounts, transactions, loans, security_events
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Summary Metrics (Single-Row Scorecard)
-- ----------------------------------------------------------------------------
-- A single row with the numbers every executive asks for:
--   - Total customers (active)
--   - Assets under management (sum of all account balances)
--   - 30-day transaction volume and count
--   - Fraud rate (flagged / total in the last 30 days)
--   - Total loan book outstanding
--   - Portfolio delinquency rate
-- ----------------------------------------------------------------------------

WITH customer_metrics AS (
    SELECT
        COUNT(*)                                    AS total_customers,
        SUM(CASE WHEN is_active THEN 1 ELSE 0 END) AS active_customers
    FROM customers
),
account_metrics AS (
    SELECT
        COUNT(*)           AS total_accounts,
        SUM(balance)       AS assets_under_management
    FROM accounts
    WHERE status = 'active'
),
txn_30d AS (
    SELECT
        COUNT(*)                                      AS txn_count_30d,
        COALESCE(SUM(amount), 0)                      AS txn_volume_30d,
        SUM(CASE WHEN is_flagged THEN 1 ELSE 0 END)  AS flagged_count_30d
    FROM transactions
    WHERE transaction_date >= CURRENT_TIMESTAMP - INTERVAL '30' DAY
),
loan_metrics AS (
    SELECT
        COUNT(*)                        AS total_loans,
        SUM(remaining_balance)          AS total_outstanding,
        SUM(CASE WHEN status IN ('delinquent', 'defaulted')
                 THEN 1 ELSE 0 END)    AS troubled_loans
    FROM loans
)
SELECT
    cm.total_customers,
    cm.active_customers,
    am.total_accounts,
    ROUND(am.assets_under_management, 2)                         AS aum,
    t.txn_count_30d,
    ROUND(t.txn_volume_30d, 2)                                   AS txn_volume_30d,
    t.flagged_count_30d,
    ROUND(100.0 * t.flagged_count_30d / NULLIF(t.txn_count_30d, 0), 4)
                                                                 AS fraud_rate_pct,
    lm.total_loans,
    ROUND(lm.total_outstanding, 2)                               AS loan_book_outstanding,
    lm.troubled_loans,
    ROUND(100.0 * lm.troubled_loans / NULLIF(lm.total_loans, 0), 2)
                                                                 AS portfolio_delinquency_pct
FROM customer_metrics cm
CROSS JOIN account_metrics am
CROSS JOIN txn_30d t
CROSS JOIN loan_metrics lm;


-- ----------------------------------------------------------------------------
-- 2. Monthly Financial Summary with 3-Month Moving Average
-- ----------------------------------------------------------------------------
-- Transaction volume and count by month, plus a trailing 3-month moving
-- average to smooth seasonal noise. Executives use this to spot trends
-- without being distracted by one-off spikes.
-- ----------------------------------------------------------------------------

WITH monthly_summary AS (
    SELECT
        DATE_TRUNC('month', transaction_date)::DATE     AS txn_month,
        COUNT(*)                                        AS txn_count,
        SUM(amount)                                     AS txn_volume,
        SUM(CASE WHEN is_flagged THEN 1 ELSE 0 END)    AS flagged_count,
        SUM(CASE WHEN transaction_type = 'debit'
                 THEN amount ELSE 0 END)                AS total_debits,
        SUM(CASE WHEN transaction_type = 'credit'
                 THEN amount ELSE 0 END)                AS total_credits
    FROM transactions
    GROUP BY DATE_TRUNC('month', transaction_date)
)
SELECT
    txn_month,
    txn_count,
    ROUND(txn_volume, 2)            AS txn_volume,
    flagged_count,
    ROUND(total_debits, 2)          AS total_debits,
    ROUND(total_credits, 2)         AS total_credits,
    -- 3-month trailing moving averages (current month + 2 prior)
    ROUND(AVG(txn_volume) OVER (
        ORDER BY txn_month
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ), 2)                           AS ma3_volume,
    ROUND(AVG(txn_count) OVER (
        ORDER BY txn_month
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ), 0)                           AS ma3_count,
    -- Month-over-month growth rate
    ROUND(
        100.0 * (txn_volume - LAG(txn_volume) OVER (ORDER BY txn_month))
        / NULLIF(LAG(txn_volume) OVER (ORDER BY txn_month), 0),
        2
    )                               AS mom_growth_pct
FROM monthly_summary
ORDER BY txn_month;


-- ----------------------------------------------------------------------------
-- 3. Customer Acquisition Trend with Cumulative Count
-- ----------------------------------------------------------------------------
-- Shows new customer registrations per month and a running total.
-- Useful for tracking whether growth is accelerating or decelerating.
-- Segments are broken out so the board can see which lines of business
-- are driving acquisition.
-- ----------------------------------------------------------------------------

WITH monthly_registrations AS (
    SELECT
        DATE_TRUNC('month', registration_date)::DATE AS reg_month,
        segment,
        COUNT(*)                                     AS new_customers
    FROM customers
    GROUP BY DATE_TRUNC('month', registration_date), segment
)
SELECT
    reg_month,
    segment,
    new_customers,
    -- Cumulative customers within each segment
    SUM(new_customers) OVER (
        PARTITION BY segment
        ORDER BY reg_month
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS cumulative_segment_customers,
    -- Cumulative across all segments (grand total)
    SUM(new_customers) OVER (
        ORDER BY reg_month
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS cumulative_all_customers,
    -- Share of that month's signups from this segment
    ROUND(
        100.0 * new_customers
        / NULLIF(SUM(new_customers) OVER (PARTITION BY reg_month), 0),
        1
    ) AS segment_share_pct
FROM monthly_registrations
ORDER BY reg_month, segment;


-- ----------------------------------------------------------------------------
-- 4. Risk Exposure by Segment
-- ----------------------------------------------------------------------------
-- Combines loan exposure, account balances, and security event density
-- by customer segment. Gives the risk committee a single view of where
-- the bank's exposure is concentrated and how active threats compare.
-- Uses ROLLUP for subtotals and grand total.
-- ----------------------------------------------------------------------------

WITH segment_loans AS (
    SELECT
        c.segment,
        COUNT(l.id)                     AS loan_count,
        SUM(l.remaining_balance)        AS loan_exposure,
        SUM(CASE WHEN l.status IN ('delinquent', 'defaulted')
                 THEN l.remaining_balance ELSE 0 END)
                                        AS troubled_exposure,
        AVG(c.credit_score)             AS avg_credit_score
    FROM customers c
    LEFT JOIN loans l ON l.customer_id = c.id
    GROUP BY c.segment
),
segment_accounts AS (
    SELECT
        c.segment,
        COUNT(a.id)                     AS account_count,
        SUM(a.balance)                  AS total_deposits
    FROM customers c
    LEFT JOIN accounts a ON a.customer_id = c.id AND a.status = 'active'
    GROUP BY c.segment
),
segment_security AS (
    SELECT
        c.segment,
        COUNT(se.id)                    AS security_events,
        SUM(CASE WHEN se.severity IN ('high', 'critical')
                 THEN 1 ELSE 0 END)    AS high_severity_events,
        SUM(CASE WHEN se.resolved = FALSE
                 THEN 1 ELSE 0 END)    AS unresolved_events
    FROM customers c
    JOIN accounts a       ON a.customer_id = c.id
    LEFT JOIN security_events se ON se.account_id = a.id
    GROUP BY c.segment
)
SELECT
    COALESCE(sl.segment, 'ALL')                      AS segment,
    sl.loan_count,
    ROUND(sl.loan_exposure, 2)                       AS loan_exposure,
    ROUND(sl.troubled_exposure, 2)                   AS troubled_exposure,
    ROUND(100.0 * sl.troubled_exposure
          / NULLIF(sl.loan_exposure, 0), 2)          AS troubled_pct,
    ROUND(sl.avg_credit_score, 0)                    AS avg_credit_score,
    sa.account_count,
    ROUND(sa.total_deposits, 2)                      AS total_deposits,
    ss.security_events,
    ss.high_severity_events,
    ss.unresolved_events
FROM segment_loans sl
JOIN segment_accounts sa  ON sa.segment = sl.segment
JOIN segment_security ss  ON ss.segment = sl.segment

UNION ALL

-- Grand total row
SELECT
    'ALL'                                            AS segment,
    SUM(sl.loan_count),
    ROUND(SUM(sl.loan_exposure), 2),
    ROUND(SUM(sl.troubled_exposure), 2),
    ROUND(100.0 * SUM(sl.troubled_exposure)
          / NULLIF(SUM(sl.loan_exposure), 0), 2),
    ROUND(AVG(sl.avg_credit_score), 0),
    SUM(sa.account_count),
    ROUND(SUM(sa.total_deposits), 2),
    SUM(ss.security_events),
    SUM(ss.high_severity_events),
    SUM(ss.unresolved_events)
FROM segment_loans sl
JOIN segment_accounts sa  ON sa.segment = sl.segment
JOIN segment_security ss  ON ss.segment = sl.segment

ORDER BY segment;
