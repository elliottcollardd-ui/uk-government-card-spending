-- Nothing lost, nothing invented: every published row ends in exactly one place, and the money follows.
create temp table result(test text, passed boolean, detail text);

insert into result select 'every file has as many raw rows as the reader counted', count(*)=0, count(*)||' files differ' from
 (select f.file_id from raw.source_file f left join (select file_id,count(*) n from raw.sheet_row group by 1) r using(file_id) where coalesce(r.n,0)<>coalesce(f.rows_extracted,0)) x;

insert into result select 'every row under a heading of a card file became a line', count(*)=0, count(*)||' rows missing' from raw.sheet_row r
 join staging.file_scope s on s.file_id=r.file_id and s.verdict='card'
 join (select file_id,sheet,min(header_row) first_heading from staging.table_block group by 1,2) b on b.file_id=r.file_id and b.sheet=r.sheet and r.row_no>b.first_heading
 where not exists (select 1 from staging.line l where l.file_id=r.file_id and l.sheet=r.sheet and l.row_no=r.row_no)
   and not exists (select 1 from staging.table_block h where h.file_id=r.file_id and h.sheet=r.sheet and h.header_row=r.row_no);

create temp table place as
 select l.line_id,l.amount,(t.transaction_id is not null)::int kept,(j.line_id is not null)::int rejected,(p.line_id is not null)::int repeated
 from staging.line l left join core.card_transaction t on t.transaction_id=l.line_id left join core.rejected_line j on j.line_id=l.line_id left join core.repeated_line p on p.line_id=l.line_id;
insert into result select 'every line is kept, rejected or a repeat, and only one of them', count(*) filter(where kept+rejected+repeated<>1)=0,
  count(*)||' lines = '||sum(kept)||' kept + '||sum(rejected)||' rejected + '||sum(repeated)||' repeats' from place;
insert into result select 'the pounds add up too', sum(amount)=sum(amount) filter(where kept=1)+coalesce(sum(amount) filter(where rejected=1),0)+sum(amount) filter(where repeated=1), sum(amount)::text from place;
insert into result select 'lines kept hold the same amount as the line they came from', count(*)=0, count(*)||' differ' from core.card_transaction t join staging.line l on l.line_id=t.transaction_id where t.amount<>l.amount;

insert into result select 'every repeat points at a transaction that was kept', count(*)=0, count(*)||' do not' from core.repeated_line r left join core.card_transaction t on t.transaction_id=r.kept_line_id where t.transaction_id is null;
insert into result select 'every repeat has the same amount, day and organisation family as the one kept', count(*)=0, count(*)||' differ' from core.repeated_line r join core.card_transaction t on t.transaction_id=r.kept_line_id join staging.dated d on d.line_id=r.line_id
 join core.organisation ko on ko.organisation_id=t.organisation_id join core.source_file rf on rf.file_id=r.file_id join core.organisation ro on ro.organisation_id=rf.organisation_id where t.amount<>r.amount or t.spend_date<>d.spend_date or ko.family<>ro.family;
\o
select case when passed then 'ok  ' else 'FAIL' end||' '||test||'  ['||detail||']' from result;
do $$ declare n int; begin select count(*) into n from result where passed is not true; if n>0 then raise exception '% tests failed',n; end if; end $$;
