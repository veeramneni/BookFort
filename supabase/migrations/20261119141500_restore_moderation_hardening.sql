-- StoryPals: Harden Story Log Snapshot Restore (Never Self-Mark Clean)
-- Review, then apply with `supabase db push`.
--
-- Fixes two security gaps:
-- 1. Restored page text ALWAYS starts as moderation_status = 'pending' so it
--    must pass server moderation before another family can read or share it.
-- 2. Restored image_path is verified to actually exist in storage.objects
--    under books/<book_id>/pages/ so a forged activity row cannot point to a
--    nonexistent or cross-book object.

create or replace function public.restore_page_snapshot(
  p_book_id uuid,
  p_event_id uuid
)
returns public.pages
language plpgsql
security definer
set search_path = public
as $$
declare
  caller_id uuid := auth.uid();
  ev public.book_activity;
  bk public.books;
  target_page_id uuid;
  target_page public.pages;
  snap_text text;
  snap_image_path text;
  snap_scene text;
  expected_prefix text;
  restored_page public.pages;
  actor_name text;
begin
  if caller_id is null then
    raise exception 'Authentication required';
  end if;

  if not public.can_access_book(p_book_id) then
    raise exception 'You do not have access to this book';
  end if;

  select * into bk from public.books where id = p_book_id;
  if not found then
    raise exception 'Book not found';
  end if;
  if bk.status = 'published' then
    raise exception 'Reopen the book before restoring an earlier page version';
  end if;

  select * into ev
  from public.book_activity
  where id = p_event_id
    and book_id = p_book_id;

  if not found or ev.snapshot is null then
    raise exception 'Snapshot not found for this book';
  end if;

  target_page_id := nullif(ev.snapshot ->> 'page_id', '')::uuid;
  snap_text := ev.snapshot ->> 'text';
  snap_image_path := nullif(ev.snapshot ->> 'image_path', '');
  snap_scene := nullif(ev.snapshot ->> 'scene', '');

  if target_page_id is null or snap_text is null then
    raise exception 'This activity entry does not contain a restorable page snapshot';
  end if;

  select * into target_page
  from public.pages
  where id = target_page_id
    and book_id = p_book_id
  for update;

  if not found then
    raise exception 'That page no longer exists in this book';
  end if;

  if not exists (
    select 1 from public.children c
    where c.id = target_page.author_child_id
      and c.parent_id = caller_id
      and c.deleted_at is null
  ) then
    raise exception 'Only the page author''s family can restore this page';
  end if;

  -- Only restore an image_path if it is strictly book-scoped AND actually exists in storage.
  expected_prefix := 'books/' || p_book_id::text || '/pages/';
  if snap_image_path is not null then
    if left(snap_image_path, length(expected_prefix)) <> expected_prefix
       or position('..' in snap_image_path) > 0
       or not exists (
         select 1 from storage.objects o
         where o.bucket_id = 'book-images'
           and o.name = snap_image_path
       ) then
      snap_image_path := null;
    end if;
  end if;

  -- Bypass client-role column lock safely inside this trusted RPC.
  perform set_config('request.jwt.claim.role', 'service_role', true);

  -- Always reset moderation_status to 'pending' so restored text goes through
  -- server moderation before becoming visible to another family.
  update public.pages
     set text = left(snap_text, 2000),
         image_path = coalesce(snap_image_path, image_path),
         scene_prompt = case
           when snap_scene is not null then jsonb_build_object('scene', snap_scene)
           else scene_prompt
         end,
         image_status = case
           when snap_image_path is not null then 'succeeded'::public.job_status
           else image_status
         end,
         moderation_status = 'pending'::public.moderation_status,
         version = version + 1,
         updated_at = now()
   where id = target_page_id
  returning * into restored_page;

  select nickname into actor_name
  from public.children
  where id = target_page.author_child_id;

  insert into public.book_activity (
    book_id,
    actor_child_id,
    event_type,
    summary,
    snapshot
  )
  values (
    p_book_id,
    target_page.author_child_id,
    'page_restored',
    coalesce(actor_name, 'Author') || ' restored Page ' || restored_page.page_number || ' from history',
    jsonb_strip_nulls(
      jsonb_build_object(
        'page_id', restored_page.id,
        'page_number', restored_page.page_number,
        'text', restored_page.text,
        'image_path', restored_page.image_path,
        'scene', snap_scene
      )
    )
  );

  return restored_page;
end;
$$;
