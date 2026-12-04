// Public browser config. The anon key is SAFE to commit: access is enforced by Row Level Security.
// NEVER put the service_role key here.
window.IDEA_LAB_CONFIG = {
  SUPABASE_URL: "https://YOUR-PROJECT-REF.supabase.co",
  SUPABASE_ANON_KEY: "YOUR-ANON-OR-PUBLISHABLE-KEY",
  // Optional: show a name for the old Claude-artifact user id found in the imported documents.
  LEGACY_USERS: { "u_tu4vM0dV3IEjIhq8VCo31Q": "Original author (Claude import)" }
};
