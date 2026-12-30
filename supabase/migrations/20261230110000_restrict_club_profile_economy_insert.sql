-- Prevent clients from choosing their own starting currency or rename count.
-- Omitted columns retain their database defaults (150 diamonds, 0 renames).
REVOKE INSERT (diamonds, rename_count) ON TABLE public.club_profiles FROM authenticated;
