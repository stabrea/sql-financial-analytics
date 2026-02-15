-- ============================================================================
-- Advanced SQL Analytics
-- ============================================================================
-- Demonstrates advanced SQL techniques: recursive CTEs, ranking functions,
-- pivot-style conditional aggregation, gap-and-island detection, and
-- cumulative distribution functions.
-- Relies on: transactions, accounts, customers
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Recursive CTE: Transaction Chain Analysis
-- ----------------------------------------------------------------------------
-- Trace chains of transfers between accounts. When account A transfers to
-- account B, which then transfers to account C, we want to see the full
-- money trail. This is invaluable for AML (anti-money-laundering) teams
-- tracing fund flows.
--
-- Assumption: a transfer's description field contains the destination
-- account id in the format "Transfer to account <id>".
-- The recursion terminates at depth 10 or when no further transfers exist.
-- ----------------------------------------------------------------------------

WITH RECURSIVE transfer_chain AS (
    -- Anchor: all transfer-type transactions as chain starters
    SELECT
        t.id                AS origin_txn_id,
        t.id                AS current_txn_id,
        t.account_id        AS source_account,
        CAST(SUBSTRING(t.description FROM 'Transfer to account (\d+)') AS INT)
                            AS dest_account,
        t.amount,
        t.transaction_date,
        1                   AS chain_depth,
        ARRAY[t.account_id] AS visited_accounts
    FROM transactions t
    WHERE t.transaction_type = 'transfer'
      AND t.description LIKE 'Transfer to account%'

    UNION ALL

    -- Recursive: find the next outbound transfer from the destination account
    SELECT
        tc.origin_txn_id,
        t2.id               AS current_txn_id,
        t2.account_id       AS source_account,
        CAST(SUBSTRING(t2.description FROM 'Transfer to account (\d+)') AS INT)
                            AS dest_account,
        t2.amount,
        t2.transaction_date,
        tc.chain_depth + 1,
        tc.visited_accounts || t2.account_id
    FROM transfer_chain tc
    JOIN transactions t2
        ON  t2.account_id = tc.dest_account
        AND t2.transaction_type = 'transfer'
        AND t2.description LIKE 'Transfer to account%'
        AND t2.transaction_date > tc.transaction_date         -- forward in time
        AND t2.account_id != ALL(tc.visited_accounts)         -- prevent cycles
    WHERE tc.chain_depth < 10                                 -- safety limit
)
SELECT
    origin_txn_id,
    chain_depth,
    source_account,
    dest_account,
    amount,
    transaction_date,
    visited_accounts AS account_trail
FROM transfer_chain
ORDER BY origin_txn_id, chain_depth;


-- ----------------------------------------------------------------------------
-- 2. Top-N Transactions Per Customer Using ROW_NUMBER
-- ----------------------------------------------------------------------------
-- For each customer, retrieve their 5 largest transactions. This is a
-- classic top-N-per-group problem elegantly solved with ROW_NUMBER.
-- Useful for relationship managers preparing for client meetings.
-- ----------------------------------------------------------------------------

WITH ranked_txns AS (
    SELECT
        c.id              AS customer_id,
        c.first_name || ' ' || c.last_name AS customer_name,
        c.segment,
        t.id              AS transaction_id,
        a.account_type,
        t.amount,
        t.transaction_type,
        t.category,
        t.merchant,
        t.transaction_date,
        ROW_NUMBER() OVER (
            PARTITION BY c.id
            ORDER BY t.amount DESC
        ) AS txn_rank
    FROM customers c
    JOIN accounts a     ON a.customer_id = c.id
    JOIN transactions t ON t.account_id = a.id
)
SELECT
    customer_id,
    customer_name,
    segment,
    txn_rank,
    transaction_id,
    account_type,
    amount,
    transaction_type,
    category,
    merchant,
    transaction_date
FROM ranked_txns
WHERE txn_rank <= 5
ORDER BY customer_id, txn_rank;


-- ----------------------------------------------------------------------------
-- 3. Pivot Monthly Totals with CASE Expressions
-- ----------------------------------------------------------------------------
-- Produce a crosstab of monthly transaction volume by transaction type.
-- SQL doesn't have a native PIVOT keyword in standard form, but conditional
-- aggregation with CASE achieves the same result. Twelve months are shown
-- as columns for the most recent calendar year.
-- ----------------------------------------------------------------------------

SELECT
    DATE_TRUNC('month', t.transaction_date)::DATE  AS txn_month,

    -- Volume by type
    ROUND(SUM(CASE WHEN t.transaction_type = 'debit'
                   THEN t.amount ELSE 0 END), 2)   AS debit_volume,
    ROUND(SUM(CASE WHEN t.transaction_type = 'credit'
                   THEN t.amount ELSE 0 END), 2)   AS credit_volume,
    ROUND(SUM(CASE WHEN t.transaction_type = 'transfer'
                   THEN t.amount ELSE 0 END), 2)   AS transfer_volume,
    ROUND(SUM(CASE WHEN t.transaction_type = 'fee'
                   THEN t.amount ELSE 0 END), 2)   AS fee_volume,
    ROUND(SUM(CASE WHEN t.transaction_type = 'refund'
                   THEN t.amount ELSE 0 END), 2)   AS refund_volume,

    -- Count by type
    SUM(CASE WHEN t.transaction_type = 'debit'    THEN 1 ELSE 0 END) AS debit_count,
    SUM(CASE WHEN t.transaction_type = 'credit'   THEN 1 ELSE 0 END) AS credit_count,
    SUM(CASE WHEN t.transaction_type = 'transfer' THEN 1 ELSE 0 END) AS transfer_count,
    SUM(CASE WHEN t.transaction_type = 'fee'      THEN 1 ELSE 0 END) AS fee_count,
    SUM(CASE WHEN t.transaction_type = 'refund'   THEN 1 ELSE 0 END) AS refund_count,

    -- Totals
    COUNT(*)                     AS total_txn_count,
    ROUND(SUM(t.amount), 2)     AS total_volume

FROM transactions t
WHERE t.transaction_date >= DATE_TRUNC('year', CURRENT_DATE)   -- current calendar year
GROUP BY DATE_TRUNC('month', t.transaction_date)
ORDER BY txn_month;


-- ----------------------------------------------------------------------------
-- 4. Gap and Island Analysis on Transaction Dates
-- ----------------------------------------------------------------------------
-- Identify continuous "islands" of daily activity and "gaps" of inactivity
-- for each account. An island is a stretch of consecutive calendar days
-- with at least one transaction. Gaps are the silent periods between islands.
--
-- Business use: dormancy detection, engagement scoring, and compliance
-- reporting (e.g., accounts with > 90-day gaps may need status review).
-- ----------------------------------------------------------------------------

WITH daily_activity AS (
    -- Distinct active days per account
    SELECT DISTINCT
        account_id,
        DATE(transaction_date) AS active_date
    FROM transactions
),
island_markers AS (
    -- Subtract a row number (in days) to create a group identifier.
    -- Consecutive dates produce the same group_id.
    SELECT
        account_id,
        active_date,
        active_date - (ROW_NUMBER() OVER (
            PARTITION BY account_id
            ORDER BY active_date
        ))::INT AS island_group
    FROM daily_activity
),
islands AS (
    SELECT
        account_id,
        island_group,
        MIN(active_date)                           AS island_start,
        MAX(active_date)                           AS island_end,
        (MAX(active_date) - MIN(active_date) + 1)  AS island_length_days,
        COUNT(*)                                   AS active_days_in_island
    FROM island_markers
    GROUP BY account_id, island_group
),
gaps AS (
    -- Gaps are the spaces between consecutive islands on the same account
    SELECT
        account_id,
        island_end                                                     AS prev_island_end,
        LEAD(island_start) OVER (
            PARTITION BY account_id ORDER BY island_start
        )                                                              AS next_island_start,
        LEAD(island_start) OVER (
            PARTITION BY account_id ORDER BY island_start
        ) - island_end - 1                                             AS gap_days
    FROM islands
)
-- Final output: islands with their subsequent gap
SELECT
    i.account_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    i.island_start,
    i.island_end,
    i.island_length_days,
    i.active_days_in_island,
    g.gap_days                          AS gap_after_island,
    CASE
        WHEN g.gap_days IS NULL     THEN 'Latest Island'
        WHEN g.gap_days > 90        THEN 'Dormancy Risk (>90d)'
        WHEN g.gap_days > 30        THEN 'Moderate Gap (>30d)'
        ELSE                             'Normal'
    END                                 AS gap_classification
FROM islands i
LEFT JOIN gaps g
    ON  g.account_id = i.account_id
    AND g.prev_island_end = i.island_end
JOIN accounts a  ON a.id = i.account_id
JOIN customers c ON c.id = a.customer_id
ORDER BY i.account_id, i.island_start;


-- ----------------------------------------------------------------------------
-- 5. Cumulative Distribution of Transaction Amounts (PERCENT_RANK)
-- ----------------------------------------------------------------------------
-- For each transaction, compute its percentile rank within its account.
-- This enables questions like "What percentage of this account's
-- transactions are smaller than $X?" -- critical for setting dynamic
-- fraud thresholds per account rather than using a single global cutoff.
-- Also includes NTILE for quartile bucketing and CUME_DIST for the
-- cumulative distribution value.
-- ----------------------------------------------------------------------------

WITH txn_distribution AS (
    SELECT
        t.id              AS transaction_id,
        t.account_id,
        a.account_type,
        c.first_name || ' ' || c.last_name AS customer_name,
        t.amount,
        t.transaction_type,
        t.transaction_date,

        -- Percentile rank: 0.0 (smallest) to 1.0 (largest) within account
        ROUND(PERCENT_RANK() OVER (
            PARTITION BY t.account_id
            ORDER BY t.amount
        )::NUMERIC, 4)     AS pct_rank,

        -- Cumulative distribution: proportion of values <= current
        ROUND(CUME_DIST() OVER (
            PARTITION BY t.account_id
            ORDER BY t.amount
        )::NUMERIC, 4)     AS cume_dist,

        -- Quartile bucket (1 = bottom 25%, 4 = top 25%)
        NTILE(4) OVER (
            PARTITION BY t.account_id
            ORDER BY t.amount
        )                   AS quartile,

        -- Account-level stats for context
        COUNT(*) OVER (PARTITION BY t.account_id)               AS account_txn_count,
        ROUND(AVG(t.amount) OVER (PARTITION BY t.account_id), 2) AS account_avg_amount,
        MAX(t.amount) OVER (PARTITION BY t.account_id)          AS account_max_amount
    FROM transactions t
    JOIN accounts a  ON a.id = t.account_id
    JOIN customers c ON c.id = a.customer_id
)
SELECT
    transaction_id,
    account_id,
    account_type,
    customer_name,
    amount,
    transaction_type,
    pct_rank,
    cume_dist,
    quartile,
    account_txn_count,
    account_avg_amount,
    account_max_amount,
    -- Dynamic flag: top 1% within the account
    CASE
        WHEN pct_rank >= 0.99 THEN 'Top 1% - Review'
        WHEN pct_rank >= 0.95 THEN 'Top 5% - Monitor'
        ELSE                       'Normal'
    END AS dynamic_alert_level
FROM txn_distribution
ORDER BY account_id, pct_rank DESC;
