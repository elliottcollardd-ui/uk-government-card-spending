-- The finished tables against the published cells, and against totals the publishers worked out themselves.
create temp table result(test text, passed boolean, detail text);
create temp table src as
 select t.transaction_id,t.amount,t.spend_date,t.date_basis,t.date_note,t.caution,r.cells[b.amount] amount_cell,r.cells[b.txn_date] date_cell
 from core.card_transaction t join raw.sheet_row r on r.file_id=t.file_id and r.sheet=t.sheet and r.row_no=t.row_no
 join staging.table_block b on b.file_id=t.file_id and b.sheet=t.sheet and t.row_no>b.header_row and t.row_no<b.next_header;
insert into result select 'every transaction leads back to one published row', count(*)=(select count(*) from core.card_transaction) and count(*)=count(distinct transaction_id), count(*)||' traced' from src;
insert into result select 'plain-number cells equal the stored amount (Postgres own cast, not the cleaning function)', count(*) filter(where round(amount_cell::numeric,2)<>amount)=0, count(*)||' compared' from src where amount_cell ~ '^-?\d+(\.\d+)?$';
insert into result select 'ISO date cells equal the stored date unless a repair is noted', count(*) filter(where left(date_cell,10)::date<>spend_date and date_note is null)=0,
  count(*)||' compared, '||count(*) filter(where left(date_cell,10)::date<>spend_date)||' repaired' from src where date_cell ~ '^20\d\d-(0\d|1[0-2])-([0-2]\d|3[01])' and date_basis='transaction date' and left(date_cell,10)<>'';
\o
select case when passed then 'ok  ' else 'FAIL' end||' '||test||'  ['||detail||']' from result;
do $$ declare n int; begin select count(*) into n from result where passed is not true; if n>0 then raise exception '% tests failed',n; end if; end $$;
