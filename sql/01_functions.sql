-- Small, pure helper functions. Each does one job and never raises an error on bad input: it returns null.
create schema if not exists clean;

-- heading text -> comparable label:  "Transaction_Amount (£)" -> "transaction amount £"
create or replace function clean.label(t text) returns text language sql immutable parallel safe as $$
  select trim(regexp_replace(replace(lower(t),'£',' £ '),'[^a-z0-9£]+',' ','g')) $$;

-- "£1,234.50", "(12.00)", "12.00 CR", "GBP 5", "-£3" -> numeric
create or replace function clean.amount(t text) returns numeric language sql immutable parallel safe as $$
  select case when s ~ '^\d+(\.\d+)?$|^\.\d+$' and length(split_part(s,'.',1))<=10
     then round(s::numeric,2) * case when t ~ '^\s*\(.*\)\s*$' or t ~ '^[^0-9]*-' or t ~* '\d\s*(-|cr)\s*$' then -1 else 1 end end
  from (select regexp_replace(regexp_replace(t,'(gbp|cr|dr)','','gi'),'[^0-9.]','','g') s
        where t !~* '[a-z]{4,}' and t ~ '\d' and t !~ '\d{1,2}[/-]\d{1,2}[/-]\d{2,4}' and t !~ '[a-zA-Z]\d|\d[a-bd-zA-BD-Z]') x $$;

create or replace function clean.make_date(y int,m int,d int) returns date language sql immutable parallel safe as $$
  select case when y between 2000 and 2099 and m between 1 and 12 and d between 1 and 31
    and d <= extract(day from (make_date(y,m,1)+interval '1 month - 1 day')) then make_date(y,m,d) end $$;

-- Reads any of the date spellings in the files, day first. Second output: the same text read month first, when that is possible.
create or replace function clean.read_date(t text, out d date, out swapped date) language plpgsql immutable parallel safe as $$
declare m text[]; mon int; y int;
begin
  if t is null or t='' then return; end if;
  m := regexp_match(t,'^\s*(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})');
  if m is not null then
    d := clean.make_date(m[1]::int,m[2]::int,m[3]::int); swapped := clean.make_date(m[1]::int,m[3]::int,m[2]::int); return; end if;
  m := regexp_match(t,'^\s*(\d{1,2})\s*[-/. ]\s*(\d{1,2})\s*[-/. ]\s*(\d{4}|\d{2})(\D|$)');
  if m is not null then
    y := m[3]::int; if y<100 then y:=y+2000; end if;
    d := clean.make_date(y,m[2]::int,m[1]::int); swapped := clean.make_date(y,m[1]::int,m[2]::int); return; end if;
  m := regexp_match(t,'^\D*?(\d{1,2})(?:st|nd|rd|th)?[-/. ]*([A-Za-z]{3})[A-Za-z]*[-/., ]*(\d{4}|\d{2})(\D|$)');
  if m is not null then
    mon := (position(lower(m[2]) in 'janfebmaraprmayjunjulaugsepoctnovdec')+2)/3;
    if position(lower(m[2]) in 'janfebmaraprmayjunjulaugsepoctnovdec')%3<>1 then return; end if;
    y := m[3]::int; if y<100 then y:=y+2000; end if;
    d := clean.make_date(y,mon,m[1]::int); return; end if;
  if t ~ '^\s*(20[012]\d)(0[1-9]|1[0-2])([0-3]\d)\s*$' then t:=trim(t); d := clean.make_date(left(t,4)::int,substr(t,5,2)::int,right(t,2)::int); return; end if;
  if t ~ '^\s*(3[89]|4[0-6])\d{3}(\.\d+)?\s*$' then d := date '1899-12-30' + floor(t::numeric)::int; return; end if; -- Excel serial number
end $$;

-- Excel sometimes turns an amount into a date: "1,132" becomes 05/02/1903. The day count since 30 December 1899 gives the pounds back; the pence are lost.
create or replace function clean.amount_from_date(t text) returns numeric language sql immutable parallel safe as $$
  select case when mon between 1 and 12 and dy between 1 and extract(day from make_date(y,mon,1)+interval '1 month -1 day') then make_date(y,mon,dy)-date '1899-12-30' end
  from (select case when b>12 then a else b end mon, case when b>12 then b else a end dy, y          -- 8/15/1901 can only be month first
        from (select m[1]::int a,m[2]::int b,m[3]::int y from regexp_match(t,'^\s*(\d{1,2})/(\d{1,2})/(19[0-2]\d)\s*$') m where m is not null) p) q $$;

-- An id that depends only on the name, so the same merchant keeps its id in every build.
create or replace function clean.stable_id(t text) returns bigint language sql immutable parallel safe as $$ select ('x'||left(md5(t),15))::bit(60)::bigint $$;

-- Does a free-text field name a person? Departments sometimes wrote "training for" and a full name. Those fields are hidden in the finished tables.
-- It looks for a common first name, a title or an initial, followed by a surname. Hiding one too many costs little, so only frequent places and firms are let through.
create or replace function clean.names_a_person(t text) returns boolean language sql immutable parallel safe as $$
 with n as (select 'Aaron|Abdul|Abigail|Adam|Adefunke|Adil|Adrian|Agnes|Ahmed|Aidan|Aimee|Aiofe|Aisha|Alan|Alastair|Alex|Alexander|Alexandra|Alfred|Ali|Alice|Alicia|Alison|Alistair|'
  'Allison|Amanda|Amelia|Amina|Amy|Andrea|Andrew|Andy|Angela|Angie|Angus|Anita|Ann|Anna|Anne|Annette|Anthony|Antonia|Aoife|Archie|Arthur|Ashley|Audrey|Barbara|Barrie|'
  'Beatrice|Becca|Ben|Benjamin|Bente|Bernadette|Bernard|Beth|Bethan|Beverley|Bradley|Brenda|Brian|Bridget|Bridie|Brogan|Bruce|Bryan|Bryony|Callum|Cameron|Carl|Carol|'
  'Caroline|Carolyn|Catherine|Cecilia|Charlene|Charles|Charlie|Charlotte|Cheryl|Chloe|Chris|Christian|Christina|Christine|Christopher|Claire|Clare|Claudia|Clive|Colin|'
  'Connor|Corinna|Craig|Crhis|Curtis|Damian|Dan|Dani|Daniel|Darren|Dave|David|Dawn|Dean|Debbie|Deborah|Declan|Deepika|Denis|Denise|Derek|Desmond|Diane|Dominic|Donna|'
  'Doreen|Dorothy|Douglas|Duncan|Dylan|Ed|Eddie|Edward|Eileen|Eimear|Elaine|Eleanor|Elisabeth|Elizabeth|Ellen|Ellie|Elsie|Emele|Emily|Emma|Eric|Estelle|Evelyn|Ewan|'
  'Fatima|Felicity|Fergus|Finlay|Fiona|Frances|Francis|Frank|Fraser|Freya|Gail|Gareth|Gary|Gavin|Gemma|Geoff|George|Georgina|Geraldine|Gerard|Gillian|Glen|Gordon|Grace|'
  'Graham|Grahame|Greg|Gretchen|Gwen|Hamza|Hannah|Harry|Harshbir|Hassan|Hayleigh|Hayley|Hazel|Heather|Helen|Hema|Henry|Hilary|Holly|Howard|Hugh|Hugo|Iain|Ian|Ibrahim|'
  'Imran|Irene|Isabel|Isabella|Isla|Ivan|Jack|Jackie|Jacob|Jacqueline|Jade|Jake|James|Jamie|Jan|Jane|Janet|Janice|Jasmine|Jason|Jean|Jen|Jenna|Jennifer|Jenny|Jeremy|'
  'Jess|Jessica|Jill|Jim|Jo|Joan|Joanna|Joanne|Jodie|Joe|John|Jon|Jonathan|Joseph|Josh|Joshua|Joyce|Judith|Julia|Julian|Julie|Juliette|Justin|Karen|Karl|Kate|Katherine|'
  'Kathleen|Kathryn|Katie|Katy|Kay|Keith|Kelly|Ken|Kenneth|Kerry|Kevin|Kieran|Kim|Kirsten|Kirstie|Kirsty|Lara|Laura|Lauren|Laverne|Lea|Leanne|Lee|Leigh|Len|Leon|Leonard|'
  'Lesley|Leslie|Lewis|Liam|Lily|Linda|Lindsay|Lisa|Liv|Liz|Lizzie|Lloyd|Lorna|Lorraine|Louise|Lucas|Lucy|Luke|Lydia|Lyn|Lynda|Lynette|Lynn|Lynne|Maggie|Maisie|Malcolm|'
  'Manbai|Mandy|Marc|Marcus|Margaret|Maria|Marian|Marie|Marilyn|Marion|Mark|Marlon|Martha|Martin|Martyn|Mary|Matt|Matthew|Maureen|Maxine|Megan|Melanie|Michael|Michelle|'
  'Mike|Miriam|Mohamed|Mohammad|Mohammed|Moira|Molly|Monica|Mopelola|Muhammad|Murray|Nadia|Naomi|Natalie|Natasha|Nathan|Neil|Niall|Nicholas|Nick|Nicky|Nicola|Nigel|Nina|'
  'Noel|Norma|Norman|Oliver|Olivia|Omar|Oscar|Owen|Paige|Pam|Pamela|Pat|Patricia|Patrick|Paul|Paula|Pauline|Penny|Pete|Peter|Phil|Philip|Philippa|Priya|Rachel|Rafiq|Raj|'
  'Rajamahendri|Ralph|Ravi|Ray|Raymond|Rebecca|Rebekah|Reece|Rhys|Richard|Rita|Rob|Robert|Robin|Roderick|Roger|Ronald|Ronnie|Rose|Rosemary|Rosie|Ross|Rowena|Roy|Rupert|'
  'Russell|Ruth|Ryan|Sabina|Sabrina|Saffron|Sally|Sam|Samantha|Samina|Samuel|Sandra|Sanjay|Sara|Sarah|Scott|Sean|Sebastian|Shane|Sharon|Shaun|Sheena|Sheila|Shelley|'
  'Sheryl|Shirley|Simon|Sinead|Siobhan|Sonia|Sophie|Stella|Steph|Stephan|Stephanie|Stephen|Steve|Steven|Stewart|Stuart|Sue|Sunil|Susan|Sushma|Suzanna|Suzanne|Sylvia|'
  'Talia|Tamsin|Tanya|Tapavi|Tara|Tarciso|Tariq|Tendai|Teresa|Terry|Theresa|Thomas|Tiffany|Tim|Timothy|Tina|Tingting|Toby|Tom|Tony|Tracey|Tracy|Tre|Trevor|Tristan|Una|'
  'Usman|Valerie|Vanessa|Verity|Veronica|Vicki|Vicky|Victor|Victoria|Vincent|Vivien|Wai|Warren|Wayne|Wendy|William|Winston|Yasmin|Yvonne|Zac|Zahra|Zainab|Zara|Zoe' as firsts),
 c as (select regexp_replace(t,'Donna Nook|Lea Marst|Leigh (Depot|Barrier|National)|Lynn (Depot|Office|Angling)|Martin (Down|Dawes)|Mary (Ward|Tavy|Sumner|Flood)|John (Deere|Muir|Street|Ambulance|Wiley)|JOHN (AMBULANCE|WILEY|STREET)|Victoria (Falls|Avenue|Angling)|G(ordon|ORDON) (Research|RESEARCH|Morris)|Lee Mill|Joe (Sandbox|Secure)|Tom Tom|P(at|AT) T(est|EST)|James Well|Ruth Lee|Shirley Sherwood|[NT] (Lancs|Levels?)','','g') as x)
 select x ~ ('\m('||firsts||') [A-Z][a-z]*[''’-]?[A-Za-z]*[a-z]') or x ~ ('\m('||upper(firsts)||') [A-Z][A-Z''’-]{2,}\M')
   or x ~ '(\m(for|by|to|and|from) |\s[-/] ?|, ?)[A-Z]\.? [A-Z][a-z]{2,}\M' or x ~ '\m(For|By|To|And|From|Ad|So) [B-WYZ]\.? [A-Z][a-z]{2,}\M'
   or x ~ '(^|\()[A-Z]\.? [A-Z][a-z]{3,}( -|\)|,|$| (to|and)\M)' or x ~ '& [A-Z]\. [A-Z][a-z]{3,}'
   or x ~ '\m(CONTACT|APPROVER|FOR|BY) [B-Z]\.? [A-Z]{4,}\M' or x ~ '\m[A-Z]\.? [A-Z][A-Z ''-]{3,20} (APPROV|MCIPD)'
   or x ~ '\m(Mr|Mrs|Miss|Dr|Sir|Dame)\.? ([A-Z]\.? )?[A-Z][a-z]+' or x ~ '\m(Auth|Appr) [A-Z][a-z]{3,}' from n,c $$;
