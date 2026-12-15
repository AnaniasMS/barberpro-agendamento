// BarberPro — public config. Swap these three values when deploying.
// DO NOT put the Supabase service_role key here — only the anon (public) key.
window.BARBERPRO_CONFIG = {
  // From Supabase Dashboard > Settings > API, after creating the project:
  SUPABASE_URL: "https://zitnsdmkflripvwspkov.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_GwhZYgg5U1TH8iDiMsio0Q_LD4abaND",
  // Your domain, once connected (no trailing slash). Used only to build the
  // shareable booking link shown in the panel: <BASE>/?agendar=<slug>
  CANONICAL_BASE: "https://ananiasms.github.io/barberpro-agendamento",
};
