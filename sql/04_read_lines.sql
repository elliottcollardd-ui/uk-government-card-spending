-- One row per published line, with text split into named fields and dates/amounts read into real types.

-- The months a file says it covers, taken from its titles. Used to settle 03/04 (3 April or 4 March?).
create or replace function clean.period(t text, out d1 date, out d2 date) language plpgsql immutable as $$
declare mons int[]; yrs int[]; r text[]; names text := 'janfebmaraprmayjunjulaugsepoctnovdec';
begin
  for r in select regexp_matches(lower(t),'(?<![a-z])(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)(?:uary|ruary|ch|il|e|y|ust|t|tember|ober|ember)?(?![a-z])','g') loop
    mons := mons || (position(r[1] in names)+2)/3; end loop;
  for r in select regexp_matches(t,'(?<!\d)(20[012]\d)(?!\d)','g') loop yrs := yrs || r[1]::int; end loop;
  if yrs is null then
    for r in select regexp_matches(lower(t),'(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*[-_ ''’]*([012]\d)(?!\d)','g') loop yrs := yrs || 2000+r[1]::int; end loop;
  end if;
  if yrs is null then return; end if;
  if mons is null then d1 := make_date(yrs[1],1,1); d2 := make_date(yrs[array_length(yrs,1)],12,31)+90; return; end if;
  d1 := make_date(yrs[1],mons[1],1);
  d2 := (make_date(yrs[array_length(yrs,1)],mons[array_length(mons,1)],1)+interval '1 month -1 day')::date;
  if d2<d1 then d2 := (d1+interval '1 month -1 day')::date; end if;
end $$;

drop table if exists staging.file_period cascade;
create table staging.file_period as
select f.file_id, p.d1, p.d2, (p.d2-p.d1)<=31 as one_month
from raw.source_file f join staging.file_scope s using(file_id)
cross join lateral (
  select x.d1,x.d2 from (values (1,f.attachment_title),(2,translate(f.filename,'_-','  ')),(3,f.publication_title)) v(o,t), clean.period(v.t) x
  where x.d1 is not null order by not (lower(v.t) ~ '(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)'), v.o limit 1) p
where s.verdict='card';
alter table staging.file_period add primary key(file_id);

drop table if exists staging.line cascade;
-- line_id is built from file, sheet and row, so a line keeps its id when new files arrive.
create table staging.line as
select r.file_id::bigint*268435456 + s.sheet_no*2097152 + r.row_no as line_id, r.file_id,r.sheet,r.row_no,b.header_row,
  nullif(r.cells[b.txn_date],'') txn_raw, nullif(r.cells[b.post_date],'') post_raw, nullif(r.cells[b.amount],'') amount_raw,
  nullif(r.cells[b.merchant],'') merchant_raw, nullif(r.cells[b.description],'') description_raw,
  nullif(r.cells[b.mcc],'') mcc_raw, nullif(r.cells[b.mcc_desc],'') mcc_desc_raw, nullif(r.cells[b.mcc_group],'') mcc_group_raw,
  nullif(r.cells[b.entity],'') entity_raw, nullif(r.cells[b.reference],'') reference_raw, nullif(r.cells[b.location],'') location_raw,
  nullif(r.cells[b.expense_type],'') expense_type_raw, nullif(r.cells[b.expense_area],'') expense_area_raw,
  coalesce(clean.amount(r.cells[b.amount]), clean.amount_from_date(r.cells[b.amount])) as amount,
  coalesce(r.cells[1],'')||'|'||coalesce(r.cells[2],'')||'|'||coalesce(r.cells[3],'') ~* '(^|\|)\s*(grand |sub[- ]?)?totals?\s*(:|=|\||$|(for|of|spend|spent|amount|value|expenditure|cost|payments?|transactions|number)\M)' as looks_total  -- the word on its own: "Total Computer Network" is a shop
from raw.sheet_row r join staging.table_block b on b.file_id=r.file_id and b.sheet=r.sheet and r.row_no>b.header_row and r.row_no<b.next_header
join (select file_id,sheet,dense_rank() over(partition by file_id order by sheet collate "C") as sheet_no from (select distinct file_id,sheet from raw.sheet_row) d) s on s.file_id=r.file_id and s.sheet=r.sheet;
alter table staging.line add primary key(line_id);

-- Read each distinct date text once.
drop table if exists staging.date_text;
create table staging.date_text as
select t as raw,(x).d,(x).swapped from (select t,clean.read_date(t) x from (select txn_raw t from staging.line union select post_raw from staging.line) u where t is not null) z;
create unique index on staging.date_text(raw);

-- Is a whole table written month first? Yes if more values are only possible month-first than are only possible day-first.
drop table if exists staging.date_order;
create table staging.date_order as
select l.file_id,l.sheet,l.header_row,
  count(*) filter(where t.d is null and t.swapped is not null) as only_month_first,
  count(*) filter(where t.d is not null and t.swapped is null and t.raw ~ '^\s*\d{1,2}\D\d') as only_day_first
from staging.line l join staging.date_text t on t.raw=coalesce(l.txn_raw,l.post_raw) group by 1,2,3;

drop table if exists staging.dated;
create table staging.dated as
with c as (
  select l.line_id, p.d1,p.d2,p.one_month,
    case when o.only_month_first>o.only_day_first then coalesce(t.swapped,t.d) else t.d end a,
    case when o.only_month_first>o.only_day_first then t.d else t.swapped end b,
    case when o.only_month_first>o.only_day_first then coalesce(q.swapped,q.d) else q.d end pa,
    case when o.only_month_first>o.only_day_first then q.d else q.swapped end pb,
    o.only_month_first>o.only_day_first as month_first
  from staging.line l left join staging.date_text t on t.raw=l.txn_raw left join staging.date_text q on q.raw=l.post_raw
  left join staging.date_order o on (o.file_id,o.sheet,o.header_row)=(l.file_id,l.sheet,l.header_row)
  left join staging.file_period p on p.file_id=l.file_id
), pick as (
  select line_id,d1,d2,one_month,month_first,a,b,pa,pb,
    case when a between d1-45 and d2+5 then a when b between d1-31 and d2 then b
         when one_month and a-1462 between d1-10 and d2+10 then a-1462   -- spreadsheet saved with the 1904 calendar, read with the 1900 one
         else coalesce(a,b) end txn,
    case when pa between d1-45 and d2+5 then pa when pb between d1-31 and d2 then pb else coalesce(pa,pb) end post
  from c
)
select line_id, x.spend_date,
  case when txn is not null then 'transaction date' when post is not null then 'posting date' when x.spend_date is not null then 'month of file' end as date_basis,
  case when coalesce(txn,post) is null then null
       when txn=a-1462 then 'four years late (1904 calendar error)'
       when month_first and coalesce(a,pa) = coalesce(txn,post) then 'month-first table'
       when coalesce(txn,post) = case when txn is not null then b else pb end and coalesce(txn,post) is distinct from case when txn is not null then a else pa end then 'day and month swapped'
       when d1 is not null and coalesce(txn,post) not between d1-120 and d2+31 then 'outside the period of the file' end as date_note
from pick cross join lateral (select case when coalesce(txn,post) between date '2003-01-01' and (select max(started_at)::date from raw.load_run) then coalesce(txn,post) when one_month then d1 end spend_date) x;
alter table staging.dated add primary key(line_id);
