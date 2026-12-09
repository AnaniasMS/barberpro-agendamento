// BarberPro — public config. Swap these three values when deploying.
// DO NOT put the Supabase service_role key here — only the anon (public) key.
window.BARBERPRO_CONFIG = {
  // From Supabase Dashboard > Settings > API, after creating the project:
  SUPABASE_URL: "https://vtprsairokehodsbjypp.supabase.co",
  SUPABASE_ANON_KEY: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZ0cHJzYWlyb2tlaG9kc2JqeXBwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY4MjAzOTQsImV4cCI6MjExMjM5NjM5NH0.LqOGgWwXkFnC9zg908DQmhtXhzkE_3MESe-B0VgPr5k",
  // Your domain, once connected (no trailing slash). Used only to build the
  // shareable booking link shown in the panel: <BASE>/?agendar=<slug>
  CANONICAL_BASE: "https://ananiasms.github.io/barberpro-agendamento",
};
