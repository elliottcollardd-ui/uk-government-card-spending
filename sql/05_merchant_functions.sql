-- Card merchant text is written by payment terminals: 22 characters, city or order number stuck on the end, payment platform on the front.

-- Which payment platform sits between the buyer and the seller (PAYPAL *SHOP, SQ *CAFE, SUMUP *TAXI ...).
create or replace function clean.paid_via(t text) returns text language sql immutable parallel safe as $$
  select case
    when t ~* '^\s*(paypal|pp\s*\*)' then 'PayPal'
    when t ~* '^\s*(sumup|sum up)\M' then 'SumUp'
    when t ~* '^\s*yoco\M' then 'Yoco'
    when t ~* '^\s*(sq\s*\*|sq  |square )' then 'Square'
    when t ~* '^\s*(iz\s*\*|izettle|zettle)' then 'Zettle'
    when t ~* '^\s*(stripe[ *-])' then 'Stripe'
    when t ~* '^\s*(sp\s*\*|sp  )' then 'Shopify'
    when t ~* '^\s*(eb\s*\*|eventbrite)' then 'Eventbrite'
    when t ~* '^\s*(dri\s*\*|dri  )' then 'Digital River'
    when t ~* '^\s*(fs\s*\*|fsprg|fastspring)' then 'FastSpring'
    when t ~* '^\s*(paddle\.net|paddle\s*\*)' then 'Paddle'
    when t ~* '^\s*(2checkout|2co\.com|2co\s*\*)' then '2Checkout'
    when t ~* '^\s*(crv\s*\*)' then 'Curve'
    when t ~* '^\s*(worldpay)' then 'Worldpay' end $$;

-- Merchant text -> the words that identify the seller, in capitals.
create or replace function clean.merchant_key(t text) returns text language plpgsql immutable parallel safe as $$
declare s text := upper(t); p text;
begin
  if s is null then return null; end if;
  s := regexp_replace(s,'^\s*(MOJ\s?ALB\d*|MOJ\s?\d{4}|MOJ)?/?\d{3,}\s*-\s*','');         -- "MOJALB000878 - OFFICE DEPOT"
  if s ~ 'REDACT|WITHHELD|WITHELD|NAME REMOVED' then return 'REDACTED'; end if;
  if s ~ '\mUKVI\M' then return 'UKVI'; end if;                                            -- one visa reference per line
  s := regexp_replace(s,'^\s*(PAYPAL|PP|SUMUP|SUM UP|SQ|SQUARE|IZ|IZETTLE|ZETTLE|STRIPE|SP|EB|DRI|FS|CRV|WPY|WORLDPAY|YOCO|PADDLE(\.NET)?)\s*[*_ -]+\s*(?=\S.?\S)','');
  p := regexp_replace(s,'^(\S.*?\S)\s{3,}.*$','\1');                                       -- fixed-width town or phone number after the name
  if length(p)>=3 then s := p; end if;
  s := regexp_replace(s,'^(HTTPS?://)?(WWW[. ]|WWW\.?)','');
  s := regexp_replace(s,'\.(CO|ORG|GOV|AC|LTD|NHS|COM)\.?(UK?|AU)?(/.*)?(\s|$)',' ');
  s := regexp_replace(s,'\.(COM|ORG|NET|IO|EU|UK|INFO|BIZ|DE|FR|AI|APP|CO)(/.*)?(\s|$)',' ');
  s := regexp_replace(s,'[''’`]','','g');
  s := regexp_replace(s,'&',' AND ','g');
  s := regexp_replace(s,'[^A-Z0-9À-ÿ]+',' ','g');
  s := regexp_replace(s,'\m(INV|REF|ORD|NO|TEL|AMZN MKTP)?\d{4,}\w*\M','','g');              -- order, invoice and phone numbers
  s := regexp_replace(s,'(?<=[A-Z])\d{5,}\M','','g');                                      -- "INN44530345"
  p := regexp_replace(s,'\m(?=(\w*\d){2})(?=\w*[A-Z])\w{6,}\M','','g');                   -- mixed codes such as H3V8VZ2
  if p ~ '[A-Z]{3}' then s := p; end if;
  s := regexp_replace(s,'\m(LIMITED|LTD|LIMITE|LIMIT|PLC|LLP|INC|LLC|GMBH|CIC|GB|GBP|T/A)\M',' ','g');
  s := regexp_replace(s,'^\s*THE\s+(?=\S)','');
  s := trim(regexp_replace(s,'\s+',' ','g'));
  s := regexp_replace(s,'(?<=\S{3})\s+(UK|U K|CO UK|CO U|COM|CO|U)$','');
  if s in ('N A','NONE','NULL','TBC','UNKNOWN','VARIOUS','') then return null; end if;
  return case when s ~ '[A-ZÀ-ÿ0-9]{2}|[A-Z] [A-Z]' then s end;
end $$;
