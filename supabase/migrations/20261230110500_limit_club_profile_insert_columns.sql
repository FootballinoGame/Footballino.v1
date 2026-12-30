-- Restrict profile creation to identity and cosmetic fields.
-- Currency and rename count remain controlled by database defaults and server-side RPC.
REVOKE INSERT ON TABLE public.club_profiles FROM authenticated;
GRANT INSERT (user_id, club_name, badge_id) ON TABLE public.club_profiles TO authenticated;
