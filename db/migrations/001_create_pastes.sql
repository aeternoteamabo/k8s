BEGIN;

CREATE TABLE IF NOT EXISTS public.pastes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    body text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now()
);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'paste_writer') THEN
        CREATE ROLE paste_writer NOLOGIN;
    END IF;
END;
$$;

GRANT USAGE ON SCHEMA public TO paste_writer;
GRANT SELECT, INSERT ON TABLE public.pastes TO paste_writer;

COMMIT;
