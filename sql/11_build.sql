-- The finished database.
drop schema if exists core cascade;
create schema core;

-- 1. Category for each distinct wording, worked out once.
drop table if exists staging.wording;
create table staging.wording as
select distinct lower(t) as t, null::text as category from (
  select mcc_raw t from staging.line union all select mcc_desc_raw from staging.line union all select mcc_group_raw from staging.line
  union all select expense_type_raw from staging.line union all select description_raw from staging.line union all select merchant_key from staging.merchant_key) x where t is not null;
do $$ declare r record; begin for r in select * from ref.text_rule order by ord loop
  update staging.wording set category=r.category where category is null and t ~ r.pattern; end loop; end $$;
create unique index on staging.wording(md5(t));

-- 2. Evidence for each line, strongest first.
drop table if exists staging.evidence;
create table staging.evidence as
select l.line_id, mt.merchant_key, mk.merchant, mk.kind, mk.rule_category as c_rule,
  coalesce(clean.code_category(l.mcc_raw),clean.code_category(l.mcc_desc_raw),clean.code_category(l.mcc_group_raw)) as c_code,
  coalesce(w1.category,w0.category) as c_desc, w2.category as c_group, w3.category as c_expense, w4.category as c_words, w5.category as c_name
from staging.line l join staging.verdict v on v.line_id=l.line_id and v.rejected is null
left join staging.merchant_text mt on mt.raw=l.merchant_raw left join staging.merchant_key mk on mk.merchant_key=mt.merchant_key
left join staging.wording w0 on md5(w0.t)=md5(lower(l.mcc_raw)) and l.mcc_raw !~ '^\d+(\.0)?$'
left join staging.wording w1 on md5(w1.t)=md5(lower(l.mcc_desc_raw)) left join staging.wording w2 on md5(w2.t)=md5(lower(l.mcc_group_raw))
left join staging.wording w3 on md5(w3.t)=md5(lower(l.expense_type_raw)) left join staging.wording w4 on md5(w4.t)=md5(lower(l.description_raw))
left join staging.wording w5 on md5(w5.t)=md5(lower(mt.merchant_key));

-- 3. What a merchant usually sells, learned from lines where a bank category exists. Needs at least 3 lines and 75% agreement.
drop table if exists staging.merchant_usual;
create table staging.merchant_usual as
select merchant,category from (
  select merchant,coalesce(c_code,c_desc) category,count(*) n,sum(count(*)) over(partition by merchant) total
  from staging.evidence where merchant is not null and coalesce(kind,'') not in ('withheld','platform') and coalesce(c_code,c_desc) is not null group by 1,2) x
where total>=3 and n>=0.75*total;
create unique index on staging.merchant_usual(merchant);

-- 4. Tables people query.
create table core.organisation(organisation_id bigint primary key, name text not null unique, short_name text not null unique, kind text not null, family text not null, note text);
insert into core.organisation(organisation_id,name,short_name,kind,family,note) select clean.stable_id(o.name),o.name,o.short_name,o.kind,o.family,o.note from ref.organisation o
where exists (select 1 from raw.source_file f join staging.file_scope s using(file_id) where s.verdict='card' and f.publisher=o.publisher) order by o.name;

create table core.category as select category as category_id,group_name,category_name,sort,covers from ref.category order by sort;
alter table core.category add primary key(category_id), add unique(group_name,category_name);

create table core.source_file as
select f.file_id,o.organisation_id,f.publication_title,f.attachment_title,f.filename,f.url,f.publication_url,f.first_published::date as first_published,f.sha256,f.detected_kind as file_kind,f.encoding,f.rows_extracted as rows_in_file,
  p.d1 as period_start,p.d2 as period_end,s.verdict,h.reason as held_back,f.still_listed,f.run_id
from raw.source_file f join staging.file_scope s using(file_id) left join staging.file_period p using(file_id) left join staging.held_file h using(file_id)
left join ref.organisation r on r.publisher=f.publisher left join core.organisation o on o.name=r.name;
alter table core.source_file add primary key(file_id), add foreign key(organisation_id) references core.organisation;

create table core.merchant(merchant_id bigint primary key, name text not null unique, kind text not null check(kind in('seller','platform','withheld')), usual_category text references core.category);
insert into core.merchant(merchant_id,name,kind,usual_category)
select clean.stable_id(k.merchant),k.merchant, case when min(k.kind) filter(where k.match_basis='curated rule') is not null then min(k.kind) filter(where k.match_basis='curated rule') else 'seller' end,
  coalesce(min(k.rule_category),min(u.category))
from staging.merchant_key k left join staging.merchant_usual u using(merchant) group by k.merchant order by k.merchant;

create table core.merchant_alias as
select k.merchant_key as cleaned_text, m.merchant_id, k.match_basis, k.lines from staging.merchant_key k join core.merchant m on m.name=k.merchant;
alter table core.merchant_alias add primary key(cleaned_text), add foreign key(merchant_id) references core.merchant;

-- Texts that name a person, such as "training for" and a full name. The category still comes from the full text; the text itself is not carried over.
drop table if exists staging.names_person;
create table staging.names_person as select t from (select description_raw t from staging.line union select expense_type_raw from staging.line) x where clean.names_a_person(t);
analyze staging.names_person;

create table core.card_transaction as
select l.line_id as transaction_id, l.file_id, l.sheet, l.row_no, f.organisation_id, nullif(l.entity_raw,'#N/A') as sub_body,
  d.spend_date, d.date_basis, d.date_note, l.amount, (l.amount<0) as is_refund,
  m.merchant_id, l.merchant_raw as merchant_text, mt.paid_via,
  c.category as category_id, c.basis as category_basis,
  case when l.mcc_raw ~ '^\d{3,4}(\.0)?$' then lpad(regexp_replace(l.mcc_raw,'\.0$',''),4,'0') when l.mcc_desc_raw ~ '^\d{4}$' then l.mcc_desc_raw end as mcc,
  coalesce(l.mcc_desc_raw,case when l.mcc_raw !~ '^\d' then l.mcc_raw end,l.mcc_group_raw) as bank_category_text,
  case when p1.t is not null then '[hidden: names a person]' else l.expense_type_raw end as expense_type,
  case when p2.t is not null then '[hidden: names a person]' else l.description_raw end as description,
  l.reference_raw as reference, l.location_raw as location,
  case when clean.amount(l.amount_raw) is null then 'amount recovered from a date, pence lost'
       when l.amount>1000000 and l.merchant_raw is not null then 'probably not in pounds'
       when l.amount>200000 and l.merchant_raw is null then 'one line for a whole month'
       when l.amount<-1000000 and l.merchant_raw is null then 'credit with no seller, nature not published' end as caution
from staging.line l join staging.verdict v on v.line_id=l.line_id and v.rejected is null
join staging.dated d on d.line_id=l.line_id join core.source_file f on f.file_id=l.file_id
join staging.evidence e on e.line_id=l.line_id left join staging.merchant_usual u on u.merchant=e.merchant
left join staging.merchant_text mt on mt.raw=l.merchant_raw left join core.merchant m on m.name=e.merchant
left join staging.names_person p1 on p1.t=l.expense_type_raw left join staging.names_person p2 on p2.t=l.description_raw
cross join lateral (select case when e.c_rule='travel.agent' then (select x from unnest(array[e.c_expense,e.c_desc,e.c_group]) x where x like 'travel.%' and x not in ('travel.agent','travel.other') limit 1) end as booked) b
cross join lateral (select * from (values
  -- The agent's own fee is a line marked 'hotels' or 'scheduled air': £2.45 appears 56,000 times. Nobody flies or sleeps for under £25, so it is a fee.
  (0,case when b.booked in ('travel.air','travel.hotel') and abs(l.amount)<25 or b.booked='travel.rail' and abs(l.amount)=10.23 then 'travel.agent' end,'booking fee of the travel agent'),
  (1,b.booked,'what the travel agent booked'),
  (2,nullif(e.c_rule,'unknown'),'curated merchant'),
  (3,e.c_code,'bank category code'),
  (4,nullif(e.c_desc,'travel.other'),'bank category wording'),
  (5,nullif(e.c_group,'travel.other'),'bank category group'),
  (6,u.category,'same merchant elsewhere'),
  (7,nullif(e.c_expense,'travel.other'),'department expense type'),
  (8,e.c_name,'words in the merchant name'),
  (9,case when e.c_words='fin.bank' and l.description_raw !~* 'financial inst|banking|bank (charge|fee|acc)|cash' then null else e.c_words end,'words in the description'),
  (10,coalesce(e.c_desc,e.c_group,e.c_expense),'travel, type not stated'),
  (11,'unknown','nothing to go on')) z(o,category,basis) where category is not null order by o limit 1) c
where not exists (select 1 from staging.repeat r where r.line_id=l.line_id);

alter table core.card_transaction add primary key(transaction_id),
  add foreign key(file_id) references core.source_file, add foreign key(organisation_id) references core.organisation,
  add foreign key(merchant_id) references core.merchant, add foreign key(category_id) references core.category,
  alter organisation_id set not null, alter spend_date set not null, alter amount set not null, alter category_id set not null,
  add unique(file_id,sheet,row_no), add check(amount<>0), add check(spend_date>=date '2003-01-01');
create index on core.card_transaction(organisation_id,spend_date);
create index on core.card_transaction(merchant_id);
create index on core.card_transaction(category_id,spend_date);

create table core.rejected_line as
select l.line_id,l.file_id,l.sheet,l.row_no,v.rejected as reason,l.amount_raw as amount_text from staging.line l join staging.verdict v using(line_id) where v.rejected is not null;
alter table core.rejected_line add primary key(line_id), add foreign key(file_id) references core.source_file;

create table core.repeated_line as
select r.line_id,l.file_id,l.sheet,l.row_no,l.amount,r.kept_line_id,r.reason from staging.repeat r join staging.line l using(line_id);
alter table core.repeated_line add primary key(line_id), add foreign key(file_id) references core.source_file;
create index on core.rejected_line(file_id);
create index on core.repeated_line(file_id);

-- 5. The log of runs, including this one.
update raw.load_run set files_held=(select count(*) from staging.held_file),purchases=(select count(*) from core.card_transaction),net_spend=(select sum(amount) from core.card_transaction)
where run_id=(select max(run_id) from raw.load_run);
create table core.pipeline_run as select * from raw.load_run;
alter table core.pipeline_run add primary key(run_id);
alter table core.source_file add foreign key(run_id) references core.pipeline_run;
analyze core.card_transaction;
