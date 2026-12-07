-- BookFort: Atomic Account Deletion Trigger & Narration Content Reporting
-- 1. Adds `public.prepare_account_deletion(uuid)` and a `BEFORE DELETE` trigger
--    on `public.parents` (`trg_cleanup_parent_before_delete`).
--    When `auth.admin.deleteUser(user_id)` runs `DELETE FROM auth.users`,
--    Postgres cascades to `public.parents` inside the SAME transaction and
--    fires `trg_cleanup_parent_before_delete` BEFORE `public.children` is
--    cascade-deleted. That detaches co-authors, deletes owned books (firing
--    `trg_enqueue_book_storage_cleanup` to durably enqueue `storage_cleanup_jobs`),
--    and clears `ON DELETE RESTRICT` rows — all atomically with Auth user deletion.
--    If Auth deletion fails or rolls back for any reason, ZERO books or
--    co-author rows are modified.
-- 2. Adds `'page_narration'` to `public.content_reports.content_type` so users
--    can also report generated read-aloud narration.
--
-- Review carefully, then apply manually (e.g., via `supabase db push --remote`).

-- ============================================================================
-- 1. ATOMIC ACCOUNT DELETION CLEANUP FUNCTION & BEFORE DELETE TRIGGER
-- ============================================================================

create or replace function public.prepare_account_deletion(
  p_parent_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_prev_role text := current_setting('request.jwt.claim.role', true);
  v_child_ids uuid[];
  v_owned_book_ids uuid[];
  v_rec record;
  v_owner_child_id uuid;
  v_page record;
  v_remaining_members int;
begin
  if p_parent_id is null then
    raise exception 'p_parent_id is required';
  end if;

  -- Ensure server-owned column locks allow ownership transfer inside this
  -- trusted SECURITY DEFINER function, then restore the prior setting below.
  perform set_config('request.jwt.claim.role', 'service_role', true);

  -- 1. Collect all child profiles belonging to this parent (including soft-deleted).
  select coalesce(array_agg(id), '{}'::uuid[])
    into v_child_ids
  from public.children
  where parent_id = p_parent_id;

  if coalesce(array_length(v_child_ids, 1), 0) = 0 then
    perform set_config('request.jwt.claim.role', coalesce(v_prev_role, ''), true);
    return jsonb_build_object('owned_book_ids', '[]'::jsonb);
  end if;

  -- 2. Identify all books owned by any child of this parent.
  select coalesce(array_agg(distinct book_id), '{}'::uuid[])
    into v_owned_book_ids
  from public.book_members
  where child_id = any(v_child_ids)
    and role = 'owner';

  -- 3. Detach co-author memberships on OTHER families' books so `ON DELETE RESTRICT`
  --    never blocks deleting `children` and the other family's book stays intact.
  for v_rec in
    select bm.book_id, bm.child_id
    from public.book_members bm
    where bm.child_id = any(v_child_ids)
      and bm.role = 'coauthor'
      and not (bm.book_id = any(v_owned_book_ids))
  loop
    -- Serialize concurrent edits on the shared book.
    perform 1 from public.books where id = v_rec.book_id for update;

    select bm.child_id
      into v_owner_child_id
    from public.book_members bm
    where bm.book_id = v_rec.book_id
      and bm.role = 'owner'
    limit 1;

    if v_owner_child_id is not null and not (v_owner_child_id = any(v_child_ids)) then
      update public.characters
         set created_by_child_id = v_owner_child_id
       where book_id = v_rec.book_id
         and created_by_child_id = v_rec.child_id;

      for v_page in
        select id
        from public.pages
        where book_id = v_rec.book_id
          and author_child_id = v_rec.child_id
      loop
        begin
          update public.pages
             set author_child_id = v_owner_child_id
           where id = v_page.id;
        exception
          when unique_violation then
            -- Duplicate alternate ending on the same page number: drop the
            -- departing child's copy so the owner's page stays intact.
            delete from public.pages where id = v_page.id;
        end;
      end loop;

      delete from public.book_members
       where book_id = v_rec.book_id
         and child_id = v_rec.child_id;

      update public.invites
         set status = 'revoked'
       where book_id = v_rec.book_id
         and status in ('pending', 'accepted');

      delete from public.share_approvals
       where book_id = v_rec.book_id
         and parent_id = p_parent_id;

      select count(*)
        into v_remaining_members
      from public.book_members
      where book_id = v_rec.book_id;

      if v_remaining_members <= 1 then
        update public.books
           set collab_mode = 'solo',
               current_turn_child_id = v_owner_child_id,
               updated_at = now()
         where id = v_rec.book_id;
      else
        update public.books
           set current_turn_child_id = case
                 when current_turn_child_id = v_rec.child_id then v_owner_child_id
                 else current_turn_child_id
               end,
               updated_at = now()
         where id = v_rec.book_id;
      end if;

      insert into public.book_activity (
        book_id,
        actor_child_id,
        event_type,
        summary
      )
      values (
        v_rec.book_id,
        null,
        'coauthor_removed',
        'A co-author left the shared book'
      );
    end if;
  end loop;

  -- 4. Delete all books owned by this parent's children. The BEFORE DELETE
  --    trigger atomically enqueues durable `storage_cleanup_jobs`.
  if coalesce(array_length(v_owned_book_ids, 1), 0) > 0 then
    delete from public.books
     where id = any(v_owned_book_ids);
  end if;

  -- 5. Safety net: remove any remaining pages/characters referencing these
  --    children so `ON DELETE RESTRICT` can never block `auth.users` deletion.
  delete from public.pages
   where author_child_id = any(v_child_ids);

  delete from public.characters
   where created_by_child_id = any(v_child_ids);

  perform set_config('request.jwt.claim.role', coalesce(v_prev_role, ''), true);

  return jsonb_build_object(
    'owned_book_ids',
    coalesce(to_jsonb(v_owned_book_ids), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.prepare_account_deletion(uuid)
  from public, anon, authenticated;
grant execute on function public.prepare_account_deletion(uuid)
  to service_role;

-- Trigger that executes `prepare_account_deletion` INSIDE the same transaction
-- as `DELETE FROM auth.users` (cascading to `public.parents`) so Auth deletion
-- and all book/co-author cleanup commit or roll back atomically together.
create or replace function public.cleanup_parent_before_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  perform public.prepare_account_deletion(old.id);
  return old;
end;
$$;

revoke all on function public.cleanup_parent_before_delete()
  from public, anon, authenticated;

drop trigger if exists trg_cleanup_parent_before_delete on public.parents;
create trigger trg_cleanup_parent_before_delete
  before delete on public.parents
  for each row execute function public.cleanup_parent_before_delete();

-- ============================================================================
-- 2. ALLOW `page_narration` IN `public.content_reports.content_type`
-- ============================================================================

alter table public.content_reports
  drop constraint if exists content_reports_content_type_check;

alter table public.content_reports
  add constraint content_reports_content_type_check check (
    content_type in (
      'page_illustration',
      'character_portrait',
      'book_cover',
      'hoot_response',
      'hoot_polish',
      'page_narration'
    )
  );
