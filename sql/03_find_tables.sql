-- Which files are card spending, where each table starts, and which column is which.
create schema if not exists staging;

-- 1. Scope. Every downloaded file gets a verdict and a reason; nothing is dropped silently.
drop table if exists staging.file_scope cascade;
create table staging.file_scope as
select f.file_id,
 case
  when f.rows_extracted=0 then 'excluded: unreadable, or a PDF without tables'
  when concat_ws(' ',publication_title,attachment_title) ~* 'covid-19 loan|loan guarantee' then 'excluded: not card spending'
  when concat_ws(' ',attachment_title,filename,publication_title) ~* 'procurement.?card|purchas\w* card|gpc|(\m|_)e-?PCS?(\M|_)|e-?payment|credit.?card|\mcards?\M' then 'card'
  when exists (select 1 from raw.sheet_row r where r.file_id=f.file_id and r.row_no<=30 and r.cells::text ~* 'merchant|merch_|\mmch\M|\mmcc\M') then 'card'
  else 'excluded: invoice ledger, not card spending' end as verdict
from raw.source_file f;
alter table staging.file_scope add primary key(file_id);

-- 2. Byte-identical copies of the same file: keep the first.
update staging.file_scope s set verdict='excluded: byte-identical copy of another file'
from (select file_id,row_number() over(partition by sha256 order by file_id) n from raw.source_file join staging.file_scope using(file_id) where verdict='card') d
where d.file_id=s.file_id and d.n>1;

-- 2b. A file that has gone from GOV.UK, whose publication now offers a newer file with the same title, was corrected. Use the correction.
update staging.file_scope s set verdict='excluded: replaced by a corrected version'
from raw.source_file f where f.file_id=s.file_id and s.verdict='card' and not f.still_listed and exists (
  select 1 from raw.source_file n where n.run_id>f.run_id and n.still_listed and n.publication_url=f.publication_url
  and (n.url=f.url or lower(n.attachment_title)=lower(f.attachment_title)));

-- 3. Heading rows. A row is a heading when at least two of its cells, and at least half, are known headings.
drop table if exists staging.table_block cascade;
create table staging.table_block as
with cand as (
  select r.file_id,r.sheet,r.row_no,u.pos,h.field,h.priority,r.cells
  from raw.sheet_row r join staging.file_scope s using(file_id)
  cross join lateral unnest(r.cells) with ordinality u(txt,pos)
  left join ref.header_synonym h on h.label=clean.label(u.txt)
  where s.verdict='card' and u.txt<>''
    and exists (select 1 from unnest(r.cells) c where lower(c) ~ '(date|amount|amnt|merchant|merch|supplier|value|£|total|spend|clearing|entered)' and length(c)<200)
    and not exists (select 1 from unnest(r.cells) c where c ~ '^[-£( ]*\d[\d,]*\.\d\d?\)?$')
), hit as (
  select file_id,sheet,row_no from cand group by 1,2,3
  having bool_or(field='amount') and (count(field)>=2 and count(field)*2>=count(*)
      or count(distinct field)>=3 and bool_or(field in ('txn_date','post_date')))   -- wide bank exports with 100+ columns
), best as (
  select distinct on (c.file_id,c.sheet,c.row_no,c.field) c.* from cand c join hit using(file_id,sheet,row_no)
  where c.field is not null order by c.file_id,c.sheet,c.row_no,c.field,c.priority,c.pos
)
select file_id,sheet,row_no as header_row,
  2147483647 as next_header,
  max(pos) filter(where field='txn_date') as txn_date, max(pos) filter(where field='post_date') as post_date,
  max(pos) filter(where field='amount') as amount, max(pos) filter(where field='merchant') as merchant,
  max(pos) filter(where field='description') as description, max(pos) filter(where field='mcc') as mcc,
  max(pos) filter(where field='mcc_desc') as mcc_desc, max(pos) filter(where field='mcc_group') as mcc_group,
  max(pos) filter(where field='entity') as entity, max(pos) filter(where field='reference') as reference,
  max(pos) filter(where field='location') as location, max(pos) filter(where field='expense_type') as expense_type,
  max(pos) filter(where field='expense_area') as expense_area, false as inferred
from best group by file_id,sheet,row_no;
-- 4. Tables published with no headings at all. Read by eye; there are few enough to list.
drop table if exists ref.manual_layout;
-- A file is named by the first 16 characters of its checksum, so a rule can only ever apply to the exact file that was read.
create temp table by_hand(file_key text,sheet text,first_row int,txn_date int,amount int,merchant int,mcc_group int,mcc_desc int,reference int,expense_type int,description int,why text);
insert into by_hand values
 ('fc27e8dfa6672a26','',89,2,5,null,3,4,1,null,null,'MOD April 2016: headings replaced by a page of spending examples'),
 ('6cd6c030921c1895','',90,2,5,null,3,4,1,null,null,'MOD January 2014: same'),
 ('2570c3ec4e2e7a7b','',90,2,5,null,3,4,1,null,null,'MOD December 2013: same'),
 ('bfe1bfe34c664356','',1,1,2,3,null,null,null,null,null,'DHSC May 2020: no headings'),
 ('e49c928852f6e710','',1,1,3,2,null,null,null,null,4,'MOJ October 2014: no headings'),
 ('cda3b58910c53d4c','',180,2,3,4,null,null,1,null,null,'MOJ June 2025: from row 180 every value sits one column to the left of its heading'),
 ('f3c0202b5b0318b3','',2,1,5,2,null,null,null,null,13,'DECC May 2012: no headings'),
 ('067bfca0b27615df','TRAVEL',2,3,2,4,null,null,null,5,null,'MOD May 2022: the kind of travel sits under the heading "employee ID"'),
 ('2553da77288e59f9','TRAVEL',2,3,2,4,null,null,null,5,null,'MOD April 2022: same'),
 ('1fdac83c29390027','2008-09',1,1,2,null,null,null,null,3,null,'HM Treasury card spending by date: no headings'),
 ('1fdac83c29390027','2009-10',1,1,2,null,null,null,null,3,null,'same workbook'),
 ('1fdac83c29390027','2010-11',1,1,2,null,null,null,null,3,null,'same workbook');
create table ref.manual_layout as select f.file_id,h.* from by_hand h join raw.source_file f on left(f.sha256,16)=h.file_key;
delete from staging.table_block b using ref.manual_layout l where (b.file_id,b.sheet,b.header_row)=(l.file_id,l.sheet,l.first_row-1);
insert into staging.table_block(file_id,sheet,header_row,next_header,txn_date,amount,merchant,mcc_group,mcc_desc,reference,expense_type,description,inferred)
select l.file_id,l.sheet,l.first_row-1,2147483647,l.txn_date,l.amount,l.merchant,l.mcc_group,l.mcc_desc,l.reference,l.expense_type,l.description,true
from ref.manual_layout l;
-- A table runs until the next heading row (a later manual block starts on its own first data row, so end one row after it).
update staging.table_block b set next_header=n.nx + (case when exists(select 1 from ref.manual_layout m where m.file_id=b.file_id and m.sheet=b.sheet and m.first_row-1=n.nx and n.nx>0) then 1 else 0 end) from
 (select file_id,sheet,header_row,lead(header_row) over(partition by file_id,sheet order by header_row) nx from staging.table_block) n
where (n.file_id,n.sheet,n.header_row)=(b.file_id,b.sheet,b.header_row) and n.nx is not null;


create index on staging.table_block(file_id,sheet,header_row);

-- 5. Headings that lost their date label ("", "1", "NA"): use the unlabelled column where at least 80% of values read as dates.
with s as (
  select b.file_id,b.sheet,b.header_row,u.pos,avg((not (clean.read_date(u.txt) is null or (clean.read_date(u.txt)).d is null and (clean.read_date(u.txt)).swapped is null))::int) share,count(*) n
  from staging.table_block b join raw.sheet_row r on r.file_id=b.file_id and r.sheet=b.sheet and r.row_no>b.header_row and r.row_no<b.next_header,
  unnest(r.cells) with ordinality u(txt,pos)
  where b.txn_date is null and b.post_date is null and u.txt<>'' and u.pos is distinct from b.amount group by 1,2,3,4
), pick as (select distinct on (file_id,sheet,header_row) * from s where share>=0.8 order by file_id,sheet,header_row,share desc,n desc)
update staging.table_block b set txn_date=p.pos, inferred=true from pick p where (p.file_id,p.sheet,p.header_row)=(b.file_id,b.sheet,b.header_row);

-- 5b. Amount and supplier headings the wrong way round (Home Office June 2016, Valuation Office Agency 2025): the amounts sit under the supplier heading.
with s as (
  select b.file_id,b.sheet,b.header_row,count(*) n,avg((clean.amount(r.cells[b.amount]) is null)::int) amount_is_text,avg((clean.amount(r.cells[b.merchant]) is not null)::int) merchant_is_number
  from staging.table_block b join raw.sheet_row r on r.file_id=b.file_id and r.sheet=b.sheet and r.row_no>b.header_row and r.row_no<b.next_header
  where r.cells[b.amount]<>'' and r.cells[b.merchant]<>'' group by 1,2,3)
update staging.table_block b set amount=b.merchant,merchant=b.amount,inferred=true from s
where (s.file_id,s.sheet,s.header_row)=(b.file_id,b.sheet,b.header_row) and s.amount_is_text>=0.8 and s.merchant_is_number>=0.8;

-- 6. The title says "card" but the content does not. Test the content, not the title.
--    Cards are for small purchases. Where 3% or more of a file (at least 3 lines), or 10% of a very short one, is over £25,000, the publisher has put
--    the wrong file, or an invoice ledger, under a card title.
drop table if exists ref.file_verdict_override;
create table ref.file_verdict_override(file_key text primary key, verdict text not null, why text not null);
insert into ref.file_verdict_override values
 ('2a9ff5d57055cb08','card','Home Office April 2020: large lines are pandemic protective equipment, genuinely bought by card'),
 ('3ae8b33e8616dec1','card','same, CSV copy'),
 ('caf71dc52cd7c184','card','Insolvency Service July 2021: ten card purchases, one of them large'),
 ('a3f9ff28f2fd742c','card','GLD July 2021: five card purchases, one of them large'),
 ('c9a140b89f9cec2b','card','DCMS May 2011: a short card list, one of them large'),
 ('a92475f005e15312','excluded: repeats transactions held in another file','DCLG statements April 2010 to May 2011 in outline layout; 96% of its amounts are already in the DCLG file for April 2006 to October 2012'),
 ('0be87798bab6119c','excluded: monthly summary, not transactions','MOD contract totals'),
 ('b04bcb86a6937c51','excluded: monthly summary, not transactions','MOD contract totals');
with v as (
  select b.file_id, count(*) n, count(*) filter(where clean.amount(r.cells[b.amount])>25000) big
  from staging.table_block b join raw.sheet_row r on r.file_id=b.file_id and r.sheet=b.sheet and r.row_no>b.header_row and r.row_no<b.next_header
  where clean.amount(r.cells[b.amount]) is not null group by 1)
update staging.file_scope s set verdict='excluded: titled as card spending but holds the invoice ledger'
from raw.source_file f left join v using(file_id)
where f.file_id=s.file_id and s.verdict='card' and (f.attachment_title ~* '25,?000|25k' or v.big>=3 and v.big>=0.03*v.n or v.big>=1 and v.big>=0.1*v.n);
update staging.file_scope s set verdict=o.verdict from ref.file_verdict_override o join raw.source_file f on left(f.sha256,16)=o.file_key where f.file_id=s.file_id;
delete from staging.table_block b using staging.file_scope s where s.file_id=b.file_id and s.verdict<>'card';
