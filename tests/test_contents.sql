-- Things that must never be in the finished database, and things that must always be.
create temp table result(test text, passed boolean, detail text);
insert into result select 'no column of staff names is read', count(*)=0, count(*)||' columns' from information_schema.columns where table_schema in('core','report') and column_name ~ 'cardholder|employee|staff|traveller|personal';
insert into result select 'no full card number in any text', count(*)=0, count(*)||' lines' from core.card_transaction where concat_ws(' ',merchant_text,description,reference,location,sub_body) ~ '\m[45]\d{3}[ -]?\d{4}[ -]?\d{4}[ -]?\d{4}\M';
insert into result select 'no e-mail address of a person in a description', count(*)=0, count(*)||' lines' from core.card_transaction where description ~* '[a-z]+\.[a-z]+@[a-z.]*gov\.uk';
insert into result select 'no free text names a person, as far as the rule can tell', count(*) filter(where clean.names_a_person(t))=0, count(*) filter(where t like '[hidden%')||' texts hidden' from (select description as t from core.card_transaction union all select expense_type from core.card_transaction) x;
insert into result select 'every transaction has a category that belongs to a group', count(*)=0, count(*)||' without' from core.card_transaction t left join core.category c using(category_id) where c.group_name is null;
insert into result select 'every category is in use', count(*)=0, coalesce(string_agg(category_name,', '),'all used') from core.category c where not exists(select 1 from core.card_transaction t where t.category_id=c.category_id);
insert into result select 'less than 3% not classified', avg((category_id='unknown')::int)<0.03, round(100*avg((category_id='unknown')::int),2)||'%' from core.card_transaction;
insert into result select 'a hidden seller never passes its category to other sellers', count(*)=0, count(*)||' merchants' from staging.merchant_usual u join core.merchant m on m.name=u.merchant where m.kind<>'seller';
insert into result select 'no total row left in the transactions', count(*)=0, count(*)||' lines' from core.card_transaction where merchant_text ~* '^\s*(grand |sub[- ]?)?total\s*:?\s*$';
insert into result select 'firms called Total-something are kept', count(*)>300, count(*)||' lines' from core.card_transaction where merchant_text ~* '^total (access|computer|politics|merchandise)';
insert into result select 'every date lies within the years published', min(spend_date)>='2003-01-01' and max(spend_date)<=current_date, min(spend_date)||' to '||max(spend_date) from core.card_transaction;
\o
select case when passed then 'ok  ' else 'FAIL' end||' '||test||'  ['||detail||']' from result;
do $$ declare n int; begin select count(*) into n from result where passed is not true; if n>0 then raise exception '% tests failed',n; end if; end $$;
