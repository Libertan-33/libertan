-- レンタルりばたん: 「昨日のデイリー」を本物のユーザーも含めて発表するための追加SQL
-- Supabase の SQL Editor に丸ごと貼って Run してください(leaderboard.sql の実行済みが前提)。
-- 何度実行しても壊れません。

-- 1) 日ごとの最終得点を残す表
create table if not exists public.lb_daily (
  day text not null,
  no  bigint not null,
  cc  text,
  s   numeric not null check (s > 0),
  primary key (day, no)
);
alter table public.lb_daily enable row level security;
revoke all on public.lb_daily from anon, authenticated;

-- 2) 得点の送信: 日付が変わる最初の送信のとき、前日の最終得点を表に残す
create or replace function public.lb_submit(p_no bigint, p_secret uuid, p_total text, p_cc text default null)
returns json language plpgsql security definer set search_path = public as $$
declare r public.lb_players; k record; t numeric;
begin
  if p_total is null or p_total !~ '^[0-9]{1,200}$' then return json_build_object('ok', false, 'why', 'bad_total'); end if;
  t := p_total::numeric;
  select * into r from public.lb_players where no = p_no and secret = p_secret for update;
  if not found then return json_build_object('ok', false, 'why', 'unknown'); end if;
  if now() - r.submitted_at < interval '2 seconds' then return json_build_object('ok', true, 'skipped', true); end if;
  if t < r.total then return json_build_object('ok', false, 'why', 'decrease'); end if;
  select * into k from public.lb_keys();
  if r.d_key is not null and r.d_key is distinct from k.dk and r.total - r.d_base > 0 then
    insert into public.lb_daily (day, no, cc, s) values (r.d_key, r.no, r.cc, r.total - r.d_base)
    on conflict (day, no) do update set s = greatest(public.lb_daily.s, excluded.s), cc = excluded.cc;
  end if;
  update public.lb_players set
    total = t,
    cc = case when p_cc ~ '^[A-Z]{2}$' then p_cc else cc end,
    d_base = case when d_key is null then t when d_key is distinct from k.dk then r.total else d_base end, d_key = k.dk,
    w_base = case when w_key is null then t when w_key is distinct from k.wk then r.total else w_base end, w_key = k.wk,
    m_base = case when m_key is null then t when m_key is distinct from k.mk then r.total else m_base end, m_key = k.mk,
    submitted_at = now()
  where no = p_no;
  return json_build_object('ok', true);
end $$;

-- 3) 昨日(日本時間)の得点一覧(内部用)
--    表に残したもの + まだ今日の送信をしていない人の「昨日の分」
create or replace function public.lb_yscores()
returns table (no bigint, cc text, s numeric)
language sql stable security definer set search_path = public as $$
  with y as (select to_char(((now() at time zone 'Asia/Tokyo')::date - 1), 'YYYY-MM-DD') as k)
  select u.no, max(u.cc), max(u.s)
  from (
    select d.no, d.cc, d.s from public.lb_daily d, y where d.day = y.k
    union all
    select p.no, p.cc, p.total - p.d_base from public.lb_players p, y where p.d_key = y.k and p.total - p.d_base > 0
  ) u
  group by u.no;
$$;

-- 4) 昨日のランキング取得: 上位30人 + 自分の順位
create or replace function public.lb_yboard(p_no bigint default null)
returns json language plpgsql security definer set search_path = public as $$
declare top json; cnt bigint; mine numeric; ahead bigint;
begin
  select coalesce(json_agg(json_build_object('no', x.no, 'cc', x.cc, 's', x.s::text) order by x.s desc, x.no), '[]'::json)
    into top from (select * from public.lb_yscores() order by s desc, no limit 30) x;
  select count(*) into cnt from public.lb_yscores();
  if p_no is not null then
    select s into mine from public.lb_yscores() where no = p_no;
    if mine is not null then select count(*) into ahead from public.lb_yscores() where s > mine; end if;
  end if;
  return json_build_object('top', top, 'count', cnt, 'ahead', ahead, 'mine', mine::text);
end $$;

revoke all on function public.lb_yscores() from public, anon, authenticated;
revoke all on function public.lb_yboard(bigint) from public, anon, authenticated;
grant execute on function public.lb_yboard(bigint) to anon, authenticated;
grant execute on function public.lb_submit(bigint, uuid, text, text) to anon, authenticated;
