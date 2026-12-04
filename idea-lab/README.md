# Idea Lab

Shared two-person idea board. Static site on **Vercel**, data + login + live sync on **Supabase**. No build step, no server (Railway not needed).

```
index.html     the board (original design, unchanged UI)
backend.js     Supabase adapter (replaces claude.use("db") / claude.use("user"))
config.js      SUPABASE_URL + anon key (public by design; protected by RLS)
supabase/migrations/001_init.sql   tables, RLS, realtime
supabase/seed.sql                  the 8 original documents
supabase/seed_members.sql          the two allowed emails
supabase/optional-normalized/      relational version of the data (for SQL/BI, not used by the app)
data/original-export/              untouched export package (backup)
```

## Setup (about 15 minutes)

1. **Supabase**: new project. SQL editor, run in order: `migrations/001_init.sql`, `seed_members.sql` (put your 2 real emails first), `seed.sql`.
2. **Supabase, Authentication**: create the two users (Users, Add user, with password, Auto-confirm). In Providers, Email: turn **off** "Allow new users to sign up".
3. **config.js**: paste Project URL and anon/publishable key (Project Settings, API). Commit. Never use the service_role key.
4. **Vercel**: Add New Project, import this GitHub repo, set **Root Directory = `idea-lab`**, Framework = Other, no build command. Deploy.
5. Open the Vercel URL, sign in. Done. Every push to the branch redeploys.

## Notes
- Access = logged in AND listed in `allowed_emails` (RLS), so a stray signup can read nothing.
- Display names come from `profiles` (defaults to the email prefix; edit the row to change).
- The old Claude user id is shown as "Original author (Claude import)" via `LEGACY_USERS` in config.js.
- Edit history is not available (the source never kept it).
- Keep the GitHub repository **private**: `seed.sql` and `data/` contain your business research.
