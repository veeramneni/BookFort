-- BookFort: Coarse, privacy-safe operational metadata on `public.parents`.
-- Stores only app version, platform, major OS version (e.g., `iOS 18`,
-- `Android 15`), and last active timestamp — zero persistent device IDs,
-- device names, or hardware fingerprints. Automatically removed on account
-- deletion since these columns live on `public.parents`.
--
-- Review carefully, then apply manually (e.g., via `supabase db push --remote`).

alter table public.parents
  add column if not exists last_app_version text
    check (last_app_version is null or char_length(last_app_version) <= 32),
  add column if not exists last_platform text
    check (
      last_platform is null
      or last_platform in ('ios', 'android', 'web', 'macos', 'windows', 'linux', 'fuchsia')
    ),
  add column if not exists last_os_major text
    check (last_os_major is null or char_length(last_os_major) <= 32),
  add column if not exists last_seen_at timestamptz;

create index if not exists parents_last_seen_at_idx
  on public.parents (last_seen_at desc);
