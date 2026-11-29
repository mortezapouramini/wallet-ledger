-- ============================================
-- wallet-ledger schema.sql
-- ============================================
-- Amounts are BIGINT in the smallest currency unit (e.g. rial), never floats.
-- Run on an EMPTY database (types/tables are not created with IF NOT EXISTS).
-- For gen_random_uuid
CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ------------------------------------------- ENUMS -------------------------------------------
CREATE TYPE account_owner_type AS ENUM('user', 'system', 'merchant');

CREATE TYPE account_label AS ENUM('main', 'savings', 'business');

CREATE TYPE account_status AS ENUM('active', 'frozen', 'closed');

CREATE TYPE transaction_type AS ENUM(
    'deposit',
    'withdrawal',
    'purchase',
    'transfer',
    'refund'
);

CREATE TYPE transaction_status AS ENUM('pending', 'completed', 'failed', 'reversed');

CREATE TYPE ledger_direction AS ENUM('debit', 'credit');

CREATE TYPE merchant_status AS ENUM('pending', 'active', 'suspended', 'rejected');

-- ------------------------------------------- TABLES -------------------------------------------
-- ---------- USERS ----------
CREATE TABLE users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name VARCHAR(100) NOT NULL,
    email VARCHAR(255) COLLATE "C" NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    -- Match the lowercase ASCII form validated by the application.
    CONSTRAINT users_email_normalized CHECK (
        email <> ''
        AND email = lower(email)
        AND email !~ '[^!-~]'
    )
);

-- ---------- REFRESH TOKENS ----------
CREATE TABLE refresh_tokens (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users (id),
    family_id UUID NOT NULL,
    token_hash CHAR(64) NOT NULL UNIQUE,
    expires_at TIMESTAMPTZ NOT NULL,
    revoked_at TIMESTAMPTZ,
    replaced_by UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT refresh_tokens_id_user_id_family_id_key UNIQUE (id, user_id, family_id),
    CONSTRAINT refresh_tokens_replaced_by_fkey FOREIGN KEY (replaced_by, user_id, family_id) REFERENCES refresh_tokens (id, user_id, family_id)
);

CREATE INDEX idx_refresh_tokens_user_id ON refresh_tokens (user_id);

CREATE INDEX idx_refresh_tokens_family_id ON refresh_tokens (family_id);

CREATE INDEX idx_refresh_tokens_expires_at ON refresh_tokens (expires_at);

-- ---------- MERCHANTS ----------
CREATE TABLE merchants (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL REFERENCES users (id) ON DELETE RESTRICT,
    business_name VARCHAR(100) NOT NULL,
    display_name VARCHAR(100),
    status merchant_status NOT NULL DEFAULT 'pending',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (user_id)
);

-- ---------- ACCOUNTS ----------
CREATE TABLE accounts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_type account_owner_type NOT NULL,
    user_id UUID REFERENCES users (id),
    merchant_id UUID REFERENCES merchants (id),
    label account_label NOT NULL DEFAULT 'main',
    status account_status NOT NULL DEFAULT 'active',
    balance BIGINT NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (
        owner_type = 'system'
        OR balance >= 0
    ),
    CHECK (
        (
            owner_type = 'system'
            AND user_id IS NULL
            AND merchant_id IS NULL
        )
        OR (
            owner_type = 'user'
            AND user_id IS NOT NULL
            AND merchant_id IS NULL
        )
        OR (
            owner_type = 'merchant'
            AND user_id IS NULL
            AND merchant_id IS NOT NULL
        )
    )
);

CREATE UNIQUE INDEX accounts_user_label_unique ON accounts (user_id, label)
WHERE
    owner_type = 'user';

CREATE UNIQUE INDEX accounts_merchant_label_unique ON accounts (merchant_id, label)
WHERE
    owner_type = 'merchant';

CREATE UNIQUE INDEX accounts_system_label_unique ON accounts (label)
WHERE
    owner_type = 'system';

CREATE INDEX idx_accounts_user_id ON accounts (user_id);

CREATE INDEX idx_accounts_merchant_id ON accounts (merchant_id);

-- ---------- TRANSACTIONS ----------
CREATE TABLE transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    type transaction_type NOT NULL,
    status transaction_status NOT NULL DEFAULT 'pending',
    initiated_by UUID NOT NULL REFERENCES users (id),
    idempotency_key VARCHAR(255) NOT NULL,
    reversed_transaction_id UUID REFERENCES transactions (id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    ledger_posted_at TIMESTAMPTZ DEFAULT NULL,
    posted_by_service TEXT DEFAULT NULL,
    UNIQUE (initiated_by, idempotency_key),
    CHECK (
        (
            type = 'refund'
            AND reversed_transaction_id IS NOT NULL
        )
        OR (
            type <> 'refund'
            AND reversed_transaction_id IS NULL
        )
    )
);

CREATE UNIQUE INDEX uq_transactions_reversed ON transactions (reversed_transaction_id)
WHERE
    reversed_transaction_id IS NOT NULL
    AND status <> 'failed';

CREATE INDEX idx_transactions_pending ON transactions (created_at)
WHERE
    status = 'pending';

CREATE INDEX idx_transactions_initiated_by_created_at ON transactions (initiated_by, created_at DESC);

-- ---------- LEDGER ENTRIES ----------
CREATE TABLE ledger_entries (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    transaction_id UUID NOT NULL REFERENCES transactions (id),
    account_id UUID NOT NULL REFERENCES accounts (id),
    direction ledger_direction NOT NULL,
    amount BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (amount > 0),
    UNIQUE (transaction_id, account_id)
);

CREATE INDEX idx_ledger_entries_account_created ON ledger_entries (account_id, created_at DESC);

CREATE INDEX idx_ledger_entries_transaction_id ON ledger_entries (transaction_id);

-- ------------------------------------------- LEDGER GUARDS -------------------------------------------
CREATE FUNCTION set_updated_at () RETURNS trigger AS $$
BEGIN
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON users FOR EACH ROW
EXECUTE FUNCTION set_updated_at ();

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON accounts FOR EACH ROW
EXECUTE FUNCTION set_updated_at ();

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON merchants FOR EACH ROW
EXECUTE FUNCTION set_updated_at ();

-- 1) Guard transaction creation and updates.
CREATE OR REPLACE FUNCTION guard_transaction_write () RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status IS DISTINCT FROM 'pending' THEN
            RAISE EXCEPTION 'transaction_must_start_pending';
        END IF;
        IF NEW.ledger_posted_at IS NOT NULL THEN
            RAISE EXCEPTION 'ledger_posted_at_must_start_null';
        END IF;
        IF NEW.posted_by_service IS NOT NULL THEN
            RAISE EXCEPTION 'posted_by_service_must_start_null';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.type <> OLD.type
       OR NEW.initiated_by <> OLD.initiated_by
       OR NEW.idempotency_key <> OLD.idempotency_key
       OR NEW.reversed_transaction_id IS DISTINCT FROM OLD.reversed_transaction_id THEN
        RAISE EXCEPTION 'transaction_fields_are_immutable';
    END IF;
    IF NEW.ledger_posted_at IS DISTINCT FROM OLD.ledger_posted_at THEN
        RAISE EXCEPTION 'ledger_posted_at_is_immutable';
    END IF;
    IF NEW.posted_by_service IS DISTINCT FROM OLD.posted_by_service THEN
        RAISE EXCEPTION 'posted_by_service_is_immutable';
    END IF;
    IF NEW.status <> OLD.status AND NOT (
         (OLD.status = 'pending'   AND NEW.status IN ('completed', 'failed'))
      OR (OLD.status = 'completed' AND NEW.status = 'reversed')
    ) THEN
        RAISE EXCEPTION 'illegal_status_transition % -> %', OLD.status, NEW.status;
    END IF;
    IF OLD.status = 'pending' AND NEW.status = 'completed'
       AND OLD.ledger_posted_at IS NULL THEN
        NEW.ledger_posted_at := now();
        IF NEW.type = 'deposit' THEN
            NEW.posted_by_service := 'mock-payment-service';
        END IF;
    END IF;
    NEW.updated_at := now();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_guard_transaction_write
BEFORE INSERT OR UPDATE ON transactions FOR EACH ROW
EXECUTE FUNCTION guard_transaction_write ();

-----------------------------------------------------------
-- 2) Require exactly two entries when a transaction completes or reverses.
--    Insert entries while pending, then mark completed in one DB transaction.
CREATE FUNCTION check_transaction_entries () RETURNS TRIGGER AS $$
DECLARE
    entry_count BIGINT;
BEGIN
    SELECT COUNT(*)
    INTO entry_count
    FROM ledger_entries
    WHERE transaction_id = NEW.id;

    IF entry_count <> 2 THEN
        RAISE EXCEPTION 'transaction_requires_exactly_two_entries';
    END IF;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER trg_check_transaction_entries
AFTER INSERT OR UPDATE OF status ON transactions
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.status IN ('completed', 'reversed'))
EXECUTE FUNCTION check_transaction_entries ();

-----------------------------------------------------------
--- 2.1) check reversed transaction has a completed refund
CREATE FUNCTION check_reversed_has_refund () RETURNS trigger AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM transactions
         WHERE reversed_transaction_id = NEW.id AND type = 'refund' AND status = 'completed'
    ) THEN
        RAISE EXCEPTION 'reversed_requires_a_completed_refund';
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER trg_check_reversed_has_refund
AFTER UPDATE OF status ON transactions
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (
    NEW.status = 'reversed'
    AND OLD.status IS DISTINCT FROM 'reversed'
)
EXECUTE FUNCTION check_reversed_has_refund ();

-----------------------------------------------------------
-- 3) The transactions can not be deleteable
CREATE FUNCTION forbid_transactions_mutation () RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'transactions is only can insert or update';
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_transactions_no_truncate
BEFORE TRUNCATE ON transactions FOR EACH STATEMENT
EXECUTE FUNCTION forbid_transactions_mutation ();

CREATE TRIGGER trg_transactions_no_delete
BEFORE DELETE ON transactions FOR EACH ROW
EXECUTE FUNCTION forbid_transactions_mutation ();

-- 3) The ledger is append-only. Fix mistakes with a new reversing transaction.
CREATE FUNCTION forbid_ledger_mutation () RETURNS trigger AS $$
BEGIN
    RAISE EXCEPTION 'ledger_entries is append-only';
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_ledger_append_only
BEFORE UPDATE OR DELETE ON ledger_entries FOR EACH ROW
EXECUTE FUNCTION forbid_ledger_mutation ();

CREATE TRIGGER trg_ledger_no_truncate
BEFORE TRUNCATE ON ledger_entries FOR EACH STATEMENT
EXECUTE FUNCTION forbid_ledger_mutation ();

-----------------------------------------------------------
-- 4) Every transaction must balance (credits = debits). Checked at COMMIT,
--    so all entries of a transaction can be inserted in any order.
CREATE FUNCTION check_transaction_balanced () RETURNS trigger AS $$
DECLARE
    diff BIGINT;
BEGIN
    SELECT COALESCE(SUM(CASE WHEN direction = 'credit' THEN amount ELSE -amount END), 0)
      INTO diff
      FROM ledger_entries
     WHERE transaction_id = NEW.transaction_id;

    IF diff <> 0 THEN
        RAISE EXCEPTION 'transaction % is not balanced (credits - debits = %)',
            NEW.transaction_id, diff;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER trg_ledger_balanced
AFTER INSERT ON ledger_entries
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION check_transaction_balanced ();

-----------------------------------------------------------
-- 5) accounts.balance follows the ledger. The UPDATE takes a row lock, so
--    concurrent spends on one account queue up, and CHECK (balance >= 0)
--    rejects an overdraft (error code 23514).
CREATE FUNCTION apply_entry_to_balance () RETURNS trigger AS $$
BEGIN
    UPDATE accounts
    SET balance = balance + 
        CASE 
            WHEN NEW.direction = 'credit' THEN NEW.amount 
            ELSE -NEW.amount 
        END
    WHERE id = NEW.account_id;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER
SET
    search_path = pg_catalog,
    public,
    pg_temp;

CREATE TRIGGER trg_ledger_apply_balance
AFTER INSERT ON ledger_entries FOR EACH ROW
EXECUTE FUNCTION apply_entry_to_balance ();

-- 5.1) Accounts start at zero and keep their ownership identity.
CREATE FUNCTION guard_account_write () RETURNS trigger AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.balance IS DISTINCT FROM 0 THEN
            RAISE EXCEPTION 'account_balance_must_start_zero';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.owner_type IS DISTINCT FROM OLD.owner_type THEN
        RAISE EXCEPTION 'account_owner_type_is_immutable';
    END IF;
    IF NEW.user_id IS DISTINCT FROM OLD.user_id
       OR NEW.merchant_id IS DISTINCT FROM OLD.merchant_id THEN
        RAISE EXCEPTION 'account_owner_is_immutable';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_account_write_guard
BEFORE INSERT OR UPDATE OF owner_type,
user_id,
merchant_id ON accounts FOR EACH ROW
EXECUTE FUNCTION guard_account_write ();

-- 5.2) Validate the final cached balance against the ledger.
CREATE FUNCTION check_account_balance () RETURNS trigger AS $$
DECLARE
    current_balance BIGINT;
    ledger_balance NUMERIC;
BEGIN

    -- Deferred events can contain intermediate balances; read the final row.
    SELECT balance INTO current_balance
    FROM accounts WHERE id = NEW.id;

    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    SELECT COALESCE(SUM(CASE WHEN direction = 'credit' THEN amount ELSE -amount END), 0)
    INTO ledger_balance
    FROM ledger_entries WHERE account_id = NEW.id;

    IF current_balance IS DISTINCT FROM ledger_balance THEN
        RAISE EXCEPTION 'account_balance_must_match_ledger: account %, balance %, ledger %',
            NEW.id, current_balance, ledger_balance;
    END IF;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

-- Watch id as well so rekeying cannot evade a queued balance check.
CREATE CONSTRAINT TRIGGER trg_account_balance_matches_ledger
AFTER UPDATE OF id,
balance ON accounts
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION check_account_balance ();

-- 5.3) A merchant profile cannot be reassigned to another user.
CREATE FUNCTION guard_merchant_owner () RETURNS trigger AS $$
BEGIN
    IF NEW.user_id IS DISTINCT FROM OLD.user_id THEN
        RAISE EXCEPTION 'merchant_owner_is_immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_merchant_owner_immutable
BEFORE UPDATE OF user_id ON merchants FOR EACH ROW
EXECUTE FUNCTION guard_merchant_owner ();

-----------------------------------------------------------
-- 6) Guard entry state, account types, and debit ownership.
CREATE FUNCTION guard_ledger_entry () RETURNS TRIGGER AS $$
DECLARE
    tra_status transaction_status;
    tra_type transaction_type;
    posted_at TIMESTAMPTZ;
    actual_owner_type account_owner_type;
    expected_owner_type account_owner_type;
    initiator_id UUID;
    account_user_id UUID;
    account_merchant_id UUID;
    debit_owner_id UUID;
    purchase_merchant_status merchant_status;
BEGIN
    SELECT status, ledger_posted_at, type, initiated_by
    INTO tra_status, posted_at, tra_type, initiator_id
    FROM transactions
    WHERE id = NEW.transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'transaction_not_found';
    END IF;

    IF TG_WHEN = 'AFTER' THEN
        IF tra_status NOT IN ('completed', 'reversed') OR posted_at IS NULL THEN
            RAISE EXCEPTION 'transaction_must_be_posted';
        END IF;
        RETURN NULL;
    END IF;

    IF tra_status <> 'pending' THEN
        RAISE EXCEPTION 'transaction_must_be_pending';
    END IF;

    IF posted_at IS NOT NULL THEN
        RAISE EXCEPTION 'transaction_ledger_already_posted';
    END IF;

    SELECT owner_type, user_id, merchant_id
    INTO actual_owner_type, account_user_id, account_merchant_id
    FROM accounts WHERE id = NEW.account_id
    FOR KEY SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'account_not_found';
    END IF;

    expected_owner_type := (
        CASE tra_type
            WHEN 'deposit' THEN CASE WHEN NEW.direction = 'debit' THEN 'system' ELSE 'user' END
            WHEN 'withdrawal' THEN CASE WHEN NEW.direction = 'debit' THEN 'user' ELSE 'system' END
            WHEN 'transfer' THEN 'user'
            WHEN 'purchase' THEN CASE WHEN NEW.direction = 'debit' THEN 'user' ELSE 'merchant' END
            WHEN 'refund' THEN CASE WHEN NEW.direction = 'debit' THEN 'merchant' ELSE 'user' END
        END
    )::account_owner_type;

    IF actual_owner_type IS DISTINCT FROM expected_owner_type THEN
        RAISE EXCEPTION 'transaction_account_type_not_allowed: type %, direction %, expected %, actual %',
            tra_type, NEW.direction, expected_owner_type, actual_owner_type;
    END IF;

    IF tra_type = 'purchase' AND NEW.direction = 'credit' THEN
        SELECT status INTO purchase_merchant_status
        FROM merchants WHERE id = account_merchant_id
        FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'merchant_not_found';
        END IF;
        IF purchase_merchant_status IS DISTINCT FROM 'active' THEN
            RAISE EXCEPTION 'merchant_must_be_active';
        END IF;
    END IF;

    -- System deposits require gateway/service authorization in the application.
    IF NEW.direction = 'debit' AND actual_owner_type IN ('user', 'merchant') THEN
        debit_owner_id := account_user_id;
        IF actual_owner_type = 'merchant' THEN
            SELECT user_id INTO debit_owner_id
            FROM merchants WHERE id = account_merchant_id
            FOR KEY SHARE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'merchant_not_found';
            END IF;
        END IF;

        IF debit_owner_id IS DISTINCT FROM initiator_id THEN
            RAISE EXCEPTION 'transaction_initiator_must_own_debit_account';
        END IF;
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_guard_ledger_entry
BEFORE INSERT ON ledger_entries FOR EACH ROW
EXECUTE FUNCTION guard_ledger_entry ();

CREATE CONSTRAINT TRIGGER trg_check_transaction_posted
AFTER INSERT ON ledger_entries
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION guard_ledger_entry ();

-----------------------------------------------------------
-- 7) refund amount must be equals to original transaction amount
CREATE OR REPLACE FUNCTION check_refund_amount () RETURNS trigger AS $$
DECLARE
    original_id     UUID;
    original_type   transaction_type;
    original_status transaction_status;
BEGIN
    SELECT reversed_transaction_id INTO original_id
      FROM transactions
     WHERE id = NEW.transaction_id AND type = 'refund';
    IF NOT FOUND THEN
        RETURN NULL;                        
    END IF;

    SELECT type, status INTO original_type, original_status
      FROM transactions WHERE id = original_id;

    IF original_type <> 'purchase' THEN
        RAISE EXCEPTION 'only_purchases_can_be_refunded';
    END IF;

    IF original_status <> 'reversed' THEN
        RAISE EXCEPTION 'original_must_be_marked_reversed';
    END IF;

    IF EXISTS (
        (SELECT account_id, amount,
                CASE direction WHEN 'debit' THEN 'credit'::ledger_direction ELSE 'debit'::ledger_direction END
           FROM ledger_entries WHERE transaction_id = original_id)
        EXCEPT ALL
        (SELECT account_id, amount, direction FROM ledger_entries WHERE transaction_id = NEW.transaction_id)
    ) THEN
        RAISE EXCEPTION 'refund_must_mirror_original';
    END IF;

    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER trg_check_refund_amount
AFTER INSERT ON ledger_entries
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION check_refund_amount ();

-----------------------------------------------------------
CREATE FUNCTION check_account_status () RETURNS TRIGGER AS $$
DECLARE 
    account_status account_status;
BEGIN

    -- Lock the transaction first to match the ledger guard's lock order.
    PERFORM 1 FROM transactions
    WHERE id = NEW.transaction_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'transaction_not_found';
    END IF;

    SELECT status
    INTO account_status
    FROM accounts
    WHERE id = NEW.account_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'account_not_found';
    END IF;

    IF account_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'account_closed_or_frozen';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_check_account_status
BEFORE INSERT ON ledger_entries FOR EACH ROW
EXECUTE FUNCTION check_account_status ();

-- ------------------------------------------- SEED: System accounts -------------------------------------------
INSERT INTO
    accounts (owner_type, label)
VALUES
    ('system', 'main')
ON CONFLICT (label)
WHERE
    owner_type = 'system' DO NOTHING;

-- ------------------------------------------- DATABASE ACCESS -------------------------------------------
-- Install as a separate owner/admin. This group is for the trusted backend,
-- not end users. Provision its non-owner LOGIN and password outside this file.
DO $$
DECLARE
    app_role_oid OID;
BEGIN
    -- Roles are cluster-wide, so another wallet database may already use it.
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'wallet_ledger_app') THEN
        CREATE ROLE wallet_ledger_app NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;

    SELECT oid INTO app_role_oid FROM pg_roles WHERE rolname = 'wallet_ledger_app';

    IF EXISTS (
        SELECT 1 FROM pg_roles WHERE oid = app_role_oid
        AND (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)
    ) OR EXISTS (
        SELECT 1 FROM pg_auth_members WHERE member = app_role_oid
    ) THEN
        RAISE EXCEPTION 'wallet_ledger_app_must_be_an_unprivileged_non_login_group';
    END IF;

    IF current_user = 'wallet_ledger_app' OR EXISTS (
        SELECT 1 FROM pg_database WHERE datname = current_database() AND datdba = app_role_oid
    ) OR EXISTS (
        SELECT 1 FROM pg_namespace WHERE nspname = 'public' AND nspowner = app_role_oid
    ) THEN
        RAISE EXCEPTION 'wallet_ledger_app_must_not_be_the_database_or_schema_owner';
    END IF;

    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC, wallet_ledger_app', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO wallet_ledger_app', current_database());
END;
$$ LANGUAGE plpgsql;

REVOKE ALL ON SCHEMA public
FROM
    PUBLIC,
    wallet_ledger_app;

GRANT USAGE ON SCHEMA public TO wallet_ledger_app;

REVOKE ALL ON ALL TABLES IN SCHEMA public
FROM
    PUBLIC,
    wallet_ledger_app;

REVOKE ALL ON ALL SEQUENCES IN SCHEMA public
FROM
    PUBLIC,
    wallet_ledger_app;

REVOKE
EXECUTE ON ALL FUNCTIONS IN SCHEMA public
FROM
    PUBLIC,
    wallet_ledger_app;

GRANT
SELECT
    ON TABLE public.users,
    public.refresh_tokens,
    public.merchants,
    public.accounts,
    public.transactions,
    public.ledger_entries TO wallet_ledger_app;

GRANT INSERT (name, email, password_hash) ON public.users TO wallet_ledger_app;

GRANT
UPDATE (name, email, password_hash) ON public.users TO wallet_ledger_app;

GRANT INSERT (user_id, family_id, token_hash, expires_at) ON public.refresh_tokens TO wallet_ledger_app;

GRANT
UPDATE (revoked_at, replaced_by) ON public.refresh_tokens TO wallet_ledger_app;

GRANT DELETE ON public.refresh_tokens TO wallet_ledger_app;

GRANT INSERT (user_id, business_name, display_name) ON public.merchants TO wallet_ledger_app;

GRANT
UPDATE (business_name, display_name, status) ON public.merchants TO wallet_ledger_app;

GRANT INSERT (owner_type, user_id, merchant_id, label) ON public.accounts TO wallet_ledger_app;

GRANT
UPDATE (label, status) ON public.accounts TO wallet_ledger_app;

GRANT INSERT (
    type,
    initiated_by,
    idempotency_key,
    reversed_transaction_id
) ON public.transactions TO wallet_ledger_app;

GRANT
UPDATE (status) ON public.transactions TO wallet_ledger_app;

GRANT INSERT (transaction_id, account_id, direction, amount) ON public.ledger_entries TO wallet_ledger_app;

-- Future objects also require explicit backend grants from the installing owner.
ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON TABLES
FROM
    PUBLIC,
    wallet_ledger_app;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON SEQUENCES
FROM
    PUBLIC,
    wallet_ledger_app;

ALTER DEFAULT PRIVILEGES
REVOKE
EXECUTE ON FUNCTIONS
FROM
    PUBLIC;

