-- The strongest check available: some files print their own total. Add up our lines above it and compare.
create temp table printed as
 select l.file_id,l.sheet,l.row_no,l.amount as printed,(select sum(k.amount) from staging.line k join staging.verdict w on w.line_id=k.line_id and w.rejected is null where k.file_id=l.file_id and k.sheet=l.sheet and k.row_no<l.row_no) as ours
 from staging.line l join staging.verdict v on v.line_id=l.line_id and v.rejected in ('total or subtotal row','total row without a label') where l.amount is not null;
-- Four that cannot match, each looked at by hand. Any new difference fails the test.
create temp table known_key(file_key text, why text); insert into known_key values
 ('2def8480361dd852','the last row is a count of rows, not pounds'),('563e039197e9525f','the last row is a count of rows, not pounds'),
 ('57478ce3e7028d47','the printed total is exactly double: it adds in its own subtotal'),('ac947a9d562d9088','the printed total leaves out the last two lines, 594.00 and 550.00');
create temp table known as select f.file_id,k.why from known_key k join raw.source_file f on left(f.sha256,16)=k.file_key;
-- Ministry of Defence workbooks carry a pivot table with a grand total for a sheet of transactions.
create temp table pivot as
 select r.file_id,r.sheet,clean.amount(r.cells[2]) printed,(select sum(l.amount) from staging.line l join staging.verdict v on v.line_id=l.line_id and v.rejected is null where l.file_id=r.file_id and upper(l.sheet)=replace(r.sheet,' PIVOT','')) ours
 from raw.sheet_row r where r.sheet in ('TRAVEL PIVOT','STATIONERY PIVOT') and r.cells[1]='Grand Total';
select 'totals printed under a table: '||count(*)||', equal within 5p: '||count(*) filter(where abs(printed-ours)<=0.05) from printed;
select '  differs: file '||file_id||' printed '||printed||' ours '||ours||' ('||coalesce(why,'NOT EXPLAINED')||')' from printed left join known using(file_id) where abs(printed-ours)>0.05 or ours is null;
select 'pivot grand totals: '||count(*)||', equal to the penny: '||count(*) filter(where printed=ours) from pivot;
select '  differs: file '||file_id||' '||sheet||' printed '||printed||' ours '||ours from pivot where printed is distinct from ours;
do $$ declare n int; begin
 select count(*) into n from printed where (abs(printed-ours)>0.05 or ours is null) and file_id not in (select file_id from known);
 if n>0 then raise exception '% printed totals differ without an explanation',n; end if; end $$;
select 'ok   every total printed in a file is matched or explained';
