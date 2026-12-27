-- Decide the fate of every published line: transaction, rejected (with a reason), or a repeat of a transaction already held.

drop table if exists staging.verdict cascade;
create table staging.verdict as
select l.line_id,
  case
    when l.looks_total then 'total or subtotal row'
    when l.amount is null and concat_ws(' ',l.txn_raw,l.post_raw,l.merchant_raw,l.description_raw,l.amount_raw,l.entity_raw) ~* '\m(nil|zero return|no (e?pcs |gpc )?(transactions|spend)|none)\M' then 'nil return (nothing spent that month)'
    when l.amount is null and coalesce(l.txn_raw,l.post_raw,l.merchant_raw,l.reference_raw,l.mcc_raw,l.mcc_desc_raw,l.mcc_group_raw,l.amount_raw) is null then 'blank template row or stray note'
    when l.amount is null and l.amount_raw is null then 'note, or a row with no amount'
    when l.amount is null then 'amount cannot be read'
    when coalesce(l.merchant_raw,l.reference_raw,l.mcc_raw,l.mcc_desc_raw,l.mcc_group_raw,l.expense_type_raw,l.description_raw) is null and coalesce(l.txn_raw,l.post_raw) is null then 'total row without a label'
    when l.amount=0 then 'zero amount'
    when d.spend_date is null then 'no usable date'
  end as rejected
from staging.line l join staging.dated d using(line_id);
alter table staging.verdict add primary key(line_id);

-- Files that arrive after the first load have not been read by a person. Hold one back when it looks misread, and publish the rest.
-- Release it by adding what is missing (a heading, an organisation, a layout) or a 'card' line in ref.file_verdict_override.
drop table if exists staging.held_file;
create table staging.held_file as
with q as (
  select l.file_id,count(*) as lines,
    count(*) filter(where v.rejected in ('amount cannot be read','no usable date') and l.amount_raw !~* '^\W*(n/?a)?$'
                       or v.rejected='note, or a row with no amount' and l.merchant_raw is not null and l.txn_raw is not null) as unread,
    count(*) filter(where v.rejected is null and d.date_note='outside the period of the file') as wrong_period
  from staging.line l join staging.verdict v using(line_id) join staging.dated d using(line_id) group by 1)
select f.file_id,case
    when o.publisher is null then 'publisher is not in the organisation list'
    when q.file_id is null then 'no table with known headings was found'
    when q.unread>=3 and q.unread>0.2*q.lines then q.unread||' of '||q.lines||' lines could not be read'
    when q.wrong_period>=3 and q.wrong_period>0.2*q.lines then q.wrong_period||' of '||q.lines||' dates fall outside the month in the title' end as reason
from raw.source_file f join staging.file_scope s using(file_id) left join q using(file_id) left join ref.organisation o on o.publisher=f.publisher
where s.verdict='card' and f.rows_extracted>1;
delete from staging.held_file where reason is null;
delete from staging.held_file h using raw.source_file f where f.file_id=h.file_id
  and (f.run_id=1 or exists (select 1 from ref.file_verdict_override v where v.file_key=left(f.sha256,16)));
update staging.verdict v set rejected='file held back until a person has looked at it' from staging.line l join staging.held_file h using(file_id) where l.line_id=v.line_id and v.rejected is null;

-- Repeats. The same month is often published twice (CSV and spreadsheet, first and corrected version, monthly and yearly file).
-- Two identical lines inside ONE sheet are real: two tickets, two visas. So count copies per sheet, and keep the highest count found in any one sheet.
drop table if exists staging.identity;
create table staging.identity as
select l.line_id,l.file_id,l.sheet,o.family,d.spend_date,l.amount,
  coalesce(left(replace(m.merchant_key,' ',''),12), lower(coalesce(l.mcc_desc_raw,l.mcc_group_raw,l.expense_type_raw,l.description_raw)),'') as who,
  case when l.reference_raw ~ 'E\+' then null else l.reference_raw end as reference, l.entity_raw as entity,
  (l.merchant_raw is not null)::int+(l.mcc_raw is not null)::int+(l.mcc_desc_raw is not null)::int+(l.description_raw is not null)::int+(l.reference_raw is not null)::int*2 as richness, f.updated
from staging.line l join staging.verdict v using(line_id) join staging.dated d using(line_id)
join raw.source_file f using(file_id) join ref.organisation o on o.publisher=f.publisher
left join staging.merchant_text m on m.raw=l.merchant_raw
where v.rejected is null;

drop table if exists staging.repeat cascade;
create table staging.repeat as
with c as (select *,row_number() over(partition by file_id,sheet,family,spend_date,amount,who,reference,entity order by line_id) as copy_no from staging.identity),
k as (select line_id,first_value(line_id) over(partition by family,spend_date,amount,who,reference,entity,copy_no order by richness desc,updated desc nulls last,line_id) as kept from c)
select line_id,kept as kept_line_id,'same line published in another file or sheet' as reason from k where line_id<>kept;
alter table staging.repeat add primary key(line_id);

-- Second pass: one copy lost its reference or body name (freedom of information releases, yearly roll-ups).
insert into staging.repeat
with i as (select * from staging.identity where not exists (select 1 from staging.repeat r where r.line_id=identity.line_id)),
a as (select *,row_number() over(partition by file_id,sheet,family,spend_date,amount,who order by line_id) copy_no from i),
k as (select a.*,first_value(line_id) over w kept,first_value(file_id) over w kept_file,first_value(reference) over w kept_ref,first_value(entity) over w kept_entity from a
  window w as (partition by family,spend_date,amount,who,copy_no order by richness desc,(entity is not null) desc,updated desc nulls last,line_id))
select line_id,kept,'same purchase, one copy without its reference or body name' from k
where line_id<>kept and file_id<>kept_file and (reference is null or kept_ref is null or reference=kept_ref) and (entity is null or kept_entity is null or entity=kept_entity);

-- Third pass: the same purchases in two files that share neither reference nor merchant text. The Ministry of Defence printed two months both in its main
-- report and in its travel report. Day and amount alone prove nothing for one line, so look at whole files: only when a fifth of the lines agree is it a copy.
create temp table left_over as select i.*,row_number() over(partition by file_id,family,spend_date,amount order by line_id) as copy_no
from staging.identity i where abs(amount)>=500 and not exists (select 1 from staging.repeat r where r.line_id=i.line_id);
create index on left_over(spend_date,amount); analyze left_over;
create temp table size as select file_id,count(*) n from left_over group by 1;
create temp table twin as
select a.file_id as file_a,b.file_id as file_b from left_over a join left_over b using(family,spend_date,amount,copy_no)
where a.file_id<b.file_id group by 1,2
having count(*)>=20 and count(*)>=0.2*least((select n from size where file_id=a.file_id),(select n from size where file_id=b.file_id));
insert into staging.repeat
select distinct on (gone) gone,kept,'same purchase in two reports that share no reference' from (
  select case when a.richness>=b.richness then b.line_id else a.line_id end gone, case when a.richness>=b.richness then a.line_id else b.line_id end kept
  from twin t join left_over a on a.file_id=t.file_a join left_over b on b.file_id=t.file_b and (b.family,b.spend_date,b.amount,b.copy_no)=(a.family,a.spend_date,a.amount,a.copy_no)) p
order by gone,kept;
delete from staging.repeat r using staging.repeat k where r.kept_line_id=k.line_id and r.reason like '%no reference';   -- never point at a line that is itself a repeat
