BEGIN;

CREATE INDEX idx_refresh_tokens_expires_at ON public.refresh_tokens (expires_at);


COMMIT;