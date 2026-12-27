-- Questions worth asking, as views.
drop schema if exists report cascade;
create schema report;

create view report.transaction as
select t.transaction_id,o.name organisation,o.short_name,o.family,t.sub_body,t.spend_date,date_trunc('month',t.spend_date)::date as month,
  extract(year from t.spend_date - interval '3 months')::int as financial_year_start,
  t.amount,t.is_refund,m.name merchant,m.kind merchant_kind,t.merchant_text,t.paid_via,c.group_name,c.category_name,t.category_basis,t.mcc,t.bank_category_text,t.description,t.date_basis,t.caution,f.url source_url,t.sheet,t.row_no
from core.card_transaction t join core.organisation o using(organisation_id) join core.category c using(category_id) join core.source_file f using(file_id) left join core.merchant m using(merchant_id);

-- Technology spending by financial year.
create view report.technology_by_year as
select extract(year from spend_date - interval '3 months')::int as financial_year_start, c.category_name, count(*) purchases, sum(amount) net_spend, count(distinct organisation_id) organisations
from core.card_transaction t join core.category c using(category_id) where c.group_name='Technology' and caution is null group by 1,2;

-- First time each technology or payment company appears in each organisation: how a tool spreads through government.
create view report.tool_adoption as
select m.name merchant,o.short_name,min(t.spend_date) first_purchase,max(t.spend_date) last_purchase,count(*) purchases,sum(t.amount) net_spend,
  row_number() over(partition by m.name order by min(t.spend_date)) as order_of_adoption
from core.card_transaction t join core.merchant m using(merchant_id) join core.organisation o using(organisation_id)
where m.usual_category like 'tech.%' or m.kind='platform' or m.usual_category like 'fin.%' group by 1,2;

-- How much of the money goes to a seller that nobody can see.
create view report.hidden_sellers as
select o.name organisation, count(*) purchases, sum(amount) net_spend,
  round(100.0*count(*) filter(where merchant_id is null)/count(*),1) pct_no_name_published,
  round(100.0*count(*) filter(where m.kind='withheld')/count(*),1) pct_name_withheld,
  round(100.0*count(*) filter(where m.kind='platform' )/count(*),1) pct_payment_platform_only
from core.card_transaction t join core.organisation o using(organisation_id) left join core.merchant m using(merchant_id) group by 1;

-- Possible split purchases: same body, same merchant, same day, three or more payments that are each under £5,000 but together above it.
-- A pattern to look at, not evidence of wrongdoing: bulk invoices look the same. Travel and prison food are left out because they always do.
create view report.possible_split_purchase as
select o.name organisation,t.sub_body,m.name merchant,t.spend_date,count(*) payments,sum(t.amount) total,max(t.amount) largest
from core.card_transaction t join core.merchant m using(merchant_id) join core.organisation o using(organisation_id) join core.category c using(category_id)
where t.amount>0 and m.kind='seller' and t.date_basis<>'month of file' and c.group_name<>'Travel' and t.category_id<>'ops.food'
group by 1,2,3,4 having count(*)>=3 and max(t.amount)<5000 and sum(t.amount)>5000;

-- What the cleaning found, file by file.
create view report.file_quality as
select f.file_id,o.name organisation,f.attachment_title,f.verdict,f.rows_in_file,
  (select count(*) from core.card_transaction t where t.file_id=f.file_id) kept,
  (select count(*) from core.rejected_line r where r.file_id=f.file_id) rejected,
  (select count(*) from core.repeated_line r where r.file_id=f.file_id) repeats,
  (select count(*) from core.card_transaction t where t.file_id=f.file_id and t.date_note is not null and t.date_note<>'outside the period of the file') dates_repaired
from core.source_file f left join core.organisation o using(organisation_id);

-- Files waiting for a person, newest first.
create view report.held_back as
select f.file_id,o.name organisation,f.attachment_title,f.held_back as reason,f.rows_in_file,f.url,r.started_at::date as arrived
from core.source_file f join core.pipeline_run r using(run_id) left join core.organisation o using(organisation_id) where f.held_back is not null order by f.file_id desc;
