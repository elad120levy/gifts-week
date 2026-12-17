-- =====================================================================
--  שבוע יום הולדת – בסיס הנתונים
--  להריץ פעם אחת ב-Supabase: SQL Editor → New query → הדבקה → Run
--
--  לפני ההרצה: להחליף את המייל בשורה המסומנת למטה (ADMIN EMAIL)
--  במייל שאיתו תתחבר לדף הניהול.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- מי מורשה לערוך ----------
create table if not exists public.admins (
  email text primary key
);
alter table public.admins enable row level security;

-- >>> ADMIN EMAIL: להחליף במייל שלך <<<
insert into public.admins(email) values ('YOUR_EMAIL@example.com')
on conflict do nothing;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')));
$$;

-- ---------- הגדרות כלליות (שורה אחת) ----------
create table if not exists public.settings (
  id           int primary key default 1 check (id = 1),
  her_name     text not null default 'עונג',
  photo_url    text,
  first_unlock timestamptz not null default '2027-01-27 08:00+02',
  birthday_at  timestamptz not null default '2027-02-03 00:00+02',
  -- מצב בדיקה: מזיז את "השעה הנוכחית" של האפליקציה. null = זמן אמיתי
  sim_offset   interval,
  updated_at   timestamptz not null default now()
);
insert into public.settings(id) values (1) on conflict do nothing;
alter table public.settings enable row level security;

-- ---------- המתנות ----------
create table if not exists public.gifts (
  id         uuid primary key default gen_random_uuid(),
  kind       text not null check (kind in ('day', 'bday')),
  unlock_at  timestamptz not null,
  type       text not null default 'note' check (type in ('note', 'riddle', 'hint', 'gift')),
  title      text not null default '',
  body       text not null default '',
  media_url  text,
  answer     text,           -- רק לחידה
  reveal     text,           -- מה נחשף אחרי תשובה נכונה
  opened_at  timestamptz,
  solved_at  timestamptz,
  created_at timestamptz not null default now()
);
alter table public.gifts enable row level security;

-- ---------- הרשאות: רק המנהל קורא וכותב ישירות ----------
drop policy if exists admin_all_settings on public.settings;
create policy admin_all_settings on public.settings for all
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists admin_all_gifts on public.gifts;
create policy admin_all_gifts on public.gifts for all
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists admin_read_admins on public.admins;
create policy admin_read_admins on public.admins for select using (public.is_admin());

-- ---------- הזמן "הנוכחי" (כולל מצב בדיקה) ----------
create or replace function public.eff_now() returns timestamptz
language sql stable security definer set search_path = public as $$
  select now() + coalesce((select sim_offset from public.settings where id = 1), interval '0');
$$;

-- ---------- מה האפליקציה שלה מקבלת ----------
-- מתנה נעולה מגיעה בלי כותרת, בלי טקסט ובלי תמונה, כך שאי אפשר להציץ מראש.
create or replace function public.get_app_state() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'server_now',   public.eff_now(),
    'her_name',     s.her_name,
    'photo_url',    s.photo_url,
    'first_unlock', s.first_unlock,
    'birthday_at',  s.birthday_at,
    'test_mode',    s.sim_offset is not null,
    'gifts', coalesce((
      select json_agg(json_build_object(
        'id',        g.id,
        'kind',      g.kind,
        'unlock_at', g.unlock_at,
        'unlocked',  g.unlock_at <= public.eff_now(),
        'type',      case when g.unlock_at <= public.eff_now() then g.type end,
        'title',     case when g.unlock_at <= public.eff_now() then g.title end,
        'body',      case when g.unlock_at <= public.eff_now() then g.body end,
        'media_url', case when g.unlock_at <= public.eff_now() then g.media_url end,
        'reveal',    case when g.solved_at is not null then g.reveal end,
        'opened',    g.opened_at is not null,
        'solved',    g.solved_at is not null
      ) order by g.unlock_at)
      from public.gifts g
    ), '[]'::json)
  )
  from public.settings s where s.id = 1;
$$;

create or replace function public.open_gift(gift_id uuid) returns void
language sql volatile security definer set search_path = public as $$
  update public.gifts set opened_at = coalesce(opened_at, now())
  where id = gift_id and unlock_at <= public.eff_now();
$$;

-- מחזיר את מה שנחשף אם התשובה נכונה, אחרת null
create or replace function public.check_answer(gift_id uuid, guess text) returns text
language plpgsql volatile security definer set search_path = public as $$
declare g public.gifts;
begin
  select * into g from public.gifts where id = gift_id and unlock_at <= public.eff_now();
  if not found or g.answer is null then return null; end if;
  if lower(btrim(guess)) = lower(btrim(g.answer)) then
    update public.gifts set solved_at = coalesce(solved_at, now()) where id = gift_id;
    return coalesce(g.reveal, 'נכון!');
  end if;
  return null;
end;
$$;

revoke all on function public.get_app_state() from public;
revoke all on function public.open_gift(uuid) from public;
revoke all on function public.check_answer(uuid, text) from public;
grant execute on function public.get_app_state() to anon, authenticated;
grant execute on function public.open_gift(uuid) to anon, authenticated;
grant execute on function public.check_answer(uuid, text) to anon, authenticated;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.eff_now() to authenticated;

-- ---------- אחסון תמונות וסרטונים ----------
insert into storage.buckets (id, name, public) values ('media', 'media', true)
on conflict (id) do nothing;

drop policy if exists media_admin_insert on storage.objects;
create policy media_admin_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and public.is_admin());
drop policy if exists media_admin_update on storage.objects;
create policy media_admin_update on storage.objects for update to authenticated
  using (bucket_id = 'media' and public.is_admin());
drop policy if exists media_admin_delete on storage.objects;
create policy media_admin_delete on storage.objects for delete to authenticated
  using (bucket_id = 'media' and public.is_admin());

-- ---------- תוכן התחלתי (לדוגמה – עורכים מדף הניהול) ----------
insert into public.gifts (kind, unlock_at, type, title, body, answer, reveal)
select * from (values
  ('day',  '2027-01-27 08:00+02'::timestamptz, 'note',   'פתק קטן מהלב',        E'שבוע שלם רק שלך.\nכל בוקר מחכה לך כאן משהו קטן, ובסוף השבוע משהו גדול.', null, null),
  ('day',  '2027-01-28 08:00+02', 'riddle', 'חידה של בוקר',        E'יש לי ערים בלי בתים, יערות בלי עצים וים בלי דגים.\nמה אני?', 'מפה', 'נכון! עכשיו לכי למגירה העליונה בשידה.'),
  ('day',  '2027-01-29 08:00+02', 'gift',   'אל תקומי עדיין',      'ארוחת בוקר במיטה בדרך אלייך.', null, null),
  ('day',  '2027-01-30 08:00+02', 'hint',   'תרימי את הכרית',      'משהו קטן מחכה לך מתחת לכרית.', null, null),
  ('day',  '2027-01-31 08:00+02', 'gift',   'תבדקי את השולחן שלך', 'כשתגיעי למשרד, קופסת הפתעות מחכה לך.', null, null),
  ('day',  '2027-02-01 08:00+02', 'note',   'פלייליסט רק בשבילך',  'השירים שלנו, ברשימה אחת.', null, null),
  ('day',  '2027-02-02 08:00+02', 'note',   'מחר זה היום',         E'תלכי לישון מוקדם.\nמחר חמש הפתעות, והראשונה ב-07:30.', null, null),
  ('bday', '2027-02-03 07:30+02', 'note',   'בוקר של יום הולדת',   'יום הולדת שמח, אהובה שלי.', null, null),
  ('bday', '2027-02-03 10:00+02', 'gift',   'תסתכלי לכיוון הקבלה', 'משהו פורח הגיע אלייך למשרד.', null, null),
  ('bday', '2027-02-03 13:00+02', 'hint',   'תפתחי את התיק',       'בכיס הפנימי מחכה לך משהו שנוצץ.', null, null),
  ('bday', '2027-02-03 17:00+02', 'note',   'תתחילי להתארגן',      'ב-20:00 אנחנו יוצאים.', null, null),
  ('bday', '2027-02-03 20:00+02', 'gift',   'השולחן מוזמן',        E'[שם המסעדה]\nאני אוהב אותך.', null, null)
) v(kind, unlock_at, type, title, body, answer, reveal)
where not exists (select 1 from public.gifts);
