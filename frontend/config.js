// BarberPro — public config. Swap these three values when deploying.
// DO NOT put the Supabase service_role key here — only the anon (public) key.
window.BARBERPRO_CONFIG = {
  // From Supabase Dashboard > Settings > API, after creating the project:
  SUPABASE_URL: "https://YOUR-PROJECT-REF.supabase.co",
  SUPABASE_ANON_KEY: "YOUR-ANON-PUBLIC-KEY",
  // Your domain, once connected (no trailing slash). Used only to build the
  // shareable booking link shown in the panel: <BASE>/?agendar=<slug>
  // Placeholder until the user's domain is known.
  CANONICAL_BASE: "https://barberpro.example.com",
};
