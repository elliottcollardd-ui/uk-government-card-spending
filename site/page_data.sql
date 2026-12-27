-- Everything the page shows, as one JSON document.
-- Left out of the money: a line that is probably not in pounds, and Defence credits of over a million with no seller. Both stay in the database, marked.
create temp view counted as select * from core.card_transaction where coalesce(caution,'') not in ('probably not in pounds','credit with no seller, nature not published');
with body as (select organisation_id,short_name,name from core.organisation),
fy as (select t.*,extract(year from spend_date-interval '3 months')::int as year from counted t where caution is null),
latest as (select max(year) as y from (select year from fy group by 1 having count(distinct date_trunc('month',spend_date))=12) x),   -- last complete year
panel as (select organisation_id from fy,latest where year between y-9 and y group by 1 having count(distinct year)=10),
named as (select m.merchant_id,m.name,m.usual_category from core.merchant m where m.kind='seller' and (m.usual_category like 'tech.%' or m.name in ('PayPal, seller not shown','Wise'))
  and (select count(*) from counted t where t.merchant_id=m.merchant_id)>=20 and exists (select 1 from core.merchant_alias a where a.merchant_id=m.merchant_id and a.match_basis='curated rule'))
select json_build_object(
 'totals',(select json_build_object('purchases',count(*),'spend',round(sum(amount)),'bodies',count(distinct organisation_id),'first',min(spend_date),'last',max(spend_date)) from counted),
 'files',(select json_build_object('all',count(*),'card',count(*) filter(where verdict='card'),'held',count(*) filter(where held_back is not null)) from core.source_file),
 'run',(select json_build_object('at',started_at,'number',run_id) from core.pipeline_run order by run_id desc limit 1),
 'runs',(select json_agg(json_build_object('run',run_id,'at',started_at::date,'new',files_new,'rows',rows_added,'held',files_held,'purchases',purchases) order by run_id desc) from (select * from core.pipeline_run order by run_id desc limit 12) r),
 'software',(select json_agg(json_build_object('year',year,'spend',spend) order by year) from (select year,round(sum(amount)) spend from fy,latest where organisation_id in (select * from panel) and category_id in ('tech.software','tech.cloud') and year between y-9 and y group by 1) s),
 'panel',(select count(*) from panel),
 'tools',(select json_agg(t order by t.spend desc) from (select n.name,c.category_name as kind,count(*) as purchases,round(sum(t.amount)) as spend,
     (select json_agg(json_build_array(b.short_name,f) order by f) from (select organisation_id,min(spend_date) f from counted x where x.merchant_id=n.merchant_id group by 1) z join body b using(organisation_id)) as bodies
   from named n join counted t using(merchant_id) join core.category c on c.category_id=n.usual_category group by n.merchant_id,n.name,c.category_name) t),
 'bodies',(select json_agg(b order by b.spend desc) from (select o.name,o.short_name as short,count(*) as purchases,round(sum(t.amount)) as spend,min(spend_date) as first,max(spend_date) as last,
     (select json_agg(json_build_array(group_name,s) order by s desc) from (select c.group_name,round(sum(amount)) s from counted x join core.category c using(category_id) where x.organisation_id=o.organisation_id group by 1) g) as groups,
     (select json_agg(json_build_array(name,s,n) order by s desc) from (select m.name,round(sum(amount)) s,count(*) n from counted x join core.merchant m using(merchant_id) where x.organisation_id=o.organisation_id and m.kind='seller' and m.name<>'Name redacted' group by 1 order by 2 desc limit 8) g) as sellers
   from counted t join core.organisation o using(organisation_id) group by o.organisation_id,o.name,o.short_name) b));
