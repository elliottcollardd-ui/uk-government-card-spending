-- The parsing functions, against values copied from the published files.
create temp table result(test text, passed boolean, detail text);
insert into result select 'amount: '||coalesce(t,'(null)'), clean.amount(t) is not distinct from want, clean.amount(t)::text from (values
  ('£1,234.50',1234.50),('(12.00)',-12.00),('-£3',-3),('12.00 CR',-12),('GBP 5',5),('1 234.50',1234.50),('.99',0.99),('Reading',null),('05/02/1903',null),(null,null)) v(t,want);
insert into result select 'date: '||t, (clean.read_date(t)).d is not distinct from want::date, (clean.read_date(t)).d::text from (values
  ('31/03/2023','2023-03-31'),('2018-02-23','2018-02-23'),('16-MAY-24','2024-05-16'),('10 May 2023','2023-05-10'),('19-Jun-18','2018-06-19'),('20230331','2023-03-31'),('41000','2012-04-01'),('31/02/2020',null),('8/15/2021',null),('n/a',null)) v(t,want);
insert into result select 'month-first reading: 8/15/2021', (clean.read_date('8/15/2021')).swapped=date '2021-08-15', null;
insert into result select 'amount hidden in a date: 05/02/1903', clean.amount_from_date('05/02/1903')=1132, clean.amount_from_date('05/02/1903')::text;
insert into result select 'merchant: '||t, clean.paid_via(t) is not distinct from want, clean.paid_via(t) from (values ('PAYPAL *EBAY','PayPal'),('SCREWFIX DIRECT',null)) v(t,want);
insert into result select 'names a person: '||t, clean.names_a_person(t)=want, clean.names_a_person(t)::text from (values   -- invented names
  ('Training course for Jane Example',true),('LEADERSHIP COURSE - PETER EXAMPLE',true),('Hotel for B. Example',true),('Authorised By So Mark Example',true),
  ('Pump repair at Donna Nook',false),('ST JOHN AMBULANCE COURSE',false),('2 x USB-C Hub',false),('Food For A Family',false)) v(t,want);
\o
select case when passed then 'ok  ' else 'FAIL' end||' '||test||case when passed then '' else '  got '||coalesce(detail,'null') end from result;
do $$ declare n int; begin select count(*) into n from result where passed is not true; if n>0 then raise exception '% tests failed',n; end if; end $$;
