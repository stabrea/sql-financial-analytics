-- ============================================================================
-- Loan Portfolio Analysis
-- ============================================================================
-- Queries for risk classification, delinquency tracking, interest income
-- projections, and concentration analysis across the loan book.
-- Relies on: loans, customers
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. Risk Tier Classification
-- ----------------------------------------------------------------------------
-- Standard credit-score bands used by lenders:
--   Prime        : 740 - 850  (lowest default probability)
--   Near-Prime   : 670 - 739  (moderate risk)
--   Subprime     : 300 - 669  (highest default probability)
--
-- Each loan is tagged with its risk tier so downstream analytics can
-- aggregate exposure, pricing, and performance by cohort.
-- ----------------------------------------------------------------------------

SELECT
    l.id                AS loan_id,
    c.id                AS customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.credit_score,
    CASE
        WHEN c.credit_score >= 740 THEN 'Prime'
        WHEN c.credit_score >= 670 THEN 'Near-Prime'
        ELSE                            'Subprime'
    END                 AS risk_tier,
    l.loan_type,
    l.principal,
    l.interest_rate,
    l.term_months,
    l.status,
    l.remaining_balance,
    l.monthly_payment,
    -- Expected total interest over the life of the loan
    ROUND(l.monthly_payment * l.term_months - l.principal, 2) AS expected_total_interest
FROM loans l
JOIN customers c ON c.id = l.customer_id
ORDER BY c.credit_score DESC, l.principal DESC;


-- ----------------------------------------------------------------------------
-- 2. Delinquency Rate by Segment
-- ----------------------------------------------------------------------------
-- Business question: which customer segment carries the most delinquency risk?
-- We calculate both count-based and balance-weighted delinquency rates.
-- A loan is considered "troubled" if its status is delinquent or defaulted.
-- ----------------------------------------------------------------------------

WITH loan_status_flags AS (
    SELECT
        c.segment,
        l.id            AS loan_id,
        l.principal,
        l.remaining_balance,
        l.status,
        CASE
            WHEN l.status IN ('delinquent', 'defaulted') THEN 1
            ELSE 0
        END AS is_troubled
    FROM loans l
    JOIN customers c ON c.id = l.customer_id
),
segment_totals AS (
    SELECT
        segment,
        COUNT(*)                                    AS total_loans,
        SUM(is_troubled)                            AS troubled_loans,
        SUM(principal)                              AS total_principal,
        SUM(remaining_balance)                      AS total_remaining,
        SUM(CASE WHEN is_troubled = 1
                 THEN remaining_balance ELSE 0 END) AS troubled_balance
    FROM loan_status_flags
    GROUP BY segment
)
SELECT
    segment,
    total_loans,
    troubled_loans,
    ROUND(100.0 * troubled_loans / NULLIF(total_loans, 0), 2)
        AS delinquency_rate_pct,
    ROUND(total_principal, 2)       AS total_principal,
    ROUND(troubled_balance, 2)      AS troubled_balance,
    ROUND(100.0 * troubled_balance / NULLIF(total_remaining, 0), 2)
        AS balance_weighted_delinquency_pct
FROM segment_totals
ORDER BY delinquency_rate_pct DESC;


-- ----------------------------------------------------------------------------
-- 3. Interest Income Projection with Window Functions
-- ----------------------------------------------------------------------------
-- For each loan, project remaining interest income (simplified straight-line
-- approximation: remaining_balance * interest_rate * remaining_term_fraction).
-- Then rank loans by projected income within each loan type and compute a
-- running cumulative total so the treasury team can see income concentration.
-- ----------------------------------------------------------------------------

WITH income_projection AS (
    SELECT
        l.id                AS loan_id,
        c.first_name || ' ' || c.last_name AS customer_name,
        c.segment,
        l.loan_type,
        l.principal,
        l.remaining_balance,
        l.interest_rate,
        l.term_months,
        l.start_date,
        -- Approximate remaining months: term minus elapsed
        GREATEST(
            l.term_months - EXTRACT(MONTH FROM AGE(CURRENT_DATE, l.start_date))
                          - 12 * EXTRACT(YEAR FROM AGE(CURRENT_DATE, l.start_date)),
            0
        ) AS remaining_months,
        -- Projected remaining interest (simple approximation)
        ROUND(
            l.remaining_balance
            * (l.interest_rate / 100.0)
            * GREATEST(
                  l.term_months - EXTRACT(MONTH FROM AGE(CURRENT_DATE, l.start_date))
                                - 12 * EXTRACT(YEAR FROM AGE(CURRENT_DATE, l.start_date)),
                  0
              ) / 12.0,
            2
        ) AS projected_remaining_interest
    FROM loans l
    JOIN customers c ON c.id = l.customer_id
    WHERE l.status IN ('current', 'delinquent')   -- only active loans
)
SELECT
    loan_id,
    customer_name,
    segment,
    loan_type,
    principal,
    remaining_balance,
    interest_rate,
    remaining_months,
    projected_remaining_interest,
    -- Rank within loan type by projected interest (descending)
    ROW_NUMBER() OVER (
        PARTITION BY loan_type
        ORDER BY projected_remaining_interest DESC
    ) AS income_rank_in_type,
    -- Cumulative interest income within loan type
    SUM(projected_remaining_interest) OVER (
        PARTITION BY loan_type
        ORDER BY projected_remaining_interest DESC
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS cumulative_interest_in_type,
    -- Percentage of total projected interest across all loans
    ROUND(
        100.0 * projected_remaining_interest
        / NULLIF(SUM(projected_remaining_interest) OVER (), 0),
        2
    ) AS pct_of_total_projected
FROM income_projection
ORDER BY loan_type, income_rank_in_type;


-- ----------------------------------------------------------------------------
-- 4. Loan Concentration Analysis
-- ----------------------------------------------------------------------------
-- Regulators and risk committees care about portfolio concentration:
--   - By loan type (product mix)
--   - By customer segment (demographic mix)
--   - By risk tier (credit quality mix)
-- GROUPING SETS produce all three views in a single pass, plus a grand total.
-- ----------------------------------------------------------------------------

SELECT
    COALESCE(l.loan_type, 'ALL')     AS loan_type,
    COALESCE(c.segment, 'ALL')       AS customer_segment,
    COALESCE(
        CASE
            WHEN c.credit_score >= 740 THEN 'Prime'
            WHEN c.credit_score >= 670 THEN 'Near-Prime'
            ELSE                            'Subprime'
        END,
        'ALL'
    )                                AS risk_tier,
    COUNT(*)                         AS loan_count,
    ROUND(SUM(l.principal), 2)       AS total_principal,
    ROUND(SUM(l.remaining_balance), 2) AS total_remaining,
    ROUND(AVG(l.interest_rate), 3)   AS avg_interest_rate,
    ROUND(AVG(c.credit_score), 0)    AS avg_credit_score,
    -- Share of the entire portfolio
    ROUND(
        100.0 * SUM(l.principal) / NULLIF(SUM(SUM(l.principal)) OVER (), 0),
        2
    ) AS pct_of_portfolio
FROM loans l
JOIN customers c ON c.id = l.customer_id
GROUP BY GROUPING SETS (
    (l.loan_type),
    (c.segment),
    (CASE
        WHEN c.credit_score >= 740 THEN 'Prime'
        WHEN c.credit_score >= 670 THEN 'Near-Prime'
        ELSE                            'Subprime'
    END),
    ()                               -- grand total
)
ORDER BY
    loan_type,
    customer_segment,
    risk_tier;
