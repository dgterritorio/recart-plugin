/* create or replace procedure validation.do_validation (nd1 bool) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int; good int; bad int;
	onerule RECORD;
	rules CURSOR FOR SELECT * FROM validation.rules where enabled and run order by code;
begin 
	OPEN rules;
	LOOP
		FETCH rules INTO onerule;
		EXIT WHEN NOT FOUND;
	
		if onerule.query is not null then
			if nd1 is true then
				execute onerule.query INTO total, good, bad;
			else
				-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
				if onerule.query_nd2 is not null then
					execute onerule.query_nd2 INTO total, good, bad;
				else 
					execute onerule.query INTO total, good, bad;
				end if;
			end if;
			raise notice 'Good? % % %', total, good, bad;
			EXECUTE format('UPDATE validation.rules SET total = %s, good = %s, bad = %s WHERE CURRENT OF rules', total, good, bad);
		end if;
	
		if bad > 0 and onerule.report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tbl := 'errors.' || onerule.entity || '_' || onerule.code;
			raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, onerule.entity);
			execute format('delete from %s', tbl);
			execute format('insert into %s %s', tbl, onerule.report);
		end if;
	
	end loop;
	CLOSE rules;
end; $$; 
*/

/* create or replace procedure validation.do_validation (nd1 bool, _code varchar) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int;
	good int;
	bad int;
	tblname text;
	schname text;

	_query text;
	_query_nd2 text;
	_report text;
	_entity text;
begin
	select query, query_nd2, report, entity from validation.rules where code=_code into _query, _query_nd2, _report, _entity;

	if _query is not null then
		if nd1 is true then
			execute _query INTO total, good, bad;
		else
			-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
			if _query_nd2 is not null then
				execute _query_nd2 INTO total, good, bad;
			else 
				execute _query INTO total, good, bad;
			end if;
		end if;
		raise notice 'Good? % % %', total, good, bad;
		execute format('UPDATE validation.rules SET total = %s, good = %s, bad = %s WHERE code = %L', total, good, bad, _code);
	end if;

	if bad > 0 and _report is not null then
		CREATE SCHEMA IF NOT EXISTS errors;
		-- tables are created without indexes
		tblname := substring(_entity from position('.' in _entity)+1 );
		-- tbl := 'errors.' || tblname || '_' || _code;
		tbl = format('%I.%I', 'errors', tblname || '_' || _code );
		raise notice '%', tbl;
		if position('.' in _entity) > 0 then
			schname = substring(_entity from 1 for position('.' in _entity)-1 );
			execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
		else
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
		end if;		
		execute format('delete from %s', tbl);
		execute format('insert into %s %s', tbl, format(_report, _args));
	end if;
end; $$;
*/
create or replace procedure validation.do_validation (nd1 bool, vrs varchar, _code varchar, _args json) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int;
	good int;
	bad int;
	tblname text;
	schname text;

	_query text;
	_query_nd2 text;
	_report text;
	_entity text;
begin
	--CALL validation.cap_temp_io_concurrency();

	select query, query_nd2, report, entity from validation.rules where code=_code and vrs=any(versoes) into _query, _query_nd2, _report, _entity;

	if _query is not null then
		if nd1 is true then
			execute format(_query, _args) INTO total, good, bad;
		else
			-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
			if _query_nd2 is not null then
				execute format(_query_nd2, _args) INTO total, good, bad;
			else 
				execute format(_query, _args) INTO total, good, bad;
			end if;
		end if;
		raise notice 'Good? % % %', total, good, bad;
		execute format('UPDATE validation.rules SET total = %s, good = %s, bad = %s WHERE code = %L', total, good, bad, _code);
	end if;

	if bad > 0 and _report is not null then
		CREATE SCHEMA IF NOT EXISTS errors;
		-- tables are created without indexes
		tblname := substring(_entity from position('.' in _entity)+1 );
		-- tbl := 'errors.' || tblname || '_' || _code;
		tbl = format('%I.%I', 'errors', tblname || '_' || _code );
		raise notice '%', tbl;
		if position('.' in _entity) > 0 then
			schname = substring(_entity from 1 for position('.' in _entity)-1 );
			execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
		else
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
		end if;		
		execute format('delete from %s', tbl);
		execute format('insert into %s %s on conflict ON constraint %s_pkey do nothing', tbl, format(_report, _args), tblname || '_' || _code);
	end if;
end; $$;


create or replace function validation.validate_schema_constraints(expected_constraints jsonb)
returns jsonb
language plpgsql
as $function$
declare
	tables_json jsonb;
	rec record;
	expected_nn jsonb;
	col text;
	expected_pk text;
	fk_elem jsonb;
	fk_cols text;
	fk_ref_table text;
	fk_ref_cols text;
	uq_elem jsonb;
	expected_uq_cols text;
	errors jsonb := '[]'::jsonb;
	system_tables text[] := array[
		'geography_columns', 'geometry_columns', 'spatial_ref_sys',
		'raster_columns', 'raster_overviews'
	];
begin
	tables_json := coalesce(expected_constraints -> 'tables', expected_constraints);

	create temp table _vsc_tables on commit drop as
		select tablename as table_name
		from pg_tables
		where schemaname = '{schema}';

	create temp table _vsc_not_null on commit drop as
		select c.relname as table_name, a.attname as column_name
		from pg_class c
		join pg_namespace n on n.oid = c.relnamespace
		join pg_attribute a on a.attrelid = c.oid
		where n.nspname = '{schema}'
			and c.relkind = 'r'
			and a.attnum > 0
			and not a.attisdropped
			and a.attnotnull;

	create temp table _vsc_pk on commit drop as
		select
			src.relname as table_name,
			string_agg(sa.attname, ',' order by src_u.ord) as pk_cols
		from pg_constraint con
		join pg_class src on src.oid = con.conrelid
		join pg_namespace n on n.oid = src.relnamespace
		join lateral unnest(con.conkey) with ordinality as src_u(attnum, ord) on true
		join pg_attribute sa on sa.attrelid = src.oid and sa.attnum = src_u.attnum
		where n.nspname = '{schema}'
			and con.contype = 'p'
		group by src.relname, con.conname;

	create temp table _vsc_unique on commit drop as
		select
			src.relname as table_name,
			string_agg(sa.attname, ',' order by src_u.ord) as uq_cols
		from pg_constraint con
		join pg_class src on src.oid = con.conrelid
		join pg_namespace n on n.oid = src.relnamespace
		join lateral unnest(con.conkey) with ordinality as src_u(attnum, ord) on true
		join pg_attribute sa on sa.attrelid = src.oid and sa.attnum = src_u.attnum
		where n.nspname = '{schema}'
			and con.contype = 'u'
		group by src.relname, con.conname;

	create temp table _vsc_fk on commit drop as
		select
			src.relname as table_name,
			string_agg(sa.attname, ',' order by src_u.ord) as src_cols,
			tgt.relname as ref_table,
			string_agg(ta.attname, ',' order by tgt_u.ord) as ref_cols
		from pg_constraint con
		join pg_class src on src.oid = con.conrelid
		join pg_class tgt on tgt.oid = con.confrelid
		join pg_namespace n on n.oid = src.relnamespace
		join lateral unnest(con.conkey) with ordinality as src_u(attnum, ord) on true
		join pg_attribute sa on sa.attrelid = src.oid and sa.attnum = src_u.attnum
		join lateral unnest(con.confkey) with ordinality as tgt_u(attnum, ord)
			on tgt_u.ord = src_u.ord
		join pg_attribute ta on ta.attrelid = tgt.oid and ta.attnum = tgt_u.attnum
		where n.nspname = '{schema}'
			and con.contype = 'f'
		group by src.relname, con.conname, tgt.relname;

	for rec in
		select key as table_name, value as table_spec
		from jsonb_each(tables_json)
		order by key
	loop
		if rec.table_name = any(system_tables) then
			continue;
		end if;

		if not exists (select 1 from _vsc_tables t where t.table_name = rec.table_name) then
			errors := errors || jsonb_build_array(jsonb_build_object(
				'tabela', rec.table_name,
				'tipo', 'tabela',
				'detalhe', rec.table_name,
				'estado', 'em falta'
			));
			continue;
		end if;

		expected_nn := coalesce(rec.table_spec -> 'not_null', '[]'::jsonb);
		for col in
			select jsonb_array_elements_text(expected_nn)
		loop
			if not exists (
				select 1
				from _vsc_not_null nn
				where nn.table_name = rec.table_name
					and nn.column_name = col
			) then
				errors := errors || jsonb_build_array(jsonb_build_object(
					'tabela', rec.table_name,
					'tipo', 'not_null',
					'detalhe', col,
					'estado', 'em falta'
				));
			end if;
		end loop;

		expected_pk := (
			select string_agg(elem, ',' order by ord)
			from (
				select elem, ord
				from jsonb_array_elements_text(coalesce(rec.table_spec -> 'primary_key', '[]'::jsonb))
					with ordinality as t(elem, ord)
			) s
		);
		if expected_pk is not null and expected_pk <> '' then
			if not exists (
				select 1
				from _vsc_pk pk
				where pk.table_name = rec.table_name
					and pk.pk_cols = expected_pk
			) then
				errors := errors || jsonb_build_array(jsonb_build_object(
					'tabela', rec.table_name,
					'tipo', 'primary_key',
					'detalhe', expected_pk,
					'estado', 'em falta'
				));
			end if;
		end if;

		for fk_elem in
			select value
			from jsonb_array_elements(coalesce(rec.table_spec -> 'foreign_keys', '[]'::jsonb))
		loop
			fk_cols := (
				select string_agg(elem, ',' order by ord)
				from (
					select elem, ord
					from jsonb_array_elements_text(fk_elem -> 'columns')
						with ordinality as t(elem, ord)
				) s
			);
			fk_ref_table := fk_elem -> 'references' ->> 'table';
			fk_ref_cols := (
				select string_agg(elem, ',' order by ord)
				from (
					select elem, ord
					from jsonb_array_elements_text(fk_elem -> 'references' -> 'columns')
						with ordinality as t(elem, ord)
				) s
			);
			if not exists (
				select 1
				from _vsc_fk fk
				where fk.table_name = rec.table_name
					and fk.src_cols = fk_cols
					and fk.ref_table = fk_ref_table
					and fk.ref_cols = fk_ref_cols
			) then
				errors := errors || jsonb_build_array(jsonb_build_object(
					'tabela', rec.table_name,
					'tipo', 'foreign_key',
					'detalhe', fk_cols || ' -> ' || fk_ref_table || '(' || fk_ref_cols || ')',
					'estado', 'em falta'
				));
			end if;
		end loop;

		for uq_elem in
			select value
			from jsonb_array_elements(coalesce(rec.table_spec -> 'unique', '[]'::jsonb))
		loop
			expected_uq_cols := (
				select string_agg(elem, ',' order by ord)
				from (
					select elem, ord
					from jsonb_array_elements_text(uq_elem -> 'columns')
						with ordinality as t(elem, ord)
				) s
			);
			if not exists (
				select 1
				from _vsc_unique uq
				where uq.table_name = rec.table_name
					and uq.uq_cols = expected_uq_cols
			) then
				errors := errors || jsonb_build_array(jsonb_build_object(
					'tabela', rec.table_name,
					'tipo', 'unique',
					'detalhe', expected_uq_cols,
					'estado', 'em falta'
				));
			end if;
		end loop;
	end loop;

	return errors;
end;
$function$;


/* create or replace procedure validation.do_validation(nd1 bool, area_tbl varchar, _code varchar, _sec_code varchar) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int; good int; bad int;
	geom_record RECORD;
	tblname text;
	schname text;

	_query text;
	_query_nd2 text;
	_report text;
	_entity text;
	_is_global boolean;
begin
	select query, query_nd2, report, entity, is_global from validation.rules_area where code=_code into _query, _query_nd2, _report, _entity, _is_global;

	if exists (
		select 1 from validation.rules_area_report 
		where rule_code::varchar = _code and geom_id::varchar = _sec_code
	) then
		raise notice 'Rule % already processed for geometry %', _code, _sec_code;
		return;
	end if;

	if _is_global then
		if exists (
			select 1 from validation.rules_area_report 
			where rule_code::varchar = _code
		) then
			raise notice 'Rule % already processed globally', _code;
			return;
		end if;
	end if;

	execute format('select geometria from %s where identificador::varchar=''%s'';', area_tbl, _sec_code) INTO geom_record;

	if _is_global is true and _query is not null then
		if nd1 is true then
			execute _query INTO total, good, bad;
		else
			-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
			if _query_nd2 is not null then
				execute _query_nd2 INTO total, good, bad;
			else 
				execute _query INTO total, good, bad;
			end if;
		end if;
		raise notice 'Good? % % %', total, good, bad;
		EXECUTE format('insert into validation.rules_area_report(rule_code, total, good, bad) values (''%s'', %s, %s, %s)', _code, total, good, bad);

		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
			end if;		
			execute format('delete from %s', tbl);
			execute format('insert into %s %s', tbl, format(_report, _args));
		end if;
	else
		if _query is not null then
			if nd1 is true then
				raise notice '%', format(_query, geom_record.geometria);
				execute format(_query, geom_record.geometria) INTO total, good, bad;
			else
				-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
				if _query_nd2 is not null then
					execute format(_query_nd2, geom_record.geometria) INTO total, good, bad;
				else 
					execute format(_query, geom_record.geometria) INTO total, good, bad;
				end if;
			end if;
			raise notice 'Good? % % %', total, good, bad;
			EXECUTE format('insert into validation.rules_area_report(rule_code, geom_id, total, good, bad) values (''%s'', ''%s'', %s, %s, %s)', _code, _sec_code, total, good, bad);
		end if;
	
		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
			end if;		
			execute format('delete from %s', tbl);
			execute format('insert into %s %s', tbl, format(_report, _args));
		end if;
	end if;
end; $$;
*/

-- Sections selected for the current section run, without duplicate geometries (filled by the validation dialog before the run).
create table if not exists validation.run_sections (
	identificador text primary key,
	geometria geometry not null,
	min_x double precision not null,
	min_y double precision not null,
	ord int not null
);
create index if not exists run_sections_geometria_idx on validation.run_sections using gist(geometria);

-- A feature is owned by the selected section with the lowest (min_x, min_y, ord) that intersects it, so each
-- feature is counted once and per-section counts can be summed. Callers must also filter by ST_Intersects(geom, sect).
-- A null sect (whole dataset) or an empty validation.run_sections owns everything.
create or replace function validation.owned_by(geom geometry, sect geometry) returns boolean
language sql stable parallel safe as $$
	select sect is null or not exists (
		select 1 from validation.run_sections s
		where s.geometria && geom
			and ((s.min_x, s.min_y) < (ST_XMin(sect), ST_YMin(sect))
				or (s.min_x = ST_XMin(sect) and s.min_y = ST_YMin(sect)
					and s.ord < (select min(r.ord) from validation.run_sections r where r.geometria = sect)))
			and ST_Intersects(s.geometria, geom))
$$;

create or replace procedure validation.do_validation(nd1 bool, vrs varchar, area_tbl varchar, _code varchar, _sec_code varchar, _args json) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int; good int; bad int;
	geom_record RECORD;
	tblname text;
	schname text;
	existe int;

	_query text;
	_query_nd2 text;
	_report text;
	_entity text;
	_is_global boolean;
begin
	--CALL validation.cap_temp_io_concurrency();

	select query, query_nd2, report, entity, is_global from validation.rules_area where code=_code and vrs=any(versoes) into _query, _query_nd2, _report, _entity, _is_global;

	if exists (
		select 1 from validation.rules_area_report 
		where rule_code::varchar = _code and geom_id::varchar = _sec_code
	) then
		raise notice 'Rule % already processed for geometry %', _code, _sec_code;
		return;
	end if;

	if _is_global then
		if exists (
			select 1 from validation.rules_area_report 
			where rule_code::varchar = _code
		) then
			raise notice 'Rule % already processed globally', _code;
			return;
		end if;
	end if;

	execute format('select geometria from %s where identificador::varchar=''%s'';', area_tbl, _sec_code) INTO geom_record;

	if _is_global is true and _query is not null then
		if nd1 is true then
			execute format(_query, _args) INTO total, good, bad;
		else
			-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
			if _query_nd2 is not null then
				execute format(_query_nd2, _args) INTO total, good, bad;
			else 
				execute format(_query, _args) INTO total, good, bad;
			end if;
		end if;
		raise notice 'Good? % % %', total, good, bad;
		EXECUTE format('insert into validation.rules_area_report(rule_code, total, good, bad) values (''%s'', %s, %s, %s)', _code, total, good, bad);

		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like public.%I INCLUDING ALL)', tbl, _entity);
			end if;	
			-- execute format('delete from %s', tbl);
			execute format('insert into %s %s on conflict ON constraint %s_pkey do nothing', tbl, _report, tblname || '_' || _code);
		end if;
	else
		if _query is not null then
			if nd1 is true then
				raise notice '%', format(_query, geom_record.geometria, _args);
				execute format(_query, geom_record.geometria, _args) INTO total, good, bad;
			else
				-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
				if _query_nd2 is not null then
					execute format(_query_nd2, geom_record.geometria, _args) INTO total, good, bad;
				else 
					execute format(_query, geom_record.geometria, _args) INTO total, good, bad;
				end if;
			end if;
			raise notice 'Good? % % %', total, good, bad;
			EXECUTE format('insert into validation.rules_area_report(rule_code, geom_id, total, good, bad) values (''%s'', ''%s'', %s, %s, %s)', _code, _sec_code, total, good, bad);
		end if;
	
		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like public.%I INCLUDING ALL)', tbl, _entity);
			end if;	
			-- execute format('delete from %s', tbl);
			raise notice '%', format('insert into %s %s on conflict ON constraint %s_pkey do nothing', tbl, format(_report, geom_record.geometria, _args), tblname || '_' || _code);
			-- intersecoes_3d_rg_4_3_2_pkey
			execute format('insert into %s %s on conflict ON constraint %s_pkey do nothing', tbl, format(_report, geom_record.geometria, _args), tblname || '_' || _code);
		end if;
	end if;
end; $$;

/* create or replace procedure validation.do_validation_sect (nd1 bool, area_tbl varchar, _code varchar) language plpgsql as $$
declare 
	tbl text;
	pkey text;
	total int; good int; bad int;
	geom_record RECORD;
	tblname text;
	schname text;

	_query text;
	_query_nd2 text;
	_report text;
	_entity text;
	_is_global boolean;
begin
	select query, query_nd2, report, entity, is_global from validation.rules_area where code=_code into _query, _query_nd2, _report, _entity, _is_global;

	if _is_global is true and _query is not null then
		if nd1 is true then
			execute _query INTO total, good, bad;
		else
			-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
			if _query_nd2 is not null then
				execute _query_nd2 INTO total, good, bad;
			else 
				execute _query INTO total, good, bad;
			end if;
		end if;
		raise notice 'Good? % % %', total, good, bad;
		EXECUTE format('insert into validation.rules_area_report(rule_code, total, good, bad) values (''%s'', %s, %s, %s)', _code, total, good, bad);

		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
			end if;		
			execute format('delete from %s', tbl);
			execute format('insert into %s %s', tbl, format(_report, _args));
		end if;
	end if;

	FOR geom_record IN
		EXECUTE format('SELECT identificador, geometria FROM %s;', area_tbl)
	LOOP
		if exists (
			select 1 
			from validation.rules_area_report 
			where rule_code = _code 
				and geom_id = geom_record.identificador
		) then
			raise notice 'Rule % already processed for geometry %', _code, geom_record.identificador;
			continue;
		end if;

		if _query is not null then
			if nd1 is true then
				raise notice '%', format(_query, geom_record.geometria);
				execute format(_query, geom_record.geometria) INTO total, good, bad;
			else
				-- só adianta escrever uma regra própria para o ND2 se for diferente da regra para o ND1
				if _query_nd2 is not null then
					execute format(_query_nd2, geom_record.geometria) INTO total, good, bad;
				else 
					execute format(_query, geom_record.geometria) INTO total, good, bad;
				end if;
			end if;
			raise notice 'Good? % % %', total, good, bad;
			EXECUTE format('insert into validation.rules_area_report(rule_code, geom_id, total, good, bad) values (''%s'', ''%s'', %s, %s, %s)', _code, geom_record.identificador, total, good, bad);
		end if;
	
		if bad > 0 and _report is not null then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- tables are created without indexes
			tblname := substring(_entity from position('.' in _entity)+1 );
			-- tbl := 'errors.' || tblname || '_' || _code;
			tbl = format('%I.%I', 'errors', tblname || '_' || _code );
			raise notice '%', tbl;
			if position('.' in _entity) > 0 then
				schname = substring(_entity from 1 for position('.' in _entity)-1 );
				execute format('CREATE TABLE IF NOT exists %s (like %I.%I INCLUDING ALL)', tbl, schname, tblname);
			else
				execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tbl, _entity);
			end if;		
			execute format('delete from %s', tbl);
			execute format('insert into %s %s', tbl, format(_report, _args));
		end if;
	end loop;
end; $$;
*/
-- supporting functions

create or replace function validation.validate_table_rows(table_name text, erows text)
 RETURNS json
 LANGUAGE plpgsql
AS $function$
declare
	val_result json;
begin
	execute format('with expected_results as (
		select * from json_to_recordset(''%1$s'') as x("identificador" varchar, "descricao" varchar)
	),
	actual_results as (
		select identificador, descricao from {schema}.%2$s
	)
	select case when not exists (select * from expected_results except select * from actual_results)
	and not exists (select * from actual_results except select * from expected_results) then ''[]''::json else (select json_agg(t) from (select * from expected_results except select * from actual_results) t) end as tres', erows, table_name) into val_result;

	return val_result;
end;
$function$
;

create or replace function validation.validate_table_columns(tname text, expected_columns jsonb)
returns boolean
language plpgsql
as $$
declare
	actual_columns jsonb;
	is_valid boolean;
begin
	select jsonb_agg(column_name) from information_schema.columns 
		where table_schema = '{schema}' and table_name = tname
	into actual_columns;

	is_valid := (actual_columns @> expected_columns) and (expected_columns @> actual_columns);

	return is_valid;
end;
$$;

create or replace function validation.initcap_pt (nome varchar) returns varchar as $$
declare 
	aux varchar;
begin
	select nome into aux;
	if regexp_match(aux, '^[A-Z]+$') is null then
		select initcap(nome) into aux;
		select REGEXP_REPLACE(aux, ' D([aeo]) ', ' d\1 ', 'g') into aux;
		select REGEXP_REPLACE(aux, ' D([ao])s ', ' d\1s ', 'g') into aux;
		select REGEXP_REPLACE(aux, ' E ', ' e ', 'g') into aux;
		select REGEXP_REPLACE(aux, ' A ', ' a ', 'g') into aux;
		select REGEXP_REPLACE(aux, ' À ', ' à ', 'g') into aux;
		select REGEXP_REPLACE(aux, 'Eb([123]) ', 'EB\1 ', 'g') into aux;
		select REGEXP_REPLACE(aux, 'Ji ', 'JI ', 'g') into aux;
		select REGEXP_REPLACE(aux, 'Sa$', 'SA', 'g') into aux;
	end if;
	return aux;
end;
$$ language plpgsql;

CREATE OR REPLACE FUNCTION validation.validcap_pt(nome character varying)
 RETURNS boolean
 LANGUAGE plpgsql
AS $function$
declare 
	parts varchar[];
	word varchar;
	aux varchar;
	res bool;
	ini bool;
begin
	res = true;
	ini = true;
	select coalesce(regexp_split_to_array(nome, '[\sºª]+'), '{}') into parts;

	foreach word in array parts
	loop
		select word into aux;
		if upper(word) <> word then
			select upper(left(word, 1)) || right(word, -1) into aux;
			if ini is not true then
				select REGEXP_REPLACE(aux, 'D([aeo''])$', 'd\1', 'g') into aux;
				select REGEXP_REPLACE(aux, 'D([ao])s$', 'd\1s', 'g') into aux;
				select REGEXP_REPLACE(aux, 'O([s]*)$', 'o\1', 'g') into aux;
				select REGEXP_REPLACE(aux, 'A([s]*)$', 'a\1', 'g') into aux;
				select REGEXP_REPLACE(aux, 'N([oa]{{1}}[s]*)$', 'n\1', 'g') into aux;
				select REGEXP_REPLACE(aux, 'Com$', 'com', 'g') into aux;
				select REGEXP_REPLACE(aux, 'Para$', 'para', 'g') into aux;
				select REGEXP_REPLACE(aux, 'Em$', 'em', 'g') into aux;
				select REGEXP_REPLACE(aux, 'E$', 'e', 'g') into aux;
				select REGEXP_REPLACE(aux, 'A$', 'a', 'g') into aux;
				select REGEXP_REPLACE(aux, 'À$', 'à', 'g') into aux;
			end if;
			select REGEXP_REPLACE(aux, 'Eb([123])$', 'EB\1', 'g') into aux;
			select REGEXP_REPLACE(aux, 'Ji$', 'JI', 'g') into aux;
			select REGEXP_REPLACE(aux, 'Sa$', 'SA', 'g') into aux;
		
			if word <> aux then
				raise notice '% - %', word, aux;
				res = false;
				exit;
			end if;
		end if;
		ini = false;
	end loop;

	return res;
end;
$function$
;

CREATE OR REPLACE FUNCTION validation.valid_noabbr(nome character varying)
 RETURNS boolean
 LANGUAGE plpgsql
AS $function$
declare 
	parts varchar[];
	word varchar;
	aux varchar;
	res bool;
begin
	res = true;
	select coalesce(regexp_split_to_array(nome, '[\sºª]+'), '{}') into parts;

	foreach word in array parts
	loop
		if word ~ '[A-Z]+[.]+' then
			res = false;
			exit;
		end if;
	end loop;

	return res;
end;
$function$
;

-- validation.rg1_2_validation
-- Invocação:
-- select * from validation.rg1_2_validation (1, 1, true );
-- select * from validation.rg1_2_validation (2, 1, true );
-- Parâmetros:
-- rg:  1|2
-- versao: 1|2|3|...
-- nd1: true|false
create or replace function validation.rg1_2_validation (rg int, versao int, nd1 boolean, _args json) returns table (total int, good int, bad int) as $$
declare 
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text;
	cvalue integer;
begin
	if nd1=true then
		select coalesce(_args->>'rg1_ndd1', '4')::int into cvalue;
	else
		select coalesce(_args->>'rg1_ndd2', '20')::int into cvalue;
	end if;

	if rg = 1 then
		tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and f_geometry_column=''geometria'' and (type = ''POLYGON'' or type = ''GEOMETRY'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' ';
	else
		if versao = 1 then
			tabelas := $q$WITH  dupla_geometria (f_table_name, f_geometry_column) AS (VALUES 
			('edificio','geometria'), 
			('ponto_interesse','geometria'), 
			('elem_assoc_agua','geometria'), 
			('elem_assoc_eletricidade','geometria'), 
			('mob_urbano_sinal','geometria'))
			SELECT * FROM dupla_geometria	$q$;
		else
			tabelas := $q$WITH  dupla_geometria (f_table_name, f_geometry_column) AS (VALUES 
			('constru_polig','geometria'), 
			('edificio','geometria'), 
			('ponto_interesse','geometria'), 
			('elem_assoc_agua','geometria'), 
			('elem_assoc_eletricidade','geometria'), 
			('elem_assoc_pgq','geometria'), 
			('mob_urbano_sinal','geometria'))
			SELECT * FROM dupla_geometria	$q$;
		end if;
	end if;

	for tabela in execute tabelas
	loop 
		-- RAISE NOTICE '-------------------------- table % -------------------------------------------------', rec.f_table_name;
		execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON''', tabela ) INTO all_aux;
		-- RAISE NOTICE 'All is % for table %', all_aux, rec.f_table_name;
		count_all := count_all + all_aux;
		execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) >= %s', tabela, cvalue) INTO good_aux;
		-- RAISE NOTICE 'Good is % for table %', good_aux, rec.f_table_name;
		count_good := count_good + good_aux;
		execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s', tabela, cvalue) INTO bad_aux;
		-- RAISE NOTICE 'Bad is % for table %', bad_aux, rec.f_table_name;
		count_bad := count_bad + bad_aux;
	
		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_' || rg;
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %s select * from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s', tabela_erro, tabela, cvalue);
		end if;
	end loop;
return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg1_2_validation (rg int, versao int, nd1 boolean, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare 
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text;
	cvalue integer;

	geom_record RECORD;
begin
	if nd1=true then
		select coalesce(_args->>'rg1_ndd1', '4')::int into cvalue;
	else
		select coalesce(_args->>'rg1_ndd2', '20')::int into cvalue;
	end if;

	if rg = 1 then
		tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and f_geometry_column=''geometria'' and (type = ''POLYGON'' or type = ''GEOMETRY'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' and f_geometry_column = ''geometria'' ';
	else
		if versao = 1 then
			tabelas := $q$WITH  dupla_geometria (f_table_name, f_geometry_column) AS (VALUES 
			('edificio','geometria'), 
			('ponto_interesse','geometria'), 
			('elem_assoc_agua','geometria'), 
			('elem_assoc_eletricidade','geometria'), 
			('mob_urbano_sinal','geometria'))
			SELECT * FROM dupla_geometria	$q$;
		else
			tabelas := $q$WITH  dupla_geometria (f_table_name, f_geometry_column) AS (VALUES 
			('constru_polig','geometria'), 
			('edificio','geometria'), 
			('ponto_interesse','geometria'), 
			('elem_assoc_agua','geometria'), 
			('elem_assoc_eletricidade','geometria'), 
			('elem_assoc_pgq','geometria'), 
			('mob_urbano_sinal','geometria'))
			SELECT * FROM dupla_geometria	$q$;
		end if;
	end if;

	for tabela in execute tabelas
	loop 
		-- RAISE NOTICE '-------------------------- table % -------------------------------------------------', rec.f_table_name;
		execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO all_aux;
		-- RAISE NOTICE 'All is % for table %', all_aux, rec.f_table_name;
		count_all := count_all + all_aux;
		-- execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) >= %s and ST_Intersects(geometria, %s)', tabela, cvalue, sect) INTO good_aux;
		-- RAISE NOTICE 'Good is % for table %', good_aux, rec.f_table_name;
		-- count_good := count_good + good_aux;
		execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s and ST_Intersects(geometria, %3$L) and validation.owned_by(geometria, %3$L)', tabela, cvalue, sect) INTO bad_aux;
		-- RAISE NOTICE 'Bad is % for table %', bad_aux, rec.f_table_name;
		count_bad := count_bad + bad_aux;
	
		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_' || rg;
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			-- execute format('delete from %s', tabela_erro);
			execute format('insert into %s select * from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s and ST_Intersects(geometria, %4$L) and validation.owned_by(geometria, %4$L) on conflict (identificador) do nothing', tabela_erro, tabela, cvalue, sect);
		end if;
	end loop;
	select (count_all - count_bad) into count_good;
return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.rg4_1_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
		-- table without indexes
		-- raise notice '%', tbl;
	CREATE TABLE IF NOT exists errors.ponto_cotado_rg_4_1 (like {schema}.ponto_cotado INCLUDING ALL);

	delete from errors.ponto_cotado_rg_4_1;

	select count(*) from {schema}.ponto_cotado pc, {schema}.area_trabalho adt where St_Contains(adt.geometria, pc.geometria) into count_all;

	WITH dumped_points AS (
		select
			pc.identificador,
			pc.geometria AS ponto_cotado_geom,
			closest_cdn.geometria as cdn_geom,
			(ST_DumpPoints(closest_cdn.geometria)).geom AS dumped_point_geom
		FROM {schema}.ponto_cotado AS pc
		CROSS JOIN LATERAL (
			SELECT geometria
			FROM validation.curva_nivel_tin AS ports
			ORDER BY pc.geometria <-> ports.geometria
			LIMIT 10
		) AS closest_cdn
		),
	z_distances AS (
		select
			identificador,
			abs(st_z(ponto_cotado_geom) - st_z(dumped_point_geom)) AS z_distance
		FROM dumped_points
		),
	min_z_distances AS (
		select
			identificador,
			MIN(z_distance) AS min_z_distance
		FROM z_distances
		GROUP BY identificador
	),
	bad_rows AS (
		INSERT INTO errors.ponto_cotado_rg_4_1
	    SELECT pc.*
	    FROM {schema}.ponto_cotado pc, {schema}.area_trabalho adt
	    WHERE St_Contains(adt.geometria, pc.geometria) and pc.identificador IN (
			SELECT identificador
	        FROM min_z_distances
	        WHERE min_z_distance > valor_equi)
		RETURNING 1
	)
	SELECT count(*) FROM bad_rows into count_bad;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg4_1_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
		-- table without indexes
		-- raise notice '%', tbl;
	CREATE TABLE IF NOT exists errors.ponto_cotado_rg_4_1 (like {schema}.ponto_cotado INCLUDING ALL);

	delete from errors.ponto_cotado_rg_4_1 pc
	where ST_Intersects(pc.geometria, sect) and validation.owned_by(pc.geometria, sect);

	select count(*) from {schema}.ponto_cotado pc, {schema}.area_trabalho adt
	where St_Contains(adt.geometria, pc.geometria)
		and ST_Intersects(pc.geometria, sect) and validation.owned_by(pc.geometria, sect)
	into count_all;

	WITH dumped_points AS (
		select
			pc.identificador,
			pc.geometria AS ponto_cotado_geom,
			closest_cdn.geometria as cdn_geom,
			(ST_DumpPoints(closest_cdn.geometria)).geom AS dumped_point_geom
		FROM {schema}.ponto_cotado AS pc
		CROSS JOIN LATERAL (
			SELECT geometria
			FROM validation.curva_nivel_tin AS ports
			ORDER BY pc.geometria <-> ports.geometria
			LIMIT 10
		) AS closest_cdn
		where ST_Intersects(pc.geometria, sect) and validation.owned_by(pc.geometria, sect)
		),
	z_distances AS (
		select
			identificador,
			abs(st_z(ponto_cotado_geom) - st_z(dumped_point_geom)) AS z_distance
		FROM dumped_points
		),
	min_z_distances AS (
		select
			identificador,
			MIN(z_distance) AS min_z_distance
		FROM z_distances
		GROUP BY identificador
	),
	bad_rows AS (
		INSERT INTO errors.ponto_cotado_rg_4_1
	    SELECT pc.*
	    FROM {schema}.ponto_cotado pc, {schema}.area_trabalho adt
	    WHERE St_Contains(adt.geometria, pc.geometria) and pc.identificador IN (
			SELECT identificador
	        FROM min_z_distances
	        WHERE min_z_distance > valor_equi)
		RETURNING 1
	)
	SELECT count(*) FROM bad_rows into count_bad;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.tin_min_z_distance(geom geometry, k int default 10)
returns double precision
language plpgsql
stable
as $$
declare
	result double precision;
begin
	select min(abs(st_z($1) - st_z(dpv.geom)))
	into result
	from (
		select geometria
		from validation.curva_nivel_tin
		order by $1 <-> geometria
		limit greatest(coalesce($2, 10), 1)
	) tin
	cross join lateral st_dumppoints(tin.geometria) dpv;
	return result;
end;
$$;

-- rg_4_1_2: linha_de_quebra vertices vs altimetry TIN
create or replace function validation.rg4_1_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	create schema if not exists errors;

	if sect is null then
		delete from errors.erros_3d where rule_code = 'rg_4_1_2';
	else
		delete from errors.erros_3d e
		where e.rule_code = 'rg_4_1_2'
			and exists (
				select 1 from {schema}.linha_de_quebra lq
				where lq.identificador = e.identificador
					and st_intersects(lq.geometria, sect) and validation.owned_by(lq.geometria, sect));
	end if;

	with verts as (
		select
			lq.identificador,
			(dp).path[1] as indice,
			(dp).geom as geometria
		from {schema}.linha_de_quebra lq
		join {schema}.area_trabalho adt on st_intersects(adt.geometria, lq.geometria)
		cross join lateral st_dumppoints(lq.geometria) dp
		where (sect is null or st_intersects(lq.geometria, sect)) and validation.owned_by(lq.geometria, sect)
	),
	scored as (
		select
			identificador,
			indice,
			geometria,
			validation.tin_min_z_distance(geometria, 10) as min_z_distance
		from verts
	),
	bad_points as (
		insert into errors.erros_3d (identificador, entidade, indice, motivo, rule_code, geometria)
		select
			identificador,
			'linha_de_quebra',
			indice,
			'discrepância em relação ao TIN: |ΔZ|=' || round(min_z_distance::numeric, 2) || ' m (limite ' || valor_equi || ' m)',
			'rg_4_1_2',
			geometria
		from scored
		where min_z_distance > valor_equi
		on conflict (identificador, entidade, motivo, geometria) do nothing
		returning 1
	)
	select
		(select count(*)::int from verts),
		(select count(*)::int from bad_points)
	into count_all, count_bad;

	count_good := count_all - count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg4_1_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.rg4_1_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.re3_1_1_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	if sect is null then
		delete from errors.erros_3d where rule_code = 're3_1_1';
	end if;

	select count(*) * 2 from {schema}.curva_de_nivel
	where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
	into count_all;

	WITH bad_points AS (
		insert into errors.erros_3d (identificador, entidade, indice, motivo, rule_code, geometria)
		select cdn.identificador, 'curva_de_nivel', 0, 'Descontinuidade fora da linha da área de trabalho', 're3_1_1', ST_StartPoint(cdn.geometria) as geometria
		from {schema}.curva_de_nivel cdn, validation.area_trabalho_multi adt
		where not ST_IsClosed(cdn.geometria) and not ST_Covers(ST_Boundary(adt.geometria), ST_StartPoint(cdn.geometria))
			and (sect is null or ST_Intersects(cdn.geometria, sect)) and validation.owned_by(cdn.geometria, sect)
		union
		select cdn.identificador, 'curva_de_nivel', -1, 'Descontinuidade fora da linha da área de trabalho', 're3_1_1', ST_EndPoint(cdn.geometria) as geometria
		from {schema}.curva_de_nivel cdn, validation.area_trabalho_multi adt
		where not ST_IsClosed(cdn.geometria) and not ST_Covers(ST_Boundary(adt.geometria), ST_EndPoint(cdn.geometria))
			and (sect is null or ST_Intersects(cdn.geometria, sect)) and validation.owned_by(cdn.geometria, sect)
		ON CONFLICT (identificador, entidade, motivo, geometria) DO NOTHING
		RETURNING 1
	)
	SELECT count(*) FROM bad_points into count_bad;

	count_good := count_all - count_bad;
	raise notice 'Existem % pontos errados', count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re3_1_1_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re3_1_1_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.re3_1_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	if sect is null then
		delete from errors.erros_3d where rule_code = 're3_1_2';
	end if;

	select coalesce(sum(ST_NPoints(geometria)), 0) from {schema}.curva_de_nivel
	where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
	into count_all;

	with
	bad as (
		select * from {schema}.curva_de_nivel
		where ST_ZMax(geometria) != ST_ZMin(geometria)
			and (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
	),
	pontos as (select
		identificador, ST_ZMax(geometria) as max, ST_ZMin(geometria) as min,
		ST_DumpPoints(geometria) as dp
		FROM bad as pc),
	media as (select identificador, percentile_disc(0.5) WITHIN GROUP (
		ORDER BY st_z((dp).geom)) as mediana
		FROM pontos
		GROUP by identificador),
	bad_points AS (
		insert into errors.erros_3d (identificador, entidade, indice, motivo, rule_code, geometria)
		select pontos.identificador, 'curva_de_nivel', (dp).path[1] as indice, 'discrepância no valor de z: ' || st_z((dp).geom) || ' em vez de ' || media.mediana, 're3_1_2', (dp).geom as geometria from pontos, media
		where pontos.identificador = media.identificador and st_z((dp).geom) != media.mediana
		ON CONFLICT (identificador, entidade, motivo, geometria) DO NOTHING
		RETURNING 1
	)
	SELECT count(*) FROM bad_points into count_bad;

	count_good := count_all - count_bad;
	raise notice 'Existem % pontos errados', count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re3_1_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re3_1_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.re4_5_2_insert (_id uuid, _arr  float[], _geo geometry) returns int as $$
declare
	var int;
	count_all integer := 0;
	inserted integer := 0;
begin
	if _arr[1] > _arr[array_upper(_arr, 1)] then
		-- a altimetria está diminuir
		for var in 1..array_upper(_arr, 1)-1 loop
			if _arr[var] < _arr[var+1] then
				insert into errors.erros_3d (identificador, entidade, indice, motivo, rule_code, geometria)
				values (_id, 'curso_de_agua_eixo', var, 'ponto de inflexão', 're4_5_2', ST_PointN(_geo, var))
				ON CONFLICT (identificador, entidade, motivo, geometria) DO NOTHING;
				get diagnostics inserted = row_count;
				count_all := count_all + inserted;
			end if;
		end loop;
	else
		-- a altimetria está aumentar
		for var in 1..array_upper(_arr, 1)-1 loop
			if _arr[var] > _arr[var+1] then
				insert into errors.erros_3d (identificador, entidade, indice, motivo, rule_code, geometria)
				values (_id, 'curso_de_agua_eixo', var, 'ponto de inflexão', 're4_5_2', ST_PointN(_geo, var))
				ON CONFLICT (identificador, entidade, motivo, geometria) DO NOTHING;
				get diagnostics inserted = row_count;
				count_all := count_all + inserted;
			end if;
		end loop;
	end if;
	return count_all;
end;
$$ language plpgsql;

create or replace function validation.re4_5_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	if sect is null then
		delete from errors.erros_3d where rule_code = 're4_5_2';
	end if;

	select coalesce(sum(ST_NPoints(geometria)), 0) from {schema}.curso_de_agua_eixo
	where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
	into count_all;

	with
		aux as (
			select identificador, geometria, (ST_DumpPoints(geometria)).*
			from {schema}.curso_de_agua_eixo
			where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
			group by identificador, geometria
		),
		pontos as (select identificador, geometria, array_agg(ST_Z(geom)) as pontos_arr from aux group by identificador, geometria),
		teste as (select identificador, geometria, pontos_arr, (pontos_arr = validation.sort_desc(pontos_arr) or pontos_arr = validation.sort_asc(pontos_arr)) as comparacao from pontos),
		bad as (
			select coalesce(sum(validation.re4_5_2_insert(identificador, pontos_arr, geometria)), 0) as n
			from teste where not comparacao)
	select bad.n into count_bad from bad;

	count_good := count_all - count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_5_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_5_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re4_4_1_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	half double precision;
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	half := case when ndd = 1 then 0.5 else 2.5 end;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.curso_de_agua_area_re4_4_1 (LIKE {schema}.curso_de_agua_area INCLUDING ALL);

	if sect is null then
		delete from errors.curso_de_agua_area_re4_4_1;
	end if;

	with src as (
		select a.*, ST_IsEmpty(ST_Buffer(ST_Force2D(a.geometria), -half)) as is_narrow
		from {schema}.curso_de_agua_area a
		where (sect is null or ST_Intersects(a.geometria, sect)) and validation.owned_by(a.geometria, sect)
	),
	ins as (
		insert into errors.curso_de_agua_area_re4_4_1
		select a.*
		from {schema}.curso_de_agua_area a
		join src s on s.identificador = a.identificador
		where s.is_narrow
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from src)::int,
		(select count(*) from src where not is_narrow)::int,
		(select count(*) from src where is_narrow)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_4_1_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_4_1_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.re4_4_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	limiar double precision;
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	limiar := case when ndd = 1 then 1.0 else 5.0 end;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.curso_de_agua_eixo_re4_4_2 (LIKE {schema}.curso_de_agua_eixo INCLUDING ALL);

	if sect is null then
		delete from errors.curso_de_agua_eixo_re4_4_2;
	end if;

	with in_scope as (
		select e.identificador
		from {schema}.curso_de_agua_eixo e
		where (sect is null or ST_Intersects(e.geometria, sect)) and validation.owned_by(e.geometria, sect)
	),
	candidates as (
		select e.*
		from {schema}.curso_de_agua_eixo e
		where e.largura is not null
			and e.largura >= limiar
			and e.ficticio = false
			and (sect is null or ST_Intersects(e.geometria, sect)) and validation.owned_by(e.geometria, sect)
	),
	classified as (
		select c.*,
			(c.id_curso_de_agua_area is not null
			 or exists (
				select 1 from {schema}.curso_de_agua_area a
				where ST_Within(c.geometria, a.geometria)
			 )) as has_area
		from candidates c
	),
	ins as (
		insert into errors.curso_de_agua_eixo_re4_4_2
		select e.*
		from {schema}.curso_de_agua_eixo e
		join classified cl on cl.identificador = e.identificador
		where not cl.has_area
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from in_scope)::int,
		(select count(*) from classified where not has_area)::int
	into count_all, count_bad
	from (select count(*) from ins) as _force_ins;

	count_good := count_all - count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_4_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_4_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


CREATE OR REPLACE PROCEDURE validation.create_agua_lentica_2d()
LANGUAGE plpgsql
AS $$
BEGIN
	IF (SELECT count(*) FROM information_schema.tables
		WHERE table_schema = 'validation' AND table_name = 'agua_lentica_2d') > 0 THEN
		RAISE NOTICE 'A tabela validation.agua_lentica_2d já existe. Nada a fazer.';
		RETURN;
	END IF;

	CREATE UNLOGGED TABLE validation.agua_lentica_2d (
		identificador uuid,
		g2d geometry,
		npts integer
	);

	INSERT INTO validation.agua_lentica_2d (identificador, g2d, npts)
	SELECT a.identificador,
		ST_Force2D(a.geometria),
		ST_NPoints(a.geometria)
	FROM {schema}.agua_lentica a
	WHERE a.geometria IS NOT NULL;

	CREATE INDEX idx_agua_lentica_2d_g2d ON validation.agua_lentica_2d USING GIST (g2d);
	CREATE INDEX idx_agua_lentica_2d_id ON validation.agua_lentica_2d (identificador);
	ANALYZE validation.agua_lentica_2d;
END;
$$;

CREATE OR REPLACE PROCEDURE validation.create_curso_de_agua_area_2d()
LANGUAGE plpgsql
AS $$
BEGIN
	IF (SELECT count(*) FROM information_schema.tables
		WHERE table_schema = 'validation' AND table_name = 'curso_de_agua_area_2d') > 0 THEN
		RAISE NOTICE 'A tabela validation.curso_de_agua_area_2d já existe. Nada a fazer.';
		RETURN;
	END IF;

	CREATE UNLOGGED TABLE validation.curso_de_agua_area_2d (
		identificador uuid,
		g2d geometry,
		npts integer
	);

	INSERT INTO validation.curso_de_agua_area_2d (identificador, g2d, npts)
	SELECT a.identificador,
		ST_Force2D(a.geometria),
		ST_NPoints(a.geometria)
	FROM {schema}.curso_de_agua_area a
	WHERE a.geometria IS NOT NULL;

	CREATE INDEX idx_curso_de_agua_area_2d_g2d ON validation.curso_de_agua_area_2d USING GIST (g2d);
	CREATE INDEX idx_curso_de_agua_area_2d_id ON validation.curso_de_agua_area_2d (identificador);
	ANALYZE validation.curso_de_agua_area_2d;
END;
$$;

CREATE OR REPLACE PROCEDURE validation.create_curso_de_agua_eixo_extremos()
LANGUAGE plpgsql
AS $$
BEGIN
	IF (SELECT count(*) FROM information_schema.tables
		WHERE table_schema = 'validation' AND table_name = 'curso_de_agua_eixo_extremos') > 0 THEN
		RAISE NOTICE 'A tabela validation.curso_de_agua_eixo_extremos já existe. Nada a fazer.';
		RETURN;
	END IF;

	CREATE UNLOGGED TABLE validation.curso_de_agua_eixo_extremos (
		identificador uuid,
		geom geometry
	);

	INSERT INTO validation.curso_de_agua_eixo_extremos (identificador, geom)
	SELECT identificador, ST_Force2D(ST_StartPoint(geometria))
	FROM {schema}.curso_de_agua_eixo
	WHERE geometria IS NOT NULL
	UNION ALL
	SELECT identificador, ST_Force2D(ST_EndPoint(geometria))
	FROM {schema}.curso_de_agua_eixo
	WHERE geometria IS NOT NULL;

	DELETE FROM validation.curso_de_agua_eixo_extremos WHERE geom IS NULL;

	CREATE INDEX idx_curso_de_agua_eixo_extremos_geom
		ON validation.curso_de_agua_eixo_extremos USING GIST (geom);
	CREATE INDEX idx_curso_de_agua_eixo_extremos_id
		ON validation.curso_de_agua_eixo_extremos (identificador);
	CREATE INDEX idx_curso_de_agua_eixo_extremos_xy
		ON validation.curso_de_agua_eixo_extremos ((ST_X(geom)), (ST_Y(geom)));
	ANALYZE validation.curso_de_agua_eixo_extremos;
END;
$$;


CREATE OR REPLACE PROCEDURE validation.create_agua_water_idx(max_vertices integer DEFAULT 256)
LANGUAGE plpgsql
AS $$
BEGIN
	CALL validation.create_agua_lentica_2d();
	CALL validation.create_curso_de_agua_area_2d();

	IF (SELECT count(*) FROM information_schema.tables
		WHERE table_schema = 'validation' AND table_name = 'agua_water_idx') > 0 THEN
		RAISE NOTICE 'A tabela validation.agua_water_idx já existe. Nada a fazer.';
		RETURN;
	END IF;

	CREATE UNLOGGED TABLE validation.agua_water_idx (
		water_id uuid,
		kind text,
		npts integer,
		geom geometry
	);

	INSERT INTO validation.agua_water_idx (water_id, kind, npts, geom)
	SELECT l.identificador,
		'lentica'::text,
		l.npts,
		l.g2d
	FROM validation.agua_lentica_2d l
	WHERE l.npts < 500
	UNION ALL
	SELECT l.identificador,
		'lentica'::text,
		l.npts,
		s.geom
	FROM validation.agua_lentica_2d l
	CROSS JOIN LATERAL ST_Subdivide(l.g2d, max_vertices) AS s(geom)
	WHERE l.npts >= 500
	UNION ALL
	SELECT a.identificador,
		'area'::text,
		a.npts,
		a.g2d
	FROM validation.curso_de_agua_area_2d a
	WHERE a.npts < 500
	UNION ALL
	SELECT a.identificador,
		'area'::text,
		a.npts,
		s.geom
	FROM validation.curso_de_agua_area_2d a
	CROSS JOIN LATERAL ST_Subdivide(a.g2d, max_vertices) AS s(geom)
	WHERE a.npts >= 500;

	CREATE INDEX idx_agua_water_idx_geom ON validation.agua_water_idx USING GIST (geom);
	CREATE INDEX idx_agua_water_idx_id ON validation.agua_water_idx (water_id, kind);
	ANALYZE validation.agua_water_idx;
END;
$$;

CREATE OR REPLACE PROCEDURE validation.cap_temp_io_concurrency()
LANGUAGE plpgsql
AS $$
BEGIN
	IF current_setting('effective_io_concurrency')::int > 16 THEN
		EXECUTE 'SET LOCAL effective_io_concurrency = 16';
	END IF;
END;
$$;


create or replace function validation.re4_6_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.agua_lentica_re4_6 (LIKE {schema}.agua_lentica INCLUDING ALL);

	if sect is null then
		delete from errors.agua_lentica_re4_6;
	end if;

	CALL validation.cap_temp_io_concurrency();
	CALL validation.create_agua_lentica_2d();
	CALL validation.create_agua_water_idx(256);

	drop table if exists _re4_6_scope;

	create temp table _re4_6_scope on commit drop as
	select i.water_id as identificador
	from validation.agua_water_idx i
	join validation.agua_lentica_2d l on l.identificador = i.water_id
	join {schema}.curso_de_agua_eixo e
		on e.geometria is not null
		and e.geometria && i.geom
	where i.kind = 'lentica'
		and (sect is null or ST_Intersects(l.g2d, sect)) and validation.owned_by(l.g2d, sect)
		and ST_Length(ST_Intersection(ST_Force2D(e.geometria), i.geom)) > 0.01
	group by i.water_id;

	create index on _re4_6_scope (identificador);

	with through as (
		select s.identificador
		from _re4_6_scope s
		where exists (
			select 1
			from validation.agua_lentica_2d l
			join {schema}.curso_de_agua_eixo e
				on e.geometria && l.g2d
				and case
					when l.npts >= 500 then ST_Contains(l.g2d, ST_LineInterpolatePoint(ST_Force2D(e.geometria), 0.5))
					else ST_Within(ST_Force2D(e.geometria), l.g2d)
				end
			where l.identificador = s.identificador
		)
	),
	classified as (
		select s.identificador,
			(t.identificador is not null) as has_through
		from _re4_6_scope s
		left join through t on t.identificador = s.identificador
	),
	ins as (
		insert into errors.agua_lentica_re4_6
		select a.*
		from {schema}.agua_lentica a
		join classified cl on cl.identificador = a.identificador
		where not cl.has_through
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from classified)::int,
		(select count(*) from classified where has_through)::int,
		(select count(*) from classified where not has_through)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_6_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_6_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re4_7_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	desvio_3D numeric;
begin
	if ndd = 1 then
		select coalesce(_args->>'desvio_3D', '0.028')::numeric into desvio_3D;
	else
		select coalesce(_args->>'desvio_3D', '0.141')::numeric into desvio_3D;
	end if;

	CALL validation.cap_temp_io_concurrency();

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.curso_de_agua_eixo_re4_7 (LIKE {schema}.curso_de_agua_eixo INCLUDING ALL);
	ALTER TABLE errors.curso_de_agua_eixo_re4_7 ADD COLUMN IF NOT EXISTS entidade text;
	ALTER TABLE errors.curso_de_agua_eixo_re4_7 ADD COLUMN IF NOT EXISTS motivo text;
	ALTER TABLE errors.curso_de_agua_eixo_re4_7 DROP CONSTRAINT IF EXISTS curso_de_agua_eixo_pkey;
	ALTER TABLE errors.curso_de_agua_eixo_re4_7 DROP CONSTRAINT IF EXISTS curso_de_agua_eixo_re4_7_pkey;
	ALTER TABLE errors.curso_de_agua_eixo_re4_7 ADD CONSTRAINT curso_de_agua_eixo_re4_7_pkey PRIMARY KEY (identificador, entidade, motivo);

	if sect is null then
		delete from errors.curso_de_agua_eixo_re4_7;
	end if;

	CALL validation.create_agua_lentica_2d();
	CALL validation.create_curso_de_agua_area_2d();
	CALL validation.create_agua_water_idx(256);

	drop table if exists _re4_7_eixos;
	drop table if exists _re4_7_hits;
	drop table if exists _re4_7_agg;
	drop table if exists _re4_7_in_scope;
	drop table if exists _re4_7_geom_3d;

	create temp table _re4_7_eixos on commit drop as
	select e.identificador,
		e.id_agua_lentica,
		e.id_curso_de_agua_area,
		ST_Force2D(e.geometria) as g2d
	from {schema}.curso_de_agua_eixo e
	where e.geometria is not null
		and e.valor_posicao_vertical = '0'
		and (sect is null or ST_Intersects(e.geometria, sect)) and validation.owned_by(e.geometria, sect);

	create index on _re4_7_eixos using gist (g2d);
	create index on _re4_7_eixos (identificador);

	create temp table _re4_7_hits on commit drop as
	select e.identificador as eixo_id,
		e.id_agua_lentica,
		e.id_curso_de_agua_area,
		p.water_id,
		p.kind,
		p.interior,
		(p.is_covered and p.interior) as is_within
	from (
		select e.identificador,
			i.water_id,
			i.kind,
			bool_or(not ST_Touches(e.g2d, i.geom)) as interior,
			coalesce(ST_Length(ST_Difference(
				e.g2d,
				ST_UnaryUnion(ST_Collect(i.geom))
			)), 0) < 0.01 as is_covered
		from _re4_7_eixos e
		join validation.agua_water_idx i on ST_Intersects(e.g2d, i.geom)
		group by e.identificador, i.water_id, i.kind, e.g2d
	) p
	join _re4_7_eixos e on e.identificador = p.identificador;

	create index on _re4_7_hits (eixo_id);

	create temp table _re4_7_agg on commit drop as
	select h.eixo_id,
		bool_or(h.is_within) as within_some,
		bool_or(h.interior) as interior_hit,
		bool_or(h.kind = 'lentica' and h.is_within and h.id_agua_lentica is distinct from h.water_id) as uuid_lentica_bad,
		bool_or(h.kind = 'area' and h.is_within and h.id_curso_de_agua_area is distinct from h.water_id) as uuid_area_bad
	from _re4_7_hits h
	group by h.eixo_id;

	create index on _re4_7_agg (eixo_id);

	create temp table _re4_7_in_scope on commit drop as
	select a.eixo_id,
		(a.interior_hit and not a.within_some) as geom_bad,
		a.uuid_lentica_bad,
		a.uuid_area_bad
	from _re4_7_agg a
	where a.interior_hit or a.within_some;

	create temp table _re4_7_geom_3d on commit drop as
	select h.eixo_id,
		h.kind,
		h.water_id,
		coalesce(ST_3DDistance(x.geometria, w.geometria) <= desvio_3D, false) as hits_3d
	from _re4_7_in_scope s
	join _re4_7_hits h on h.eixo_id = s.eixo_id and h.interior
	join {schema}.curso_de_agua_eixo x on x.identificador = h.eixo_id
	left join lateral (
		select a.geometria
		from {schema}.curso_de_agua_area a
		where h.kind = 'area' and a.identificador = h.water_id
		union all
		select a.geometria
		from {schema}.agua_lentica a
		where h.kind = 'lentica' and a.identificador = h.water_id
	) w on true
	where s.geom_bad;

	update _re4_7_in_scope s
	set geom_bad = false
	where s.geom_bad
		and not exists (
			select 1 from _re4_7_geom_3d d
			where d.eixo_id = s.eixo_id and d.hits_3d
		);

	delete from _re4_7_in_scope s
	where exists (
			select 1 from _re4_7_geom_3d d where d.eixo_id = s.eixo_id
		)
		and not exists (
			select 1 from _re4_7_geom_3d d
			where d.eixo_id = s.eixo_id and d.hits_3d
		);

	with failures as (
		select s.eixo_id,
			case d.kind when 'lentica' then 'agua_lentica' else 'curso_de_agua_area' end as entidade,
			'não incluído'::text as motivo
		from _re4_7_in_scope s
		join (
			select distinct eixo_id, kind
			from _re4_7_geom_3d
			where hits_3d
		) d on d.eixo_id = s.eixo_id
		where s.geom_bad
		union all
		select s.eixo_id, 'agua_lentica', 'uuid'
		from _re4_7_in_scope s
		where s.uuid_lentica_bad
		union all
		select s.eixo_id, 'curso_de_agua_area', 'uuid'
		from _re4_7_in_scope s
		where s.uuid_area_bad
	),
	ins as (
		insert into errors.curso_de_agua_eixo_re4_7
		select e.*, f.entidade, f.motivo
		from {schema}.curso_de_agua_eixo e
		join failures f on f.eixo_id = e.identificador
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from _re4_7_in_scope)::int,
		(select count(*) from _re4_7_in_scope where not geom_bad and not uuid_lentica_bad and not uuid_area_bad)::int,
		(select count(*) from _re4_7_in_scope where geom_bad or uuid_lentica_bad or uuid_area_bad)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_7_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_7_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;

-- select * from validation.rg5_validation ();
create or replace function validation.rg5_validation () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text[];
begin
	tabelas = array['agua_lentica', 'curso_de_agua_area', 'margem', 'zona_humida', 'area_infra_trans_aereo', 'area_agricola_florestal_mato', 'areas_artificializadas'];

	for tabela in select unnest(tabelas)
	loop 
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where St_Contains(adt.geometria, t.geometria)', tabela) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where not St_Contains(adt.geometria, t.geometria)', tabela) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_5';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %1$s select t.* from {schema}.%2$I t, validation.area_trabalho_multi adt
				where not St_Contains(adt.geometria, t.geometria) on conflict ON constraint %3$s_pkey do nothing', tabela_erro, tabela, tabela || '_rg_5');
		end if;
	end loop;
	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg5_validation(sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text[];
begin
	tabelas = array['agua_lentica', 'curso_de_agua_area', 'margem', 'zona_humida', 'area_infra_trans_aereo', 'area_agricola_florestal_mato', 'areas_artificializadas'];

	for tabela in select unnest(tabelas)
	loop 
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where ST_Intersects(t.geometria, %L) and St_Contains(adt.geometria, t.geometria)', tabela, sect) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where ST_Intersects(t.geometria, %L) and not St_Contains(adt.geometria, t.geometria)', tabela, sect) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_5';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %1$s select t.* from {schema}.%2$I t, validation.area_trabalho_multi adt
				where ST_Intersects(t.geometria, %3$L) and not St_Contains(adt.geometria, t.geometria) on conflict ON constraint %4$s_pkey do nothing', tabela_erro, tabela, sect, tabela || '_rg_5');
		end if;
	end loop;
	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

-- select * from validation.rg5_validation ();
create or replace function validation.rg5_validation_v2 () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text[];
begin
	tabelas = array['agua_lentica', 'curso_de_agua_area', 'terreno_marginal', 'zona_humida', 'area_infra_trans_aereo', 'area_agricola_florestal_mato', 'areas_artificializadas'];

	for tabela in select unnest(tabelas)
	loop 
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where St_Contains(adt.geometria, t.geometria)', tabela) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where not St_Contains(adt.geometria, t.geometria)', tabela) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_5';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %1$s select t.* from {schema}.%2$I t, validation.area_trabalho_multi adt
				where not St_Contains(adt.geometria, t.geometria) on conflict ON constraint %3$s_pkey do nothing', tabela_erro, tabela, tabela || '_rg_5');
		end if;
	end loop;
	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg5_validation_v2(sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text[];
begin
	tabelas = array['agua_lentica', 'curso_de_agua_area', 'terreno_marginal', 'zona_humida', 'area_infra_trans_aereo', 'area_agricola_florestal_mato', 'areas_artificializadas'];

	for tabela in select unnest(tabelas)
	loop 
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where ST_Intersects(t.geometria, %2$L) and validation.owned_by(t.geometria, %2$L) and St_Contains(adt.geometria, t.geometria)', tabela, sect) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(t.*) from {schema}.%I t, validation.area_trabalho_multi adt
			where ST_Intersects(t.geometria, %2$L) and validation.owned_by(t.geometria, %2$L) and not St_Contains(adt.geometria, t.geometria)', tabela, sect) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_5';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %1$s where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela_erro, sect);
			execute format('insert into %1$s select t.* from {schema}.%2$I t, validation.area_trabalho_multi adt
				where ST_Intersects(t.geometria, %3$L) and validation.owned_by(t.geometria, %3$L) and not St_Contains(adt.geometria, t.geometria) on conflict ON constraint %4$s_pkey do nothing', tabela_erro, tabela, sect, tabela || '_rg_5');
		end if;
	end loop;
	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

-- select * from validation.rg6_validation ();
create or replace function validation.rg6_validation () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tabelas text;
begin
	tabelas := $q$select t.table_name from information_schema.tables t
		inner join information_schema.columns c on
			t.table_name = c.table_name and t.table_schema = c.table_schema
		where
			t.table_schema = '{schema}'
			and t.table_type= 'BASE TABLE'
			and c.table_schema = t.table_schema
			and c.column_name = 'nome'
			and LEFT(t.table_name, 1) != '_'$q$;
	RAISE NOTICE '------------------------------------------------------------------------------';
	RAISE NOTICE '%', tabelas;
	RAISE NOTICE '------------------------------------------------------------------------------';
	for tabela in execute tabelas
	loop
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I where nome is not null', tabela ) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(*) from {schema}.%I where nome is not null and validation.validcap_pt(nome)=true', tabela ) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(*) from {schema}.%I where nome is not null and validation.validcap_pt(nome)<>true', tabela ) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_6';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %s select * from {schema}.%I where nome is not null and validation.validcap_pt(nome)<>true', tabela_erro, tabela);
		end if;
	end loop;
return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

-- select * from validation.rg7_validation ();
create or replace function validation.rg7_validation () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	coluna text;
	tabela_erro text;
	tabelas text;
begin
	tabelas := $q$select t.table_name, c.column_name from information_schema.tables t
		inner join information_schema.columns c on
			t.table_name = c.table_name and t.table_schema = c.table_schema
		where
			t.table_schema = '{schema}'
			and t.table_type= 'BASE TABLE'
			and c.table_schema = t.table_schema
			and (c.column_name = 'nome' or c.column_name = 'nome_alternativo' or c.column_name = 'nome_proprietario' or c.column_name = 'nome_produtor')
			and LEFT(t.table_name, 1) != '_'
			and t.table_name <> 'via_rodov'$q$;
	RAISE NOTICE '------------------------------------------------------------------------------';
	RAISE NOTICE '%', tabelas;
	RAISE NOTICE '------------------------------------------------------------------------------';
	for tabela, coluna in execute tabelas
	loop 
		RAISE NOTICE '-------------------------- table % -------------------------------------------------', tabela;
		execute format('select count(*) from {schema}.%I where %s is not null', tabela, coluna) INTO all_aux;
		RAISE NOTICE 'All is % for table %', all_aux, tabela;
		count_all := count_all + all_aux;
	
		execute format('select count(*) from {schema}.%1$I where %2$s is not null and validation.valid_noabbr(%2$s)=true', tabela, coluna) INTO good_aux;
		RAISE NOTICE 'Good is % for table %', good_aux, tabela;
		count_good := count_good + good_aux;
	
		execute format('select count(*) from {schema}.%1$I where %2$s is not null and validation.valid_noabbr(%2$s)<>true', tabela, coluna) INTO bad_aux;
		RAISE NOTICE 'Bad is % for table %', bad_aux, tabela;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_rg_7';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('insert into %s select * from {schema}.%I where validation.valid_noabbr(%s)<>true', tabela_erro, tabela, coluna);
		end if;
	end loop;
return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


drop function if exists validation.descontinuidades_quadrantes(text);
drop function if exists validation.descontinuidades_quadrantes(text, geometry);

create or replace function validation.descontinuidades_quadrantes (entidade text, limite double precision) returns table (p1_id uuid, p2_id uuid, dist_p1_p2 double precision, p1_endpoint_geom geometry) as $$
begin
	return query execute format('WITH p AS (
		SELECT  {schema}.%1$I.identificador AS id, {schema}.st_startpoint(%1$I.geometria) AS geom
			FROM {schema}.%1$I
		UNION
		SELECT  {schema}.%1$I.identificador, {schema}.st_endpoint(%1$I.geometria) AS geom
			FROM {schema}.%1$I
	), q AS (
		SELECT  p.id, p.geom, trunc(ST_X(p.geom)/100)::text || '','' || trunc(ST_Y(p.geom)/100)::text AS quad
			FROM p
	)
	SELECT p1.id AS p1_id, p2.id AS p2_id, st_3ddistance(p1.geom, p2.geom) AS dist_p1_p2,
	 st_setsrid((p1.geom)::geometry(PointZ), 3763) AS p1_endpoint_geom
		FROM (q p1
			JOIN q p2 ON p1.quad = p2.quad
			 AND (((st_3ddistance(p1.geom, p2.geom) <> (0)::double precision) AND (st_3ddistance(p1.geom, p2.geom) < (%2$s)::double precision)))
			 AND (
				p1.id < p2.id
				OR (
					p1.id = p2.id
					AND (ST_X(p1.geom), ST_Y(p1.geom), COALESCE(ST_Z(p1.geom), 0))
						< (ST_X(p2.geom), ST_Y(p2.geom), COALESCE(ST_Z(p2.geom), 0))
				)
			 )
		);', entidade, limite);
end;
$$ language plpgsql;

create or replace function validation.descontinuidades_quadrantes (entidade text, sect geometry, limite double precision) returns table (p1_id uuid, p2_id uuid, dist_p1_p2 double precision, p1_endpoint_geom geometry) as $$
begin
	return query execute format('WITH p AS (
		SELECT  {schema}.%1$I.identificador AS id, {schema}.st_startpoint(%1$I.geometria) AS geom
			FROM {schema}.%1$I
		UNION
		SELECT  {schema}.%1$I.identificador, {schema}.st_endpoint(%1$I.geometria) AS geom
			FROM {schema}.%1$I
	), q AS (
		SELECT  p.id, p.geom, trunc(ST_X(p.geom)/100)::text || '','' || trunc(ST_Y(p.geom)/100)::text AS quad
			FROM p
	)
	SELECT p1.id AS p1_id, p2.id AS p2_id, st_3ddistance(p1.geom, p2.geom) AS dist_p1_p2,
	 st_setsrid((p1.geom)::geometry(PointZ), 3763) AS p1_endpoint_geom
		FROM (q p1
			JOIN q p2 ON p1.quad = p2.quad
			 AND (((st_3ddistance(p1.geom, p2.geom) <> (0)::double precision) AND (st_3ddistance(p1.geom, p2.geom) < (%2$s)::double precision)))
			 AND (
				p1.id < p2.id
				OR (
					p1.id = p2.id
					AND (ST_X(p1.geom), ST_Y(p1.geom), COALESCE(ST_Z(p1.geom), 0))
						< (ST_X(p2.geom), ST_Y(p2.geom), COALESCE(ST_Z(p2.geom), 0))
				)
			 )
			 -- the pair is reported once, by the section that owns the first endpoint; the other endpoint may lie in any section
			 AND ST_Intersects(p1.geom, %3$L) AND validation.owned_by(p1.geom, %3$L)
		);', entidade, limite, sect);
end;
$$ language plpgsql;


drop function if exists validation.rg_3_validation();
drop function if exists validation.rg_3_validation(geometry);

create or replace function validation.rg_3_validation (limite double precision) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	bad_aux integer := 0;

	entidades text[] := ARRAY['seg_via_rodov', 'via_rodov_limite', 'seg_via_ferrea', 'curva_de_nivel', 'curso_de_agua_eixo'];
	tabela text;
	tabela_erro text;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	tabela_erro := 'errors.descontinuidades_rg_3';
	execute format('CREATE TABLE IF NOT exists %s (like validation.descontinuidades INCLUDING ALL)', tabela_erro);
	execute format('delete from %s', tabela_erro);

	foreach tabela in array entidades
	loop
		execute format('select count(*) from {schema}.%I', tabela) into all_aux;
		execute format(
			'with bad_rows AS (
				INSERT INTO %s (p1_id, p2_id, dist_p1_p2, geometria, entidade, motivo)
				SELECT p1_id, p2_id, dist_p1_p2, p1_endpoint_geom, %L,
					CASE WHEN p1_id = p2_id THEN ''linha quase fechada''
					     ELSE ''extremos quase coincidentes'' END
				FROM validation.descontinuidades_quadrantes(%L, %s)
				RETURNING 1
			)
			SELECT count(*) FROM bad_rows', tabela_erro, tabela, tabela, limite) into bad_aux;

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.rg_3_validation (sect geometry, limite double precision) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	bad_aux integer := 0;

	entidades text[] := ARRAY['seg_via_rodov', 'via_rodov_limite', 'seg_via_ferrea', 'curva_de_nivel', 'curso_de_agua_eixo'];
	tabela text;
	tabela_erro text;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	tabela_erro := 'errors.descontinuidades_rg_3';
	execute format('CREATE TABLE IF NOT exists %s (like validation.descontinuidades INCLUDING ALL)', tabela_erro);

	foreach tabela in array entidades
	loop
		execute format('select count(*) from {schema}.%I where ST_Intersects(geometria, %L) and validation.owned_by(geometria, %L)', tabela, sect, sect) into all_aux;
		execute format(
			'with bad_rows AS (
				INSERT INTO %s (p1_id, p2_id, dist_p1_p2, geometria, entidade, motivo)
				SELECT p1_id, p2_id, dist_p1_p2, p1_endpoint_geom, %L,
					CASE WHEN p1_id = p2_id THEN ''linha quase fechada''
					     ELSE ''extremos quase coincidentes'' END
				FROM validation.descontinuidades_quadrantes(%L, %L, %s)
				RETURNING 1
			)
			SELECT count(*) FROM bad_rows', tabela_erro, tabela, tabela, sect, limite) into bad_aux;

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.valid_simple () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer;
	bad_aux integer;

	tabela text;
	tabelas text;
	tabela_erro text;
begin
	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and (type = ''LINESTRING'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' and f_geometry_column = ''geometria''';
	for tabela in execute tabelas
	loop
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		count_all := count_all + all_aux;

		execute format('select count(*) from {schema}.%I where not st_issimple(geometria)', tabela) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('delete from %s', tabela_erro);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);

			execute format('insert into %s select t.*, ''not simple'' from {schema}.%I t where not st_issimple(geometria) ON CONFLICT (identificador) DO NOTHING', tabela_erro, tabela);
		end if;
	end loop;

	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and (type = ''POLYGON'' or type = ''MULTIPOLYGON'') and coord_dimension = 2 and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' and f_geometry_column = ''geometria''';
	for tabela in execute tabelas
	loop
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		count_all := count_all + all_aux;

		execute format('select count(*) from {schema}.%I where not st_isvalid(geometria)', tabela) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);

			execute format('delete from %s', tabela_erro);
			execute format('insert into %s select t.*, st_isvalidreason(geometria) from {schema}.%I t where not st_isvalid(geometria) ON CONFLICT (identificador) DO NOTHING', tabela_erro, tabela);
		end if;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.valid_simple (sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer;
	bad_aux integer;

	tabela text;
	tabelas text;
	tabela_erro text;
begin
	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and (type = ''LINESTRING'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' and f_geometry_column = ''geometria''';
	for tabela in execute tabelas
	loop
		execute format('select count(*) from {schema}.%I where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO all_aux;
		count_all := count_all + all_aux;

		execute format('select count(*) from {schema}.%I where not st_issimple(geometria) and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);

			execute format('insert into %s select t.*, ''not simple'' from {schema}.%I t where not st_issimple(geometria) and ST_Intersects(geometria, %3$L) and validation.owned_by(geometria, %3$L) ON CONFLICT (identificador) DO NOTHING', tabela_erro, tabela, sect);
		end if;
	end loop;

	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and (type = ''POLYGON'' or type = ''MULTIPOLYGON'') and coord_dimension = 2 and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_'' and f_geometry_column = ''geometria''';
	for tabela in execute tabelas
	loop
		execute format('select count(*) from {schema}.%I where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO all_aux;
		count_all := count_all + all_aux;

		execute format('select count(*) from {schema}.%I where not st_isvalid(geometria) and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			CREATE SCHEMA IF NOT EXISTS errors;
			-- table without indexes
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			-- raise notice '%', tbl;
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);

			execute format('insert into %s select t.*, st_isvalidreason(geometria) from {schema}.%I t where not st_isvalid(geometria) and ST_Intersects(geometria, %3$L) and validation.owned_by(geometria, %3$L) ON CONFLICT (identificador) DO NOTHING', tabela_erro, tabela, sect);
		end if;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.pq1_1_validation () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	bad_aux integer := 0;

	tabelas_2d text[];
	tabelas_3d text[];

	tabela text;
	tabela_erro text;
begin
	tabelas_2d = array['area_agricola_florestal_mato', 'area_infra_trans_aereo', 'area_infra_trans_ferrov',
	 'area_infra_trans_rodov', 'area_infra_trans_via_navegavel', 'area_trabalho', 'areas_artificializadas',
	 'barreira', 'cabo_electrico', 'conduta_de_agua', 'constru_linear', 'constru_polig', 'designacao_local',
	 'edificio', 'elem_assoc_agua', 'elem_assoc_eletricidade', 'elem_assoc_pgq', 'elem_assoc_telecomunicacoes',
	 'fronteira', 'infra_trans_aereo', 'infra_trans_ferrov', 'infra_trans_rodov', 'infra_trans_via_navegavel',
	 'margem', 'mob_urbano_sinal', 'oleoduto_gasoduto_subtancias_quimicas', 'ponto_interesse', 'seg_via_cabo',
	 'sinal_geodesico'];

	tabelas_3d = array['agua_lentica', 'curso_de_agua_area', 'curso_de_agua_eixo', 'no_hidrografico',
	 'curva_de_nivel', 'fronteira_terra_agua', 'linha_de_quebra', 'nascente', 'obra_arte',
	 'ponto_cotado', 'queda_de_agua', 'seg_via_ferrea', 'seg_via_rodov', 'via_rodov_limite', 'zona_humida'];

	CREATE SCHEMA IF NOT EXISTS errors;
	tabela := 'comissao';
	tabela_erro := 'errors.' || tabela || '_pq1_1';
	execute format('CREATE TABLE IF NOT exists %s (like validation.%I INCLUDING ALL)', tabela_erro, tabela);

	for tabela in select unnest(tabelas_2d)
	loop
		execute format('select count(*) from {schema}.%I', tabela) into all_aux;
		execute format('SELECT COUNT(*) FROM (SELECT ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ''%1$s'' as ft
			FROM %1$I GROUP BY geometria HAVING COUNT(*) > 1) as foo', tabela) into bad_aux;

		execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
		SELECT ''%1$s'', %2$s, %3$s, ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ST_Force3D(geometria)
			FROM %1$I GROUP BY geometria HAVING COUNT(*) > 1', tabela, all_aux, bad_aux, tabela_erro);

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	for tabela in select unnest(tabelas_3d)
	loop
		execute format('select count(*) from {schema}.%I', tabela) into all_aux;
		execute format('SELECT COUNT(*) FROM (SELECT ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ''%1$s'' as ft
			FROM {schema}.%1$I GROUP BY geometria HAVING COUNT(*) > 1) as foo', tabela) into bad_aux;

		execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
		SELECT ''%1$s'', %2$s, %3$s, ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, geometria
			FROM {schema}.%1$I GROUP BY geometria HAVING COUNT(*) > 1', tabela, all_aux, bad_aux, tabela_erro);

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	tabela := 'no_trans_rodov';
	execute format('select count(*) from {schema}.%I', tabela) into all_aux;
	execute format('SELECT COUNT(*) FROM (select geom, ids, ft from
		(SELECT ST_AsText(geometria) AS geom,
			array_agg(identificador) AS ids,
       		array_agg(valor_tipo_no_trans_rodov) AS valor,
       		''no_trans_rodov'' as ft
		FROM no_trans_rodov
		GROUP BY geom HAVING COUNT(*) > 1) sub
			where not((array_position(valor, ''4'') = 1 and array_position(valor, ''5'') = 2) or 
				(array_position(valor, ''5'') = 1 and array_position(valor, ''4'') = 2))) as foo') into bad_aux;

	execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
	SELECT ''%1$s'', %2$s, %3$s, geom, ids, geometria
		FROM (SELECT ST_AsText(geometria) AS geom,
       			array_agg(identificador) AS ids,
       			array_agg(valor_tipo_no_trans_rodov) AS valor,
       			''no_trans_rodov'' as ft,
				geometria
			FROM no_trans_rodov
			GROUP BY geom, geometria
			HAVING COUNT(*) > 1) sub
				where not((array_position(valor, ''4'') = 1 and array_position(valor, ''5'') = 2) or 
					(array_position(valor, ''5'') = 1 and array_position(valor, ''4'') = 2))', tabela, all_aux, bad_aux, tabela_erro);

	count_all := count_all + all_aux;
	count_bad := count_bad + bad_aux;

	tabela := 'no_trans_ferrov';
	execute format('select count(*) from {schema}.%I', tabela) into all_aux;
	execute format('SELECT COUNT(*) FROM (select geom, ids, ft from
		(SELECT ST_AsText(geometria) AS geom,
			array_agg(identificador) AS ids,
			array_agg(valor_tipo_no_trans_ferrov::text ORDER BY valor_tipo_no_trans_ferrov) AS valor,
			''no_trans_ferrov'' as ft
		FROM {schema}.no_trans_ferrov
		GROUP BY geom HAVING COUNT(*) > 1) sub
			where valor <> ARRAY[''4'', ''5'']) as foo') into bad_aux;

	execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
	SELECT ''%1$s'', %2$s, %3$s, geom, ids, geometria
		FROM (SELECT ST_AsText(geometria) AS geom,
				array_agg(identificador) AS ids,
				array_agg(valor_tipo_no_trans_ferrov::text ORDER BY valor_tipo_no_trans_ferrov) AS valor,
				''no_trans_ferrov'' as ft,
				geometria
			FROM {schema}.no_trans_ferrov
			GROUP BY geom, geometria
			HAVING COUNT(*) > 1) sub
				where valor <> ARRAY[''4'', ''5'']', tabela, all_aux, bad_aux, tabela_erro);

	count_all := count_all + all_aux;
	count_bad := count_bad + bad_aux;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.pq1_1_validation_v2 () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	bad_aux integer := 0;

	tabelas_2d text[];
	tabelas_3d text[];

	tabela text;
	tabela_erro text;
begin
	tabelas_2d = array['area_agricola_florestal_mato', 'area_infra_trans_aereo', 'area_infra_trans_ferrov',
	 'area_infra_trans_rodov', 'area_infra_trans_via_navegavel', 'area_trabalho', 'areas_artificializadas',
	 'barreira', 'cabo_electrico', 'conduta_de_agua', 'constru_linear', 'constru_polig', 'designacao_local',
	 'edificio', 'elem_assoc_agua', 'elem_assoc_eletricidade', 'elem_assoc_pgq', 'elem_assoc_telecomunicacoes',
	 'fronteira', 'infra_trans_aereo', 'infra_trans_ferrov', 'infra_trans_rodov', 'infra_trans_via_navegavel',
	 'terreno_marginal', 'mob_urbano_sinal', 'oleoduto_gasoduto_subtancias_quimicas', 'ponto_interesse', 'seg_via_cabo',
	 'constru_na_margem', 'numero_policia', 'sinal_geodesico'];

	tabelas_3d = array['agua_lentica', 'curso_de_agua_area', 'curso_de_agua_eixo', 'no_hidrografico',
	 'curva_de_nivel', 'fronteira_terra_agua', 'linha_de_quebra', 'nascente', 'obra_arte',
	 'ponto_cotado', 'queda_de_agua', 'seg_via_ferrea', 'seg_via_rodov', 'via_rodov_limite', 'zona_humida'];

	CREATE SCHEMA IF NOT EXISTS errors;
	tabela := 'comissao';
	tabela_erro := 'errors.' || tabela || '_pq1_1';
	execute format('CREATE TABLE IF NOT exists %s (like validation.%I INCLUDING ALL)', tabela_erro, tabela);

	for tabela in select unnest(tabelas_2d)
	loop
		execute format('select count(*) from {schema}.%I', tabela) into all_aux;
		execute format('SELECT COUNT(*) FROM (SELECT ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ''%1$s'' as ft
			FROM %1$I GROUP BY geometria HAVING COUNT(*) > 1) as foo', tabela) into bad_aux;

		execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
		SELECT ''%1$s'', %2$s, %3$s, ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ST_Force3D(geometria)
			FROM %1$I GROUP BY geometria HAVING COUNT(*) > 1', tabela, all_aux, bad_aux, tabela_erro);

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	for tabela in select unnest(tabelas_3d)
	loop
		execute format('select count(*) from {schema}.%I', tabela) into all_aux;
		execute format('SELECT COUNT(*) FROM (SELECT ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, ''%1$s'' as ft
			FROM {schema}.%1$I GROUP BY geometria HAVING COUNT(*) > 1) as foo', tabela) into bad_aux;

		execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
		SELECT ''%1$s'', %2$s, %3$s, ST_AsText(geometria) AS geom, array_agg(identificador) AS ids, geometria
			FROM {schema}.%1$I GROUP BY geometria HAVING COUNT(*) > 1', tabela, all_aux, bad_aux, tabela_erro);

		count_all := count_all + all_aux;
		count_bad := count_bad + bad_aux;
	end loop;

	tabela := 'no_trans_rodov';
	execute format('select count(*) from {schema}.%I', tabela) into all_aux;
	execute format('SELECT COUNT(*) FROM (select geom, ids, ft from
		(SELECT ST_AsText(geometria) AS geom,
			array_agg(identificador) AS ids,
       		array_agg(valor_tipo_no_trans_rodov) AS valor,
       		''no_trans_rodov'' as ft
		FROM no_trans_rodov
		GROUP BY geom HAVING COUNT(*) > 1) sub
			where not((array_position(valor, ''4'') = 1 and array_position(valor, ''5'') = 2) or 
				(array_position(valor, ''5'') = 1 and array_position(valor, ''4'') = 2))) as foo') into bad_aux;

	execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
	SELECT ''%1$s'', %2$s, %3$s, geom, ids, geometria
		FROM (SELECT ST_AsText(geometria) AS geom,
       			array_agg(identificador) AS ids,
       			array_agg(valor_tipo_no_trans_rodov) AS valor,
       			''no_trans_rodov'' as ft,
				geometria
			FROM no_trans_rodov
			GROUP BY geom, geometria
			HAVING COUNT(*) > 1) sub
				where not((array_position(valor, ''4'') = 1 and array_position(valor, ''5'') = 2) or 
					(array_position(valor, ''5'') = 1 and array_position(valor, ''4'') = 2))', tabela, all_aux, bad_aux, tabela_erro);

	count_all := count_all + all_aux;
	count_bad := count_bad + bad_aux;

	tabela := 'no_trans_ferrov';
	execute format('select count(*) from {schema}.%I', tabela) into all_aux;
	execute format('SELECT COUNT(*) FROM (select geom, ids, ft from
		(SELECT ST_AsText(geometria) AS geom,
			array_agg(identificador) AS ids,
			array_agg(valor_tipo_no_trans_ferrov::text ORDER BY valor_tipo_no_trans_ferrov) AS valor,
			''no_trans_ferrov'' as ft
		FROM {schema}.no_trans_ferrov
		GROUP BY geom HAVING COUNT(*) > 1) sub
			where valor <> ARRAY[''4'', ''5'']) as foo') into bad_aux;

	execute format('INSERT INTO %4$s (entidade, entidade_total, entidade_duplicados, geom, ids, geometria)
	SELECT ''%1$s'', %2$s, %3$s, geom, ids, geometria
		FROM (SELECT ST_AsText(geometria) AS geom,
				array_agg(identificador) AS ids,
				array_agg(valor_tipo_no_trans_ferrov::text ORDER BY valor_tipo_no_trans_ferrov) AS valor,
				''no_trans_ferrov'' as ft,
				geometria
			FROM {schema}.no_trans_ferrov
			GROUP BY geom, geometria
			HAVING COUNT(*) > 1) sub
				where valor <> ARRAY[''4'', ''5'']', tabela, all_aux, bad_aux, tabela_erro);

	count_all := count_all + all_aux;
	count_bad := count_bad + bad_aux;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.pq2_1_1_validation () returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	good_aux integer := 0;
	bad_aux integer := 0;

	rec_aux RECORD;

	tabela text;
	tabela_erro text;

	p1_id uuid;
	p2_id uuid;
	dist_p1_p2 numeric;
	p1_endpoint_geom geometry;
begin
	-- conformidade seg_via_rodov
	select count(*) from {schema}.seg_via_rodov into count_all;

	CREATE SCHEMA IF NOT EXISTS errors;
	tabela := 'conformidade';
	tabela_erro := 'errors.' || tabela || '_pq2_1_1';
	execute format('CREATE TABLE IF NOT exists %s (like validation.%I INCLUDING ALL)', tabela_erro, tabela);

	execute format('delete from %s', tabela_erro);
	execute format(
		'with bad_rows AS (
			INSERT INTO %s
			select identificador, ''seg_via_rodov'', ''valor_tipo_circulacao'', geometria from {schema}.seg_via_rodov where identificador not in (select seg_via_rodov_id from {schema}.lig_valor_tipo_circulacao_seg_via_rodov)
			RETURNING 1
		)
		SELECT count(*) FROM bad_rows', tabela_erro) into count_bad;

	-- conformidade equip_util_coletiva
	select count(*) from {schema}.equip_util_coletiva into all_aux;
	execute format(
		'with bad_rows AS (
			INSERT INTO %s
			select identificador, ''equip_util_coletiva'', ''valor_tipo_equipamento_coletivo'', NULL from {schema}.equip_util_coletiva where identificador not in (select equip_util_coletiva_id from {schema}.lig_valor_tipo_equipamento_coletivo_equip_util_coletiva)
			RETURNING 1
		)
		SELECT count(*) FROM bad_rows', tabela_erro) into bad_aux;

	count_all := count_all + all_aux;
	count_bad := count_bad + bad_aux;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.pq2_4_1_validation (nd1 boolean) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	good_aux integer := 0;
	bad_aux integer := 0;

	rec_aux RECORD;

	tabelas text;
	tabela text;
	tabela_erro text;

	cvalue double precision;
begin
	if nd1=true then
		select 0.2 into cvalue;
	else
		select 1 into cvalue;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;

	-- valid geometries (is_valid && is_simple)
	rec_aux := (select validation.valid_simple());
	count_all := count_all + rec_aux.total;
	count_bad := count_bad + rec_aux.bad;

	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and f_geometry_column=''geometria'' and (type = ''LINESTRING'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_''';

	for tabela in execute tabelas
	loop 
		execute format('select count(*) from {schema}.%I', tabela) INTO all_aux;
		count_all := count_all + all_aux;

		execute format(
			'select count(*) from {schema}.%1$I t, validation.area_trabalho_multi adt
			where st_3dlength(t.geometria) < %2$s
			and not ST_Intersects(t.geometria, ST_Boundary(adt.geometria))', tabela, cvalue) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);
			execute format(
				'insert into %1$s select t.*, ''min length'' from {schema}.%2$I t, validation.area_trabalho_multi adt
				where st_3dlength(t.geometria) < %3$s
				and not ST_Intersects(t.geometria, ST_Boundary(adt.geometria))
				on conflict (identificador) do nothing', tabela_erro, tabela, cvalue);
		end if;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.pq2_4_1_validation (nd1 boolean, sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	all_aux integer := 0;
	good_aux integer := 0;
	bad_aux integer := 0;

	rec_aux RECORD;

	tabelas text;
	tabela text;
	tabela_erro text;

	cvalue double precision;
begin
	if nd1=true then
		select 0.2 into cvalue;
	else
		select 1 into cvalue;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;

	-- valid geometries (is_valid && is_simple)
	rec_aux := (select validation.valid_simple(sect));
	count_all := count_all + rec_aux.total;
	count_bad := count_bad + rec_aux.bad;

	tabelas := 'select f_table_name, f_geometry_column from geometry_columns where f_table_schema = ''{schema}'' and f_geometry_column=''geometria'' and (type = ''LINESTRING'') and LEFT(f_table_name, 1) != ''_'' and LEFT(f_table_name, 3) != ''ls_''';

	for tabela in execute tabelas
	loop 
		execute format('select count(*) from {schema}.%I where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) INTO all_aux;
		count_all := count_all + all_aux;

		execute format(
			'select count(*) from {schema}.%1$I t, validation.area_trabalho_multi adt
			where st_3dlength(t.geometria) < %2$s
			and ST_Intersects(t.geometria, %3$L) and validation.owned_by(t.geometria, %3$L)
			and not ST_Intersects(t.geometria, ST_Boundary(adt.geometria))', tabela, cvalue, sect) INTO bad_aux;
		count_bad := count_bad + bad_aux;

		if bad_aux > 0 then
			tabela_erro := 'errors.' || tabela || '_pq2_4_1';
			execute format('CREATE TABLE IF NOT exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
			execute format('ALTER TABLE %s ADD COLUMN IF NOT EXISTS motivo TEXT NULL', tabela_erro);
			execute format(
				'insert into %1$s select t.*, ''min length'' from {schema}.%2$I t, validation.area_trabalho_multi adt
				where st_3dlength(t.geometria) < %3$s
				and ST_Intersects(t.geometria, %4$L) and validation.owned_by(t.geometria, %4$L)
				and not ST_Intersects(t.geometria, ST_Boundary(adt.geometria))
				on conflict (identificador) do nothing', tabela_erro, tabela, cvalue, sect);
		end if;
	end loop;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.pq2_4_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	count_all_nh integer := 0;
	count_bad_nh integer := 0;
	count_all_nf integer := 0;
	count_bad_nf integer := 0;
	count_all_nr integer := 0;
	count_bad_nr integer := 0;
	eps_at constant double precision := 0.1;
begin
	CALL validation.cap_temp_io_concurrency();

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.no_hidrografico_pq2_4_2 (like {schema}.no_hidrografico INCLUDING ALL);
	ALTER TABLE errors.no_hidrografico_pq2_4_2 ADD COLUMN IF NOT EXISTS motivo text;
	CREATE TABLE IF NOT EXISTS errors.no_trans_ferrov_pq2_4_2 (like {schema}.no_trans_ferrov INCLUDING ALL);
	ALTER TABLE errors.no_trans_ferrov_pq2_4_2 ADD COLUMN IF NOT EXISTS motivo text;
	CREATE TABLE IF NOT EXISTS errors.no_trans_rodov_pq2_4_2 (like {schema}.no_trans_rodov INCLUDING ALL);
	ALTER TABLE errors.no_trans_rodov_pq2_4_2 ADD COLUMN IF NOT EXISTS motivo text;

	if sect is null then
		delete from errors.no_hidrografico_pq2_4_2;
		delete from errors.no_trans_ferrov_pq2_4_2;
		delete from errors.no_trans_rodov_pq2_4_2;
	end if;

	CALL validation.create_curso_de_agua_eixo_extremos();

	drop table if exists _pq2_4_2_ids;
	drop table if exists _pq2_4_2_nodes;
	drop table if exists _pq2_4_2_fluxo;
	drop table if exists _pq2_4_2_deg2;
	drop table if exists _pq2_4_2_scoped_nh;
	drop table if exists _pq2_4_2_bad;
	drop table if exists _pq2_4_2_nf_extremos;
	drop table if exists _pq2_4_2_nf_ids;
	drop table if exists _pq2_4_2_nf_clu;
	drop table if exists _pq2_4_2_nf_nodes;
	drop table if exists _pq2_4_2_nf_deg2;
	drop table if exists _pq2_4_2_scoped_nf;
	drop table if exists _pq2_4_2_nf_raw;
	drop table if exists _pq2_4_2_nf_grp;
	drop table if exists _pq2_4_2_nf_bad;
	drop table if exists _pq2_4_2_nr_extremos;
	drop table if exists _pq2_4_2_nr_ids;
	drop table if exists _pq2_4_2_nr_clu;
	drop table if exists _pq2_4_2_nr_nodes;
	drop table if exists _pq2_4_2_nr_deg2;
	drop table if exists _pq2_4_2_scoped_nr;
	drop table if exists _pq2_4_2_nr_raw;
	drop table if exists _pq2_4_2_nr_grp;
	drop table if exists _pq2_4_2_nr_bad;

	-- =========================================================================
	-- Hydrography (curso_de_agua_eixo / no_hidrografico)
	-- =========================================================================
	create temp table _pq2_4_2_ids (
		identificador uuid primary key
	) on commit drop;

	insert into _pq2_4_2_ids
	select identificador
	from {schema}.curso_de_agua_eixo
	where sect is null or ST_Intersects(geometria, sect);

	if sect is not null then
		insert into _pq2_4_2_ids
		select distinct e.identificador
		from validation.curso_de_agua_eixo_extremos e
		where exists (
			select 1
			from validation.curso_de_agua_eixo_extremos seed
			inner join _pq2_4_2_ids s on s.identificador = seed.identificador
			where ST_X(e.geom) = ST_X(seed.geom)
			  and ST_Y(e.geom) = ST_Y(seed.geom)
		)
		on conflict do nothing;
	end if;

	create temp table _pq2_4_2_nodes on commit drop as
	select ST_X(e.geom) as x,
	       ST_Y(e.geom) as y,
	       count(distinct e.identificador) as degree,
	       (array_agg(e.geom))[1] as geom,
	       array_agg(distinct e.identificador) as ids
	from validation.curso_de_agua_eixo_extremos e
	inner join _pq2_4_2_ids w on w.identificador = e.identificador
	group by ST_X(e.geom), ST_Y(e.geom);

	create index on _pq2_4_2_nodes (x, y);

	create temp table _pq2_4_2_fluxo on commit drop as
	select case
		when ST_Dimension(ST_Force2D(geometria)) = 2 then ST_Force2D(ST_Boundary(geometria))
		else ST_Force2D(geometria)
	end as geom
	from {schema}.queda_de_agua
	where geometria is not null
	union all
	select ST_Force2D(ST_Boundary(geometria))
	from {schema}.zona_humida
	where geometria is not null
	union all
	select case
		when ST_Dimension(ST_Force2D(geometria)) = 2 then ST_Force2D(ST_Boundary(geometria))
		else ST_Force2D(geometria)
	end
	from {schema}.barreira
	where geometria is not null;

	delete from _pq2_4_2_fluxo where geom is null;
	create index on _pq2_4_2_fluxo using gist (geom);

	create temp table _pq2_4_2_deg2 on commit drop as
	select d.x,
	       d.y,
	       d.geom,
	       not (
	           a.nome is not distinct from b.nome and
	           a.delimitacao_conhecida is not distinct from b.delimitacao_conhecida and
	           a.ficticio is not distinct from b.ficticio and
	           a.largura is not distinct from b.largura and
	           a.id_hidrografico is not distinct from b.id_hidrografico and
	           a.id_curso_de_agua_area is not distinct from b.id_curso_de_agua_area and
	           a.ordem_hidrologica is not distinct from b.ordem_hidrologica and
	           a.origem_natural is not distinct from b.origem_natural and
	           a.valor_curso_de_agua is not distinct from b.valor_curso_de_agua and
	           a.valor_persistencia_hidrologica is not distinct from b.valor_persistencia_hidrologica and
	           a.valor_posicao_vertical is not distinct from b.valor_posicao_vertical
	       ) as attr_break,
	       exists (
	           select 1 from _pq2_4_2_fluxo f
	           where ST_DWithin(d.geom, f.geom, 0)
	       ) as near_fluxo
	from _pq2_4_2_nodes d
	inner join {schema}.curso_de_agua_eixo a on a.identificador = d.ids[1]
	inner join {schema}.curso_de_agua_eixo b on b.identificador = d.ids[2]
	where d.degree = 2;

	create index on _pq2_4_2_deg2 (x, y);

	create temp table _pq2_4_2_scoped_nh on commit drop as
	select n.identificador,
	       n.valor_tipo_no_hidrografico,
	       n.geometria,
	       ST_X(ST_Force2D(n.geometria)) as x,
	       ST_Y(ST_Force2D(n.geometria)) as y,
	       count(*) over (partition by ST_X(ST_Force2D(n.geometria)), ST_Y(ST_Force2D(n.geometria))) as n_at_pt
	from {schema}.no_hidrografico n
	where (sect is null or ST_Intersects(n.geometria, sect)) and validation.owned_by(n.geometria, sect);

	create index on _pq2_4_2_scoped_nh (x, y);

	create temp table _pq2_4_2_bad (
		identificador uuid,
		motivo text
	) on commit drop;

	-- Check 1: Pseudo-nó at attribute alteration
	insert into _pq2_4_2_bad (identificador, motivo)
	select nh.identificador, 'classificacao errada ou no duplicado'
	from _pq2_4_2_scoped_nh nh
	inner join _pq2_4_2_deg2 d on d.x = nh.x and d.y = nh.y
	where d.attr_break
	  and not d.near_fluxo
	  and not (nh.n_at_pt = 1 and nh.valor_tipo_no_hidrografico in ('4', '5', '6'));

	-- Check 2: Início / Fim only at extremidade
	insert into _pq2_4_2_bad (identificador, motivo)
	select nh.identificador, 'inicio/fim fora da extremidade'
	from _pq2_4_2_scoped_nh nh
	inner join _pq2_4_2_nodes v on v.x = nh.x and v.y = nh.y
	where nh.valor_tipo_no_hidrografico in ('1', '2')
	  and v.degree <> 1;

	-- Check 3: Limite do trabalho on AT boundary
	insert into _pq2_4_2_bad (identificador, motivo)
	select nh.identificador, 'limite do trabalho fora do limite da AT'
	from _pq2_4_2_scoped_nh nh
	where nh.valor_tipo_no_hidrografico = '8'
	  and not exists (
	      select 1
	      from validation.area_trabalho_multi adt
	      where ST_DWithin(ST_Boundary(adt.geometria), ST_Force2D(nh.geometria), eps_at)
	  );

	insert into errors.no_hidrografico_pq2_4_2
	select n.*, b.motivo
	from {schema}.no_hidrografico n
	inner join (
		select distinct on (identificador) identificador, motivo
		from _pq2_4_2_bad
		order by identificador, motivo
	) b on b.identificador = n.identificador
	on conflict (identificador) do nothing;

	select count(*)::int from _pq2_4_2_scoped_nh into count_all_nh;
	select count(distinct identificador)::int from _pq2_4_2_bad into count_bad_nh;

	-- =========================================================================
	-- Railway (seg_via_ferrea / no_trans_ferrov)
	-- =========================================================================
	create temp table _pq2_4_2_nf_extremos on commit drop as
	select identificador,
	       valor_posicao_vertical_transportes as zpos,
	       ST_X(ST_Force2D(ST_StartPoint(geometria))) as x,
	       ST_Y(ST_Force2D(ST_StartPoint(geometria))) as y,
	       ST_Z(ST_StartPoint(geometria)) as z
	from {schema}.seg_via_ferrea
	where geometria is not null
	union all
	select identificador,
	       valor_posicao_vertical_transportes,
	       ST_X(ST_Force2D(ST_EndPoint(geometria))),
	       ST_Y(ST_Force2D(ST_EndPoint(geometria))),
	       ST_Z(ST_EndPoint(geometria))
	from {schema}.seg_via_ferrea
	where geometria is not null;

	create index on _pq2_4_2_nf_extremos (identificador);
	create index on _pq2_4_2_nf_extremos (x, y);

	create temp table _pq2_4_2_nf_ids (
		identificador uuid primary key
	) on commit drop;

	insert into _pq2_4_2_nf_ids
	select identificador
	from {schema}.seg_via_ferrea
	where sect is null or ST_Intersects(geometria, sect);

	if sect is not null then
		insert into _pq2_4_2_nf_ids
		select distinct e.identificador
		from _pq2_4_2_nf_extremos e
		where exists (
			select 1
			from _pq2_4_2_nf_extremos seed
			inner join _pq2_4_2_nf_ids s on s.identificador = seed.identificador
			where e.x = seed.x
			  and e.y = seed.y
		)
		on conflict do nothing;
	end if;

	-- Cluster endpoints that share XY and whose Z differs by at most eps_at.
	create temp table _pq2_4_2_nf_clu on commit drop as
	with scoped as (
		select e.*
		from _pq2_4_2_nf_extremos e
		inner join _pq2_4_2_nf_ids w on w.identificador = e.identificador
	),
	ordered as (
		select s.*,
		       row_number() over (partition by x, y order by z, identificador) as rn
		from scoped s
	),
	marked as (
		select o.*,
		       case
		         when rn = 1 then 1
		         when z - lag(z) over (partition by x, y order by z, identificador) > eps_at then 1
		         else 0
		       end as new_grp
		from ordered o
	)
	select identificador, zpos, x, y, z,
	       sum(new_grp) over (partition by x, y order by z, identificador) as zgrp
	from marked;

	create index on _pq2_4_2_nf_clu (x, y);

	create temp table _pq2_4_2_nf_nodes on commit drop as
	select e.x,
	       e.y,
	       e.zgrp,
	       avg(e.z) as z,
	       count(*) as degree,
	       array_agg(distinct e.identificador) as ids
	from _pq2_4_2_nf_clu e
	group by e.x, e.y, e.zgrp;

	create index on _pq2_4_2_nf_nodes (x, y);

	create temp table _pq2_4_2_nf_deg2 on commit drop as
	select d.x,
	       d.y,
	       d.zgrp,
	       not (
	           a.eletrific is not distinct from b.eletrific and
	           a.gestao is not distinct from b.gestao and
	           a.velocidade_max is not distinct from b.velocidade_max and
	           a.valor_categoria_bitola is not distinct from b.valor_categoria_bitola and
	           a.valor_estado_linha_ferrea is not distinct from b.valor_estado_linha_ferrea and
	           a.valor_posicao_vertical_transportes is not distinct from b.valor_posicao_vertical_transportes and
	           a.valor_tipo_linha_ferrea is not distinct from b.valor_tipo_linha_ferrea and
	           a.valor_tipo_troco_via_ferrea is not distinct from b.valor_tipo_troco_via_ferrea and
	           a.valor_via_ferrea is not distinct from b.valor_via_ferrea and
	           a.jurisdicao is not distinct from b.jurisdicao
	       ) as attr_break
	from _pq2_4_2_nf_nodes d
	inner join {schema}.seg_via_ferrea a on a.identificador = d.ids[1]
	inner join {schema}.seg_via_ferrea b on b.identificador = d.ids[2]
	where d.degree = 2;

	create index on _pq2_4_2_nf_deg2 (x, y, zgrp);

	create temp table _pq2_4_2_nf_raw on commit drop as
	select n.identificador,
	       n.valor_tipo_no_trans_ferrov,
	       n.geometria,
	       ST_X(ST_Force2D(n.geometria)) as x,
	       ST_Y(ST_Force2D(n.geometria)) as y,
	       ST_Z(n.geometria) as z
	from {schema}.no_trans_ferrov n
	where (sect is null or ST_Intersects(n.geometria, sect)) and validation.owned_by(n.geometria, sect);

	create index on _pq2_4_2_nf_raw (x, y);

	-- Assign each node to the 3D junction group with the closest Z
	create temp table _pq2_4_2_nf_grp on commit drop as
	select distinct on (r.identificador)
	       r.identificador,
	       g.zgrp,
	       g.degree
	from _pq2_4_2_nf_raw r
	inner join _pq2_4_2_nf_nodes g on g.x = r.x and g.y = r.y
	order by r.identificador, abs(g.z - r.z);

	create temp table _pq2_4_2_scoped_nf on commit drop as
	select r.identificador,
	       r.valor_tipo_no_trans_ferrov,
	       r.geometria,
	       r.x,
	       r.y,
	       g.zgrp,
	       coalesce(g.degree, 0) as degree,
	       count(*) over (partition by r.x, r.y, g.zgrp) as n_at_pt
	from _pq2_4_2_nf_raw r
	left join _pq2_4_2_nf_grp g on g.identificador = r.identificador;

	create index on _pq2_4_2_scoped_nf (x, y);

	create temp table _pq2_4_2_nf_bad (
		identificador uuid,
		motivo text
	) on commit drop;

	-- Check 1: Pseudo-nó at attribute alteration (except Paragem '5')
	insert into _pq2_4_2_nf_bad (identificador, motivo)
	select nf.identificador, 'classificacao errada ou no duplicado'
	from _pq2_4_2_scoped_nf nf
	inner join _pq2_4_2_nf_deg2 d on d.x = nf.x and d.y = nf.y and d.zgrp = nf.zgrp
	where d.attr_break
	  and not (nf.n_at_pt = 1 and nf.valor_tipo_no_trans_ferrov in ('2', '3', '5'));

	-- Check 2: Fim da via ferroviária ('4') only at extremidade
	insert into _pq2_4_2_nf_bad (identificador, motivo)
	select nf.identificador, 'fim da via fora da extremidade'
	from _pq2_4_2_scoped_nf nf
	where nf.valor_tipo_no_trans_ferrov = '4'
	  and nf.zgrp is not null
	  and nf.degree <> 1;

	-- Check 3: Limite do trabalho ('7') only on AT boundary
	insert into _pq2_4_2_nf_bad (identificador, motivo)
	select nf.identificador, 'limite do trabalho fora do limite da AT'
	from _pq2_4_2_scoped_nf nf
	where nf.valor_tipo_no_trans_ferrov = '7'
	  and not exists (
	      select 1
	      from validation.area_trabalho_multi adt
	      where ST_DWithin(ST_Boundary(adt.geometria), ST_Force2D(nf.geometria), eps_at)
	  );

	-- Check 4: Passagem de nível ('2') on Funcional ('5') railway requires coincident road Passagem de nível ('2')
	insert into _pq2_4_2_nf_bad (identificador, motivo)
	select nf.identificador, 'passagem de nivel sem no rodoviario coincidente'
	from _pq2_4_2_scoped_nf nf
	where nf.valor_tipo_no_trans_ferrov = '2'
	  and exists (
	      select 1
	      from {schema}.seg_via_ferrea svf
	      where svf.valor_estado_linha_ferrea = '5'
	        and svf.geometria && nf.geometria
	        and ST_Intersects(ST_Force2D(svf.geometria), ST_Force2D(nf.geometria))
	  )
	  and not exists (
	      select 1
	      from {schema}.no_trans_rodov nr
	      where nr.valor_tipo_no_trans_rodov = '2'
	        and nr.geometria && nf.geometria
	        and ST_X(ST_Force2D(nr.geometria)) = nf.x
	        and ST_Y(ST_Force2D(nr.geometria)) = nf.y
	  );

	insert into errors.no_trans_ferrov_pq2_4_2
	select n.*, b.motivo
	from {schema}.no_trans_ferrov n
	inner join (
		select distinct on (identificador) identificador, motivo
		from _pq2_4_2_nf_bad
		order by identificador, motivo
	) b on b.identificador = n.identificador
	on conflict (identificador) do nothing;

	select count(*)::int from _pq2_4_2_scoped_nf into count_all_nf;
	select count(distinct identificador)::int from _pq2_4_2_nf_bad into count_bad_nf;

	-- =========================================================================
	-- Road (seg_via_rodov / no_trans_rodov)
	-- =========================================================================
	create temp table _pq2_4_2_nr_extremos on commit drop as
	select identificador,
	       valor_posicao_vertical_transportes as zpos,
	       ST_X(ST_Force2D(ST_StartPoint(geometria))) as x,
	       ST_Y(ST_Force2D(ST_StartPoint(geometria))) as y,
	       ST_Z(ST_StartPoint(geometria)) as z
	from {schema}.seg_via_rodov
	where geometria is not null
	union all
	select identificador,
	       valor_posicao_vertical_transportes,
	       ST_X(ST_Force2D(ST_EndPoint(geometria))),
	       ST_Y(ST_Force2D(ST_EndPoint(geometria))),
	       ST_Z(ST_EndPoint(geometria))
	from {schema}.seg_via_rodov
	where geometria is not null;

	create index on _pq2_4_2_nr_extremos (identificador);
	create index on _pq2_4_2_nr_extremos (x, y);

	create temp table _pq2_4_2_nr_ids (
		identificador uuid primary key
	) on commit drop;

	insert into _pq2_4_2_nr_ids
	select identificador
	from {schema}.seg_via_rodov
	where sect is null or ST_Intersects(geometria, sect);

	if sect is not null then
		insert into _pq2_4_2_nr_ids
		select distinct e.identificador
		from _pq2_4_2_nr_extremos e
		where exists (
			select 1
			from _pq2_4_2_nr_extremos seed
			inner join _pq2_4_2_nr_ids s on s.identificador = seed.identificador
			where e.x = seed.x
			  and e.y = seed.y
		)
		on conflict do nothing;
	end if;

	-- Cluster endpoints that share XY and whose Z differs by at most eps_at.
	create temp table _pq2_4_2_nr_clu on commit drop as
	with scoped as (
		select e.*
		from _pq2_4_2_nr_extremos e
		inner join _pq2_4_2_nr_ids w on w.identificador = e.identificador
	),
	ordered as (
		select s.*,
		       row_number() over (partition by x, y order by z, identificador) as rn
		from scoped s
	),
	marked as (
		select o.*,
		       case
		         when rn = 1 then 1
		         when z - lag(z) over (partition by x, y order by z, identificador) > eps_at then 1
		         else 0
		       end as new_grp
		from ordered o
	)
	select identificador, zpos, x, y, z,
	       sum(new_grp) over (partition by x, y order by z, identificador) as zgrp
	from marked;

	create index on _pq2_4_2_nr_clu (x, y);

	create temp table _pq2_4_2_nr_nodes on commit drop as
	select e.x,
	       e.y,
	       e.zgrp,
	       avg(e.z) as z,
	       count(*) as degree,
	       array_agg(distinct e.identificador) as ids
	from _pq2_4_2_nr_clu e
	group by e.x, e.y, e.zgrp;

	create index on _pq2_4_2_nr_nodes (x, y);

	create temp table _pq2_4_2_nr_deg2 on commit drop as
	select d.x,
	       d.y,
	       d.zgrp,
	       not (
	           a.gestao is not distinct from b.gestao and
	           a.largura_via_rodov is not distinct from b.largura_via_rodov and
	           a.multipla_faixa_rodagem is not distinct from b.multipla_faixa_rodagem and
	           a.num_vias_transito is not distinct from b.num_vias_transito and
	           a.pavimentado is not distinct from b.pavimentado and
	           a.velocidade_max is not distinct from b.velocidade_max and
	           a.jurisdicao is not distinct from b.jurisdicao and
	           a.valor_caract_fisica_rodov is not distinct from b.valor_caract_fisica_rodov and
	           a.valor_estado_via_rodov is not distinct from b.valor_estado_via_rodov and
	           a.valor_posicao_vertical_transportes is not distinct from b.valor_posicao_vertical_transportes and
	           a.valor_restricao_acesso is not distinct from b.valor_restricao_acesso and
	           a.valor_sentido is not distinct from b.valor_sentido and
	           a.valor_tipo_troco_rodoviario is not distinct from b.valor_tipo_troco_rodoviario
	       ) as attr_break
	from _pq2_4_2_nr_nodes d
	inner join {schema}.seg_via_rodov a on a.identificador = d.ids[1]
	inner join {schema}.seg_via_rodov b on b.identificador = d.ids[2]
	where d.degree = 2;

	create index on _pq2_4_2_nr_deg2 (x, y, zgrp);

	create temp table _pq2_4_2_nr_raw on commit drop as
	select n.identificador,
	       n.valor_tipo_no_trans_rodov,
	       n.geometria,
	       ST_X(ST_Force2D(n.geometria)) as x,
	       ST_Y(ST_Force2D(n.geometria)) as y,
	       ST_Z(n.geometria) as z
	from {schema}.no_trans_rodov n
	where (sect is null or ST_Intersects(n.geometria, sect)) and validation.owned_by(n.geometria, sect);

	create index on _pq2_4_2_nr_raw (x, y);

	-- Assign each node to the 3D junction group with the closest Z
	create temp table _pq2_4_2_nr_grp on commit drop as
	select distinct on (r.identificador)
	       r.identificador,
	       g.zgrp,
	       g.degree
	from _pq2_4_2_nr_raw r
	inner join _pq2_4_2_nr_nodes g on g.x = r.x and g.y = r.y
	order by r.identificador, abs(g.z - r.z);

	create temp table _pq2_4_2_scoped_nr on commit drop as
	select r.identificador,
	       r.valor_tipo_no_trans_rodov,
	       r.geometria,
	       r.x,
	       r.y,
	       g.zgrp,
	       coalesce(g.degree, 0) as degree,
	       count(*) over (partition by r.x, r.y, g.zgrp) as n_at_pt
	from _pq2_4_2_nr_raw r
	left join _pq2_4_2_nr_grp g on g.identificador = r.identificador;

	create index on _pq2_4_2_scoped_nr (x, y);

	create temp table _pq2_4_2_nr_bad (
		identificador uuid,
		motivo text
	) on commit drop;

	-- Check 1: Pseudo-nó at attribute alteration (except Infraestrutura '5')
	insert into _pq2_4_2_nr_bad (identificador, motivo)
	select nr.identificador, 'classificacao errada ou no duplicado'
	from _pq2_4_2_scoped_nr nr
	inner join _pq2_4_2_nr_deg2 d on d.x = nr.x and d.y = nr.y and d.zgrp = nr.zgrp
	where d.attr_break
	  and not (nr.n_at_pt = 1 and nr.valor_tipo_no_trans_rodov in ('2', '3', '5'));

	-- Check 2: Fim da via rodoviária ('4') only at extremidade
	insert into _pq2_4_2_nr_bad (identificador, motivo)
	select nr.identificador, 'fim da via fora da extremidade'
	from _pq2_4_2_scoped_nr nr
	where nr.valor_tipo_no_trans_rodov = '4'
	  and nr.zgrp is not null
	  and nr.degree <> 1;

	-- Check 3: Limite do trabalho ('7') only on AT boundary
	insert into _pq2_4_2_nr_bad (identificador, motivo)
	select nr.identificador, 'limite do trabalho fora do limite da AT'
	from _pq2_4_2_scoped_nr nr
	where nr.valor_tipo_no_trans_rodov = '7'
	  and not exists (
	      select 1
	      from validation.area_trabalho_multi adt
	      where ST_DWithin(ST_Boundary(adt.geometria), ST_Force2D(nr.geometria), eps_at)
	  );

	-- Check 4: Passagem de nível ('2') on Funcional ('5') railway requires coincident rail Passagem de nível ('2')
	insert into _pq2_4_2_nr_bad (identificador, motivo)
	select nr.identificador, 'passagem de nivel sem no ferroviario coincidente'
	from _pq2_4_2_scoped_nr nr
	where nr.valor_tipo_no_trans_rodov = '2'
	  and exists (
	      select 1
	      from {schema}.seg_via_ferrea svf
	      where svf.valor_estado_linha_ferrea = '5'
	        and svf.geometria && nr.geometria
	        and ST_Intersects(ST_Force2D(svf.geometria), ST_Force2D(nr.geometria))
	  )
	  and not exists (
	      select 1
	      from {schema}.no_trans_ferrov nf
	      where nf.valor_tipo_no_trans_ferrov = '2'
	        and nf.geometria && nr.geometria
	        and ST_X(ST_Force2D(nf.geometria)) = nr.x
	        and ST_Y(ST_Force2D(nf.geometria)) = nr.y
	  );

	insert into errors.no_trans_rodov_pq2_4_2
	select n.*, b.motivo
	from {schema}.no_trans_rodov n
	inner join (
		select distinct on (identificador) identificador, motivo
		from _pq2_4_2_nr_bad
		order by identificador, motivo
	) b on b.identificador = n.identificador
	on conflict (identificador) do nothing;

	select count(*)::int from _pq2_4_2_scoped_nr into count_all_nr;
	select count(distinct identificador)::int from _pq2_4_2_nr_bad into count_bad_nr;

	count_all := count_all_nh + count_all_nf + count_all_nr;
	count_bad := count_bad_nh + count_bad_nf + count_bad_nr;
	count_good := count_all - count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.pq2_4_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.pq2_4_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.rg_min_area (rg text, tabela text, minv int) returns table (total int, good int, bad int) as $$
declare 
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	tabela_erro text;
begin
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON''', tabela) into count_all;
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) >= %s', tabela, minv) into count_good;
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s', tabela, minv) into count_bad;

	if count_bad > 0 then
		create schema if not exists errors;
		-- table without indexes
		tabela_erro := 'errors.' || tabela || '_' || rg;
		-- raise notice '%', tbl;
		execute format('create table if not exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
		execute format('delete from %s', tabela_erro);
		execute format('insert into %s select * from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and st_area(geometria) < %s', tabela_erro, tabela, minv);
	end if;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.rg_min_area (rg text, tabela text, minv int, sect geometry) returns table (total int, good int, bad int) as $$
declare 
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	tabela_erro text;
begin
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela, sect) into count_all;
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L) and st_area(geometria) >= %3$s', tabela, sect, minv) into count_good;
	execute format('select count(*) from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L) and st_area(geometria) < %3$s', tabela, sect, minv) into count_bad;

	if count_bad > 0 then
		create schema if not exists errors;
		-- table without indexes
		tabela_erro := 'errors.' || tabela || '_' || rg;
		-- raise notice '%', tbl;
		execute format('create table if not exists %s (like {schema}.%I INCLUDING ALL)', tabela_erro, tabela);
		execute format('delete from %1$s where ST_Intersects(geometria, %2$L) and validation.owned_by(geometria, %2$L)', tabela_erro, sect);
		execute format('insert into %s select * from {schema}.%I where geometrytype(geometria) = ''POLYGON'' and ST_Intersects(geometria, %3$L) and validation.owned_by(geometria, %3$L) and st_area(geometria) < %4$s', tabela_erro, tabela, sect, minv);
	end if;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re7_8_validation (minv int, tipos text[], sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.areas_artificializadas_re7_8 (LIKE {schema}.areas_artificializadas INCLUDING ALL);

	if sect is null then
		delete from errors.areas_artificializadas_re7_8;
	end if;

	with src as (
		select aa.*, (ST_Area(aa.geometria) < minv) as is_small
		from {schema}.areas_artificializadas aa
		where geometrytype(aa.geometria) = 'POLYGON'
		  and aa.valor_areas_artificializadas = '7'
		  and exists (
			select 1
			from {schema}.lig_valor_tipo_equipamento_coletivo_equip_util_coletiva lig
			where lig.equip_util_coletiva_id = aa.equip_util_coletiva_id
			  and lig.valor_tipo_equipamento_coletivo_id = any(tipos)
		  )
		  and (sect is null or ST_Intersects(aa.geometria, sect)) and validation.owned_by(aa.geometria, sect)
	),
	ins as (
		insert into errors.areas_artificializadas_re7_8
		select aa.*
		from {schema}.areas_artificializadas aa
		join src s on s.identificador = aa.identificador
		where s.is_small
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from src)::int,
		(select count(*) from src where not is_small)::int,
		(select count(*) from src where is_small)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re7_8_validation (minv int, tipos text[]) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re7_8_validation(minv, tipos, null::geometry);
end;
$$ language plpgsql;


create or replace function validation.re7_9_validation (sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	eps_area constant double precision := 0.01;
	eps_len constant double precision := 0.1;
	has_margem boolean := false;
	has_terreno_marginal boolean := false;
begin
	CALL validation.cap_temp_io_concurrency();

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.areas_artificializadas_re7_9 (LIKE {schema}.areas_artificializadas INCLUDING ALL);
	ALTER TABLE errors.areas_artificializadas_re7_9 ADD COLUMN IF NOT EXISTS motivo text;
	ALTER TABLE errors.areas_artificializadas_re7_9 DROP CONSTRAINT IF EXISTS areas_artificializadas_pkey;
	ALTER TABLE errors.areas_artificializadas_re7_9 DROP CONSTRAINT IF EXISTS areas_artificializadas_re7_9_pkey;

	CREATE TABLE IF NOT EXISTS errors.seg_via_rodov_re7_9 (LIKE {schema}.seg_via_rodov INCLUDING ALL);

	if sect is null then
		delete from errors.areas_artificializadas_re7_9;
		delete from errors.seg_via_rodov_re7_9;
	end if;

	ALTER TABLE errors.areas_artificializadas_re7_9
		ADD CONSTRAINT areas_artificializadas_re7_9_pkey PRIMARY KEY (identificador, motivo);

	select exists (
		select 1 from information_schema.tables
		where table_schema = '{schema}' and table_name = 'margem'
	) into has_margem;

	select exists (
		select 1 from information_schema.tables
		where table_schema = '{schema}' and table_name = 'terreno_marginal'
	) into has_terreno_marginal;

	drop table if exists _re7_9_aa;
	create temp table _re7_9_aa on commit drop as
	select aa.identificador,
		ST_Force2D(aa.geometria) as g2d,
		aa.equip_util_coletiva_id,
		aa.inst_producao_id,
		aa.inst_gestao_ambiental_id
	from {schema}.areas_artificializadas aa
	where aa.geometria is not null
		and geometrytype(aa.geometria) in ('POLYGON', 'MULTIPOLYGON')
		and (sect is null or ST_Intersects(aa.geometria, sect)) and validation.owned_by(aa.geometria, sect);

	create index on _re7_9_aa using gist (g2d);

	drop table if exists _re7_9_fail_aa;
	create temp table _re7_9_fail_aa (
		aa_id uuid not null,
		motivo text not null,
		primary key (aa_id, motivo)
	) on commit drop;

	-- Coincidência total com equipamentos edifício (uma linha por AA)
	insert into _re7_9_fail_aa (aa_id, motivo)
	select distinct a.identificador, 'coincidente_outro_tema'
	from _re7_9_aa a
	where (
		a.equip_util_coletiva_id is not null
		and exists (
			select 1
			from {schema}.lig_equip_util_coletiva_edificio lig
			join {schema}.edificio e on e.identificador = lig.edificio_id
			where lig.equip_util_coletiva_id = a.equip_util_coletiva_id
				and e.geometria is not null
				and ST_Equals(a.g2d, ST_Force2D(e.geometria))
		)
	) or (
		a.inst_producao_id is not null
		and exists (
			select 1 from {schema}.edificio e
			where e.inst_producao_id = a.inst_producao_id
				and e.geometria is not null
				and ST_Equals(a.g2d, ST_Force2D(e.geometria))
		)
	) or (
		a.inst_gestao_ambiental_id is not null
		and exists (
			select 1 from {schema}.edificio e
			where e.inst_gestao_ambiental_id = a.inst_gestao_ambiental_id
				and e.geometria is not null
				and ST_Equals(a.g2d, ST_Force2D(e.geometria))
		)
	)
	on conflict do nothing;

	-- Sobreposição entre áreas artificializadas (uma linha por AA envolvida)
	insert into _re7_9_fail_aa (aa_id, motivo)
	select a1.identificador, 'sobreposicao'
	from _re7_9_aa a1
	where exists (
		select 1
		from {schema}.areas_artificializadas a2
		where a2.identificador <> a1.identificador
			and a2.geometria is not null
			and geometrytype(a2.geometria) in ('POLYGON', 'MULTIPOLYGON')
			and a2.geometria && a1.g2d
			and ST_Area(ST_Intersection(a1.g2d, ST_Force2D(a2.geometria))) > eps_area
	)
	on conflict do nothing;

	-- Interseção de área com polígonos de hidrografia (tabelas conforme versão do modelo)
	drop table if exists _re7_9_hydro;
	create temp table _re7_9_hydro (
		entidade text not null,
		identificador uuid not null,
		g2d geometry not null
	) on commit drop;

	insert into _re7_9_hydro (entidade, identificador, g2d)
	select 'agua_lentica', h.identificador, ST_Force2D(h.geometria)
	from {schema}.agua_lentica h
	where h.geometria is not null;

	insert into _re7_9_hydro (entidade, identificador, g2d)
	select 'curso_de_agua_area', h.identificador, ST_Force2D(h.geometria)
	from {schema}.curso_de_agua_area h
	where h.geometria is not null;

	if has_margem then
		insert into _re7_9_hydro (entidade, identificador, g2d)
		select 'margem', h.identificador, ST_Force2D(h.geometria)
		from {schema}.margem h
		where h.geometria is not null;
	end if;

	insert into _re7_9_hydro (entidade, identificador, g2d)
	select 'zona_humida', h.identificador, ST_Force2D(h.geometria)
	from {schema}.zona_humida h
	where h.geometria is not null;

	if has_terreno_marginal then
		insert into _re7_9_hydro (entidade, identificador, g2d)
		select 'terreno_marginal', h.identificador, ST_Force2D(h.geometria)
		from {schema}.terreno_marginal h
		where h.geometria is not null;
	end if;

	create index on _re7_9_hydro using gist (g2d);

	insert into _re7_9_fail_aa (aa_id, motivo)
	select distinct a.identificador, 'nao_recortada_hidro'
	from _re7_9_aa a
	join _re7_9_hydro h on a.g2d && h.g2d and ST_Intersects(a.g2d, h.g2d)
	where ST_Area(ST_Intersection(a.g2d, h.g2d)) > eps_area
	on conflict do nothing;

	-- Recorte por vias rodoviárias
	drop table if exists _re7_9_lim;
	create temp table _re7_9_lim on commit drop as
	select distinct l.identificador,
		ST_Force2D(l.geometria) as g2d
	from {schema}.via_rodov_limite l
	join {schema}.lig_segviarodov_viarodovlimite lig on lig.via_rodov_limite_id = l.identificador
	join {schema}.seg_via_rodov s on s.identificador = lig.seg_via_rodov_id
	where l.geometria is not null
		and s.valor_posicao_vertical_transportes = '0'
		and s.valor_tipo_troco_rodoviario is distinct from '4'
	union
	select l.identificador,
		ST_Force2D(l.geometria) as g2d
	from {schema}.via_rodov_limite l
	where l.geometria is not null
		and not exists (
			select 1
			from {schema}.lig_segviarodov_viarodovlimite lig
			where lig.via_rodov_limite_id = l.identificador
		);

	create index on _re7_9_lim using gist (g2d);

	insert into _re7_9_fail_aa (aa_id, motivo)
	select distinct a.identificador, 'nao_recortada_via'
	from _re7_9_aa a
	join _re7_9_lim l on a.g2d && l.g2d and ST_Intersects(a.g2d, l.g2d)
	where ST_Length(ST_Intersection(l.g2d, a.g2d)) > eps_len
		and (
			ST_Length(ST_Intersection(l.g2d, a.g2d))
			- coalesce(ST_Length(ST_Intersection(l.g2d, ST_Boundary(a.g2d))), 0)
		) > eps_len
	on conflict do nothing;

	drop table if exists _re7_9_seg;
	create temp table _re7_9_seg on commit drop as
	select s.identificador,
		s.valor_tipo_troco_rodoviario,
		ST_Force2D(s.geometria) as g2d
	from {schema}.seg_via_rodov s
	where s.geometria is not null
		and s.valor_posicao_vertical_transportes = '0';

	create index on _re7_9_seg using gist (g2d);

	-- Eixos no interior da AA
	drop table if exists _re7_9_seg_interior;
	create temp table _re7_9_seg_interior on commit drop as
	select a.identificador as aa_id,
		s.identificador as seg_id,
		s.valor_tipo_troco_rodoviario
	from _re7_9_aa a
	join _re7_9_seg s on a.g2d && s.g2d and ST_Contains(a.g2d, s.g2d)
	where ST_Length(s.g2d) > eps_len;

	create index on _re7_9_seg_interior (aa_id);
	create index on _re7_9_seg_interior (seg_id);

	with ins_seg as (
		insert into errors.seg_via_rodov_re7_9
		select s.*
		from {schema}.seg_via_rodov s
		join _re7_9_seg_interior si on si.seg_id = s.identificador
		where si.valor_tipo_troco_rodoviario is distinct from '4'
		on conflict do nothing
		returning 1
	),
	ins_aa as (
		insert into errors.areas_artificializadas_re7_9
		select aa.*, f.motivo
		from {schema}.areas_artificializadas aa
		join _re7_9_fail_aa f on f.aa_id = aa.identificador
		on conflict do nothing
		returning 1
	)
	select
		(select count(*)::int from _re7_9_aa)
		+ (select count(distinct seg_id)::int from _re7_9_seg_interior),
		(select count(distinct aa_id)::int from _re7_9_fail_aa)
		+ (select count(*)::int from ins_seg)
	into count_all, count_bad
	from (select count(*) from ins_aa) as _force_ins;

	count_good := count_all - count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re7_9_validation (_args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re7_9_validation(null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re7_10_validation (sect geometry, minv int) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	eps_area constant double precision := 0.01;
	has_margem boolean := false;
	has_terreno_marginal boolean := false;
begin
	CALL validation.cap_temp_io_concurrency();

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.area_agricola_florestal_mato_re7_10 (
		LIKE {schema}.area_agricola_florestal_mato INCLUDING ALL
	);
	ALTER TABLE errors.area_agricola_florestal_mato_re7_10 ADD COLUMN IF NOT EXISTS motivo text;
	ALTER TABLE errors.area_agricola_florestal_mato_re7_10
		DROP CONSTRAINT IF EXISTS area_agricola_florestal_mato_pkey;
	ALTER TABLE errors.area_agricola_florestal_mato_re7_10
		DROP CONSTRAINT IF EXISTS area_agricola_florestal_mato_re7_10_pkey;

	if sect is null then
		delete from errors.area_agricola_florestal_mato_re7_10;
	end if;

	ALTER TABLE errors.area_agricola_florestal_mato_re7_10
		ADD CONSTRAINT area_agricola_florestal_mato_re7_10_pkey PRIMARY KEY (identificador, motivo);

	select exists (
		select 1 from information_schema.tables
		where table_schema = '{schema}' and table_name = 'margem'
	) into has_margem;

	select exists (
		select 1 from information_schema.tables
		where table_schema = '{schema}' and table_name = 'terreno_marginal'
	) into has_terreno_marginal;

	drop table if exists _re7_10_afm;
	create temp table _re7_10_afm on commit drop as
	select
		afm.identificador,
		afm.valor_areas_agricolas_florestais_matos as valor,
		(d).path as part_path,
		ST_Force2D((d).geom) as g2d
	from {schema}.area_agricola_florestal_mato afm,
		lateral ST_Dump(afm.geometria) as d
	where afm.geometria is not null
		and geometrytype((d).geom) in ('POLYGON', 'MULTIPOLYGON')
		and (sect is null or ST_Intersects(afm.geometria, sect)) and validation.owned_by(afm.geometria, sect);

	create index on _re7_10_afm (valor);
	create index on _re7_10_afm using gist (g2d);

	drop table if exists _re7_10_aa;
	create temp table _re7_10_aa on commit drop as
	select ST_Force2D(aa.geometria) as g2d
	from {schema}.areas_artificializadas aa
	where aa.geometria is not null
		and geometrytype(aa.geometria) in ('POLYGON', 'MULTIPOLYGON');

	create index on _re7_10_aa using gist (g2d);

	drop table if exists _re7_10_hydro;
	create temp table _re7_10_hydro (
		g2d geometry not null
	) on commit drop;

	insert into _re7_10_hydro (g2d)
	select ST_Force2D(h.geometria)
	from {schema}.agua_lentica h
	where h.geometria is not null;

	insert into _re7_10_hydro (g2d)
	select ST_Force2D(h.geometria)
	from {schema}.curso_de_agua_area h
	where h.geometria is not null;

	if has_margem then
		insert into _re7_10_hydro (g2d)
		select ST_Force2D(h.geometria)
		from {schema}.margem h
		where h.geometria is not null;
	end if;

	insert into _re7_10_hydro (g2d)
	select ST_Force2D(h.geometria)
	from {schema}.zona_humida h
	where h.geometria is not null;

	if has_terreno_marginal then
		insert into _re7_10_hydro (g2d)
		select ST_Force2D(h.geometria)
		from {schema}.terreno_marginal h
		where h.geometria is not null;
	end if;

	create index on _re7_10_hydro using gist (g2d);

	drop table if exists _re7_10_lim;
	create temp table _re7_10_lim on commit drop as
	select ST_Force2D(l.geometria) as g2d
	from {schema}.via_rodov_limite l
	where l.geometria is not null;

	create index on _re7_10_lim using gist (g2d);

	drop table if exists _re7_10_fail;
	create temp table _re7_10_fail (
		afm_id uuid not null,
		motivo text not null,
		primary key (afm_id, motivo)
	) on commit drop;

	-- Mesma classificação: toque ou sobreposição entre partes distintas (vários objetos ou MULTIPOLYGON)
	insert into _re7_10_fail (afm_id, motivo)
	select distinct ids.afm_id, 'nao_continua'
	from (
		select a1.identificador as afm_id
		from _re7_10_afm a1
		join _re7_10_afm a2
			on a1.valor is not distinct from a2.valor
			and a1.g2d && a2.g2d
			and (a1.identificador, a1.part_path) is distinct from (a2.identificador, a2.part_path)
			and (a1.identificador::text || a1.part_path::text)
				< (a2.identificador::text || a2.part_path::text)
		where ST_Touches(a1.g2d, a2.g2d)
			or ST_Area(ST_Intersection(a1.g2d, a2.g2d)) > eps_area
		union
		select a2.identificador as afm_id
		from _re7_10_afm a1
		join _re7_10_afm a2
			on a1.valor is not distinct from a2.valor
			and a1.g2d && a2.g2d
			and (a1.identificador, a1.part_path) is distinct from (a2.identificador, a2.part_path)
			and (a1.identificador::text || a1.part_path::text)
				< (a2.identificador::text || a2.part_path::text)
		where ST_Touches(a1.g2d, a2.g2d)
			or ST_Area(ST_Intersection(a1.g2d, a2.g2d)) > eps_area
	) ids
	on conflict do nothing;

	-- Buracos interiores com área inferior ao mínimo RE7.1 sem justificação admissível
	-- (ST_DumpRings devolve cada anel como POLYGON; path {0} exterior, {1..} interiores)
	insert into _re7_10_fail (afm_id, motivo)
	select distinct p.identificador, 'buraco_nao_admitido'
	from _re7_10_afm p,
		lateral ST_DumpRings(p.g2d) as dr
	where (dr).path[1] > 0
		and ST_Area((dr).geom) < minv
		and not exists (
			select 1 from _re7_10_aa x
			where x.g2d && (dr).geom and ST_Intersects(x.g2d, (dr).geom)
		)
		and not exists (
			select 1 from _re7_10_hydro h
			where h.g2d && (dr).geom and ST_Intersects(h.g2d, (dr).geom)
		)
		and not exists (
			select 1 from _re7_10_lim l
			where l.g2d && (dr).geom and ST_Intersects(l.g2d, (dr).geom)
		)
	on conflict do nothing;

	with ins_afm as (
		insert into errors.area_agricola_florestal_mato_re7_10
		select afm.*, f.motivo
		from {schema}.area_agricola_florestal_mato afm
		join _re7_10_fail f on f.afm_id = afm.identificador
		on conflict do nothing
		returning 1
	)
	select
		(select count(distinct identificador)::int from _re7_10_afm),
		(select count(distinct identificador)::int from _re7_10_afm a where not exists (
			select 1 from _re7_10_fail f where f.afm_id = a.identificador
		)),
		(select count(distinct identificador)::int from _re7_10_afm a where exists (
			select 1 from _re7_10_fail f where f.afm_id = a.identificador
		))::int
	into count_all, count_good, count_bad
	from (select count(*) from ins_afm) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re7_10_validation (minv int) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re7_10_validation(null::geometry, minv);
end;
$$ language plpgsql;

-- RG4.2: Z coherence of line endpoints vs XY-coincident nodes.
-- kind: hidro | rodov | ferrov. sect NULL = whole dataset; otherwise one section.
create or replace function validation.rg4_2_validation (ndd integer, kind text, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all int := 0;
	count_good int := 0;
	count_bad int := 0;
	desvio_3D numeric := 0;
	tabela_linha text;
	tabela_no text;
	codigo text;
	tbl_erro text;
begin
	-- if ndd = 1 then
	-- 	select coalesce(_args->>'desvio_3D', '0.028')::numeric into desvio_3D;
	-- else
	-- 	select coalesce(_args->>'desvio_3D', '0.141')::numeric into desvio_3D;
	-- end if;

	case kind
		when 'hidro' then
			tabela_linha := 'curso_de_agua_eixo';
			tabela_no := 'no_hidrografico';
			codigo := 'rg_4_2_1';
		when 'rodov' then
			tabela_linha := 'seg_via_rodov';
			tabela_no := 'no_trans_rodov';
			codigo := 'rg_4_2_2';
		when 'ferrov' then
			tabela_linha := 'seg_via_ferrea';
			tabela_no := 'no_trans_ferrov';
			codigo := 'rg_4_2_3';
		else
			raise exception 'rg4_2_validation: kind % desconhecido', kind;
	end case;

	tbl_erro := format('%I.%I', 'errors', 'intersecoes_3d_' || codigo);

	CREATE SCHEMA IF NOT EXISTS errors;

	execute format($ct$
		CREATE TABLE IF NOT EXISTS %s (
			LIKE validation.intersecoes_3d INCLUDING DEFAULTS,
			extremo text NOT NULL,
			PRIMARY KEY (id_1, extremo)
		)
	$ct$, tbl_erro);

	if sect is null then
		execute format('DELETE FROM %s', tbl_erro);
	else
		execute format('DELETE FROM %s WHERE ST_Intersects(geometria, $1) AND validation.owned_by(geometria, $1)', tbl_erro) using sect;
	end if;

	execute format($q$
		WITH endpoints AS (
			SELECT
				e.identificador AS id_linha,
				ep.extremo,
				ep.geom AS geometria
			FROM {schema}.%I e
			CROSS JOIN LATERAL (VALUES
				('start', ST_StartPoint(e.geometria)),
				('end',   ST_EndPoint(e.geometria))
			) AS ep(extremo, geom)
			WHERE ($2::geometry IS NULL OR ST_Intersects(ep.geom, $2)) AND validation.owned_by(ep.geom, $2)
		),
		ligacoes AS (
			SELECT
				ep.id_linha,
				ep.extremo,
				ep.geometria AS p_linha,
				n.identificador AS id_no,
				n.geometria AS p_no,
				abs(ST_Z(ep.geometria) - ST_Z(n.geometria)) AS delta_z
			FROM endpoints ep
			JOIN LATERAL (
				SELECT n.identificador, n.geometria
				FROM {schema}.%I n
				WHERE ST_DWithin(n.geometria, ep.geometria, 0)
				ORDER BY n.geometria <-> ep.geometria
				LIMIT 1
			) n ON true
		)
		INSERT INTO %s (
			id_1, id_2, tabela_1, tabela_2,
			geom_1, geom_2, geometria,
			p1_intersecao, p2_intersecao,
			delta_z, regra, extremo
		)
		SELECT
			id_linha, id_no, %L, %L,
			NULL, NULL, ST_Force3D(p_linha),
			p_linha, p_no,
			delta_z, %L, extremo
		FROM ligacoes
		WHERE delta_z > $1
		ON CONFLICT (id_1, extremo) DO NOTHING
	$q$, tabela_linha, tabela_no, tbl_erro, tabela_linha, tabela_no, codigo)
	USING desvio_3D, sect;

	execute format($q$
		WITH endpoints AS (
			SELECT
				e.identificador AS id_linha,
				ep.extremo,
				ep.geom AS geometria
			FROM {schema}.%I e
			CROSS JOIN LATERAL (VALUES
				('start', ST_StartPoint(e.geometria)),
				('end',   ST_EndPoint(e.geometria))
			) AS ep(extremo, geom)
			WHERE ($2::geometry IS NULL OR ST_Intersects(ep.geom, $2)) AND validation.owned_by(ep.geom, $2)
		),
		ligacoes AS (
			SELECT abs(ST_Z(ep.geometria) - ST_Z(n.geometria)) AS delta_z
			FROM endpoints ep
			JOIN LATERAL (
				SELECT n.geometria
				FROM {schema}.%I n
				WHERE ST_DWithin(n.geometria, ep.geometria, 0)
				ORDER BY n.geometria <-> ep.geometria
				LIMIT 1
			) n ON true
		)
		SELECT
			count(*)::int,
			count(*) FILTER (WHERE delta_z <= $1)::int,
			count(*) FILTER (WHERE delta_z > $1)::int
		FROM ligacoes
	$q$, tabela_linha, tabela_no)
	USING desvio_3D, sect
	INTO count_all, count_good, count_bad;

	return query select coalesce(count_all, 0), coalesce(count_good, 0), coalesce(count_bad, 0);
end;
$$ language plpgsql;

create or replace function validation.rg4_2_validation (ndd integer, kind text, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.rg4_2_validation(ndd, kind, NULL::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.rg4_3_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all int := 0;
	count_good int := 0;
	count_bad int := 0;
	res record;
	desvio_3D numeric;
	tolerancia numeric := 0.15;
begin
	if ndd=1 then
		select coalesce(_args->>'desvio_3D', '0.028')::numeric into desvio_3D;
		tolerancia = 0.018;
	else
		select coalesce(_args->>'desvio_3D', '0.141')::numeric into desvio_3D;
		tolerancia = 0.075;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.intersecoes_3d_rg_4_3_2 (like validation.intersecoes_3d INCLUDING ALL);

	delete from errors.intersecoes_3d_rg_4_3_2;

	CALL validation.create_curva_de_nivel_segmento(tolerancia, 256);

	WITH z_values AS (
		SELECT
			cn.identificador AS id_curva_de_nivel,
			ca.identificador AS id_curso_de_agua,
			ST_StartPoint(pt.geom) AS pt,
			cn.z_curva AS z_curva_de_nivel,
			ST_Z(ST_LineInterpolatePoint(
					ca.geometria,
					ST_LineLocatePoint(ST_Force2D(ca.geometria), ST_StartPoint(pt.geom))
				)) AS z_curso_de_agua
		FROM validation.curva_de_nivel_segmento cn
		JOIN {schema}.curso_de_agua_eixo ca
			ON ST_Intersects(cn.geom2d, ST_Force2D(ca.geometria))
		AND ca.valor_posicao_vertical = '0'	AND ca.delimitacao_conhecida AND NOT ca.ficticio
		CROSS JOIN LATERAL ST_Dump(ST_Intersection(cn.geom2d, ST_Force2D(ca.geometria))) AS pt
		WHERE NOT ST_IsEmpty(pt.geom)
	),
	bad_rows AS (
			INSERT INTO errors.intersecoes_3d_rg_4_3_2 
			select id_curva_de_nivel as id_1, id_curso_de_agua as id_2,
				'curva_de_nivel' as tabela_1, 'curso_de_agua_eixo' as tabela_2, 
				null as geom_1,
				null as geom_2,
				ST_Force3D(pt) AS geometria,
				null as p1_intersecao,
				null as p2_intersecao,
				abs(z_curva_de_nivel - z_curso_de_agua) AS delta_z,
				'rg_4_3_2' as regra
			from z_values where abs(z_curva_de_nivel - z_curso_de_agua) > desvio_3D	limit 100
			on conflict do nothing
			RETURNING 1
		)
	select -1 as total, -1 as good, count(*) as bad 
	from bad_rows into res;

	return query select res.total::int, res.good::int, res.bad::int;
end;
$$ language plpgsql;

create or replace function validation.rg4_3_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all int := 0;
	count_good int := 0;
	count_bad int := 0;
	res record;
	desvio_3D numeric;
	tolerancia numeric := 0.15;
begin
	if ndd=1 then
		select coalesce(_args->>'desvio_3D', '0.028')::numeric into desvio_3D;
		tolerancia = 0.018;
	else
		select coalesce(_args->>'desvio_3D', '0.141')::numeric into desvio_3D;
		tolerancia = 0.075;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.intersecoes_3d_rg_4_3_2 (like validation.intersecoes_3d INCLUDING ALL);

	if sect is null then
		delete from errors.intersecoes_3d_rg_4_3_2;
	else
		delete from errors.intersecoes_3d_rg_4_3_2
		where ST_Intersects(geometria, sect) and validation.owned_by(geometria, sect);
	end if;

	CALL validation.create_curva_de_nivel_segmento(tolerancia, 256);

	WITH z_values AS (
		SELECT
			cn.identificador AS id_curva_de_nivel,
			ca.identificador AS id_curso_de_agua,
			ST_StartPoint(pt.geom) AS pt,
			cn.z_curva AS z_curva_de_nivel,
			ST_Z(ST_LineInterpolatePoint(
					ca.geometria,
					ST_LineLocatePoint(ST_Force2D(ca.geometria), ST_StartPoint(pt.geom))
				)) AS z_curso_de_agua
		FROM validation.curva_de_nivel_segmento cn
		JOIN {schema}.curso_de_agua_eixo ca
			ON ST_Intersects(cn.geom2d, ST_Force2D(ca.geometria))
		AND ca.valor_posicao_vertical = '0'	AND ca.delimitacao_conhecida AND NOT ca.ficticio
		CROSS JOIN LATERAL ST_Dump(ST_Intersection(cn.geom2d, ST_Force2D(ca.geometria))) AS pt
		WHERE NOT ST_IsEmpty(pt.geom)
			and (sect is null or ST_Intersects(ST_StartPoint(pt.geom), sect))
			and validation.owned_by(ST_StartPoint(pt.geom), sect)
	),
	bad_rows AS (
			INSERT INTO errors.intersecoes_3d_rg_4_3_2 
			select id_curva_de_nivel as id_1, id_curso_de_agua as id_2,
				'curva_de_nivel' as tabela_1, 'curso_de_agua_eixo' as tabela_2, 
				null as geom_1,
				null as geom_2,
				ST_Force3D(pt) AS geometria,
				null as p1_intersecao,
				null as p2_intersecao,
				abs(z_curva_de_nivel - z_curso_de_agua) AS delta_z,
				'rg_4_3_2' as regra
			from z_values where abs(z_curva_de_nivel - z_curso_de_agua) > desvio_3D	limit 100
			on conflict do nothing
			RETURNING 1
		)
	select -1 as total, -1 as good, count(*) as bad 
	from bad_rows into res;

	return query select res.total::int, res.good::int, res.bad::int;
end;
$$ language plpgsql;

create or replace function validation.rg4_3_3_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all int := 0;
	count_good int := 0;
	count_bad int := 0;
	desvio_3D numeric;
begin
	if ndd = 1 then
		select coalesce(_args->>'desvio_3D', '0.028')::numeric into desvio_3D;
	else
		select coalesce(_args->>'desvio_3D', '0.141')::numeric into desvio_3D;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.intersecoes_3d_rg_4_3_3 (like validation.intersecoes_3d INCLUDING ALL);

	if sect is null then
		delete from errors.intersecoes_3d_rg_4_3_3;
	else
		delete from errors.intersecoes_3d_rg_4_3_3
		where ST_Intersects(geometria, sect) and validation.owned_by(geometria, sect);
	end if;

	WITH linhas1 as (
		select identificador, geometria, 'curva_de_nivel' as tabela
		from {schema}.curva_de_nivel
		where sect is null or ST_Intersects(geometria, sect)
	),
	linhas2 as (
		select identificador, geometria, valor_posicao_vertical, 'curso_de_agua_eixo' as tabela
		from {schema}.curso_de_agua_eixo
		where valor_posicao_vertical != '0' and delimitacao_conhecida and not ficticio
	),
	allintersections as (
		SELECT linhas1.tabela as tabela_1, linhas2.tabela as tabela_2,
			linhas1.identificador as id_1, linhas1.geometria as geom_1,
			linhas2.identificador as id_2, linhas2.geometria as geom_2,
			linhas2.valor_posicao_vertical,
			ST_DumpPoints( ST_Intersection(linhas1.geometria, linhas2.geometria) ) as dp
		FROM linhas1, linhas2
		where ST_Intersects(linhas1.geometria, linhas2.geometria)
	),
	confirmacoes as (
		select tabela_1, tabela_2, id_1, id_2, geom_1, geom_2, valor_posicao_vertical,
			ST_LineInterpolatePoint( geom_1, ST_LineLocatePoint(geom_1, (dp).geom)) as p1_intersecao,
			ST_LineInterpolatePoint( geom_2, ST_LineLocatePoint(geom_2, (dp).geom)) as p2_intersecao,
			(dp).geom as geometria
		from allintersections
	),
	verificar as (
		select id_1, id_2, tabela_1, tabela_2, geom_1, geom_2, geometria, p1_intersecao, p2_intersecao, valor_posicao_vertical,
			(st_z(p2_intersecao) - st_z(p1_intersecao)) as delta_z
		from confirmacoes
	),
	classificados as (
		select *,
			(
				(valor_posicao_vertical = '1' and -delta_z >= desvio_3D)
				or (valor_posicao_vertical = '-1' and delta_z >= desvio_3D)
			) as erro
		from verificar
		where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect)
	),
	inserted as (
		INSERT INTO errors.intersecoes_3d_rg_4_3_3 (
			id_1, id_2, tabela_1, tabela_2, geom_1, geom_2, geometria,
			p1_intersecao, p2_intersecao, delta_z, regra
		)
		SELECT id_1, id_2, tabela_1, tabela_2, geom_1, geom_2, geometria,
			p1_intersecao, p2_intersecao, delta_z, 'rg_4_3_3'
		FROM classificados
		WHERE erro is true
		ON CONFLICT DO NOTHING
		RETURNING 1
	)
	SELECT count(*)::int,
		count(*) FILTER (WHERE erro is not true)::int,
		count(*) FILTER (WHERE erro is true)::int
	FROM classificados
	WHERE (SELECT count(*) FROM inserted) >= 0
	INTO count_all, count_good, count_bad;

	return query select coalesce(count_all, 0), coalesce(count_good, 0), coalesce(count_bad, 0);
end;
$$ language plpgsql;

create or replace function validation.rg4_3_3_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.rg4_3_3_validation(ndd, NULL::geometry, _args);
end;
$$ language plpgsql;

create or replace function validation.re4_8_1_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.curso_de_agua_eixo_re_4_8_1 (like {schema}.curso_de_agua_eixo INCLUDING ALL);

	delete from errors.curso_de_agua_eixo_re_4_8_1;

	WITH intersections AS (
		SELECT 
			a.identificador,	
			BOOL_OR(
				a.identificador != b.identificador 
				AND NOT ST_Touches(a.geometria, b.geometria)
			) AS has_bad
		FROM {schema}.curso_de_agua_eixo a
		JOIN {schema}.curso_de_agua_eixo b 
			ON a.valor_posicao_vertical = b.valor_posicao_vertical
			AND ST_Intersects(a.geometria, b.geometria)
		WHERE a.identificador != b.identificador
		GROUP BY a.identificador
	),
	bad_rows AS (
		INSERT INTO errors.curso_de_agua_eixo_re_4_8_1
			select * from {schema}.curso_de_agua_eixo
				where identificador in (select identificador from intersections WHERE has_bad)
			on conflict do nothing
			RETURNING 1
	)
	SELECT 
		COUNT(*) AS total,
		COUNT(*) FILTER (WHERE NOT has_bad) AS good,
		COUNT(*) FILTER (WHERE has_bad) AS bad
	FROM intersections into count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_8_1_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.curso_de_agua_eixo_re_4_8_1 (like {schema}.curso_de_agua_eixo INCLUDING ALL);

	WITH intersections AS (
		SELECT 
			a.identificador,	
			BOOL_OR(
				a.identificador != b.identificador 
				AND NOT ST_Touches(a.geometria, b.geometria)
			) AS has_bad
		FROM {schema}.curso_de_agua_eixo a
		JOIN {schema}.curso_de_agua_eixo b 
			ON a.valor_posicao_vertical = b.valor_posicao_vertical
			AND ST_Intersects(a.geometria, b.geometria)
		WHERE ST_Intersects(a.geometria, sect) AND validation.owned_by(a.geometria, sect) AND a.identificador != b.identificador
		GROUP BY a.identificador
	),
	bad_rows AS (
		INSERT INTO errors.curso_de_agua_eixo_re_4_8_1
			select * from {schema}.curso_de_agua_eixo
				where identificador in (select identificador from intersections WHERE has_bad)
			on conflict do nothing
			RETURNING 1
	)
	SELECT 
		COUNT(*) AS total,
		COUNT(*) FILTER (WHERE NOT has_bad) AS good,
		COUNT(*) FILTER (WHERE has_bad) AS bad
	FROM intersections into count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re4_8_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CALL validation.cap_temp_io_concurrency();

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.curso_de_agua_eixo_re4_8_2 (like {schema}.curso_de_agua_eixo INCLUDING ALL);

	if sect is null then
		delete from errors.curso_de_agua_eixo_re4_8_2;
	end if;

	CALL validation.create_curso_de_agua_eixo_extremos();

	drop table if exists _re4_8_2_ids;
	drop table if exists _re4_8_2_owned;
	drop table if exists _re4_8_2_nodes;
	drop table if exists _re4_8_2_fluxo;
	drop table if exists _re4_8_2_deg2;
	drop table if exists _re4_8_2_classified;

	create temp table _re4_8_2_ids (
		identificador uuid primary key
	) on commit drop;

	insert into _re4_8_2_ids
	select identificador
	from {schema}.curso_de_agua_eixo
	where (sect is null or ST_Intersects(geometria, sect)) and validation.owned_by(geometria, sect);

	-- Only owned eixos are counted and reported; neighbours are added below just to complete node degrees.
	create temp table _re4_8_2_owned on commit drop as
	select identificador from _re4_8_2_ids;
	alter table _re4_8_2_owned add primary key (identificador);

	if sect is not null then
		insert into _re4_8_2_ids
		select distinct e.identificador
		from validation.curso_de_agua_eixo_extremos e
		where exists (
			select 1
			from validation.curso_de_agua_eixo_extremos seed
			inner join _re4_8_2_ids s on s.identificador = seed.identificador
			where ST_X(e.geom) = ST_X(seed.geom)
			  and ST_Y(e.geom) = ST_Y(seed.geom)
		)
		on conflict do nothing;
	end if;

	create temp table _re4_8_2_nodes on commit drop as
	select ST_X(e.geom) as x,
	       ST_Y(e.geom) as y,
	       count(distinct e.identificador) as degree,
	       (array_agg(e.geom))[1] as geom,
	       array_agg(distinct e.identificador) as ids
	from validation.curso_de_agua_eixo_extremos e
	inner join _re4_8_2_ids w on w.identificador = e.identificador
	group by ST_X(e.geom), ST_Y(e.geom);

	create temp table _re4_8_2_fluxo on commit drop as
	select case
		when ST_Dimension(ST_Force2D(geometria)) = 2 then ST_Force2D(ST_Boundary(geometria))
		else ST_Force2D(geometria)
	end as geom
	from {schema}.queda_de_agua
	where geometria is not null
	union all
	select ST_Force2D(ST_Boundary(geometria))
	from {schema}.zona_humida
	where geometria is not null
	union all
	select case
		when ST_Dimension(ST_Force2D(geometria)) = 2 then ST_Force2D(ST_Boundary(geometria))
		else ST_Force2D(geometria)
	end
	from {schema}.barreira
	where geometria is not null;

	delete from _re4_8_2_fluxo where geom is null;
	create index on _re4_8_2_fluxo using gist (geom);

	create temp table _re4_8_2_deg2 on commit drop as
	select n.geom, n.ids, n.ids[1] as id1, n.ids[2] as id2
	from _re4_8_2_nodes n
	where n.degree = 2;

	create temp table _re4_8_2_classified on commit drop as
	select d.ids,
		not (
			a.nome is not distinct from b.nome and
			a.delimitacao_conhecida is not distinct from b.delimitacao_conhecida and
			a.ficticio is not distinct from b.ficticio and
			a.largura is not distinct from b.largura and
			a.id_hidrografico is not distinct from b.id_hidrografico and
			a.id_curso_de_agua_area is not distinct from b.id_curso_de_agua_area and
			a.ordem_hidrologica is not distinct from b.ordem_hidrologica and
			a.origem_natural is not distinct from b.origem_natural and
			a.valor_curso_de_agua is not distinct from b.valor_curso_de_agua and
			a.valor_persistencia_hidrologica is not distinct from b.valor_persistencia_hidrologica and
			a.valor_posicao_vertical is not distinct from b.valor_posicao_vertical
		) or exists (
			select 1 from _re4_8_2_fluxo f
			where ST_DWithin(d.geom, f.geom, 0)
		) as justified
	from _re4_8_2_deg2 d
	inner join {schema}.curso_de_agua_eixo a on a.identificador = d.id1
	inner join {schema}.curso_de_agua_eixo b on b.identificador = d.id2;

	insert into errors.curso_de_agua_eixo_re4_8_2
		select e.*
		from {schema}.curso_de_agua_eixo e
		where e.identificador in (
			select unnest(c.ids) from _re4_8_2_classified c where not c.justified
		)
			and e.identificador in (select identificador from _re4_8_2_owned)
		on conflict do nothing;

	select
		count(*)::int,
		count(*) filter (where not is_bad)::int,
		count(*) filter (where is_bad)::int
	into count_all, count_good, count_bad
	from (
		select u.identificador, bool_or(not c.justified) as is_bad
		from _re4_8_2_classified c
		cross join lateral unnest(c.ids) as u(identificador)
		inner join _re4_8_2_owned o on o.identificador = u.identificador
		group by u.identificador
	) eixos;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_8_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_8_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re4_11_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.no_hidrografico_re_4_11 (like {schema}.no_hidrografico INCLUDING ALL);

	delete from errors.no_hidrografico_re_4_11;

	WITH inter AS (
		SELECT 
			ST_Intersection(l1.geometria, l2.geometria) AS geom
		FROM {schema}.curso_de_agua_eixo l1
		JOIN {schema}.curso_de_agua_eixo l2 
			ON l1.identificador < l2.identificador
			AND ST_Intersects(l1.geometria, l2.geometria)
	),
	intersection_counts AS (
		SELECT geom FROM inter
		GROUP BY geom
		HAVING COUNT(*) > 2
	),
	nos_classified AS (
		SELECT 
			n.identificador,
			CASE 
				WHEN COUNT(*) OVER (PARTITION BY n.geometria) = 1 
					AND n.valor_tipo_no_hidrografico IN ('3', '5', '6')
				THEN 'good'
				ELSE 'bad'
			END AS classification
		FROM {schema}.no_hidrografico n
		WHERE EXISTS (
			SELECT 1 FROM intersection_counts ic 
			WHERE ic.geom = n.geometria
		)
	),
	bad_rows AS (
		INSERT INTO errors.no_hidrografico_re_4_11
			select * from {schema}.no_hidrografico
				where identificador in (select identificador from nos_classified WHERE classification = 'bad')
			on conflict do nothing
			RETURNING 1
	)
	SELECT 
		COUNT(*) AS total,
		COUNT(*) FILTER (WHERE classification = 'good') AS good,
		COUNT(*) FILTER (WHERE classification = 'bad') AS bad
	FROM nos_classified into count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_11_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.no_hidrografico_re_4_11 (like {schema}.no_hidrografico INCLUDING ALL);

	WITH inter AS (
		SELECT 
			ST_Intersection(l1.geometria, l2.geometria) AS geom
		FROM {schema}.curso_de_agua_eixo l1
		JOIN {schema}.curso_de_agua_eixo l2 
			ON l1.identificador < l2.identificador
			AND ST_Intersects(l1.geometria, l2.geometria)
		WHERE ST_Intersects(l1.geometria, sect)
	),
	intersection_counts AS (
		SELECT geom FROM inter
		GROUP BY geom
		HAVING COUNT(*) > 2
	),
	nos_classified AS (
		SELECT 
			n.identificador,
			CASE 
				WHEN COUNT(*) OVER (PARTITION BY n.geometria) = 1 
					AND n.valor_tipo_no_hidrografico IN ('3', '5', '6')
				THEN 'good'
				ELSE 'bad'
			END AS classification
		FROM {schema}.no_hidrografico n
		WHERE ST_Intersects(n.geometria, sect) AND validation.owned_by(n.geometria, sect)
		AND EXISTS (
			SELECT 1 FROM intersection_counts ic 
			WHERE ic.geom = n.geometria
		)
	),
	bad_rows AS (
		INSERT INTO errors.no_hidrografico_re_4_11
			select * from {schema}.no_hidrografico
				where identificador in (select identificador from nos_classified WHERE classification = 'bad')
			on conflict do nothing
			RETURNING 1
	)
	SELECT 
		COUNT(*) AS total,
		COUNT(*) FILTER (WHERE classification = 'good') AS good,
		COUNT(*) FILTER (WHERE classification = 'bad') AS bad
	FROM nos_classified into count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re5_2_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.seg_via_ferrea_re5_2_2 (like {schema}.seg_via_ferrea INCLUDING ALL);

	if sect is null then
		delete from errors.seg_via_ferrea_re5_2_2;
	end if;

	drop table if exists _re5_2_2_pairs;
	drop table if exists _re5_2_2_endpoints;
	drop table if exists _re5_2_2_points;
	drop table if exists _re5_2_2_bad_ids;
	drop table if exists _re5_2_2_all_ids;

	create temp table _re5_2_2_pairs on commit drop as
	select cf1.identificador as id1,
		cf2.identificador as id2,
		ST_Intersection(cf1.geometria, cf2.geometria) as geom
	from {schema}.seg_via_ferrea cf1
	join {schema}.seg_via_ferrea cf2
		on cf1.identificador < cf2.identificador
		and cf1.valor_posicao_vertical_transportes = cf2.valor_posicao_vertical_transportes
		and ST_Intersects(cf1.geometria, cf2.geometria);

	create temp table _re5_2_2_endpoints on commit drop as
	select ST_StartPoint(geometria) as geom
	from {schema}.seg_via_ferrea
	union
	select ST_EndPoint(geometria)
	from {schema}.seg_via_ferrea;

	create temp table _re5_2_2_points on commit drop as
	select d.geom as pt
	from _re5_2_2_pairs p
	cross join lateral ST_Dump(p.geom) as d
	where GeometryType(p.geom) in ('POINT', 'MULTIPOINT')
		and d.geom not in (select geom from _re5_2_2_endpoints);

	create temp table _re5_2_2_bad_ids on commit drop as
	select svf.identificador as id
	from {schema}.seg_via_ferrea svf
	join _re5_2_2_points bp on ST_Contains(svf.geometria, bp.pt)
	union
	select p.id1
	from _re5_2_2_pairs p
	where GeometryType(p.geom) not in ('POINT', 'MULTIPOINT')
	union
	select p.id2
	from _re5_2_2_pairs p
	where GeometryType(p.geom) not in ('POINT', 'MULTIPOINT');

	create temp table _re5_2_2_all_ids on commit drop as
	select id1 as id from _re5_2_2_pairs
	union
	select id2 from _re5_2_2_pairs;

	-- pairs are found against every segment; only segments owned by the section are counted and reported
	delete from _re5_2_2_all_ids a
	where not exists (
		select 1 from {schema}.seg_via_ferrea e
		where e.identificador = a.id
			and (sect is null or ST_Intersects(e.geometria, sect)) and validation.owned_by(e.geometria, sect));
	delete from _re5_2_2_bad_ids b
	where not exists (select 1 from _re5_2_2_all_ids a where a.id = b.id)
		and not exists (
			select 1 from {schema}.seg_via_ferrea e
			where e.identificador = b.id
				and (sect is null or ST_Intersects(e.geometria, sect)) and validation.owned_by(e.geometria, sect));

	insert into errors.seg_via_ferrea_re5_2_2
	select e.*
	from {schema}.seg_via_ferrea e
	where e.identificador in (select id from _re5_2_2_bad_ids)
	on conflict do nothing;

	select
		(select count(*) from (
			select id from _re5_2_2_all_ids
			union
			select id from _re5_2_2_bad_ids
		) t)::int,
		(select count(*) from _re5_2_2_all_ids a
			where not exists (
				select 1 from _re5_2_2_bad_ids b where b.id = a.id
			))::int,
		(select count(*) from _re5_2_2_bad_ids)::int
	into count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_2_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re5_2_2_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re5_5_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.seg_via_rodov_re_5_5_2 (like {schema}.seg_via_rodov INCLUDING ALL);

	delete from errors.seg_via_rodov_re_5_5_2;

	WITH
		intersection_pairs AS (
			SELECT 
				cf1.identificador AS id1,
				cf2.identificador AS id2,
				cf1.geometria AS geom1,
				cf2.geometria AS geom2,
				st_relate(cf1.geometria, cf2.geometria) AS de9im
			FROM {schema}.seg_via_rodov cf1
			JOIN {schema}.seg_via_rodov cf2
				ON cf1.identificador < cf2.identificador
				AND cf1.valor_posicao_vertical_transportes = cf2.valor_posicao_vertical_transportes
				AND st_intersects(cf1.geometria, cf2.geometria)
		),
		classified AS (
			SELECT 
				id1, id2,
				CASE
					-- Lines share interior points (overlap/duplicate)
					WHEN st_relate(geom1, geom2, '1********') THEN 'duplicate'
					-- Lines cross (interior intersects interior at point)
					WHEN st_relate(geom1, geom2, '0********') THEN 'crossing'
					-- Lines touch at boundary only (valid connection)
					WHEN st_relate(geom1, geom2, 'FF*F*****') 
					OR st_relate(geom1, geom2, 'FF*0F****') THEN 'valid'
					ELSE 'valid'
				END AS status
			FROM intersection_pairs
		),
		bad_ids AS (
			SELECT DISTINCT id FROM (
				SELECT id1 AS id FROM classified WHERE status IN ('duplicate', 'crossing')
				UNION
				SELECT id2 FROM classified WHERE status IN ('duplicate', 'crossing')
			) x
		),
		good_ids AS (
			SELECT DISTINCT id FROM (
				SELECT id1 AS id FROM classified WHERE status = 'valid'
				UNION
				SELECT id2 FROM classified WHERE status = 'valid'
			) x
			WHERE id NOT IN (SELECT id FROM bad_ids)
		),
		bad_rows AS (
			INSERT INTO errors.seg_via_rodov_re_5_5_2
			SELECT * FROM {schema}.seg_via_rodov
			WHERE identificador IN (SELECT id FROM bad_ids)
			ON CONFLICT DO NOTHING
			RETURNING 1
		)
		SELECT
			(SELECT COUNT(*) FROM (SELECT id1 FROM classified UNION SELECT id2 FROM classified) t) AS total,
			(SELECT COUNT(*) FROM good_ids) AS good,
			(SELECT COUNT(*) FROM bad_ids) AS bad
		INTO count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_5_2_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.seg_via_rodov_re_5_5_2 (like {schema}.seg_via_rodov INCLUDING ALL);

	WITH
		intersection_pairs AS (
			SELECT 
				cf1.identificador AS id1,
				cf2.identificador AS id2,
				cf1.geometria AS geom1,
				cf2.geometria AS geom2,
				st_relate(cf1.geometria, cf2.geometria) AS de9im
			FROM {schema}.seg_via_rodov cf1
			JOIN {schema}.seg_via_rodov cf2
				ON cf1.identificador < cf2.identificador
				AND cf1.valor_posicao_vertical_transportes = cf2.valor_posicao_vertical_transportes
				AND st_intersects(cf1.geometria, cf2.geometria)
			WHERE (ST_Intersects(cf1.geometria, sect) AND validation.owned_by(cf1.geometria, sect))
				OR (ST_Intersects(cf2.geometria, sect) AND validation.owned_by(cf2.geometria, sect))
		),
		classified AS (
			SELECT 
				id1, id2,
				CASE
					-- Lines share interior points (overlap/duplicate)
					WHEN st_relate(geom1, geom2, '1********') THEN 'duplicate'
					-- Lines cross (interior intersects interior at point)
					WHEN st_relate(geom1, geom2, '0********') THEN 'crossing'
					-- Lines touch at boundary only (valid connection)
					WHEN st_relate(geom1, geom2, 'FF*F*****') 
					OR st_relate(geom1, geom2, 'FF*0F****') THEN 'valid'
					ELSE 'valid'
				END AS status
			FROM intersection_pairs
		),
		-- pairs are found against every segment; only segments owned by the section are counted and reported
		owned AS (
			SELECT identificador
			FROM {schema}.seg_via_rodov
			WHERE ST_Intersects(geometria, sect) AND validation.owned_by(geometria, sect)
		),
		bad_ids AS (
			SELECT DISTINCT id FROM (
				SELECT id1 AS id FROM classified WHERE status IN ('duplicate', 'crossing')
				UNION
				SELECT id2 FROM classified WHERE status IN ('duplicate', 'crossing')
			) x
			WHERE id IN (SELECT identificador FROM owned)
		),
		good_ids AS (
			SELECT DISTINCT id FROM (
				SELECT id1 AS id FROM classified WHERE status = 'valid'
				UNION
				SELECT id2 FROM classified WHERE status = 'valid'
			) x
			WHERE id NOT IN (SELECT id FROM bad_ids)
				AND id IN (SELECT identificador FROM owned)
		),
		bad_rows AS (
			INSERT INTO errors.seg_via_rodov_re_5_5_2
			SELECT * FROM {schema}.seg_via_rodov
			WHERE identificador IN (SELECT id FROM bad_ids)
			ON CONFLICT DO NOTHING
			RETURNING 1
		)
		SELECT
			(SELECT COUNT(*) FROM (SELECT id1 FROM classified UNION SELECT id2 FROM classified) t
				WHERE id1 IN (SELECT identificador FROM owned)) AS total,
			(SELECT COUNT(*) FROM good_ids) AS good,
			(SELECT COUNT(*) FROM bad_ids) AS bad
		INTO count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re5_2_4_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	DROP TABLE IF EXISTS errors.no_trans_ferrov_re5_2_4;
	CREATE TABLE IF NOT EXISTS errors.infra_trans_ferrov_re5_2_4 (LIKE {schema}.infra_trans_ferrov INCLUDING ALL);

	if sect is null then
		delete from errors.infra_trans_ferrov_re5_2_4;
	end if;

	with endpoints as (
		select ST_Force2D(ST_StartPoint(geometria)) as pt
		from {schema}.seg_via_ferrea
		union all
		select ST_Force2D(ST_EndPoint(geometria))
		from {schema}.seg_via_ferrea
	),
	infras as (
		select i.identificador,
			ST_X(ST_Force2D(i.geometria)) as x,
			ST_Y(ST_Force2D(i.geometria)) as y
		from {schema}.infra_trans_ferrov i
		where (sect is null or ST_Intersects(i.geometria, sect)) and validation.owned_by(i.geometria, sect)
			and exists (
			select 1 from endpoints e
			where ST_Intersects(e.pt, ST_Force2D(i.geometria))
		)
	),
	counts as (
		select f.identificador, count(n.identificador) as node_count
		from infras f
		left join {schema}.no_trans_ferrov n
			on ST_X(ST_Force2D(n.geometria)) = f.x
			and ST_Y(ST_Force2D(n.geometria)) = f.y
		group by f.identificador
	),
	ins as (
		insert into errors.infra_trans_ferrov_re5_2_4
		select i.*
		from {schema}.infra_trans_ferrov i
		join counts c on c.identificador = i.identificador
		where c.node_count <> 2
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from counts)::int,
		(select count(*) from counts where node_count = 2)::int,
		(select count(*) from counts where node_count <> 2)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_2_4_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re5_2_4_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re5_5_4_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	DROP TABLE IF EXISTS errors.no_trans_rodov_re_5_5_4;
	CREATE TABLE IF NOT EXISTS errors.infra_trans_rodov_re5_5_4 (LIKE {schema}.infra_trans_rodov INCLUDING ALL);

	if sect is null then
		delete from errors.infra_trans_rodov_re5_5_4;
	end if;

	with endpoints as (
		select ST_Force2D(ST_StartPoint(geometria)) as pt
		from {schema}.seg_via_rodov
		union all
		select ST_Force2D(ST_EndPoint(geometria))
		from {schema}.seg_via_rodov
	),
	infras as (
		select i.identificador,
			ST_X(ST_Force2D(i.geometria)) as x,
			ST_Y(ST_Force2D(i.geometria)) as y
		from {schema}.infra_trans_rodov i
		where (sect is null or ST_Intersects(i.geometria, sect)) and validation.owned_by(i.geometria, sect)
			and exists (
			select 1 from endpoints e
			where ST_Intersects(e.pt, ST_Force2D(i.geometria))
		)
	),
	counts as (
		select f.identificador, count(n.identificador) as node_count
		from infras f
		left join {schema}.no_trans_rodov n
			on ST_X(ST_Force2D(n.geometria)) = f.x
			and ST_Y(ST_Force2D(n.geometria)) = f.y
		group by f.identificador
	),
	ins as (
		insert into errors.infra_trans_rodov_re5_5_4
		select i.*
		from {schema}.infra_trans_rodov i
		join counts c on c.identificador = i.identificador
		where c.node_count <> 2
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from counts)::int,
		(select count(*) from counts where node_count = 2)::int,
		(select count(*) from counts where node_count <> 2)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_5_4_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re5_5_4_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


create or replace function validation.re5_5_5_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.no_trans_rodov_re5_5_5 (like {schema}.no_trans_rodov INCLUDING ALL);

	delete from errors.no_trans_rodov_re5_5_5;

	WITH endpoints AS (
		SELECT identificador, valor_posicao_vertical_transportes AS zpos,
			ST_StartPoint(geometria) AS pt
		FROM {schema}.seg_via_rodov
		UNION ALL
		SELECT identificador, valor_posicao_vertical_transportes,
			ST_EndPoint(geometria)
		FROM {schema}.seg_via_rodov
	),
	junctions AS (
		SELECT pt
		FROM endpoints
		GROUP BY pt, zpos
		HAVING COUNT(DISTINCT identificador) > 2
	),
	nos AS (
		SELECT n.identificador, n.valor_tipo_no_trans_rodov,
			COUNT(*) OVER (PARTITION BY n.geometria) AS n_at_pt
		FROM {schema}.no_trans_rodov n
		JOIN junctions j ON n.geometria = j.pt
	),
	estat AS (
		SELECT
			COUNT(*) AS total,
			COUNT(*) FILTER (
				WHERE n_at_pt = 1 AND valor_tipo_no_trans_rodov IN ('1', '5')
			) AS good,
			COUNT(*) FILTER (
				WHERE n_at_pt > 1 OR valor_tipo_no_trans_rodov NOT IN ('1', '5')
			) AS bad
		FROM nos
	),
	bad_rows AS (
		INSERT INTO errors.no_trans_rodov_re5_5_5
			SELECT n.*
			FROM {schema}.no_trans_rodov n
			WHERE n.identificador IN (
				SELECT identificador FROM nos
				WHERE n_at_pt > 1 OR valor_tipo_no_trans_rodov NOT IN ('1', '5')
			)
			ON CONFLICT DO NOTHING
			RETURNING 1
	)
	SELECT s.total, s.good, s.bad FROM estat s INTO count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_5_5_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT exists errors.no_trans_rodov_re5_5_5 (like {schema}.no_trans_rodov INCLUDING ALL);

	WITH endpoints AS (
		SELECT identificador, valor_posicao_vertical_transportes AS zpos,
			ST_StartPoint(geometria) AS pt
		FROM {schema}.seg_via_rodov
		UNION ALL
		SELECT identificador, valor_posicao_vertical_transportes,
			ST_EndPoint(geometria)
		FROM {schema}.seg_via_rodov
	),
	junctions AS (
		SELECT pt
		FROM endpoints
		GROUP BY pt, zpos
		HAVING COUNT(DISTINCT identificador) > 2
	),
	nos_all AS (
		SELECT n.identificador, n.valor_tipo_no_trans_rodov, n.geometria,
			COUNT(*) OVER (PARTITION BY n.geometria) AS n_at_pt
		FROM {schema}.no_trans_rodov n
		JOIN junctions j ON n.geometria = j.pt
	),
	nos AS (
		SELECT identificador, valor_tipo_no_trans_rodov, n_at_pt
		FROM nos_all
		WHERE ST_Intersects(geometria, sect) AND validation.owned_by(geometria, sect)
	),
	estat AS (
		SELECT
			COUNT(*) AS total,
			COUNT(*) FILTER (
				WHERE n_at_pt = 1 AND valor_tipo_no_trans_rodov IN ('1', '5')
			) AS good,
			COUNT(*) FILTER (
				WHERE n_at_pt > 1 OR valor_tipo_no_trans_rodov NOT IN ('1', '5')
			) AS bad
		FROM nos
	),
	bad_rows AS (
		INSERT INTO errors.no_trans_rodov_re5_5_5
			SELECT n.*
			FROM {schema}.no_trans_rodov n
			WHERE n.identificador IN (
				SELECT identificador FROM nos
				WHERE n_at_pt > 1 OR valor_tipo_no_trans_rodov NOT IN ('1', '5')
			)
			ON CONFLICT DO NOTHING
			RETURNING 1
	)
	SELECT s.total, s.good, s.bad FROM estat s INTO count_all, count_good, count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re5_5_8_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	cvalue double precision;
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
begin
	if ndd = 1 then
		cvalue := coalesce(_args->>'rg1_ndd1', '4')::double precision;
	else
		cvalue := coalesce(_args->>'rg1_ndd2', '20')::double precision;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.area_infra_trans_rodov_re5_5_8 (LIKE {schema}.area_infra_trans_rodov INCLUDING ALL);

	if sect is null then
		delete from errors.area_infra_trans_rodov_re5_5_8;
	end if;

	with src as (
		select a.*, (ST_Area(a.geometria) < cvalue) as is_small
		from {schema}.area_infra_trans_rodov a
		where (sect is null or ST_Intersects(a.geometria, sect)) and validation.owned_by(a.geometria, sect)
	),
	ins as (
		insert into errors.area_infra_trans_rodov_re5_5_8
		select a.*
		from {schema}.area_infra_trans_rodov a
		join src s on s.identificador = a.identificador
		where s.is_small
		on conflict do nothing
		returning 1
	)
	select
		(select count(*) from src)::int,
		(select count(*) from src where not is_small)::int,
		(select count(*) from src where is_small)::int
	into count_all, count_good, count_bad
	from (select count(*) from ins) as _force_ins;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re5_5_8_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re5_5_8_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


-- select * from validation.re3_2_validation ();
create or replace function validation.re3_2_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
		-- table without indexes
		-- raise notice '%', tbl;
	CREATE TABLE IF NOT exists errors.curva_de_nivel_re3_2 (like {schema}.curva_de_nivel INCLUDING ALL);

	delete from errors.curva_de_nivel_re3_2;

	select count(*) from {schema}.curva_de_nivel into count_all;

	with candidates AS (
    	SELECT identificador, geometria, ST_PointN(geometria, 1) AS first_point
    		FROM {schema}.curva_de_nivel
    	WHERE valor_tipo_curva IN ('1', '2')
	),
	pares AS (
        SELECT 
            all_cdn.identificador,
            round(abs(st_z(all_cdn.first_point) - st_z(ST_PointN(closest_cdn.geometria, 1)))::numeric, 2) AS z_distance
        FROM candidates AS all_cdn
        CROSS JOIN LATERAL (
            SELECT geometria FROM candidates AS ports
            WHERE all_cdn.identificador != ports.identificador
            ORDER BY all_cdn.first_point <-> ports.geometria
            LIMIT 1
        ) AS closest_cdn
    ),
    bad_ids AS ( 
    	SELECT identificador FROM pares WHERE z_distance NOT IN (0, valor_equi)
    ),
    bad_rows AS (        
		INSERT INTO errors.curva_de_nivel_re3_2
	    SELECT cn.*
	    FROM {schema}.curva_de_nivel cn
	    WHERE cn.identificador IN (SELECT identificador FROM bad_ids)
		RETURNING 1
    )
	SELECT count(*) FROM bad_rows into count_bad;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


CREATE OR REPLACE FUNCTION validation.re3_2_validation(ndd integer, sect geometry, _args json)
 RETURNS TABLE(total integer, good integer, bad integer)
 LANGUAGE plpgsql
AS $function$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
		-- table without indexes
		-- raise notice '%', tbl;
	CREATE TABLE IF NOT exists errors.curva_de_nivel_re3_2 (like {schema}.curva_de_nivel INCLUDING ALL);

	execute format('select count(*) from {schema}.curva_de_nivel') into count_all;

	execute format(
		'WITH candidates AS ('
    			'SELECT identificador, geometria, ST_PointN(geometria, 1) AS first_point '
    		'FROM {schema}.curva_de_nivel c '
    	'WHERE valor_tipo_curva IN (''1'', ''2'') and ST_Intersects(c.geometria, %1$L)'
		'),'
		'pares AS ('
			'SELECT '
				'all_cdn.identificador,'
				'round(abs(st_z(all_cdn.first_point) - st_z(ST_PointN(closest_cdn.geometria, 1)))::numeric, 2) AS z_distance '
			'FROM candidates AS all_cdn '
			'CROSS JOIN LATERAL ('
				'SELECT geometria '
				'FROM candidates AS ports '
				'WHERE all_cdn.identificador != ports.identificador '
				'ORDER BY all_cdn.first_point <-> ports.geometria '
				'LIMIT 1 '
			') AS closest_cdn'
		'),'
		'bad_ids AS ( '
    		'SELECT identificador FROM pares WHERE z_distance NOT IN (0,  %2$L)'
    	'),'
		'bad_rows AS ('
			'INSERT INTO errors.curva_de_nivel_re3_2 '
			'SELECT cn.* '
			'FROM {schema}.curva_de_nivel cn '
			'WHERE cn.identificador IN ('
				'SELECT identificador '
				'FROM bad_ids )'
			'ON CONFLICT (identificador) DO NOTHING '
			'RETURNING 1 '
		')'
		'SELECT count(*) FROM bad_rows;'
	, sect, valor_equi) into count_bad;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$function$
;

create or replace function validation.re3_2_restantes (ndd integer, _args json) returns table (total integer, good integer, bad integer) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;

	valor_equi integer;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;

	CREATE TABLE IF NOT exists errors.curva_de_nivel_re3_2 (like {schema}.curva_de_nivel INCLUDING ALL);

	select count(*) from validation.curva_de_nivel_restantes into count_all;

	with candidates AS (
    	SELECT identificador, geometria, ST_PointN(geometria, 1) AS first_point
    		FROM validation.curva_de_nivel_restantes
	),
	pares AS (
        SELECT 
            all_cdn.identificador,
            round(abs(st_z(all_cdn.first_point) - st_z(ST_PointN(closest_cdn.geometria, 1)))::numeric, 2) AS z_distance
        FROM candidates AS all_cdn
        CROSS JOIN LATERAL (
            SELECT geometria FROM {schema}.curva_de_nivel AS ports
            WHERE all_cdn.identificador != ports.identificador
			  AND ports.valor_tipo_curva IN ('1', '2')
            ORDER BY all_cdn.first_point <-> ports.geometria
            LIMIT 1
        ) AS closest_cdn
    ),
    bad_ids AS ( 
    	SELECT identificador FROM pares WHERE z_distance NOT IN (0, valor_equi)
    ),
    bad_rows AS (        
		INSERT INTO errors.curva_de_nivel_re3_2
	    SELECT cn.*
	    FROM validation.curva_de_nivel_restantes cn
	    WHERE cn.identificador IN (SELECT identificador FROM bad_ids)
		ON CONFLICT (identificador) DO nothing
		RETURNING 1
    )
	SELECT count(*) FROM bad_rows into count_bad;

	select (count_all - count_bad) into count_good;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

CREATE OR REPLACE FUNCTION validation.re3_2_new_validation(ndd integer, _args json)
 RETURNS TABLE(total integer, good integer, bad integer) AS $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	count_all_restantes integer := 0;
	count_good_restantes integer := 0;
	count_bad_restantes integer := 0;
	valor_equi integer;
	res record;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	-- CREATE EXTENSION IF NOT EXISTS postgis_raster;
	CREATE TABLE IF NOT exists errors.curva_de_nivel_re3_2 (like {schema}.curva_de_nivel INCLUDING ALL);
	-- TRUNCATE errors.curva_de_nivel_re3_2;

	CREATE TABLE IF NOT exists validation.area_trabalho_grid_50 as
	WITH param as (select 50 as gridsize),
	area as (
		select ST_Envelope(geometria) as envelope from {schema}.area_trabalho t
		),
	canto as (select ceil(ST_XMin(envelope))::int as minimoX, ceil(ST_YMin(envelope))::int as minimoY, ceil(ST_XMax(envelope))::int as maximoX, ceil(ST_YMax(envelope))::int as maximoY,
		ceil(ST_XMax(envelope) - ST_XMin(envelope))::int as largura, ceil(ST_YMax(envelope) - ST_YMin(envelope))::int as altura 
		from area),
	grid AS (
	    SELECT (ST_PixelAsPolygons( ST_AddBand(
	            ST_MakeEmptyRaster(
	            ceil((maximoX - minimoX) / gridsize)::int,
	            ceil((maximoY - minimoY) / gridsize)::int,
	            minimoX, maximoY, gridsize, -1 * gridsize, 0, 0, 3763), '8BUI'), 1)).geom AS geom
	    from canto, param
	),
	lines AS (
	    SELECT DISTINCT
	        (ST_DumpSegments(ST_Boundary(geom))).geom AS line
	    FROM grid
	),
	classified AS (
	    SELECT
	        line,
	        abs(ST_YMin(line) - ST_YMax(line)) as delta_horizontal,
	        abs(ST_XMin(line) - ST_XMax(line)) as delta_vertical,
	        CASE
	            WHEN ST_YMin(line) = ST_YMax(line) THEN 'horizontal'
	            WHEN ST_XMin(line) = ST_XMax(line) THEN 'vertical'
	        END AS orientation
	    FROM lines
	),
	merged as (
		SELECT gen_random_uuid() as id, ST_LineMerge(ST_Union(line)) AS line, 'horizontal' AS orientation
		FROM classified WHERE orientation = 'horizontal'
		GROUP BY ST_YMin(line)
		UNION ALL
		SELECT gen_random_uuid() as id, ST_LineMerge(ST_Union(line)) AS line, 'vertical' AS orientation
		FROM classified WHERE orientation = 'vertical'
		GROUP BY ST_XMin(line)),
	clipped as (
		select st_intersection(line, geometria) as line, orientation
		from merged, {schema}.area_trabalho)
	select gen_random_uuid() as id, (st_dump(line)).geom as line, orientation
	from clipped;
	
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_grid_50_geometria ON validation.area_trabalho_grid_50 USING gist(line);

	CREATE TABLE IF NOT exists validation.area_trabalho_pontos_50 as
	WITH intersecoes AS (
	    SELECT
	        atg.id,
	        cdn.identificador,
	        atg.orientation,
	        ST_Intersection(cdn.geometria, atg.line) AS line
	    FROM validation.area_trabalho_grid_50 atg
	    JOIN curva_de_nivel cdn
	        ON cdn.valor_tipo_curva IN ('1', '2')
	        AND ST_Intersects(cdn.geometria, atg.line)
	),
	geometrias AS (
	    SELECT
	        id,
	        identificador,
	        orientation,
	        ST_StartPoint(dumped.geom)            AS geometria,
	        ST_Z(ST_StartPoint(dumped.geom))      AS z
	    FROM intersecoes,
	    LATERAL (SELECT (ST_Dump(line)).geom) AS dumped(geom)
	)
	SELECT * FROM geometrias;
	
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_pontos_50_geometria ON validation.area_trabalho_pontos_50 USING gist(geometria);
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_pontos_50_identificador ON validation.area_trabalho_pontos_50(identificador);

	INSERT INTO errors.curva_de_nivel_re3_2
	with horizontal as (
		SELECT
		  identificador,
		  z,
		  LAG(z, 1) OVER ( partition by id ORDER BY st_x(geometria)) ponto_anterior,
		  LEAD(z, 1) OVER ( partition by id ORDER BY st_x(geometria)) ponto_seguinte
		FROM
		  validation.area_trabalho_pontos_50 where orientation = 'horizontal'),
	vertical as (
		SELECT
		  identificador,
		  z,
		  LAG(z, 1) OVER ( partition by id ORDER BY st_y(geometria)) ponto_anterior,
		  LEAD(z, 1) OVER ( partition by id ORDER BY st_y(geometria)) ponto_seguinte
		FROM
		  validation.area_trabalho_pontos_50 where orientation = 'vertical')	  
	select cdn.* from horizontal, {schema}.curva_de_nivel cdn
	where horizontal.identificador = cdn.identificador and not (
	(abs(z-coalesce(ponto_anterior,z)) = valor_equi or abs(z-coalesce(ponto_anterior,z)) = 0) and (abs(z-coalesce(ponto_seguinte,z)) = valor_equi or abs(z-coalesce(ponto_seguinte,z)) = 0)
	)
	union
	select cdn.* from vertical, {schema}.curva_de_nivel cdn
	where vertical.identificador = cdn.identificador and not (
	(abs(z-coalesce(ponto_anterior,z)) = valor_equi or abs(z-coalesce(ponto_anterior,z)) = 0) and (abs(z-coalesce(ponto_seguinte,z)) = valor_equi or abs(z-coalesce(ponto_seguinte,z)) = 0)
	)
	ON CONFLICT (identificador) DO nothing;

	select count(*) from {schema}.curva_de_nivel into count_all;
	select count(*) from errors.curva_de_nivel_re3_2 into count_bad;

	drop table if exists validation.curva_de_nivel_restantes;

	CREATE TABLE IF NOT exists validation.curva_de_nivel_restantes as
	select * from {schema}.curva_de_nivel cdn
	where valor_tipo_curva IN ('1', '2') and identificador not in (select identificador from validation.area_trabalho_pontos_50);

	select v.total, v.good, v.bad from validation.re3_2_restantes(ndd, _args) as v into res;
	raise notice '% % %', res.total, res.good, res.bad;

	select (count_all - count_bad - res.bad) into count_good;

	select (count_bad + res.bad) into count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

CREATE OR REPLACE FUNCTION validation.re3_2_new_validation(ndd integer, sect geometry, _args json)
 RETURNS TABLE(total integer, good integer, bad integer) AS $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	count_all_restantes integer := 0;
	count_good_restantes integer := 0;
	count_bad_restantes integer := 0;
	valor_equi integer;
	res record;
begin
	if ndd=1 then
		select coalesce(_args->>'re3_2_ndd1', '2')::int into valor_equi;
	else
		select coalesce(_args->>'re3_2_ndd2', '5')::int into valor_equi;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	-- CREATE EXTENSION IF NOT EXISTS postgis_raster;
	CREATE TABLE IF NOT exists errors.curva_de_nivel_re3_2 (like {schema}.curva_de_nivel INCLUDING ALL);
	-- TRUNCATE errors.curva_de_nivel_re3_2;

	CREATE TABLE IF NOT exists validation.area_trabalho_grid_50 as
	WITH param as (select 50 as gridsize),
	area as (
		select ST_Envelope(sect) as envelope
		),
	canto as (select ceil(ST_XMin(envelope))::int as minimoX, ceil(ST_YMin(envelope))::int as minimoY, ceil(ST_XMax(envelope))::int as maximoX, ceil(ST_YMax(envelope))::int as maximoY,
		ceil(ST_XMax(envelope) - ST_XMin(envelope))::int as largura, ceil(ST_YMax(envelope) - ST_YMin(envelope))::int as altura 
		from area),
	grid AS (
	    SELECT (ST_PixelAsPolygons( ST_AddBand(
	            ST_MakeEmptyRaster(
	            ceil((maximoX - minimoX) / gridsize)::int,
	            ceil((maximoY - minimoY) / gridsize)::int,
	            minimoX, maximoY, gridsize, -1 * gridsize, 0, 0, 3763), '8BUI'), 1)).geom AS geom
	    from canto, param
	),
	lines AS (
	    SELECT DISTINCT
	        (ST_DumpSegments(ST_Boundary(geom))).geom AS line
	    FROM grid
	),
	classified AS (
	    SELECT
	        line,
	        abs(ST_YMin(line) - ST_YMax(line)) as delta_horizontal,
	        abs(ST_XMin(line) - ST_XMax(line)) as delta_vertical,
	        CASE
	            WHEN ST_YMin(line) = ST_YMax(line) THEN 'horizontal'
	            WHEN ST_XMin(line) = ST_XMax(line) THEN 'vertical'
	        END AS orientation
	    FROM lines
	),
	merged as (
		SELECT gen_random_uuid() as id, ST_LineMerge(ST_Union(line)) AS line, 'horizontal' AS orientation
		FROM classified WHERE orientation = 'horizontal'
		GROUP BY ST_YMin(line)
		UNION ALL
		SELECT gen_random_uuid() as id, ST_LineMerge(ST_Union(line)) AS line, 'vertical' AS orientation
		FROM classified WHERE orientation = 'vertical'
		GROUP BY ST_XMin(line)),
	clipped as (
		select st_intersection(line, sect) as line, orientation
		from merged)
	select gen_random_uuid() as id, (st_dump(line)).geom as line, orientation
	from clipped;
	
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_grid_50_geometria ON validation.area_trabalho_grid_50 USING gist(line);

	CREATE TABLE IF NOT exists validation.area_trabalho_pontos_50 as
	WITH intersecoes AS (
	    SELECT
	        atg.id,
	        cdn.identificador,
	        atg.orientation,
	        ST_Intersection(cdn.geometria, atg.line) AS line
	    FROM validation.area_trabalho_grid_50 atg
	    JOIN curva_de_nivel cdn
	        ON cdn.valor_tipo_curva IN ('1', '2')
	        AND ST_Intersects(cdn.geometria, atg.line)
	),
	geometrias AS (
	    SELECT
	        id,
	        identificador,
	        orientation,
	        ST_StartPoint(dumped.geom)            AS geometria,
	        ST_Z(ST_StartPoint(dumped.geom))      AS z
	    FROM intersecoes,
	    LATERAL (SELECT (ST_Dump(line)).geom) AS dumped(geom)
	)
	SELECT * FROM geometrias;
	
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_pontos_50_geometria ON validation.area_trabalho_pontos_50 USING gist(geometria);
	CREATE INDEX IF NOT EXISTS idx_area_trabalho_pontos_50_identificador ON validation.area_trabalho_pontos_50(identificador);

	INSERT INTO errors.curva_de_nivel_re3_2
	with horizontal as (
		SELECT
		  identificador,
		  z,
		  LAG(z, 1) OVER ( partition by id ORDER BY st_x(geometria)) ponto_anterior,
		  LEAD(z, 1) OVER ( partition by id ORDER BY st_x(geometria)) ponto_seguinte
		FROM
		  validation.area_trabalho_pontos_50 where orientation = 'horizontal'),
	vertical as (
		SELECT
		  identificador,
		  z,
		  LAG(z, 1) OVER ( partition by id ORDER BY st_y(geometria)) ponto_anterior,
		  LEAD(z, 1) OVER ( partition by id ORDER BY st_y(geometria)) ponto_seguinte
		FROM
		  validation.area_trabalho_pontos_50 where orientation = 'vertical')	  
	select cdn.* from horizontal, {schema}.curva_de_nivel cdn
	where horizontal.identificador = cdn.identificador and not (
	(abs(z-coalesce(ponto_anterior,z)) = valor_equi or abs(z-coalesce(ponto_anterior,z)) = 0) and (abs(z-coalesce(ponto_seguinte,z)) = valor_equi or abs(z-coalesce(ponto_seguinte,z)) = 0)
	)
	union
	select cdn.* from vertical, {schema}.curva_de_nivel cdn
	where vertical.identificador = cdn.identificador and not (
	(abs(z-coalesce(ponto_anterior,z)) = valor_equi or abs(z-coalesce(ponto_anterior,z)) = 0) and (abs(z-coalesce(ponto_seguinte,z)) = valor_equi or abs(z-coalesce(ponto_seguinte,z)) = 0)
	)
	ON CONFLICT (identificador) DO nothing;

	select count(*) from {schema}.curva_de_nivel into count_all;
	select count(*) from errors.curva_de_nivel_re3_2 into count_bad;

	drop table if exists validation.curva_de_nivel_restantes;

	CREATE TABLE IF NOT exists validation.curva_de_nivel_restantes as
	select cdn.* from {schema}.curva_de_nivel cdn
	where cdn.valor_tipo_curva IN ('1', '2') 
		and st_intersects(cdn.geometria, sect) 
		and cdn.identificador not in (select identificador from validation.area_trabalho_pontos_50);

	select v.total, v.good, v.bad from validation.re3_2_restantes(ndd, _args) as v into res;
	raise notice '% % %', res.total, res.good, res.bad;

	select (count_all - count_bad - res.bad) into count_good;

	select (count_bad + res.bad) into count_bad;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;


create or replace function validation.re3_3_validation (ndd integer, sect geometry, _args json) returns table (total int, good int, bad int) as $$
declare
	count_bad integer := 0;
	buffer_m integer;
	work_area geometry;
begin
	if ndd = 1 then
		select coalesce(_args->>'re3_3_ndd1', '100')::int into buffer_m;
	else
		select coalesce(_args->>'re3_3_ndd2', '500')::int into buffer_m;
	end if;

	if sect is null then
		select geometria from validation.area_trabalho_multi into work_area;
	else
		work_area := sect;
	end if;

	CREATE SCHEMA IF NOT EXISTS errors;
	CREATE TABLE IF NOT EXISTS errors.ponto_cotado_re3_3 (like {schema}.ponto_cotado INCLUDING ALL);

	if sect is null then
		delete from errors.ponto_cotado_re3_3;
	end if;

	with cdn_buffer as (
		select st_union(st_buffer(cdn.geometria, buffer_m)) as geometria
		from {schema}.curva_de_nivel cdn
		where sect is null or ST_Intersects(cdn.geometria, sect)
	),
	pc_buffer as (
		select st_union(st_buffer(pc.geometria, buffer_m)) as geometria
		from {schema}.ponto_cotado pc
		where sect is null or ST_Intersects(pc.geometria, sect)
	),
	difference as (
		select (st_dump(st_difference(st_difference(work_area, cdn_buffer.geometria), pc_buffer.geometria))).*
		from cdn_buffer, pc_buffer
	),
	gaps as (
		select d.geom
		from difference d
		where st_area(d.geom) > 3000 and ST_MaxDistance(d.geom, d.geom) < (st_area(d.geom)/10)
	),
	water as (
		select st_union(st_makevalid(st_force2d(w.geometria))) as geometria
		from (
			select geometria from {schema}.agua_lentica
			where sect is null or ST_Intersects(geometria, sect)
			union all
			select geometria from {schema}.curso_de_agua_area
			where sect is null or ST_Intersects(geometria, sect)
		) w
	),
	land_pieces as (
		select (st_dump(
			case
				when w.geometria is null then g.geom
				else st_difference(st_force2d(g.geom), w.geometria)
			end
		)).*
		from gaps g, water w
	),
	land_gaps as (
		select d.geom
		from land_pieces d
		where st_area(d.geom) > 3000 and ST_MaxDistance(d.geom, d.geom) < (st_area(d.geom)/10)
	),
	bad_rows as (
		insert into errors.ponto_cotado_re3_3 (identificador, inicio_objeto, fim_objeto, valor_classifica_las, geometria)
		select uuid_generate_v1mc(), now(), null, 1, ST_Force3D(ST_PointOnSurface(g.geom))
		from land_gaps g
		on conflict do nothing
		returning 1
	)
	select count(*) from bad_rows into count_bad;

	return query select coalesce(count_bad, 0), 0, coalesce(count_bad, 0);
end;
$$ language plpgsql;

create or replace function validation.re3_3_validation (ndd integer, _args json) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re3_3_validation(ndd, null::geometry, _args);
end;
$$ language plpgsql;


drop function if exists validation.re4_10_validation();
drop function if exists validation.re4_10_validation(geometry);

create or replace function validation.re4_10_validation (spec int, sect geometry) returns table (total int, good int, bad int) as $$
declare
	count_all integer := 0;
	count_good integer := 0;
	count_bad integer := 0;
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela text;
	tabela_erro text;
	tipo_no text;
	extra text;
	scope_sql text;
	fail_sql text;
begin
	for tabela in select unnest(array['queda_de_agua', 'zona_humida', 'barreira'])
	loop
		if tabela = 'zona_humida' and spec = 2 then
			scope_sql := $f$
				($1::geometry is null or ST_Intersects(t.geometria, $1)) and validation.owned_by(t.geometria, $1)
				and exists (
					select 1 from {schema}.curso_de_agua_eixo e
					where ST_Crosses(e.geometria, t.geometria)
				)
			$f$;
			fail_sql := $f$
				exists (
					select 1
					from {schema}.curso_de_agua_eixo e
					left join lateral (
						select p.geom
						from ST_Dump(ST_CollectionExtract(ST_Intersection(e.geometria, ST_Boundary(t.geometria)), 1)) p
					) pts on true
					where ST_Crosses(e.geometria, t.geometria)
						and (
							e.ficticio is not true
							or pts.geom is null
							or not exists (
								select 1 from {schema}.no_hidrografico nh
								where nh.valor_tipo_no_hidrografico = '5'
									and ST_Intersects(nh.geometria, pts.geom)
							)
						)
				)
			$f$;
		else
			if tabela = 'barreira' then
				tipo_no := '6';
				if spec = 2 then
					extra := 't.valor_barreira = ''1''';
				else
					extra := 'true';
				end if;
			else
				tipo_no := '5';
				extra := 'true';
			end if;

			scope_sql := format($f$
				($1::geometry is null or ST_Intersects(t.geometria, $1)) and validation.owned_by(t.geometria, $1)
				and (%s)
				and exists (
					select 1 from {schema}.curso_de_agua_eixo e
					where ST_Intersects(t.geometria, e.geometria)
				)
			$f$, extra);
			fail_sql := format($f$
				not exists (
					select 1
					from {schema}.curso_de_agua_eixo e
					join {schema}.no_hidrografico nh
						on nh.valor_tipo_no_hidrografico = %L
						and ST_Intersects(nh.geometria, t.geometria)
						and ST_Intersects(nh.geometria, e.geometria)
					where ST_Intersects(t.geometria, e.geometria)
				)
			$f$, tipo_no);
		end if;

		execute format('select count(*)::int from {schema}.%I t where %s', tabela, scope_sql) using sect into all_aux;
		execute format('select count(*)::int from {schema}.%I t where %s and (%s)', tabela, scope_sql, fail_sql) using sect into bad_aux;
		good_aux := all_aux - bad_aux;

		raise notice 're4_10_1 % spec % total % good % bad %', tabela, spec, all_aux, good_aux, bad_aux;
		count_all := count_all + all_aux;
		count_good := count_good + good_aux;
		count_bad := count_bad + bad_aux;

		tabela_erro := 'errors.' || tabela || '_re4_10_1';
		if bad_aux > 0 or to_regclass(tabela_erro) is not null then
			create schema if not exists errors;
			execute format('create table if not exists %s (like {schema}.%I including all)', tabela_erro, tabela);
			execute format('delete from %s t where ($1::geometry is null or ST_Intersects(t.geometria, $1)) and validation.owned_by(t.geometria, $1)', tabela_erro) using sect;
			if bad_aux > 0 then
				execute format('insert into %s select t.* from {schema}.%I t where %s and (%s)', tabela_erro, tabela, scope_sql, fail_sql) using sect;
			end if;
		end if;
	end loop;

	return query select count_all as total, count_good as good, count_bad as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_10_validation (spec int) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_10_validation(spec, null::geometry);
end;
$$ language plpgsql;


create or replace function validation.re4_10_2_validation (spec int, sect geometry) returns table (total int, good int, bad int) as $$
declare
	all_aux integer;
	good_aux integer;
	bad_aux integer;
	tabela_erro text := 'errors.no_hidrografico_re4_10_2';
begin
	drop table if exists pg_temp._re4_10_2_scope;
	create temp table _re4_10_2_scope on commit drop as
	select nh.identificador,
		(
			(
				nh.valor_tipo_no_hidrografico = '5'
				and (
					exists (
						select 1 from {schema}.queda_de_agua q
						where ST_Intersects(nh.geometria, q.geometria)
					)
					or (
						spec = 1
						and exists (
							select 1 from {schema}.zona_humida z
							where ST_Intersects(nh.geometria, z.geometria)
						)
					)
					or (
						spec = 2
						and exists (
							select 1
							from {schema}.zona_humida z
							join {schema}.curso_de_agua_eixo e
								on e.ficticio is true
								and ST_Crosses(e.geometria, z.geometria)
							where ST_Intersects(nh.geometria, ST_Boundary(z.geometria))
								and ST_Intersects(nh.geometria, e.geometria)
						)
					)
				)
			)
			or (
				nh.valor_tipo_no_hidrografico = '6'
				and exists (
					select 1 from {schema}.barreira b
					where ST_Intersects(nh.geometria, b.geometria)
						and (spec = 1 or b.valor_barreira = '1')
				)
			)
		) as is_good
	from {schema}.no_hidrografico nh
	where (sect is null or ST_Intersects(nh.geometria, sect)) and validation.owned_by(nh.geometria, sect)
		and nh.valor_tipo_no_hidrografico in ('5', '6')
		and exists (
			select 1 from {schema}.curso_de_agua_eixo e
			where ST_Intersects(nh.geometria, e.geometria)
		);

	select count(*)::int, (count(*) filter (where is_good))::int
	into all_aux, good_aux
	from _re4_10_2_scope;
	bad_aux := all_aux - good_aux;

	raise notice 're4_10_2 spec % total % good % bad %', spec, all_aux, good_aux, bad_aux;

	if bad_aux > 0 or to_regclass(tabela_erro) is not null then
		create schema if not exists errors;
		create table if not exists errors.no_hidrografico_re4_10_2 (like {schema}.no_hidrografico including all);
		delete from errors.no_hidrografico_re4_10_2 t
		where (sect is null or ST_Intersects(t.geometria, sect)) and validation.owned_by(t.geometria, sect);
		insert into errors.no_hidrografico_re4_10_2
		select nh.*
		from {schema}.no_hidrografico nh
		join _re4_10_2_scope s on s.identificador = nh.identificador
		where not s.is_good;
	end if;

	return query select all_aux as total, good_aux as good, bad_aux as bad;
end;
$$ language plpgsql;

create or replace function validation.re4_10_2_validation (spec int) returns table (total int, good int, bad int) as $$
begin
	return query select * from validation.re4_10_2_validation(spec, null::geometry);
end;
$$ language plpgsql;

--
-- supporting tables...
--

-- feedback visual do ponto_cotado à curva de nível mais próxima
/* create table validation.ponto_cotado_curva_de_nivel_proxima as
SELECT
  pc.identificador, 
  closest_cdn.identificador as identificador_mais_proximo,
  abs( st_z(pc.geometria) - st_z(ST_PointN(closest_cdn.geometria, 1))) as z_distance,
  ST_MakeLine( pc.geometria, ST_ClosestPoint(closest_cdn.geometria, pc.geometria)) as geometria
 FROM public.ponto_cotado as pc
CROSS JOIN LATERAL 
  (SELECT
      identificador, 
      geometria
      FROM public.curva_de_nivel ports
      ORDER BY pc.geometria <-> ports.geometria
     LIMIT 1
   ) AS closest_cdn; */

-- feedback visual da relação entre curvas de nível
/* create table validation.curva_de_nivel_proxima as
SELECT
  all_cdn.identificador, 
  closest_cdn.identificador as identificador_mais_proximo,
  round( abs(st_z(ST_PointN(all_cdn.geometria, 1)) - st_z(ST_PointN(closest_cdn.geometria, 1)))::numeric, 2) as z_distance,
  ST_MakeLine( ST_PointN(all_cdn.geometria, 1), ST_ClosestPoint(closest_cdn.geometria, ST_PointN(all_cdn.geometria, 1))) as geometria
 FROM public.curva_de_nivel as all_cdn
CROSS JOIN LATERAL 
  (SELECT
      identificador, 
      geometria
      FROM public.curva_de_nivel ports
      where all_cdn.identificador != ports.identificador
      ORDER BY ST_PointN(all_cdn.geometria, 1) <-> ports.geometria
     LIMIT 1
   ) AS closest_cdn; */

/* drop table if exists validation.curva_de_nivel_equidistancia;
create table validation.curva_de_nivel_equidistancia as
SELECT
  all_cdn.*,
  closest_cdn.identificador as identificador_mais_proximo,
  st_zmax(all_cdn.geometria) as z, 
  st_zmax(closest_cdn.geometria) as z_mais_proximo, 
  abs(st_zmax(all_cdn.geometria) - st_zmax(closest_cdn.geometria)) as equidistancia,
  closest_cdn.dist as distancia
 FROM {schema}.curva_de_nivel as all_cdn
CROSS JOIN LATERAL 
  (SELECT
      identificador, 
      geometria,
      ST_Distance(ports.geometria, all_cdn.geometria) as dist
      FROM {schema}.curva_de_nivel ports
      where all_cdn.identificador != identificador
      ORDER BY all_cdn.geometria <-> ports.geometria
     LIMIT 1
   ) AS closest_cdn; */

-- Compute DEM resolution parameters: /2 |  /4
--
/* with sources as (
	select st_union(geometria) as geometria
	from {schema}.curva_de_nivel
	union	
	select st_union(geometria) as geometria
	from {schema}.ponto_cotado
	union
	select st_union(geometria) as geometria
	from {schema}.area_trabalho
), envelope as (
select ST_Envelope(st_union(geometria)) as geometria
from sources
) select ' -txe ' || round(st_xmin(geometria)) || ' ' || round(st_xmax(geometria)) || 
' -tye ' || round(st_ymin(geometria)) || ' ' || round(st_ymax(geometria)) || 
' -outsize ' || round((st_xmax(geometria)-st_xmin(geometria))/4) || ' ' ||
round((st_ymax(geometria)-st_ymin(geometria))/4) 
from envelope;
 */
-- for first DEM (CDN)
-- gdal_grid -l validation.curva_de_nivel_points_interval -a_srs EPSG:3763 -a linear -ot Float32 -of GTiff -txe -48658 -38737 -tye 167016 171072 -outsize 2480 1014 "PG:host=localhost port=5433 user=geobox dbname=homologacao sslmode=disable" dem_linear_cdn.tif --config GDAL_NUM_THREADS ALL_CPUS
-- usar tiles, por questões de performance
-- /usr/lib/postgresql/12/bin/raster2pgsql -t 200x200 -s 3763 -d -C -M -I dem_linear_cdn.tif validation.dem_linear_cdn | psql -h localhost -p 5433 -U geobox homologacao
-- for DEM (CDN +PC)  
-- gdal_grid -l validation.curva_de_nivel_ponto_cotado -a_srs EPSG:3763 -a linear -ot Float32 -of GTiff -txe -48658 -38737 -tye 167016 171072 -outsize 2480 1014 "PG:host=localhost port=5433 user=geobox dbname=homologacao sslmode=disable" dem_linear_cdn_pc.tif --config GDAL_NUM_THREADS ALL_CPUS
-- /usr/lib/postgresql/12/bin/raster2pgsql -t 200x200 -s 3763 -d -C -M -I dem_linear_cdn_pc.tif validation.dem_linear_cdn_pc | psql -h localhost -p 5433 -U geobox homologacao
-- gdal_grid -l validation.curva_de_nivel_ponto_cotado -a_srs EPSG:3763 -a linear -ot Float32 -of GTiff -txe -24000 -22400 -tye 237000 238000 -outsize 400 250 "PG:service=ortos" dem_linear_cdn_pc.tif --config GDAL_NUM_THREADS ALL_CPUS

-- primeiro e último ponto da curva de nível
-- um ponto intercalar a cada 10 metros, para curvas de nível com mais de 10 metros
--
-- drop table if exists validation.curva_de_nivel_points_interval;
-- create table validation.curva_de_nivel_points_interval as
-- SELECT concat( identificador::text, '-', path[1]::text) as identificador, geom::geometry(POINTZ, 3763) as geometria
-- FROM (
-- SELECT cdn.identificador, (ST_DumpPoints(ST_LineInterpolatePoints(geometria, 10.0/st_length(geometria)))).*
-- from (select identificador, (ST_Dump(geometria)).geom as geometria from {schema}.curva_de_nivel) as cdn
-- where st_length(geometria) > 10.0
-- ) as pontos
-- union SELECT concat( identificador::text, '-0') as identificador, ST_PointN(geometria, 1) as geometria
-- from {schema}.curva_de_nivel cdn
-- union SELECT concat( identificador::text, '-', ST_NPoints(geometria)) as identificador, ST_PointN(geometria, -1) as geometria
-- from {schema}.curva_de_nivel cdn;


-- drop table if exists validation.curva_de_nivel_ponto_cotado;
-- create table validation.curva_de_nivel_ponto_cotado as
-- SELECT pc.identificador::text, pc.geometria
-- from {schema}.ponto_cotado pc, {schema}.valor_classifica_las vc 
-- where pc.valor_classifica_las = vc.identificador and vc.descricao = 'Terreno'
-- union
-- select * 
-- from validation.curva_de_nivel_points_interval;

-- CREATE TABLE IF NOT EXISTS validation.tin (
--     id integer generated by default as identity NOT NULL PRIMARY KEY,
--     geometria geometry(POLYGONZ, 3763) not null
-- );

-- insert into validation.tin ( geometria)
-- with tin as (SELECT ST_DelaunayTriangles(st_union(geometria)) as geom
-- from validation.curva_de_nivel_ponto_cotado cnpc)
-- select (ST_Dump(geom)).geom As geometria from tin;

create or replace function validation.create_tin() returns void as $$
declare
	atgr RECORD;
begin
	-- test if table exists and has rows
	if (select count(*) from information_schema.tables where table_schema='validation' and table_name='curva_nivel_tin') = 0 then

		drop table if exists validation.curva_nivel_tin;
		create table validation.curva_nivel_tin (
			id int4 GENERATED BY DEFAULT AS IDENTITY( INCREMENT BY 1 MINVALUE 1 MAXVALUE 2147483647 START 1 CACHE 1 NO CYCLE) NOT null,
			geometria public.geometry(polygonz, 3763) NOT null
		);

		drop table if exists validation.curva_de_nivel_points_interval_v2;
		create table validation.curva_de_nivel_points_interval_v2 as
			SELECT concat( identificador::text, '-', path[1]::text) as identificador, geom::geometry(POINTZ, 3763) as geometria
			FROM (
				SELECT cdn.identificador, (ST_DumpPoints(ST_LineInterpolatePoints(geometria, least(4.0/st_length(geometria), 1.0)))).*
					from (select identificador, (ST_Dump(geometria)).geom as geometria from {schema}.curva_de_nivel) as cdn
			) as pontos
			union SELECT concat( identificador::text, '-0') as identificador, ST_PointN(geometria, 1) as geometria
				from {schema}.curva_de_nivel cdn
			union SELECT concat( identificador::text, '-', ST_NPoints(geometria)) as identificador, ST_PointN(geometria, -1) as geometria
				from {schema}.curva_de_nivel cdn;

		for atgr in select * from validation.area_trabalho_grid loop
			insert into validation.curva_nivel_tin (geometria)
			with tin as (
				SELECT ST_DelaunayTriangles(st_union(geometria), 0.1) as geom
				from (
					select geometria from validation.curva_de_nivel_points_interval_v2
						where ST_Intersects(geometria, atgr.geometria)
					union
					select geometria from {schema}.ponto_cotado
						where ST_Intersects(geometria, atgr.geometria)
				) as foo
			) select (ST_Dump(geom)).geom As geometria from tin;
		end loop;

		CREATE INDEX curva_nivel_tin_geom_idx ON validation.curva_nivel_tin USING gist (geometria);
	end if;
end;
$$ language plpgsql;

select validation.create_tin();

CREATE OR REPLACE PROCEDURE validation.create_curva_de_nivel_segmento(
    tolerancia    double precision,
    max_vertices  integer DEFAULT 256
)
LANGUAGE plpgsql
AS $$
DECLARE
    ultimo_id uuid := '00000000-0000-0000-0000-000000000000';
    ids_lote  int;
    max_id    uuid;
    feitas    int := 0;
BEGIN
    IF tolerancia <= 0 OR tolerancia > 5 THEN
        RAISE EXCEPTION 'Tolerância % fora do intervalo razoável (0, 5] m', tolerancia;
    END IF;
    IF max_vertices < 128 THEN
        RAISE EXCEPTION 'max_vertices % é demasiado baixo; o mínimo é 128', max_vertices;
    END IF;

    IF (SELECT count(*) FROM information_schema.tables
        WHERE table_schema = 'validation' AND table_name = 'curva_de_nivel_segmento') > 0 THEN
        RAISE NOTICE 'A tabela já existe. Nada a fazer.';
        RETURN;
    END IF;

    CREATE UNLOGGED TABLE validation.curva_de_nivel_segmento (
        identificador uuid,
        z_curva       double precision,
        geom2d        geometry
    );

	INSERT INTO validation.curva_de_nivel_segmento (identificador, z_curva, geom2d)
	SELECT cn.identificador,
	       ST_Z(ST_StartPoint(cn.geometria)),
	       ST_Subdivide(ST_SimplifyPreserveTopology(ST_Force2D(cn.geometria), tolerancia), max_vertices)
	FROM {schema}.curva_de_nivel cn;

    CREATE INDEX idx_curva_de_nivel_segmento
        ON validation.curva_de_nivel_segmento USING GIST (geom2d);
    ANALYZE validation.curva_de_nivel_segmento;
END;
$$;

-- Criar área de trabalho multi-polígono para casos com múltiplas áreas de trabalho no mesmo projecto
CREATE TABLE IF NOT EXISTS validation.area_trabalho_multi AS
(
	SELECT st_multi(st_union(geometria)) as geometria
	FROM {schema}.area_trabalho
);
CREATE INDEX ON validation.area_trabalho_multi USING gist(geometria);

CREATE TABLE IF NOT EXISTS validation.no_hidro AS (
	SELECT ST_Collect(f.geometria) AS geom_col FROM (
		SELECT geometria FROM {schema}.no_hidrografico
	) AS f
);

CREATE TABLE IF NOT EXISTS validation.consistencia_valores_def (
	entidade text NULL,
	atributo text NULL,
	versao text[] NULL,
	ndd text NULL,
	valores text[] NULL
);

DELETE FROM validation.consistencia_valores_def;
INSERT INTO validation.consistencia_valores_def (entidade, atributo, versao, ndd, valores) VALUES
('adm_publica', 'valor_tipo_adm_publica', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5}'),
('adm_publica', 'valor_tipo_adm_publica', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4,5}'),
('agua_lentica', 'valor_agua_lentica', '{v1.1.2}', '1', '{1,2,3}'),
('agua_lentica', 'valor_agua_lentica', '{v1.1.2}', '2', '{1,2}'),
('agua_lentica', 'valor_agua_lentica', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('agua_lentica', 'valor_agua_lentica', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4}'),
('area_agricola_florestal_mato', 'valor_areas_agricolas_florestais_matos', '{v1.1.2}', '1', '{1,2.1,2.2,3,4.1,4.2,5}'),
('area_agricola_florestal_mato', 'valor_areas_agricolas_florestais_matos', '{v1.1.2}', '2', '{1.1,1.2,1.3,1.4,1.5,2.1,2.2,3,4.1.1,4.1.2,4.1.3,4.1.4,4.1.5,4.1.6,4.1.7,4.2.1,4.2.2,4.2.3,5}'),
('area_agricola_florestal_mato', 'valor_areas_agricolas_florestais_matos', '{v2.0.1,v2.0.2}', '1', '{1,2.1,2.2,3,4.1,4.2,4.3,5}'),
('area_agricola_florestal_mato', 'valor_areas_agricolas_florestais_matos', '{v2.0.1,v2.0.2}', '2', '{1.1,1.2,1.3,1.4,1.5,1.6,1.7,1.8,2.1,2.2,3,4.1.1,4.1.2,4.1.3,4.1.4,4.1.5,4.1.6,4.1.7,4.2.1,4.2.2,4.2.3,4.3,5}'),
('area_infra_trans_aereo', 'valor_tipo_area_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('area_infra_trans_aereo', 'valor_tipo_area_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('area_infra_trans_via_navegavel', 'valor_tipo_area_infra_trans_via_navegavel', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('area_infra_trans_via_navegavel', 'valor_tipo_area_infra_trans_via_navegavel', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('area_trabalho', 'valor_nivel_de_detalhe', '{v2.0.1,v2.0.2}', '1', '{1}'),
('area_trabalho', 'valor_nivel_de_detalhe', '{v2.0.1,v2.0.2}', '2', '{2}'),
('areas_artificializadas', 'valor_areas_artificializadas', '{v1.1.2}', '1', '{1,2,3,4,5,6,7,8,9}'),
('areas_artificializadas', 'valor_areas_artificializadas', '{v1.1.2}', '2', '{1,2,3,4,5,6,7,8,9}'),
('areas_artificializadas', 'valor_areas_artificializadas', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8,9,10,11,12,13}'),
('areas_artificializadas', 'valor_areas_artificializadas', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,8,9,10,11,12,13}'),
('barreira', 'valor_barreira', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6}'),
('barreira', 'valor_barreira', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6}'),
('cabo_electrico', 'valor_designacao_tensao', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('cabo_electrico', 'valor_designacao_tensao', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('cabo_electrico', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,0,-1}'),
('cabo_electrico', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,0,-1}'),
('conduta_de_agua', 'valor_conduta_agua', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('conduta_de_agua', 'valor_conduta_agua', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('conduta_de_agua', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,0,-1}'),
('conduta_de_agua', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,0,-1}'),
('constru_linear', 'valor_construcao_linear', '{v1.1.2}', '1', '{1,2,3,4,5,6,7,8}'),
('constru_linear', 'valor_construcao_linear', '{v1.1.2}', '2', '{1,2,3,4,5,8}'),
('constru_linear', 'valor_construcao_linear', '{v2.0.1}', '1', '{1,2,3,4,5,6,7,8,11}'),
('constru_linear', 'valor_construcao_linear', '{v2.0.1}', '2', '{1,2,3,4,5,8,11}'),
('constru_linear', 'valor_construcao_linear', '{v2.0.2}', '1', '{5,6,7,8,11,12,13,14}'),
('constru_linear', 'valor_construcao_linear', '{v2.0.2}', '2', '{5,8,11,12,13,14}'),
('constru_na_margem', 'valor_tipo_const_margem', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6}'),
('constru_na_margem', 'valor_tipo_const_margem', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6}'),
('constru_polig', 'valor_tipo_construcao', '{v1.1.2}', '1', '{1,2,3,4,5,6,7,8,10,11}'),
('constru_polig', 'valor_tipo_construcao', '{v1.1.2}', '2', '{1,2,3,4,5,6,7,8,10,11}'),
('constru_polig', 'valor_tipo_construcao', '{v2.0.1}', '1', '{3,4,5,6,7,8,10,11,12}'),
('constru_polig', 'valor_tipo_construcao', '{v2.0.1}', '2', '{3,4,5,6,7,8,10,11,12}'),
('constru_polig', 'valor_tipo_construcao', '{v2.0.2}', '1', '{3,4,5,6,7,8,10,11,12,13}'),
('constru_polig', 'valor_tipo_construcao', '{v2.0.2}', '2', '{3,4,5,6,7,8,10,11,12,13}'),
('curso_de_agua_eixo', 'valor_curso_de_agua', '{v1.1.2}', '1', '{1,2,3,4,5,6}'),
('curso_de_agua_eixo', 'valor_curso_de_agua', '{v1.1.2}', '2', '{1,2,3,4,5,6}'),
('curso_de_agua_eixo', 'valor_curso_de_agua', '{v2.0.1,v2.0.2}', '1', '{3,4,5,6,7}'),
('curso_de_agua_eixo', 'valor_curso_de_agua', '{v2.0.1,v2.0.2}', '2', '{3,4,5,6,7}'),
('curso_de_agua_eixo', 'valor_natureza', '{v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('curso_de_agua_eixo', 'valor_natureza', '{v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('curso_de_agua_eixo', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,0,-1}'),
('curso_de_agua_eixo', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,0,-1}'),
('curva_de_nivel', 'valor_tipo_curva', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('curva_de_nivel', 'valor_tipo_curva', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('designacao_local', 'valor_local_nomeado', '{v1.1.2}', '1', '{3,4,5,6.2,6.3,6.4,6.5,6.6,6.7,6.8,6.9,6.10,7.1,7.2,7.3,8,9,10,11,12,13,14,15}'),
('designacao_local', 'valor_local_nomeado', '{v1.1.2}', '2', '{1,2,3,4,5,6.1,6.2,6.3,6.4,6.5,6.6,6.7,6.8,6.9,6.10,7.1,7.2,7.3,8,9,10,11,12,13,14,15}'),
('designacao_local', 'valor_local_nomeado', '{v2.0.1,v2.0.2}', '1', '{3,4,5,6.1,6.2,6.3,6.4,6.5,6.6,6.7,6.8,6.9,6.10,6.11,6.12,6.13,7.1,7.2,7.3,8,9,10,11,12,13,14,15}'),
('designacao_local', 'valor_local_nomeado', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6.1,6.2,6.3,6.4,6.5,6.6,6.7,6.8,6.9,6.10,6.11,6.12,6.13,7.1,7.2,7.3,8,9,10,11,12,13,14,15}'),
('edificio', 'valor_condicao_const', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{3,5}'),
('edificio', 'valor_condicao_const', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{3,5}'),
('edificio', 'valor_elemento_edificio_xy', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{4,6}'),
('edificio', 'valor_elemento_edificio_xy', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{4,6}'),
('edificio', 'valor_elemento_edificio_z', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{14}'),
('edificio', 'valor_elemento_edificio_z', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{14}'),
('edificio', 'valor_forma_edificio', '{v1.1.2}', '1', '{1,2,3,4,5,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29}'),
('edificio', 'valor_forma_edificio', '{v1.1.2}', '2', '{1,2,3,4,5,7,8,9,10,12,13,14,15,16,17,18,19,20,21,23,24,25,26,27,28,29}'),
('edificio', 'valor_forma_edificio', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35}'),
('edificio', 'valor_forma_edificio', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,7,8,9,10,12,13,14,15,16,17,18,19,20,21,23,24,25,26,27,28,29,30,31,32,33,34,35}'),
('elem_assoc_agua', 'valor_elemento_associado_agua', '{v1.1.2}', '1', '{2,3,4,5,7,8,9}'),
('elem_assoc_agua', 'valor_elemento_associado_agua', '{v1.1.2}', '2', '{2,3,4,5,7,8,9}'),
('elem_assoc_agua', 'valor_elemento_associado_agua', '{v2.0.1,v2.0.2}', '1', '{2.1,2.2,3,4,5,7.1,7.2,8,9}'),
('elem_assoc_agua', 'valor_elemento_associado_agua', '{v2.0.1,v2.0.2}', '2', '{2.1,2.2,3,4,5,7.1,7.2,8,9}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v1.1.2}', '1', '{1.1,1.2,1.4,2,3,4,5,6.1,6.2,7.1,7.2,7.3,7.4,8}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v1.1.2}', '2', '{1.1,1.2,1.4,2,3,4,7.1,7.4,8}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v2.0.1}', '1', '{1.1,1.2,1.3,1.4,1.5,1.6,2,3,4,5,6.1,6.2,6.3,7.1,7.2,7.3,7.4,8,9}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v2.0.1}', '2', '{1.1,1.2,1.3,1.4,1.5,1.6,2,3,4,7.1,7.4,8}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v2.0.2}', '1', '{1.1,1.2,1.3,1.4,1.5,1.6,2,3,4,6.1,6.2,6.3,7.1,7.2,7.3,7.4,8,9}'),
('elem_assoc_eletricidade', 'valor_elemento_associado_electricidade', '{v2.0.2}', '2', '{1.1,1.2,1.3,1.4,1.5,1.6,2,3,4,7.1,7.4,8}'),
('elem_assoc_pgq', 'valor_elemento_associado_pgq', '{v1.1.2}', '1', '{1,2.1,2.2,2.3,2.4,3}'),
('elem_assoc_pgq', 'valor_elemento_associado_pgq', '{v1.1.2}', '2', '{1,2.1,2.2,2.3,2.4,3}'),
('elem_assoc_pgq', 'valor_elemento_associado_pgq', '{v2.0.1,v2.0.2}', '1', '{1,2.1,2.2,2.3,2.4,2.100,3}'),
('elem_assoc_pgq', 'valor_elemento_associado_pgq', '{v2.0.1,v2.0.2}', '2', '{1,2.1,2.2,2.3,2.4,2.100,3}'),
('elem_assoc_telecomunicacoes', 'valor_elemento_associado_telecomunicacoes', '{v1.1.2}', '1', '{1,3}'),
('elem_assoc_telecomunicacoes', 'valor_elemento_associado_telecomunicacoes', '{v1.1.2}', '2', '{3}'),
('elem_assoc_telecomunicacoes', 'valor_elemento_associado_telecomunicacoes', '{v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('elem_assoc_telecomunicacoes', 'valor_elemento_associado_telecomunicacoes', '{v2.0.1,v2.0.2}', '2', '{3}'),
('fronteira', 'valor_estado_fronteira', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('fronteira', 'valor_estado_fronteira', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('fronteira_terra_agua', 'valor_tipo_fronteira_terra_agua', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('fronteira_terra_agua', 'valor_tipo_fronteira_terra_agua', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4}'),
('infra_trans_aereo', 'valor_categoria_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('infra_trans_aereo', 'valor_categoria_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('infra_trans_aereo', 'valor_restricao_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1}'),
('infra_trans_aereo', 'valor_restricao_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1}'),
('infra_trans_aereo', 'valor_tipo_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('infra_trans_aereo', 'valor_tipo_infra_trans_aereo', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4}'),
('infra_trans_ferrov', 'valor_tipo_infra_trans_ferrov', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('infra_trans_ferrov', 'valor_tipo_infra_trans_ferrov', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('infra_trans_rodov', 'valor_tipo_infra_trans_rodov', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8,9}'),
('infra_trans_rodov', 'valor_tipo_infra_trans_rodov', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{2,4,5,6,7,8}'),
('infra_trans_via_navegavel', 'valor_tipo_infra_trans_via_navegavel', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('infra_trans_via_navegavel', 'valor_tipo_infra_trans_via_navegavel', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('inst_gestao_ambiental', 'valor_instalacao_gestao_ambiental', '{v1.1.2}', '1', '{1,2,3,4}'),
('inst_gestao_ambiental', 'valor_instalacao_gestao_ambiental', '{v1.1.2}', '2', '{1,2,3,4}'),
('inst_gestao_ambiental', 'valor_instalacao_gestao_ambiental', '{v2.0.1,v2.0.2}', '1', '{1.1,1.2,2.1,2.2,5,6}'),
('inst_gestao_ambiental', 'valor_instalacao_gestao_ambiental', '{v2.0.1,v2.0.2}', '2', '{1.1,1.2,2.1,2.2,5,6}'),
('inst_producao', 'valor_instalacao_producao', '{v1.1.2}', '1', '{1.1,1.2,1.3,1.4,2,3,4.1,4.2,4.4,5,6,7.1,7.2,7.3,8,9,10,11,12}'),
('inst_producao', 'valor_instalacao_producao', '{v1.1.2}', '2', '{1,4.1,4.2,4.4,5,6,7,8,11,12}'),
('inst_producao', 'valor_instalacao_producao', '{v2.0.1,v2.0.2}', '1', '{1.1,1.2,1.3,1.100,4.1,4.2,4.4,5,6,7.1,7.2,7.3,8,11,12,13.1,13.2,13.3,13.4,13.5,13.100}'),
('inst_producao', 'valor_instalacao_producao', '{v2.0.1,v2.0.2}', '2', '{1.1,1.2,1.3,1.100,4.1,4.2,4.4,5,6,7,8,11,12,13.1,13.2,13.3,13.4,13.5,13.100}'),
('lig_valor_tipo_circulacao_seg_via_rodov', 'valor_tipo_circulacao_id', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('lig_valor_tipo_circulacao_seg_via_rodov', 'valor_tipo_circulacao_id', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4}'),
('lig_valor_tipo_equipamento_coletivo_equip_util_coletiva', 'valor_tipo_equipamento_coletivo_id', '{v1.1.2}', '1', '{1.1,1.2,1.3,1.4,1.5,2.1,2.2,2.3,3,4.1,4.2,5,6.1,6.2,7.1,7.2,7.3,7.4,8}'),
('lig_valor_tipo_equipamento_coletivo_equip_util_coletiva', 'valor_tipo_equipamento_coletivo_id', '{v1.1.2}', '2', '{1.1,1.2,1.3,1.4,1.5,2.1,2.2,2.3,3,4.1,4.2,5,6.1,6.2,7.1,7.2,7.3,7.4,8}'),
('lig_valor_tipo_equipamento_coletivo_equip_util_coletiva', 'valor_tipo_equipamento_coletivo_id', '{v2.0.1,v2.0.2}', '1', '{1.1,1.2,1.3,1.4,1.5,2.1,2.2,2.100,3,4.1,4.2,5,6.1,6.2,7.1,7.2,7.3,7.4,7.5,8,9}'),
('lig_valor_tipo_equipamento_coletivo_equip_util_coletiva', 'valor_tipo_equipamento_coletivo_id', '{v2.0.1,v2.0.2}', '2', '{1.1,1.2,1.3,1.4,1.5,2.1,2.2,2.100,3,4.1,4.2,5,6.1,6.2,7.1,7.2,7.3,7.4,7.5,8,9}'),
('lig_valor_tipo_servico_infra_trans_rodov', 'valor_tipo_servico_id', '{v1.1.2}', '1', '{1,2,3,4,5,6,995}'),
('lig_valor_tipo_servico_infra_trans_rodov', 'valor_tipo_servico_id', '{v1.1.2}', '2', '{1,2,3,4,5,6,995}'),
('lig_valor_tipo_servico_infra_trans_rodov', 'valor_tipo_servico_id', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,995}'),
('lig_valor_tipo_servico_infra_trans_rodov', 'valor_tipo_servico_id', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,995}'),
('lig_valor_utilizacao_atual_edificio', 'valor_utilizacao_atual_id', '{v1.1.2}', '1', '{1.1,1.2,2.1,2.2,2.3,3,4.1,4.2,4.3,4.4,5.1,5.2,5.3,6.1.1,6.1.2,6.2.1,6.2.2,6.3.1,6.3.2,6.4.1,6.4.2,6.4.3,6.5,6.6,7.1,7.2,7.3,8.1,8.2,8.3,8.4,9}'),
('lig_valor_utilizacao_atual_edificio', 'valor_utilizacao_atual_id', '{v1.1.2}', '2', '{1.1,1.2,2,3,4,5,6.1.1,6.1.2,6.2.1,6.2.2,6.3.1,6.3.2,6.4.2,6.4.3,6.5,6.6,7.1,7.2,7.3,8.1,8.2,8.3,8.4,9}'),
('lig_valor_utilizacao_atual_edificio', 'valor_utilizacao_atual_id', '{v2.0.1,v2.0.2}', '1', '{1.1,1.2,2.1,2.2,2.3,3,4.1,4.2,4.3,4.4,4.5,5.1,5.2,5.3,6.1.1,6.1.2,6.2.1,6.2.2,6.3.1,6.3.2,6.4.1,6.4.2,6.4.3,6.5,6.6,7.1,7.2,7.3,8.1,8.2,8.3,8.4,9}'),
('lig_valor_utilizacao_atual_edificio', 'valor_utilizacao_atual_id', '{v2.0.1,v2.0.2}', '2', '{1.1,1.2,2,3,4,5,6.1.1,6.1.2,6.2.1,6.2.2,6.3.1,6.3.2,6.4.2,6.4.3,6.5,6.6,7.1,7.2,7.3,8.1,8.2,8.3,8.4,9}'),
('linha_de_quebra', 'valor_classifica', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,6}'),
('linha_de_quebra', 'valor_classifica', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,6}'),
('linha_de_quebra', 'valor_natureza_linha', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4}'),
('linha_de_quebra', 'valor_natureza_linha', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4}'),
('margem', 'valor_tipo_margem', '{v1.1.2}', '1', '{5,6,8,995}'),
('margem', 'valor_tipo_margem', '{v1.1.2}', '2', '{5,6,8,995}'),
('mob_urbano_sinal', 'valor_tipo_de_mob_urbano_sinal', '{v1.1.2}', '1', '{5,11,17}'),
('mob_urbano_sinal', 'valor_tipo_de_mob_urbano_sinal', '{v1.1.2}', '2', '{5,11,17}'),
('no_hidrografico', 'valor_tipo_no_hidrografico', '{v1.1.2}', '1', '{1,2,3,4,5,6}'),
('no_hidrografico', 'valor_tipo_no_hidrografico', '{v1.1.2}', '2', '{1,2,3,4,5,6}'),
('no_hidrografico', 'valor_tipo_no_hidrografico', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8}'),
('no_hidrografico', 'valor_tipo_no_hidrografico', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,8}'),
('no_trans_ferrov', 'valor_tipo_no_trans_ferrov', '{v1.1.2}', '1', '{1,2,3,4,5}'),
('no_trans_ferrov', 'valor_tipo_no_trans_ferrov', '{v1.1.2}', '2', '{1,2,3,4,5}'),
('no_trans_ferrov', 'valor_tipo_no_trans_ferrov', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7}'),
('no_trans_ferrov', 'valor_tipo_no_trans_ferrov', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7}'),
('no_trans_rodov', 'valor_tipo_no_trans_rodov', '{v1.1.2}', '1', '{1,2,3,4,5}'),
('no_trans_rodov', 'valor_tipo_no_trans_rodov', '{v1.1.2}', '2', '{1,2,3,4,5}'),
('no_trans_rodov', 'valor_tipo_no_trans_rodov', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7}'),
('no_trans_rodov', 'valor_tipo_no_trans_rodov', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7}'),
('obra_arte', 'valor_tipo_obra_arte', '{v1.1.2}', '1', '{1,2,3,4,5,6,7}'),
('obra_arte', 'valor_tipo_obra_arte', '{v1.1.2}', '2', '{1,2,3,4,5,6,7}'),
('obra_arte', 'valor_tipo_obra_arte', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,9}'),
('obra_arte', 'valor_tipo_obra_arte', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,9}'),
('oleoduto_gasoduto_subtancias_quimicas', 'valor_gasoduto_oleoduto_sub_quimicas', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('oleoduto_gasoduto_subtancias_quimicas', 'valor_gasoduto_oleoduto_sub_quimicas', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('oleoduto_gasoduto_subtancias_quimicas', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,0,-1}'),
('oleoduto_gasoduto_subtancias_quimicas', 'valor_posicao_vertical', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,0,-1}'),
('ponto_cotado', 'valor_classifica_las', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1}'),
('ponto_cotado', 'valor_classifica_las', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1}'),
('ponto_interesse', 'valor_tipo_ponto_interesse', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8,9,10,11,12,13}'),
('ponto_interesse', 'valor_tipo_ponto_interesse', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{2,4,5,6,7,8,9,10,11,12,13}'),
('seg_via_ferrea', 'valor_categoria_bitola', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,995}'),
('seg_via_ferrea', 'valor_categoria_bitola', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,995}'),
('seg_via_ferrea', 'valor_estado_linha_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,5}'),
('seg_via_ferrea', 'valor_estado_linha_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,5}'),
('seg_via_ferrea', 'valor_posicao_vertical_transportes', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{3,2,1,0,-1,-2,-3}'),
('seg_via_ferrea', 'valor_posicao_vertical_transportes', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{3,2,1,0,-1,-2,-3}'),
('seg_via_ferrea', 'valor_tipo_linha_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8}'),
('seg_via_ferrea', 'valor_tipo_linha_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,8}'),
('seg_via_ferrea', 'valor_tipo_troco_via_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('seg_via_ferrea', 'valor_tipo_troco_via_ferrea', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('seg_via_rodov', 'valor_caract_fisica_rodov', '{v1.1.2}', '1', '{1,2,3,4,5,6}'),
('seg_via_rodov', 'valor_caract_fisica_rodov', '{v1.1.2}', '2', '{1,2,3,4,5,6}'),
('seg_via_rodov', 'valor_caract_fisica_rodov', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7}'),
('seg_via_rodov', 'valor_caract_fisica_rodov', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7}'),
('seg_via_rodov', 'valor_estado_via_rodov', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,5}'),
('seg_via_rodov', 'valor_estado_via_rodov', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,5}'),
('seg_via_rodov', 'valor_posicao_vertical_transportes', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{3,2,1,0,-1,-2,-3}'),
('seg_via_rodov', 'valor_posicao_vertical_transportes', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{3,2,1,0,-1,-2,-3}'),
('seg_via_rodov', 'valor_sentido', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('seg_via_rodov', 'valor_sentido', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}'),
('seg_via_rodov', 'valor_tipo_troco_rodoviario', '{v1.1.2}', '1', '{1,2,3,4,5,6,7}'),
('seg_via_rodov', 'valor_tipo_troco_rodoviario', '{v1.1.2}', '2', '{1,2,3,4,5,6,7}'),
('seg_via_rodov', 'valor_tipo_troco_rodoviario', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8}'),
('seg_via_rodov', 'valor_tipo_troco_rodoviario', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,8}'),
('sinal_geodesico', 'valor_local_geodesico', '{v1.1.2}', '1', '{1,2,3,4,5,6,7,8,9,10,11,995}'),
('sinal_geodesico', 'valor_local_geodesico', '{v1.1.2}', '2', '{1,2,3,4,5,6,7,8,9,10,11,995}'),
('sinal_geodesico', 'valor_ordem', '{v1.1.2}', '1', '{1,2,995}'),
('sinal_geodesico', 'valor_ordem', '{v1.1.2}', '2', '{1,2,995}'),
('sinal_geodesico', 'valor_categoria', '{v2.0.1,v2.0.2}', '1', '{1,2,995}'),
('sinal_geodesico', 'valor_categoria', '{v2.0.1,v2.0.2}', '2', '{1,2,995}'),
('sinal_geodesico', 'valor_tipo_sinal_geodesico', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3,4,5}'),
('sinal_geodesico', 'valor_tipo_sinal_geodesico', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3,4,5}'),
('terreno_marginal', 'valor_tipo_terreno_marginal', '{v2.0.1,v2.0.2}', '1', '{1,2,3,4,5,6,7,8}'),
('terreno_marginal', 'valor_tipo_terreno_marginal', '{v2.0.1,v2.0.2}', '2', '{1,2,3,4,5,6,7,8}'),
('via_rodov_limite', 'valor_tipo_limite', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2}'),
('via_rodov_limite', 'valor_tipo_limite', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2}'),
('zona_humida', 'valor_zona_humida', '{v1.1.2,v2.0.1,v2.0.2}', '1', '{1,2,3}'),
('zona_humida', 'valor_zona_humida', '{v1.1.2,v2.0.1,v2.0.2}', '2', '{1,2,3}');


CREATE TABLE IF NOT EXISTS validation.consistencia_valores_report (
	tabela text NULL,
	atributo text NULL,
	valor text NULL,
	numero integer NULL
);

create or replace function validation.atualiza_consistencia_valores_report(_ndd text, _versao text) returns void language plpgsql as $$
declare
	tbl text;
	attr text;
	vals text[];

	tables cursor for
		select entidade, atributo, valores from validation.consistencia_valores_def
		where ndd = _ndd and versao::text like '%' || _versao || '%';
begin
	delete from validation.consistencia_valores_report;

	open tables;
	loop
		fetch tables into tbl, attr, vals;
		exit when not found;

		EXECUTE format('
			insert into validation.consistencia_valores_report (tabela, atributo, valor, numero)
			select ''%1$s'' as tabela, ''%2$s'' as atributo, %2$I as valor, count(*) as numero
				from {schema}.%1$I where %2$s<>all(''%3$s'')
				group by %2$s
		', tbl, attr, vals);
	end loop;
	close tables;
end; $$;


CREATE TABLE IF NOT EXISTS validation.geometrias_invalidas_report (
    tabela       text NOT NULL,
    identificador uuid NOT NULL,
    motivo       text NULL,
    geometria    geometry NULL,
    CONSTRAINT geometrias_invalidas_report_pkey PRIMARY KEY (tabela, identificador)
);

ALTER TABLE validation.geometrias_invalidas_report
    ALTER COLUMN geometria TYPE geometry
    USING geometria::geometry;

CREATE INDEX IF NOT EXISTS geometrias_invalidas_report_geom_idx
    ON validation.geometrias_invalidas_report USING GIST (geometria);


CREATE OR REPLACE FUNCTION validation.check_geometries_extensions()
RETURNS INTEGER AS $$
DECLARE
    tbl TEXT;
    uuid_ossp_available BOOLEAN;
    postgis_raster_available BOOLEAN;
    invalid_found BOOLEAN := FALSE;
    row_invalid_count BIGINT;
BEGIN
    SELECT EXISTS(
        SELECT 1 FROM pg_extension WHERE extname = 'uuid-ossp'
    ) INTO uuid_ossp_available;
    
    IF NOT uuid_ossp_available THEN
        RAISE WARNING 'Extension uuid-ossp is not installed.';
        RETURN 1;
    END IF;

    SELECT EXISTS(
        SELECT 1 FROM pg_extension WHERE extname = 'postgis_raster'
    ) INTO postgis_raster_available;
    
    IF NOT postgis_raster_available THEN
        RAISE WARNING 'Extension postgis_raster is not installed.';
        RETURN 3;
    END IF;

	DELETE FROM validation.geometrias_invalidas_report;

    FOR tbl IN 
        SELECT c.table_name::TEXT
        FROM information_schema.columns c
        JOIN information_schema.tables t 
            ON c.table_schema = t.table_schema 
            AND c.table_name = t.table_name
        WHERE c.table_schema = '{schema}'
            AND c.column_name = 'geometria'
            AND t.table_type = 'BASE TABLE'
    LOOP
        EXECUTE format(
            'INSERT INTO validation.geometrias_invalidas_report (tabela, identificador, motivo, geometria)
			SELECT %L, identificador, ST_IsValidReason(geometria), geometria
			FROM {schema}.%I
			WHERE geometria IS NOT NULL AND NOT ST_IsValid(geometria)',
			tbl, tbl
        );
        
        GET DIAGNOSTICS row_invalid_count = ROW_COUNT;
		IF row_invalid_count > 0 THEN
			invalid_found := TRUE;
		END IF;
    END LOOP;

    IF invalid_found THEN
        RETURN 2;
    END IF;

    RETURN 0;
END;
$$ LANGUAGE plpgsql;


-- drop index IF EXISTS validation.tin_geom_idx;
-- create index tin_geom_idx ON validation.tin using gist(geometria);

-- tabela para acumular os possíveis erros de consistência 3D
-- id_1, id_2 - ids dos elementos que se intersetam em 2D, mas não em 3D
-- tabela_1, tabela_2 - tabelas dos elementos que estão inconsistentes
-- geom_1, geom_2 - geometria dos elementos que estão inconsistentes
-- p_intersecao - ponto de interseção entre as duas geometrias (resulta de ST_Intersection)
-- p1_intersecao - ponto da geom_1 mais próximo do ponto de interseção
-- p2_intersecao - ponto da geom_2 mais próximo do ponto de interseção
-- delta_z - diferença de cota entre os pontos de interseção
-- regra - regra que foi violada
CREATE TABLE IF NOT EXISTS validation.intersecoes_3d (
	id_1 uuid NULL,
	id_2 uuid NULL,
	tabela_1 text NULL,
	tabela_2 text NULL,
	geom_1 public.geometry(linestringz, 3763) NULL,
	geom_2 public.geometry(linestringz, 3763) NULL,
	geometria public.geometry(pointz, 3763) NOT NULL,
	p1_intersecao public.geometry(pointz, 3763) NULL,
	p2_intersecao public.geometry(pointz, 3763) NULL,
	delta_z float8 null,
	regra text NULL
);

-- As copias desta tabela terão primary keys com o nome deste genero: intersecoes_3d_rg_4_3_2_pkey
-- quando se cria a tabela com um LIKE INCLUDING ALL os nomes das restrições são gerados automaticamente
ALTER TABLE validation.intersecoes_3d DROP CONSTRAINT IF EXISTS ponto_unico;
ALTER TABLE validation.intersecoes_3d ADD CONSTRAINT ponto_unico PRIMARY KEY (geometria);

CREATE TABLE IF NOT EXISTS validation.comissao (
	entidade text NULL,
	entidade_total integer NULL,
	entidade_duplicados integer NULL,
	geom text NULL,
	ids text NULL,
	geometria geometry(GEOMETRYZ, 3763) NULL
);

CREATE TABLE IF NOT EXISTS validation.conformidade (
	identificador uuid NULL,
	entidade text NULL,
	atributo text NULL,
	geometria geometry(linestringz, 3763) NULL
);

CREATE TABLE IF NOT EXISTS validation.descontinuidades (
	p1_id uuid NULL,
	p2_id uuid NULL,
	dist_p1_p2 double precision,
	geometria geometry(pointz, 3763) NULL,
	entidade text NULL,
	motivo text NULL
);

ALTER TABLE validation.descontinuidades ADD COLUMN IF NOT EXISTS entidade text;
ALTER TABLE validation.descontinuidades ADD COLUMN IF NOT EXISTS motivo text;


CREATE TABLE IF NOT EXISTS validation.intersecoes_2d (
    p1_id uuid NULL,
	p2_id uuid NULL,
	geometria geometry(pointz, 3763) NULL
);

ALTER TABLE validation.intersecoes_2d DROP CONSTRAINT IF EXISTS intersecoes_2d_pk;
ALTER TABLE validation.intersecoes_2d ADD CONSTRAINT intersecoes_2d_pk PRIMARY KEY (p1_id, p2_id);

CREATE SCHEMA IF NOT EXISTS errors;

CREATE TABLE IF NOT EXISTS errors.erros_3d (
	identificador uuid NULL,
	entidade text NULL,
	indice integer NULL,
	motivo text NULL,
	rule_code varchar NULL,
	geometria geometry(pointz, 3763) NULL
);

ALTER TABLE errors.erros_3d ADD COLUMN IF NOT EXISTS rule_code varchar;

ALTER TABLE errors.erros_3d DROP CONSTRAINT IF EXISTS erros_3d_pk;
ALTER TABLE errors.erros_3d ADD CONSTRAINT erros_3d_pk PRIMARY KEY (identificador, entidade, motivo, geometria);

UPDATE errors.erros_3d SET rule_code = 're3_1_1'
WHERE rule_code IS NULL AND entidade = 'curva_de_nivel' AND motivo = 'Ponto fora da linha da área de trabalho';
UPDATE errors.erros_3d SET rule_code = 're3_1_2'
WHERE rule_code IS NULL AND entidade = 'curva_de_nivel' AND motivo LIKE 'discrepância no valor de z:%';
UPDATE errors.erros_3d SET rule_code = 're4_5_2'
WHERE rule_code IS NULL AND entidade = 'curso_de_agua_eixo' AND motivo = 'ponto de inflexão';

create or replace function validation.sort_asc(p_input double precision[]) 
  returns double precision[]
as
$$
  select array_agg(i order by i asc)
  from unnest(p_input) as a(i);
$$
language sql
immutable;

create or replace function validation.sort_desc(p_input double precision[]) 
  returns double precision[]
as
$$
  select array_agg(i order by i desc)
  from unnest(p_input) as a(i);
$$
language sql
immutable;

CREATE OR REPLACE FUNCTION validation.create_missing_gist_indexes()
RETURNS INTEGER AS $$
DECLARE
    rec record;
BEGIN
    FOR rec IN 
	    with tabelas as (SELECT table_name::regclass, table_name as nome, column_name, data_type, udt_name
		FROM information_schema.columns 
		WHERE table_schema = 'public' and udt_name = 'geometry'
		order by table_name, ordinal_position),
		todos as (
		SELECT i.relname as indname,
		       i.relowner as indowner,
		       idx.indrelid::regclass as table_name,
		       am.amname as tipo_indice,
		       idx.indkey,
		       ARRAY(
		       SELECT pg_get_indexdef(idx.indexrelid, k + 1, true)
		       FROM generate_subscripts(idx.indkey, 1) as k
		       ORDER BY k
		       ) as indkey_names,
		       idx.indexprs IS NOT NULL as indexprs,
		       idx.indpred IS NOT NULL as indpred
		FROM   pg_index as idx
		JOIN   pg_class as i
		ON     i.oid = idx.indexrelid
		JOIN   pg_am as am
		ON     i.relam = am.oid
		JOIN   pg_namespace as ns
		ON     ns.oid = i.relnamespace
		AND    ns.nspname = ANY(current_schemas(false)))
		select tabelas.nome, tabelas.column_name, todos.indname, todos.tipo_indice
		from tabelas
		left join todos
		on tabelas.table_name = todos.table_name and todos.tipo_indice = 'gist'
		order by tabelas.nome
    LOOP
		IF rec.indname IS NULL and rec.nome <> 'raster_columns' THEN
			RAISE NOTICE 'NÃO EXISTE para a Tabela % Índice % Tipo %', rec.nome, rec.indname, rec.tipo_indice;
			RAISE NOTICE 'CREATE INDEX ON %.% USING GIST (%)', 'public', rec.nome, rec.column_name;
			EXECUTE format( 'CREATE INDEX ON %I.%I USING GIST (%I)', 'public', rec.nome, rec.column_name );
		ELSE
			RAISE NOTICE 'Já existe para a Tabela % Índice % Tipo %', rec.nome, rec.indname, rec.tipo_indice;
		END IF;
    END LOOP;
	RETURN 0;
END;
$$
LANGUAGE plpgsql;
