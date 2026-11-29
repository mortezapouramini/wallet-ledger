BEGIN;

ALTER TABLE public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_id_user_id_family_id_key UNIQUE (id, user_id, family_id);

ALTER TABLE public.refresh_tokens
    DROP CONSTRAINT refresh_tokens_replaced_by_fkey,
    ADD CONSTRAINT refresh_tokens_replaced_by_fkey
        FOREIGN KEY (replaced_by, user_id, family_id)
        REFERENCES public.refresh_tokens (id, user_id, family_id);

COMMIT;
