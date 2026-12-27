-- Turn every spelling of a merchant into one merchant.
create extension if not exists pg_trgm;

-- 1. Clean each distinct spelling once.
drop table if exists staging.merchant_text cascade;
create table staging.merchant_text as
with d as materialized (select merchant_raw as raw, count(*) as lines from staging.line where merchant_raw is not null group by 1)
select raw, lines, clean.merchant_key(raw) as merchant_key, null::text as paid_via from d;
-- Separate step: Postgres keeps only 32 compiled patterns, so running both functions together recompiles them for every row.
update staging.merchant_text set paid_via=clean.paid_via(raw)
where raw ~* '^\s*(paypal|pp\s*\*|sum ?up|sq|iz|zettle|stripe|sp|eb|eventbrite|dri|fs|paddle|2c|crv|worldpay|yoco)';
create unique index on staging.merchant_text(raw);

drop table if exists staging.merchant_key cascade;
create table staging.merchant_key as
select merchant_key, sum(lines) as lines, bool_or(length(raw) between 20 and 26) as may_be_cut_short,
  null::text as merchant, null::text as rule_category, null::text as kind, null::text as match_basis
from staging.merchant_text where merchant_key is not null group by 1;
alter table staging.merchant_key add primary key(merchant_key), add column p6 text generated always as (left(merchant_key,6)) stored,
  add column p14 text generated always as (left(merchant_key,14)) stored;

-- 2. Curated names. Looping rule by rule lets Postgres compile each pattern once; the obvious join took over 5 minutes, this takes seconds.
do $$ declare r record; begin
  for r in select * from ref.merchant_rule order by ord loop
    update staging.merchant_key set merchant=case when r.kind='group' then null else r.merchant end, rule_category=r.category, kind=r.kind,
      match_basis=case when r.kind='group' then null else 'curated rule' end
    where kind is null and merchant_key ~ r.pattern;
  end loop; end $$;

-- 3. Names cut off at the terminal's 22 characters: join to the most common longer name that begins the same way.
vacuum analyze staging.merchant_key;
set enable_nestloop=off;
update staging.merchant_key a set merchant=b.full_name, match_basis='cut-off name completed'
from (select distinct on (s.merchant_key) s.merchant_key, l.merchant_key as full_name
      from staging.merchant_key s join staging.merchant_key l on l.p14=s.p14 and starts_with(l.merchant_key,s.merchant_key) and l.merchant_key<>s.merchant_key
      where s.merchant is null and l.merchant is null and s.may_be_cut_short and length(s.merchant_key)>=15 and length(l.merchant_key)-length(s.merchant_key)<=12
      order by s.merchant_key, l.lines desc, length(l.merchant_key)) b
where a.merchant_key=b.merchant_key;

-- 4. Typing differences: join a rare spelling to a common one when they start the same, share the same digits and are at least 80% alike.
update staging.merchant_key a set merchant=b.target, match_basis='similar spelling'
from (select distinct on (r.merchant_key) r.merchant_key, c.merchant_key as target
      from staging.merchant_key r join staging.merchant_key c on c.p6=r.p6 and c.lines>=5*r.lines and c.lines>=10
      where r.merchant is null and c.merchant is null and length(r.merchant_key)>=9 and r.merchant_key !~ '^(HOTEL|RESTAU|CAFE |UNIVER)'
        and regexp_replace(r.merchant_key,'\D','','g')=regexp_replace(c.merchant_key,'\D','','g')
        and similarity(r.merchant_key,c.merchant_key)>=0.8
      order by r.merchant_key, similarity(r.merchant_key,c.merchant_key) desc, c.lines desc) b
where a.merchant_key=b.merchant_key;

reset enable_nestloop;

-- 5. Everything else keeps its own cleaned name. Then follow chains (A -> B -> C) to the end.
update staging.merchant_key set merchant=merchant_key, match_basis='own name' where merchant is null;
do $$ declare n int:=1; begin while n>0 loop
  update staging.merchant_key a set merchant=b.merchant from staging.merchant_key b
  where a.merchant=b.merchant_key and b.merchant<>b.merchant_key and a.merchant<>b.merchant; get diagnostics n=row_count; end loop; end $$;
update staging.merchant_key a set rule_category=b.rule_category from staging.merchant_key b where a.rule_category is null and a.merchant=b.merchant_key and b.rule_category is not null;
