-- The current UI uses rename_club; disable the older duplicate RPC.
revoke all on function public.rename_my_club(text) from public, anon, authenticated;
