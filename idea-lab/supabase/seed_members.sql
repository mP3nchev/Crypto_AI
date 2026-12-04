-- Replace with the two real emails (lowercase), then run once in the Supabase SQL editor.
insert into allowed_emails (email) values ('person1@example.com'), ('person2@example.com') on conflict do nothing;
