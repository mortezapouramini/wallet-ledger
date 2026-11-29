BEGIN;

CREATE OR REPLACE FUNCTION public.check_transaction_entries() RETURNS trigger AS $$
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

COMMIT;
