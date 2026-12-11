/**
 *  This test case verifies CBRD-27329: the serial CONNECT BY refactor (hash child-finding and in-memory DFS)
 *  keeps the results of hierarchical queries.
 *
 *  Cases 3 to 5 also cover CBRD-27505, which changed the plan of a single table CONNECT BY without an index on
 *  the child key. JSON keys keep the single table plan, and keys of different types or NUMERIC scales run as a
 *  hash list scan, which hashes both keys in one domain common to the pair. Each of these queries is followed
 *  by its NO_HASH_LIST_SCAN twin, so that the two results must match row by row.
 *
 *  Coverage:
 *    Case 1:  COUNT, MIN and MAX over a hierarchical query on a table with a primary key equal the same
 *             aggregate over the hierarchical query wrapped in a derived table. Before the fix the aggregate
 *             index optimization answered COUNT from the index alone and returned the table row count, 4.
 *    Case 2:  JSON keys that are equal by comparison but differ in text - the JSON string true and true,
 *             the JSON string false and false, -0.0 and 0.0. NOCYCLE sees the second row as a repeat of the
 *             first, so each query returns 1 row with CONNECT_BY_ISCYCLE = 1.
 *    Case 3:  JSON child keys 1.0 and the JSON string 1 compare equal to the parent key 1 on a table without
 *             an index, so both rows are children of the root. The hash list scan hashes JSON by text, so the
 *             query keeps the single table plan.
 *    Case 4:  NUMERIC(12,4) parent key against NUMERIC(10,2) child key and the reverse, without an index
 *    Case 5:  SMALLINT parent key against INT child key holding 100000, CHAR(3) against VARCHAR(10) holding
 *             abcdef, and BIGINT 9007199254740993 against DOUBLE 9007199254740992, equal as DOUBLE. No
 *             coercion error, and the child of 9007199254740993 is found.
 *    Case 6:  a CONNECT BY without PRIOR over a one-row table that assigns a session variable, directly or in
 *             the condition of CASE, IF, DECODE or a predicate, does not take the LEVEL generator fast path,
 *             which evaluates the child scan once and returns 10. The last query, a deterministic
 *             CONNECT BY LEVEL <= 5, may take it.
 *    Case 7:  CONNECT BY PRIOR id = pid AND grp = 7, grp IN (7, 8) and (grp = 7 OR grp = 8) with an index on
 *             (grp, pid) keeps the single table plan with an index scan on i_gt. With the index (grp, x, pid),
 *             which the CONNECT BY does not fix on x, the query on gx runs as a hash list scan.
 */
drop table if exists tc_pk;
drop table if exists tj;
drop table if exists tj2;
drop table if exists tj3;
drop table if exists m3;
drop table if exists tn;
drop table if exists tn4;
drop table if exists tt1;
drop table if exists tt2;
drop table if exists tt3;
drop table if exists t1row;
drop table if exists gt;
drop table if exists gx;

evaluate 'Case 1: an aggregate over a hierarchical query counts the hierarchical rows, not the table rows; result = COUNT 8, 4, 2, 4, 8, 8 and MIN, MAX 1, 4 and 2, 4, each equal to the derived table';
create table tc_pk (id int primary key, pid int);
insert into tc_pk values (1, null), (2, 1), (3, 1), (4, 2);

select h.c, d.c
from (select count(*) c from tc_pk connect by prior id = pid) h,
     (select count(*) c from (select id from tc_pk connect by prior id = pid) x) d;

select h.c, d.c
from (select count(*) c from tc_pk start with pid is null connect by prior id = pid) h,
     (select count(*) c from (select id from tc_pk start with pid is null connect by prior id = pid) x) d;

select h.c, d.c
from (select count(*) c from tc_pk start with id = 2 connect by prior id = pid) h,
     (select count(*) c from (select id from tc_pk start with id = 2 connect by prior id = pid) x) d;

select h.c, d.c
from (select count(*) c from tc_pk start with id = 1 connect by prior id = pid) h,
     (select count(*) c from (select id from tc_pk start with id = 1 connect by prior id = pid) x) d;

select h.c, d.c
from (select count(id) c from tc_pk connect by prior id = pid) h,
     (select count(id) c from (select id from tc_pk connect by prior id = pid) x) d;

select h.c, d.c
from (select count(*) c from tc_pk where id > 0 connect by prior id = pid) h,
     (select count(*) c from (select id from tc_pk where id > 0 connect by prior id = pid) x) d;

select h.mn, h.mx, d.mn, d.mx
from (select min(id) mn, max(id) mx from tc_pk connect by prior id = pid) h,
     (select min(id) mn, max(id) mx from (select id from tc_pk connect by prior id = pid) x) d;

select h.mn, h.mx, d.mn, d.mx
from (select min(id) mn, max(id) mx from tc_pk start with id = 2 connect by prior id = pid) h,
     (select min(id) mn, max(id) mx from (select id from tc_pk start with id = 2 connect by prior id = pid) x) d;

evaluate 'Case 2: NOCYCLE sees JSON keys equal by comparison as a cycle; result = 1 row with CONNECT_BY_ISCYCLE = 1 each';
create table tj (id int, pid int, j json);
insert into tj values (1, 1, '"true"'), (1, 1, 'true');
select id, pid, json_type (j) jt, level lv, connect_by_iscycle cyc
from tj start with json_type (j) = 'STRING' connect by nocycle prior id = pid;

create table tj3 (id int, pid int, j json);
insert into tj3 values (1, 1, '"false"'), (1, 1, 'false');
select id, pid, json_type (j) jt, level lv, connect_by_iscycle cyc
from tj3 start with json_type (j) = 'STRING' connect by nocycle prior id = pid;

create table tj2 (id int, pid int, j json);
insert into tj2 values (1, 1, '-0.0'), (1, 1, '0.0');
select id, cast (j as varchar) jv, level lv, connect_by_iscycle cyc
from tj2 start with cast (j as varchar) like '-%' connect by nocycle prior id = pid;

evaluate 'Case 3: JSON child keys equal to the parent key by comparison keep the single table plan; result = 3 rows, the same as NO_HASH_LIST_SCAN';
create table m3 (id int, j json, pj json);
insert into m3 values (1, '1', null), (2, '5', '1.0'), (3, '6', '"1"');
select id, level lv from m3 start with id = 1 connect by prior j = pj order siblings by id;
select /*+ NO_HASH_LIST_SCAN */ id, level lv from m3 start with id = 1 connect by prior j = pj order siblings by id;

evaluate 'Case 4: NUMERIC keys of different scales; result = 3 rows each, the same as NO_HASH_LIST_SCAN';
create table tn4 (k numeric(12,4), pk numeric(10,2), n int);
insert into tn4 values (1, null, 1), (2, 1, 2), (3, 2, 3);
select n, level lv from tn4 start with n = 1 connect by prior k = pk order siblings by n;
select /*+ NO_HASH_LIST_SCAN */ n, level lv from tn4 start with n = 1 connect by prior k = pk order siblings by n;

create table tn (k numeric(10,2), pk numeric(12,4), n int);
insert into tn values (1, null, 1), (2, 1.0, 2), (3, 2.0000, 3);
select n, level lv from tn start with n = 1 connect by prior k = pk order siblings by n;
select /*+ NO_HASH_LIST_SCAN */ n, level lv from tn start with n = 1 connect by prior k = pk order siblings by n;

evaluate 'Case 5: keys of different types raise no coercion error; result = 3 rows each, the same as NO_HASH_LIST_SCAN';
create table tt1 (id smallint, pid int, n int);
insert into tt1 values (1, null, 1), (2, 1, 2), (3, 100000, 3), (4, 2, 4);
select n, level lv from tt1 start with n = 1 connect by prior id = pid order siblings by n;
select /*+ NO_HASH_LIST_SCAN */ n, level lv from tt1 start with n = 1 connect by prior id = pid order siblings by n;

create table tt2 (id char(3), pid varchar(10), n int);
insert into tt2 values ('abc', null, 1), ('def', 'abc', 2), ('x', 'abcdef', 3), ('y', 'def', 4);
select n, level lv from tt2 start with n = 1 connect by prior id = pid order siblings by n;
select /*+ NO_HASH_LIST_SCAN */ n, level lv from tt2 start with n = 1 connect by prior id = pid order siblings by n;

create table tt3 (id bigint, pid double, n int);
insert into tt3 values (9007199254740993, null, 1), (2, 9007199254740992, 2), (3, 2, 3);
select n, level lv from tt3 start with n = 1 connect by prior id = pid order siblings by n;
select /*+ NO_HASH_LIST_SCAN */ n, level lv from tt3 start with n = 1 connect by prior id = pid order siblings by n;

evaluate 'Case 6: a CONNECT BY that assigns a session variable does not take the LEVEL generator fast path; result = 4, 4, 2, 4, 2, 4, then 5';
create table t1row (c int);
insert into t1row values (1);

set @w = 0;
select x.c
from (select count(*) c from t1row connect by (@w := @w + 1) + level * 0 > 0 and c + @w < 4 and level <= 10) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 10 and case when c + (@w := @w + 1) <= 4 then 1 else 0 end = 1) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 10 and case c + (@w := @w + 1) when 2 then 1 when 3 then 1 when 4 then 1 else 0 end = 1) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 10 and if (c + (@w := @w + 1) <= 4, 1, 0) = 1) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 10 and decode (c + (@w := @w + 1), 2, 1, 3, 1, 4, 1, 0) = 1) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 10 and (c + (@w := @w + 1) <= 4) + 0 = 1) x;

set @w = 0;
select x.c
from (select count(*) c from t1row connect by level <= 5) x;

evaluate 'Case 7: an index on (grp, pid) keeps the single table plan with an index scan on i_gt, an index on (grp, x, pid) does not';
create table gt (id int, pid int, grp int, x int);
insert into gt values (1, null, 7, 0), (2, 1, 7, 0), (3, 1, 7, 0), (4, 2, 7, 0),
  (11, null, 8, 0), (12, 11, 8, 0), (13, 12, 8, 0), (21, null, 9, 0), (22, 21, 9, 0);
create index i_gt on gt (grp, pid);
create table gx (id int, pid int, grp int, x int);
insert into gx select * from gt;
create index i_gx on gx (grp, x, pid);
update statistics on gt, gx with fullscan;

--@queryplan
select /*+ recompile */ id, level lv from gt start with pid is null and grp = 7 connect by prior id = pid and grp = 7 order siblings by id;
--@queryplan
select /*+ recompile */ id, level lv from gt start with pid is null and grp in (7, 8) connect by prior id = pid and grp in (7, 8) order siblings by id;
--@queryplan
select /*+ recompile */ id, level lv from gt start with pid is null and grp in (7, 8) connect by prior id = pid and (grp = 7 or grp = 8) order siblings by id;
--@queryplan
select /*+ recompile */ id, level lv from gx start with pid is null and grp = 7 connect by prior id = pid and grp = 7 order siblings by id;

drop table tc_pk;
drop table tj;
drop table tj2;
drop table tj3;
drop table m3;
drop table tn;
drop table tn4;
drop table tt1;
drop table tt2;
drop table tt3;
drop table t1row;
drop table gt;
drop table gx;
