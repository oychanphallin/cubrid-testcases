/**
 *  This test case verifies CBRD-28371: A UNION ALL view member checks the
 *  range derived from a bound LIKE twice on every row before the LIKE
 *
 *  A LIKE on a pattern that is not a constant, such as a host variable or a
 *  session variable, gets a range derived from it, bounded below by
 *  like_match_lower_bound and above by like_match_upper_bound of the pattern.
 *  mq_copypush_sargable_terms () pushed the LIKE and that range into each
 *  UNION ALL member as two terms, and qo_rewrite_like_terms () of the member
 *  derived the range from the LIKE a second time, so a member that reads the
 *  column without a cast carried the range twice. Since CBRD-27855 the
 *  duplicate has selectivity 1 and is evaluated ahead of the LIKE on every row.
 *  The fix makes qo_rewrite_like_terms () skip the range when the range
 *  derived from the same LIKE is already among the terms.
 *
 *  Cases 1 to 6 print the plan of a COUNT over a view, and the plan lists the
 *  WHERE of every member. With the fix every member carries each LIKE and one
 *  range for it. Without the fix the members without a cast carry the range
 *  twice. Whether the range runs before or after the LIKE in the data filter
 *  does not show in a plan, so the cases check the number of ranges.
 *
 *  Coverage:
 *    Case 1:  LIKE on a session variable over members that read the column
 *             without a cast - one range per member
 *    Case 2:  LIKE on a pattern concatenated around a session variable -
 *             one range per member
 *    Case 3:  prefix pattern with an index on two members - one range per
 *             member, and the indexed members scan i_kc_g_nm and i_kc_e_nm
 *    Case 4:  the first member casts the column from VARCHAR(150) to
 *             VARCHAR(180) - one range per member
 *    Case 5:  Case 1 through PREPARE and EXECUTE USING, the host variable
 *             path of the issue - one range per member
 *    Case 6:  two LIKEs on the same column through PREPARE and EXECUTE
 *             USING - one range per LIKE in each member
 *    Case 7:  each view counts the same rows as its member tables
 */
drop view if exists kc_v180;
drop view if exists kc_v;
drop table if exists kc_g, kc_g150, kc_e, kc_u;

create table kc_g (esntl_id char(20) primary key, mber_id varchar(60) not null, mber_nm varchar(180));
create table kc_g150 (esntl_id char(20) primary key, mber_id varchar(60) not null, mber_nm varchar(150));
create table kc_e (esntl_id char(20) primary key, entrprs_mber_id varchar(60) not null, cmpny_nm varchar(180));
create table kc_u (esntl_id char(20) primary key, emplyr_id varchar(60) not null, user_nm varchar(180));

insert into kc_g select 'G' || lpad(rownum, 19, '0'), 'id' || rownum, 'nm' || mod(rownum, 500) from db_class a, db_class b, db_class c limit 20000;
insert into kc_g150 select esntl_id, mber_id, mber_nm from kc_g;
insert into kc_e select 'E' || lpad(rownum, 19, '0'), 'eid' || rownum, 'nm' || mod(rownum, 500) from db_class a, db_class b, db_class c limit 20000;
insert into kc_u select 'U' || lpad(rownum, 19, '0'), 'uid' || rownum, 'nm' || mod(rownum, 500) from db_class a, db_class b limit 2000;

create view kc_v180 (esntl_id, user_id, user_nm, user_se) as
  select esntl_id, mber_id, mber_nm, 'GNR' from kc_g
  union all select esntl_id, entrprs_mber_id, cmpny_nm, 'ENT' from kc_e
  union all select esntl_id, emplyr_id, user_nm, 'USR' from kc_u;
create view kc_v (esntl_id, user_id, user_nm, user_se) as
  select esntl_id, mber_id, mber_nm, 'GNR' from kc_g150
  union all select esntl_id, entrprs_mber_id, cmpny_nm, 'ENT' from kc_e
  union all select esntl_id, emplyr_id, user_nm, 'USR' from kc_u;

update statistics on kc_g, kc_g150, kc_e, kc_u with fullscan;

set @p = '%nm17%';
set @q = '%5%';
set @w = 'nm17';
set @x = 'nm17%';

evaluate 'Case 1: LIKE on a session variable, members without a cast - one range per member';
--@queryplan
select count(*) from kc_v180 where user_nm like @p;

evaluate 'Case 2: LIKE on a pattern concatenated around a session variable - one range per member';
--@queryplan
select count(*) from kc_v180 where user_nm like '%' || @w || '%';

evaluate 'Case 3: prefix pattern, index on two members - one range per member, the indexed members scan their index';
create index i_kc_g_nm on kc_g (mber_nm);
create index i_kc_e_nm on kc_e (cmpny_nm);
update statistics on kc_g, kc_e with fullscan;
--@queryplan
select count(*) from kc_v180 where user_nm like @x;
drop index i_kc_g_nm on kc_g;
drop index i_kc_e_nm on kc_e;

evaluate 'Case 4: the first member casts the column - one range per member';
--@queryplan
select count(*) from kc_v where user_nm like @p;

evaluate 'Case 5: LIKE on a host variable through PREPARE and EXECUTE USING - one range per member';
--@queryplan
prepare q_like from 'select count(*) from kc_v180 where user_nm like ?';
--@queryplan
execute q_like using @p;
deallocate prepare q_like;

evaluate 'Case 6: two LIKEs on the same column on host variables - one range per LIKE in each member';
--@queryplan
prepare q_like2 from 'select count(*) from kc_v180 where user_nm like ? and user_nm like ?';
--@queryplan
execute q_like2 using @p, @q;
deallocate prepare q_like2;

evaluate 'Case 7: each view counts the same rows as its member tables; result = view and table counts are equal in each pair';
select (select count(*) from kc_v180 where user_nm like @p) as view_any,
       (select count(*) from kc_g where mber_nm like '%nm17%')
     + (select count(*) from kc_e where cmpny_nm like '%nm17%')
     + (select count(*) from kc_u where user_nm like '%nm17%') as table_any,
       (select count(*) from kc_v180 where user_nm like @x) as view_prefix,
       (select count(*) from kc_g where mber_nm like 'nm17%')
     + (select count(*) from kc_e where cmpny_nm like 'nm17%')
     + (select count(*) from kc_u where user_nm like 'nm17%') as table_prefix,
       (select count(*) from kc_v180 where user_nm like @p and user_nm like @q) as view_two,
       (select count(*) from kc_g where mber_nm like '%nm17%' and mber_nm like '%5%')
     + (select count(*) from kc_e where cmpny_nm like '%nm17%' and cmpny_nm like '%5%')
     + (select count(*) from kc_u where user_nm like '%nm17%' and user_nm like '%5%') as table_two,
       (select count(*) from kc_v where user_nm like @p) as cast_view_any,
       (select count(*) from kc_g150 where mber_nm like '%nm17%')
     + (select count(*) from kc_e where cmpny_nm like '%nm17%')
     + (select count(*) from kc_u where user_nm like '%nm17%') as cast_table_any;

drop variable @p, @q, @w, @x;
drop view kc_v180;
drop view kc_v;
drop table kc_g, kc_g150, kc_e, kc_u;
