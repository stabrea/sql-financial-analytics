-- ============================================================================
-- Transaction Pattern Analysis
-- ============================================================================
-- Monthly trends, category breakdowns, peak-hour analysis, and
-- month-over-month growth metrics.
-- Compatible with MySQL 8+ and PostgreSQL 12+.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Monthly Revenue Trends with Running Totals
-- ----------------------------------------------------------------------------
-- Aggregates credit (inflow) and debit (outflow) per month, then computes
-- a cumulative running total using SUM() OVER.
-- ----------------------------------------------------------------------------

WITH monthly_summary AS (
    SELECT
        EXTRACT(YEAR FROM transaction_date)              AS txn_year,
        EXTRACT(MONTH FROM transaction_date)             AS txn_month,
        SUM(CASE WHEN transaction_type = 'credit'
                 THEN amount ELSE 0 END)                 AS total_inflow,
        SUM(CASE WHEN transaction_type = 'debit'
                 THEN amount ELSE 0 END)                 AS total_outflow,
        SUM(CASE WHEN transaction_type = 'credit'
                 THEN amount
                 WHEN transaction_type = 'debit'
                 THEN -amount
                 ELSE 0 END)                             AS net_flow,
        COUNT(*)                                         AS transaction_count
    FROM transactions
    GROUP BY
        EXTRACT(YEAR FROM transaction_date),
        EXTRACT(MONTH FROM transaction_date)
)

SELECT
    txn_year,
    txn_month,
    total_inflow,
    total_outflow,
    net_flow,
    transaction_count,
    -- Running cumulative net flow across all months
    SUM(net_flow) OVER (
        ORDER BY txn_year, txn_month
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    )                                                    AS cumulative_net_flow,
    -- Running total inflow
    SUM(total_inflow) OVER (
        ORDER BY txn_year, txn_month
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    )                                                    AS cumulative_inflow
FROM monthly_summary
ORDER BY txn_year, txn_month;


-- ----------------------------------------------------------------------------
-- 2. Category Breakdown with ROLLUP
-- ----------------------------------------------------------------------------
-- Shows total amount and count per category, with subtotals by transaction
-- type and a grand total via ROLLUP.
-- ----------------------------------------------------------------------------

SELECT
    COALESCE(transaction_type, 'ALL TYPES')              AS transaction_type,
    COALESCE(category, 'ALL CATEGORIES')                 AS category,
    COUNT(*)                                             AS transaction_count,
    ROUND(SUM(amount), 2)                                AS total_amount,
    ROUND(AVG(amount), 2)                                AS avg_amount,
    ROUND(MIN(amount), 2)                                AS min_amount,
    ROUND(MAX(amount), 2)                                AS max_amount
FROM transactions
GROUP BY ROLLUP(transaction_type, category)
ORDER BY transaction_type, total_amount DESC;


-- ----------------------------------------------------------------------------
-- 3. Peak Transaction Hours
-- ----------------------------------------------------------------------------
-- Extracts the hour from transaction timestamps to find when activity
-- is highest. Useful for capacity planning and fraud detection.
-- ----------------------------------------------------------------------------

SELECT
    EXTRACT(HOUR FROM transaction_date)                  AS hour_of_day,
    COUNT(*)                                             AS transaction_count,
    ROUND(SUM(amount), 2)                                AS total_amount,
    ROUND(AVG(amount), 2)                                AS avg_amount,
    -- Percentage of total transactions
    ROUND(
        COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (),
        2
    )                                                    AS pct_of_total,
    -- Flag peak hours (top 3 by count)
    CASE
        WHEN RANK() OVER (ORDER BY COUNT(*) DESC) <= 3
        THEN 'PEAK'
        ELSE ''
    END                                                  AS peak_flag
FROM transactions
GROUP BY EXTRACT(HOUR FROM transaction_date)
ORDER BY hour_of_day;


-- ----------------------------------------------------------------------------
-- 4. Month-over-Month Growth with LAG
-- ----------------------------------------------------------------------------
-- Compares each month's transaction volume and total amount to the
-- prior month using LAG window function.
-- ----------------------------------------------------------------------------

WITH monthly_metrics AS (
    SELECT
        EXTRACT(YEAR FROM transaction_date)              AS txn_year,
        EXTRACT(MONTH FROM transaction_date)             AS txn_month,
        COUNT(*)                                         AS transaction_count,
        ROUND(SUM(amount), 2)                            AS total_amount
    FROM transactions
    GROUP BY
        EXTRACT(YEAR FROM transaction_date),
        EXTRACT(MONTH FROM transaction_date)
)

SELECT
    txn_year,
    txn_month,
    transaction_count,
    total_amount,
    -- Previous month values
    LAG(transaction_count) OVER (
        ORDER BY txn_year, txn_month
    )                                                    AS prev_month_count,
    LAG(total_amount) OVER (
        ORDER BY txn_year, txn_month
    )                                                    AS prev_month_amount,
    -- Count growth %
    ROUND(
        (transaction_count - LAG(transaction_count) OVER (ORDER BY txn_year, txn_month))
        * 100.0
        / NULLIF(LAG(transaction_count) OVER (ORDER BY txn_year, txn_month), 0),
        2
    )                                                    AS count_growth_pct,
    -- Amount growth %
    ROUND(
        (total_amount - LAG(total_amount) OVER (ORDER BY txn_year, txn_month))
        * 100.0
        / NULLIF(LAG(total_amount) OVER (ORDER BY txn_year, txn_month), 0),
        2
    )                                                    AS amount_growth_pct
FROM monthly_metrics
ORDER BY txn_year, txn_month;
