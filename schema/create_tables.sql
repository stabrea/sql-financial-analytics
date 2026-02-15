-- ============================================================================
-- Financial Analytics Database Schema
-- ============================================================================
-- A normalized relational schema for financial services analytics.
-- Covers customer management, accounts, transactions, loans, and security.
-- Compatible with MySQL 8+ and PostgreSQL 12+.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- customers: Core customer records with segmentation and credit data
-- ----------------------------------------------------------------------------
CREATE TABLE customers (
    id              INT PRIMARY KEY,
    first_name      VARCHAR(50)  NOT NULL,
    last_name       VARCHAR(50)  NOT NULL,
    email           VARCHAR(120) NOT NULL UNIQUE,
    segment         VARCHAR(20)  NOT NULL CHECK (segment IN ('retail', 'premium', 'business')),
    registration_date DATE       NOT NULL,
    credit_score    INT          NOT NULL CHECK (credit_score BETWEEN 300 AND 850),
    city            VARCHAR(80),
    state_code      CHAR(2),
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE
);

-- ----------------------------------------------------------------------------
-- accounts: Bank accounts linked to customers (checking, savings, credit)
-- ----------------------------------------------------------------------------
CREATE TABLE accounts (
    id              INT PRIMARY KEY,
    customer_id     INT          NOT NULL,
    account_type    VARCHAR(20)  NOT NULL CHECK (account_type IN ('checking', 'savings', 'credit', 'investment')),
    balance         DECIMAL(15,2) NOT NULL DEFAULT 0.00,
    currency        CHAR(3)      NOT NULL DEFAULT 'USD',
    opened_date     DATE         NOT NULL,
    status          VARCHAR(15)  NOT NULL CHECK (status IN ('active', 'closed', 'frozen', 'dormant')),
    FOREIGN KEY (customer_id) REFERENCES customers(id)
);

CREATE INDEX idx_accounts_customer ON accounts(customer_id);
CREATE INDEX idx_accounts_status   ON accounts(status);

-- ----------------------------------------------------------------------------
-- transactions: Individual financial transactions on accounts
-- ----------------------------------------------------------------------------
CREATE TABLE transactions (
    id                INT PRIMARY KEY,
    account_id        INT            NOT NULL,
    transaction_type  VARCHAR(15)    NOT NULL CHECK (transaction_type IN ('debit', 'credit', 'transfer', 'fee', 'refund')),
    amount            DECIMAL(12,2)  NOT NULL CHECK (amount > 0),
    category          VARCHAR(30)    NOT NULL,
    merchant          VARCHAR(100),
    transaction_date  TIMESTAMP      NOT NULL,
    description       VARCHAR(255),
    is_flagged        BOOLEAN        NOT NULL DEFAULT FALSE,
    FOREIGN KEY (account_id) REFERENCES accounts(id)
);

CREATE INDEX idx_txn_account    ON transactions(account_id);
CREATE INDEX idx_txn_date       ON transactions(transaction_date);
CREATE INDEX idx_txn_category   ON transactions(category);
CREATE INDEX idx_txn_flagged    ON transactions(is_flagged);

-- ----------------------------------------------------------------------------
-- loans: Loan products issued to customers
-- ----------------------------------------------------------------------------
CREATE TABLE loans (
    id              INT PRIMARY KEY,
    customer_id     INT            NOT NULL,
    loan_type       VARCHAR(20)    NOT NULL CHECK (loan_type IN ('personal', 'mortgage', 'auto', 'business')),
    principal       DECIMAL(15,2)  NOT NULL CHECK (principal > 0),
    interest_rate   DECIMAL(5,3)   NOT NULL CHECK (interest_rate > 0),
    term_months     INT            NOT NULL CHECK (term_months > 0),
    start_date      DATE           NOT NULL,
    status          VARCHAR(15)    NOT NULL CHECK (status IN ('current', 'delinquent', 'paid_off', 'defaulted')),
    monthly_payment DECIMAL(10,2)  NOT NULL CHECK (monthly_payment > 0),
    remaining_balance DECIMAL(15,2) NOT NULL DEFAULT 0.00,
    FOREIGN KEY (customer_id) REFERENCES customers(id)
);

CREATE INDEX idx_loans_customer ON loans(customer_id);
CREATE INDEX idx_loans_status   ON loans(status);

-- ----------------------------------------------------------------------------
-- security_events: Audit log for account security incidents
-- ----------------------------------------------------------------------------
CREATE TABLE security_events (
    id              INT PRIMARY KEY,
    account_id      INT          NOT NULL,
    event_type      VARCHAR(30)  NOT NULL CHECK (event_type IN (
                        'login_failed', 'login_success', 'password_reset',
                        'suspicious_activity', 'account_locked', 'ip_change',
                        'device_change', 'large_transfer'
                    )),
    ip_address      VARCHAR(45)  NOT NULL,
    user_agent      VARCHAR(255),
    event_timestamp TIMESTAMP    NOT NULL,
    severity        VARCHAR(10)  NOT NULL CHECK (severity IN ('low', 'medium', 'high', 'critical')),
    resolved        BOOLEAN      NOT NULL DEFAULT FALSE,
    notes           VARCHAR(500),
    FOREIGN KEY (account_id) REFERENCES accounts(id)
);

CREATE INDEX idx_security_account   ON security_events(account_id);
CREATE INDEX idx_security_type      ON security_events(event_type);
CREATE INDEX idx_security_severity  ON security_events(severity);
CREATE INDEX idx_security_timestamp ON security_events(event_timestamp);
