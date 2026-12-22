-- Rollback of 0271_ved_faq.sql (Ved chatbot: FAQ list in the database). STAGING FIRST.
-- Deploy order when rolling back: first the web app (the chat route calls ved_faq_for_chat, the admin page calls
-- ved_admin_faq_*), or set app_flags.ved_chat = 'off'; then this.
--
-- Data note: this DROPS public.ved_faq with every FAQ and every edit made in the admin page. Export the list first
-- (admin page → Ved chatbot → FAQ → Export CSV) if it is still needed; scripts/ved/seed-faq.sql only has the
-- rows of 22 Dec 2026. ved_messages.faq_id of old chats stays (it is plain text, not a foreign key).
-- public.faqs (the Vedam One site FAQ) was never touched by 0271 and is not touched here.
-- After running it, delete 0271's row from supabase_migrations.schema_migrations.

drop function if exists public.ved_admin_faq_import(jsonb);
drop function if exists public.ved_admin_faq_save(jsonb);
drop function if exists public.ved_admin_faq_list(jsonb);
drop function if exists public.ved_faq_for_chat();
drop table if exists public.ved_faq;
drop function if exists public.ved__faq_sort(text);
drop function if exists public.ved__clean(text);
