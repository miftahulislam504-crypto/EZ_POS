-- EZ POS - 0037: ask the Supabase API (PostgREST) to reload its schema cache.
-- Without this, tables and functions created by the migrations can keep answering "Could not find ... in the schema cache"
-- until the API restarts.
notify pgrst, 'reload schema';
