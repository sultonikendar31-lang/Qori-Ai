begin;

create table if not exists public.qori_reset_actions (
    action_id text primary key,
    username text not null,
    reset_siswa boolean not null,
    clear_state boolean not null,
    progress_revision jsonb not null default '{}'::jsonb,
    student_progress_revision jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default clock_timestamp()
);
alter table public.qori_reset_actions
    add column if not exists progress_revision jsonb not null default '{}'::jsonb;
alter table public.qori_reset_actions
    add column if not exists student_progress_revision jsonb not null default '{}'::jsonb;
alter table public.qori_reset_actions enable row level security;
revoke all on table public.qori_reset_actions from public, anon, authenticated;

alter table public.progress_belajar add column if not exists nama_siswa text;
alter table public.progress_belajar add column if not exists mode text;
alter table public.progress_belajar add column if not exists xp numeric not null default 0;
alter table public.progress_belajar add column if not exists level integer not null default 1;
alter table public.progress_belajar add column if not exists halaman integer not null default 1;
alter table public.progress_belajar add column if not exists skor_terakhir numeric;
alter table public.progress_belajar add column if not exists jumlah_percobaan integer not null default 0;
alter table public.progress_belajar add column if not exists materi_selesai jsonb not null default '[]'::jsonb;
alter table public.progress_belajar add column if not exists revision bigint not null default 0;

with source as (
    select pb.*,
           case lower(substring(pb.materi_id from 6))
               when 'iqro' then 'iqro'''
               when 'iqro''' then 'iqro'''
               when 'tahsin' then 'tahsin'
               when 'tahfidz' then 'tahfidz'
               else null
           end as mode_key,
           case lower(substring(pb.materi_id from 6))
               when 'iqro' then 'Iqro'''
               when 'iqro''' then 'Iqro'''
               when 'tahsin' then 'Tahsin'
               when 'tahfidz' then 'Tahfidz'
               else null
           end as mode_name
    from public.progress_belajar pb
    where pb.username is not null
      and pb.materi_id like 'mode:%'
), ranked as (
    select distinct on (source.username, source.mode_key) *
    from source
    where source.mode_key is not null
    order by source.username, source.mode_key, source.revision desc,
             source.updated_at desc nulls last, source.id desc
)
insert into public.progress_belajar (
    username, nama_siswa, materi_id, materi_nama, mode, status,
    nilai, xp, level, halaman, skor_terakhir, jumlah_percobaan,
    materi_selesai, revision, terakhir_dibuka, updated_at
)
select ranked.username,
       coalesce(nullif(ranked.nama_siswa, ''), ranked.username || ' [' || ranked.mode_key || ']'),
       'mode:' || ranked.mode_key, ranked.mode_name, ranked.mode_name, 'dalam_progres',
       ranked.xp, ranked.xp, ranked.level, ranked.halaman, ranked.skor_terakhir,
       ranked.jumlah_percobaan,
       case when jsonb_typeof(ranked.materi_selesai) = 'array'
            then ranked.materi_selesai else '[]'::jsonb end,
       ranked.revision,
       coalesce(ranked.terakhir_dibuka, ranked.updated_at, clock_timestamp()),
       coalesce(ranked.updated_at, clock_timestamp())
from ranked
on conflict (username, materi_id) do update set
    nama_siswa = excluded.nama_siswa,
    materi_nama = excluded.materi_nama,
    mode = excluded.mode,
    status = excluded.status,
    nilai = excluded.nilai,
    xp = excluded.xp,
    level = excluded.level,
    halaman = excluded.halaman,
    skor_terakhir = excluded.skor_terakhir,
    jumlah_percobaan = excluded.jumlah_percobaan,
    materi_selesai = excluded.materi_selesai,
    revision = excluded.revision,
    terakhir_dibuka = excluded.terakhir_dibuka,
    updated_at = greatest(public.progress_belajar.updated_at, excluded.updated_at);

create or replace function public.qori_progress_metadata_load(p_token text)
returns table (
    mode text,
    xp numeric,
    level integer,
    halaman integer,
    skor_terakhir numeric,
    jumlah_percobaan integer,
    materi_selesai jsonb,
    revision bigint
)
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_username text;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        return;
    end if;
    return query
    with metadata as (
        select case pb.materi_id
            when 'mode:iqro''' then 'Iqro'''
            when 'mode:tahsin' then 'Tahsin'
            when 'mode:tahfidz' then 'Tahfidz'
            else null
        end as mode,
        pb.materi_id, pb.xp, pb.level, pb.halaman, pb.skor_terakhir,
        pb.jumlah_percobaan, pb.materi_selesai, pb.revision, pb.updated_at
        from public.progress_belajar pb
        where pb.username = v_username
          and pb.materi_id like 'mode:%'
    )
    select distinct on (metadata.mode)
        metadata.mode, metadata.xp, metadata.level, metadata.halaman,
        metadata.skor_terakhir, metadata.jumlah_percobaan,
        metadata.materi_selesai, metadata.revision
    from metadata
    where metadata.mode is not null
      and metadata.materi_id = 'mode:' || lower(metadata.mode)
    order by metadata.mode, metadata.revision desc, metadata.updated_at desc nulls last;
end $$;

create or replace function public.qori_progress_save(
    p_token text,
    p_progress jsonb,
    p_reset_action_id text default ''
)
returns void
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_item record;
    v_mode text;
    v_materi_id text;
    v_materi_nama text;
    v_xp numeric;
    v_level integer;
    v_halaman integer;
    v_skor numeric;
    v_percobaan integer;
    v_materi_selesai jsonb;
    v_revision bigint;
    v_max_revision bigint;
    v_reset_revision bigint;
    v_reset_targeted boolean := false;
    v_reset public.qori_reset_actions%rowtype;
    v_existing public.progress_belajar%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid';
    end if;
    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'Peran tidak diizinkan menyimpan progress';
    end if;
    if p_progress is null or jsonb_typeof(p_progress) <> 'object' then
        raise exception 'Format progress tidak valid';
    end if;
    if coalesce(p_reset_action_id, '') !~ '^([0-9a-f]{16,64})?$' then
        raise exception 'RESET_GENERATION_TIDAK_VALID';
    end if;
    v_max_revision := floor(extract(epoch from clock_timestamp()) * 1000000000)::bigint
        + 31622400000000000;

    for v_item in select key, value from jsonb_each(p_progress) loop
        v_mode := lower(btrim(v_item.key));
        if v_mode = 'iqro' then
            v_mode := 'iqro''';
        end if;
        if v_mode not in ('iqro''', 'tahsin', 'tahfidz') then
            raise exception 'Mode progress tidak dikenali';
        end if;
        begin
            if jsonb_typeof(v_item.value) <> 'object' then
                raise exception 'Metadata progress harus berupa objek';
            end if;
            if coalesce(v_item.value ->> 'revision', '') !~ '^[0-9]+$' then
                raise exception 'Revision progress tidak valid';
            end if;
            v_revision := (v_item.value ->> 'revision')::bigint;
            if v_revision > v_max_revision then
                raise exception 'Revision progress di luar batas';
            end if;
            v_xp := greatest(coalesce((v_item.value ->> 'xp')::numeric, 0), 0);
            v_level := greatest(1, least(6, coalesce((v_item.value ->> 'level')::integer, 1)));
            v_halaman := greatest(1, coalesce((v_item.value ->> 'halaman')::integer, 1));
            v_skor := nullif(btrim(v_item.value ->> 'skor_terakhir'), '')::numeric;
            v_percobaan := greatest(0, coalesce((v_item.value ->> 'jumlah_percobaan')::integer, 0));
            if v_skor is not null and (v_skor < 0 or v_skor > 100) then
                raise exception 'Skor terakhir tidak valid';
            end if;
            if coalesce(jsonb_typeof(v_item.value -> 'materi_selesai'), '') <> 'array' then
                raise exception 'materi_selesai harus array JSONB';
            end if;
            v_materi_selesai := v_item.value -> 'materi_selesai';
            if exists (
                select 1
                from jsonb_array_elements(v_materi_selesai) as item(value)
                where jsonb_typeof(item.value) <> 'string'
            ) then
                raise exception 'materi_selesai harus berisi string';
            end if;
        exception when others then
            raise exception 'Nilai atau metadata progress untuk % harus valid', v_mode;
        end;

        v_materi_id := 'mode:' || v_mode;
        v_materi_nama := case v_mode
            when 'iqro''' then 'Iqro'''
            when 'tahsin' then 'Tahsin'
            else 'Tahfidz'
        end;
        perform pg_advisory_xact_lock(hashtextextended(v_username || ':' || v_materi_id, 0));
        select r.* into v_reset
        from public.qori_reset_actions r
        where r.username = v_username
           or (r.reset_siswa and v_role = 'Siswa')
        order by r.created_at desc, r.action_id desc
        limit 1;
        if found then
            v_reset_targeted := true;
            if v_reset_targeted and coalesce(p_reset_action_id, '') <> v_reset.action_id then
                raise exception 'RESET_GENERATION_LAMA';
            end if;
        elsif coalesce(p_reset_action_id, '') <> '' and not exists (
            select 1 from public.qori_reset_actions r
            where r.action_id = p_reset_action_id
              and not (r.username = v_username or (r.reset_siswa and v_role = 'Siswa'))
        ) then
            raise exception 'RESET_GENERATION_TIDAK_VALID';
        end if;

        select pb.* into v_existing
        from public.progress_belajar pb
        where pb.username = v_username and pb.materi_id = v_materi_id
        for update;
        if found then
            if v_revision < v_existing.revision then
                raise exception 'PROGRESS_REVISION_LEBIH_LAMA';
            end if;
            if v_revision = v_existing.revision then
                if v_existing.nilai is distinct from v_xp
                   or v_existing.xp is distinct from v_xp
                   or v_existing.level is distinct from v_level
                   or v_existing.halaman is distinct from v_halaman
                   or v_existing.skor_terakhir is distinct from v_skor
                   or v_existing.jumlah_percobaan is distinct from v_percobaan
                   or v_existing.materi_selesai is distinct from v_materi_selesai then
                    raise exception 'PROGRESS_REVISION_BENTROK';
                end if;
                continue;
            end if;
        end if;
        if v_reset_targeted then
            if v_reset.username = v_username then
                v_reset_revision := (v_reset.progress_revision ->> v_mode)::bigint;
            else
                v_reset_revision := (v_reset.student_progress_revision
                    ->> v_username ->> v_mode)::bigint;
            end if;
            v_reset_revision := greatest(coalesce(v_reset_revision, 0),
                floor(extract(epoch from v_reset.created_at) * 1000000000)::bigint);
            if v_revision <= v_reset_revision then
                raise exception 'PROGRESS_REVISION_LEBIH_LAMA';
            end if;
        end if;

        insert into public.progress_belajar (
            username, nama_siswa, materi_id, materi_nama, mode, status,
            nilai, xp, level, halaman, skor_terakhir, jumlah_percobaan,
            materi_selesai, revision, terakhir_dibuka, updated_at
        )
        values (
            v_username, v_username || ' [' || v_materi_id || ']', v_materi_id,
            v_materi_nama, v_materi_nama, 'dalam_progres', v_xp, v_xp,
            v_level, v_halaman, v_skor, v_percobaan, v_materi_selesai,
            v_revision, now(), now()
        )
        on conflict (username, materi_id) do update set
            nama_siswa = excluded.nama_siswa,
            materi_nama = excluded.materi_nama,
            mode = excluded.mode,
            status = excluded.status,
            nilai = excluded.nilai,
            xp = excluded.xp,
            level = excluded.level,
            halaman = excluded.halaman,
            skor_terakhir = excluded.skor_terakhir,
            jumlah_percobaan = excluded.jumlah_percobaan,
            materi_selesai = excluded.materi_selesai,
            revision = excluded.revision,
            terakhir_dibuka = now(),
            updated_at = now();
    end loop;
end $$;

revoke all on function public.qori_progress_metadata_load(text) from public, anon, authenticated;
revoke all on function public.qori_progress_save(text, jsonb, text)
    from public, anon, authenticated;
grant execute on function public.qori_progress_metadata_load(text) to anon, authenticated, service_role;
grant execute on function public.qori_progress_save(text, jsonb, text)
    to anon, authenticated, service_role;

do $legacy$
declare
    v_function record;
begin
    for v_function in
        select p.oid::regprocedure::text as signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname = 'qori_progress_save'
          and p.oid <> to_regprocedure(
              'public.qori_progress_save(text,jsonb,text)')::oid
    loop
        execute format('revoke all on function %s from public, anon, authenticated, service_role',
                       v_function.signature);
    end loop;
    if to_regprocedure('public.qori_progress_upsert(text,text,text,numeric)') is not null then
        revoke all on function public.qori_progress_upsert(text, text, text, numeric)
            from public, anon, authenticated;
        grant execute on function public.qori_progress_upsert(text, text, text, numeric)
            to service_role;
    end if;
end;
$legacy$;

commit;

select column_name, data_type, is_nullable, column_default
from information_schema.columns
where table_schema = 'public'
  and table_name = 'progress_belajar'
  and column_name in ('nama_siswa', 'mode', 'xp', 'level', 'halaman',
                      'skor_terakhir', 'jumlah_percobaan', 'materi_selesai', 'revision')
order by column_name;

select p.proname, p.proacl
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('qori_progress_metadata_load', 'qori_progress_save')
order by p.proname;
