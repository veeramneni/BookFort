-- Private storage bucket for StoryPals character sheets and page illustrations.
-- Review and apply manually via Supabase Dashboard SQL Editor or `supabase db push`.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'book-images',
  'book-images',
  false,
  10485760,
  array['image/png', 'image/jpeg', 'image/webp']
)
on conflict (id) do nothing;
