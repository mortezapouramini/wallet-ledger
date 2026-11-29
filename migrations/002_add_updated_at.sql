BEGIN;

ALTER TABLE public.users
ADD COLUMN updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

ALTER TABLE public.accounts
ADD COLUMN updated_at TIMESTAMPTZ NOT NULL DEFAULT now();

CREATE FUNCTION public.set_updated_at () RETURNS trigger AS $$
    BEGIN
        NEW.updated_at := now();
        RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON public.users FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at ();

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON public.accounts FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at ();

CREATE TRIGGER trg_set_updated_at
BEFORE UPDATE ON public.merchants FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at ();


COMMIT;
