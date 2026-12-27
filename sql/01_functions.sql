-- Small, pure helper functions. Each does one job and never raises an error on bad input: it returns null.
create schema if not exists clean;

-- heading text -> comparable label:  "Transaction_Amount (£)" -> "transaction amount £"
create or replace function clean.label(t text) returns text language sql immutable parallel safe as $$
  select trim(regexp_replace(replace(lower(t),'£',' £ '),'[^a-z0-9£]+',' ','g')) $$;

-- "£1,234.50", "(12.00)", "12.00 CR", "GBP 5", "-£3" -> numeric
create or replace function clean.amount(t text) returns numeric language sql immutable parallel safe as $$
  select case when s ~ '^\d+(\.\d+)?$|^\.\d+$' and length(split_part(s,'.',1))<=10
     then round(s::numeric,2) * case when t ~ '^\s*\(.*\)\s*$' or t ~ '^[^0-9]*-' or t ~* '\d\s*(-|cr)\s*$' then -1 else 1 end end
  from (select regexp_replace(regexp_replace(t,'(gbp|cr|dr)','','gi'),'[^0-9.]','','g') s
        where t !~* '[a-z]{4,}' and t ~ '\d' and t !~ '\d{1,2}[/-]\d{1,2}[/-]\d{2,4}' and t !~ '[a-zA-Z]\d|\d[a-bd-zA-BD-Z]') x $$;

create or replace function clean.make_date(y int,m int,d int) returns date language sql immutable parallel safe as $$
  select case when y between 2000 and 2099 and m between 1 and 12 and d between 1 and 31
    and d <= extract(day from (make_date(y,m,1)+interval '1 month - 1 day')) then make_date(y,m,d) end $$;

-- Reads any of the date spellings in the files, day first. Second output: the same text read month first, when that is possible.
create or replace function clean.read_date(t text, out d date, out swapped date) language plpgsql immutable parallel safe as $$
declare m text[]; mon int; y int;
begin
  if t is null or t='' then return; end if;
  m := regexp_match(t,'^\s*(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})');
  if m is not null then
    d := clean.make_date(m[1]::int,m[2]::int,m[3]::int); swapped := clean.make_date(m[1]::int,m[3]::int,m[2]::int); return; end if;
  m := regexp_match(t,'^\s*(\d{1,2})\s*[-/. ]\s*(\d{1,2})\s*[-/. ]\s*(\d{4}|\d{2})(\D|$)');
  if m is not null then
    y := m[3]::int; if y<100 then y:=y+2000; end if;
    d := clean.make_date(y,m[2]::int,m[1]::int); swapped := clean.make_date(y,m[1]::int,m[2]::int); return; end if;
  m := regexp_match(t,'^\D*?(\d{1,2})(?:st|nd|rd|th)?[-/. ]*([A-Za-z]{3})[A-Za-z]*[-/., ]*(\d{4}|\d{2})(\D|$)');
  if m is not null then
    mon := (position(lower(m[2]) in 'janfebmaraprmayjunjulaugsepoctnovdec')+2)/3;
    if position(lower(m[2]) in 'janfebmaraprmayjunjulaugsepoctnovdec')%3<>1 then return; end if;
    y := m[3]::int; if y<100 then y:=y+2000; end if;
    d := clean.make_date(y,mon,m[1]::int); return; end if;
  if t ~ '^\s*(20[012]\d)(0[1-9]|1[0-2])([0-3]\d)\s*$' then t:=trim(t); d := clean.make_date(left(t,4)::int,substr(t,5,2)::int,right(t,2)::int); return; end if;
  if t ~ '^\s*(3[89]|4[0-6])\d{3}(\.\d+)?\s*$' then d := date '1899-12-30' + floor(t::numeric)::int; return; end if; -- Excel serial number
end $$;

-- Excel sometimes turns an amount into a date: "1,132" becomes 05/02/1903. The day count since 30 December 1899 gives the pounds back; the pence are lost.
create or replace function clean.amount_from_date(t text) returns numeric language sql immutable parallel safe as $$
  select case when mon between 1 and 12 and dy between 1 and extract(day from make_date(y,mon,1)+interval '1 month -1 day') then make_date(y,mon,dy)-date '1899-12-30' end
  from (select case when b>12 then a else b end mon, case when b>12 then b else a end dy, y          -- 8/15/1901 can only be month first
        from (select m[1]::int a,m[2]::int b,m[3]::int y from regexp_match(t,'^\s*(\d{1,2})/(\d{1,2})/(19[0-2]\d)\s*$') m where m is not null) p) q $$;

-- An id that depends only on the name, so the same merchant keeps its id in every build.
create or replace function clean.stable_id(t text) returns bigint language sql immutable parallel safe as $$ select ('x'||left(md5(t),15))::bit(60)::bigint $$;
