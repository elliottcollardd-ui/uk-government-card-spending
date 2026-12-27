-- Add the files that were downloaded and read. The raw layer only ever grows; nothing already in it is changed.
begin;
create temp table downloaded(file_id int primary key,path text,publisher text,bytes bigint,sha256 text);
\copy downloaded from 'data/downloaded.csv' csv header
create temp table extracted(file_id int primary key,detected_kind text,encoding text,sheets int,rows_extracted int,blank_rows_skipped int,extract_error text);
\copy extracted from 'data/extract.csv' csv header
insert into raw.source_file
select a.file_id,a.url,a.filename,a.extension,a.attachment_title,a.publication_title,a.publication_url,a.publisher,a.first_published,a.updated,d.bytes,d.sha256,
  e.detected_kind,e.encoding,e.sheets,e.rows_extracted,e.blank_rows_skipped,e.extract_error,(select max(run_id) from raw.load_run),true
from raw.arriving a join downloaded d using(file_id) join extracted e using(file_id);
\copy raw.sheet_row from 'data/rows.tsv'
update raw.load_run set files_new=(select count(*) from extracted),rows_added=(select coalesce(sum(rows_extracted),0) from extracted) where run_id=(select max(run_id) from raw.load_run);
drop table raw.arriving;
commit;
create index if not exists sheet_row_file on raw.sheet_row(file_id);
analyze raw.sheet_row; analyze raw.source_file;
