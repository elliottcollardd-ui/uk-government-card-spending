-- Compare today's list of files with what is already loaded. Whatever is new goes to data/new_files.csv; nothing else is downloaded.
create extension if not exists pg_trgm;
create schema if not exists raw;
create schema if not exists ref;
create schema if not exists clean;
create schema if not exists staging;

create table if not exists raw.load_run(
  run_id int generated always as identity primary key, started_at timestamptz not null default now(),
  files_listed int, files_new int, files_withdrawn int, rows_added int,
  files_held int, purchases int, net_spend numeric);
create table if not exists raw.source_file(
  file_id int primary key, url text not null, filename text not null, extension text not null, attachment_title text, publication_title text, publication_url text,
  publisher text, first_published timestamptz, updated timestamptz, bytes bigint, sha256 text,
  detected_kind text, encoding text, sheets int, rows_extracted int, blank_rows_skipped int, extract_error text,
  run_id int not null references raw.load_run, still_listed boolean not null default true);
create table if not exists raw.sheet_row(file_id int not null, sheet text not null, row_no int not null, cells text[] not null);

create temp table listed(file_id int,url text,filename text,extension text,attachment_title text,publication_title text,publication_url text,publisher text,first_published timestamptz,updated timestamptz,bytes bigint,sha256 text);
\copy listed from 'data/listed.csv' csv header

-- A sudden drop in the list means GOV.UK search is having a bad day, not that departments withdrew their files.
do $$ declare had int; have int; begin
  select count(*) into had from raw.source_file where still_listed;
  select count(*) into have from raw.source_file f join listed l using(url) where f.still_listed;
  if have<0.95*had and had-have>10 then raise exception 'only % of % known files are still listed; stopping',have,had; end if; end $$;

insert into raw.load_run(files_listed) select count(*) from listed;

-- New means an address not seen before, or a known address whose file has a different size.
drop table if exists raw.arriving;
create table raw.arriving as
select coalesce(l.file_id,(select coalesce(max(file_id),0) from raw.source_file)+row_number() over(order by l.first_published,l.url collate "C"))::int as file_id,
  l.url,l.filename,l.extension,l.attachment_title,l.publication_title,l.publication_url,l.publisher,l.first_published,l.updated,l.sha256
from listed l where not exists (select 1 from raw.source_file f where f.url=l.url and f.bytes=l.bytes and f.still_listed);

update raw.source_file f set still_listed=false where still_listed and (not exists (select 1 from listed l where l.url=f.url) or exists (select 1 from raw.arriving a where a.url=f.url));
update raw.source_file f set still_listed=true where not still_listed and exists (select 1 from listed l where l.url=f.url and l.bytes=f.bytes);
delete from raw.arriving a using raw.source_file f where f.url=a.url and f.still_listed;
update raw.load_run set files_new=(select count(*) from raw.arriving),files_withdrawn=(select count(*) from raw.source_file where not still_listed) where run_id=(select max(run_id) from raw.load_run);
\copy (select * from raw.arriving order by file_id) to 'data/new_files.csv' csv header
