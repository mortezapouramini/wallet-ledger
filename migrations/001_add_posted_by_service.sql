-- For existing databases that predate posted_by_service.
BEGIN;

ALTER TABLE public.transactions
ADD COLUMN posted_by_service TEXT;

CREATE OR REPLACE FUNCTION public.guard_transaction_write () RETURNS trigger AS $$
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

COMMIT;
