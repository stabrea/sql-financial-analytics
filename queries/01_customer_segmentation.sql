-- ============================================================================
-- Customer Segmentation Analysis
-- ============================================================================
-- RFM scoring, lifetime value estimation, and segment distribution.
-- Compatible with MySQL 8+ and PostgreSQL 12+.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. RFM Scoring (Recency, Frequency, Monetary)
-- ----------------------------------------------------------------------------
-- Assigns each customer an RFM score (1-5 per dimension) using NTILE
-- window functions. Higher scores = more valuable behavior.
-- ----------------------------------------------------------------------------

WITH customer_transactions AS (
    SELECT
        c.id                                            AS customer_id,
        c.first_name,
        c.last_name,
        c.segment,
        MAX(t.transaction_date)                         AS last_transaction_date,
        COUNT(t.id)                                     AS transaction_count,
        COALESCE(SUM(t.amount), 0)                      AS total_spent
    FROM customers c
    LEFT JOIN accounts a   ON a.customer_id = c.id
    LEFT JOIN transactions t ON t.account_id = a.id
    GROUP BY c.id, c.first_name, c.last_name, c.segment
),

rfm_scores AS (
    SELECT
        customer_id,
        first_name,
        last_name,
        segment,
        last_transaction_date,
        transaction_count,
        total_spent,
        -- Recency: 5 = most recent, 1 = least recent
        NTILE(5) OVER (ORDER BY last_transaction_date ASC)  AS recency_score,
        -- Frequency: 5 = most frequent, 1 = least frequent
        NTILE(5) OVER (ORDER BY transaction_count ASC)      AS frequency_score,
        -- Monetary: 5 = highest spender, 1 = lowest spender
        NTILE(5) OVER (ORDER BY total_spent ASC)             AS monetary_score
    FROM customer_transactions
)

SELECT
    customer_id,
    first_name,
    last_name,
    segment,
    last_transaction_date,
    transaction_count,
    total_spent,
    recency_score,
    frequency_score,
    monetary_score,
    (recency_score + frequency_score + monetary_score)  AS rfm_total,
    -- Classify into actionable buckets
    CASE
        WHEN recency_score >= 4 AND frequency_score >= 4 AND monetary_score >= 4
            THEN 'Champion'
        WHEN recency_score >= 4 AND frequency_score >= 3
            THEN 'Loyal'
        WHEN recency_score >= 4 AND frequency_score <= 2
            THEN 'New Customer'
        WHEN recency_score <= 2 AND frequency_score >= 3
            THEN 'At Risk'
        WHEN recency_score <= 2 AND frequency_score <= 2
            THEN 'Lost'
        ELSE 'Potential'
    END                                                  AS rfm_segment
FROM rfm_scores
ORDER BY rfm_total DESC, customer_id;


-- ----------------------------------------------------------------------------
-- 2. Customer Lifetime Value (CLV) Estimation
-- ----------------------------------------------------------------------------
-- Uses average monthly revenue, account tenure, and credit score to
-- estimate a simplified CLV per customer.
-- ----------------------------------------------------------------------------

WITH monthly_revenue AS (
    SELECT
        c.id                                            AS customer_id,
        c.first_name,
        c.last_name,
        c.segment,
        c.credit_score,
        c.registration_date,
        -- Tenure in months (at least 1 to avoid division by zero)
        GREATEST(
            EXTRACT(YEAR FROM CURRENT_DATE) * 12 + EXTRACT(MONTH FROM CURRENT_DATE)
            - (EXTRACT(YEAR FROM c.registration_date) * 12 + EXTRACT(MONTH FROM c.registration_date)),
            1
        )                                               AS tenure_months,
        COALESCE(SUM(t.amount), 0)                      AS total_revenue,
        COUNT(DISTINCT a.id)                             AS account_count
    FROM customers c
    LEFT JOIN accounts a   ON a.customer_id = c.id
    LEFT JOIN transactions t ON t.account_id = a.id AND t.transaction_type = 'credit'
    GROUP BY c.id, c.first_name, c.last_name, c.segment, c.credit_score, c.registration_date
)

SELECT
    customer_id,
    first_name,
    last_name,
    segment,
    credit_score,
    tenure_months,
    total_revenue,
    account_count,
    ROUND(total_revenue / tenure_months, 2)             AS avg_monthly_revenue,
    -- Projected 24-month CLV = avg monthly revenue * 24 * retention factor
    -- Retention factor derived from credit score: higher score = higher retention
    ROUND(
        (total_revenue / tenure_months)
        * 24
        * (credit_score / 850.0),
        2
    )                                                    AS projected_clv_24m
FROM monthly_revenue
ORDER BY projected_clv_24m DESC;


-- ----------------------------------------------------------------------------
-- 3. Segment Distribution Summary
-- ----------------------------------------------------------------------------
-- Aggregates key metrics per segment to compare retail, premium, and
-- business customers at a glance.
-- ----------------------------------------------------------------------------

SELECT
    c.segment,
    COUNT(DISTINCT c.id)                                AS customer_count,
    ROUND(AVG(c.credit_score), 0)                       AS avg_credit_score,
    ROUND(AVG(a.balance), 2)                             AS avg_account_balance,
    COALESCE(SUM(
        CASE WHEN t.transaction_type = 'credit' THEN t.amount ELSE 0 END
    ), 0)                                                AS total_deposits,
    COALESCE(SUM(
        CASE WHEN t.transaction_type = 'debit' THEN t.amount ELSE 0 END
    ), 0)                                                AS total_withdrawals,
    COUNT(t.id)                                          AS total_transactions,
    COUNT(DISTINCT l.id)                                 AS active_loans,
    COALESCE(SUM(l.remaining_balance), 0)                AS total_loan_exposure
FROM customers c
LEFT JOIN accounts a      ON a.customer_id = c.id
LEFT JOIN transactions t  ON t.account_id = a.id
LEFT JOIN loans l         ON l.customer_id = c.id AND l.status IN ('current', 'delinquent')
GROUP BY c.segment
ORDER BY total_deposits DESC;
