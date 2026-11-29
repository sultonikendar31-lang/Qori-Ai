-- Migrasi aditif akun, profil, dan progress QORI AI.
-- Jalankan manual di Supabase SQL Editor setelah diperiksa. Tidak ada DROP/TRUNCATE/DELETE.

begin;

create extension if not exists pgcrypto with schema extensions;

create table if not exists public.profiles (
    id uuid primary key default gen_random_uuid(),
    username text not null,
    nama text not null,
    email text,
    role text not null default 'Siswa',
    password_hash text not null,
    foto text,
    created_at timestamptz not null default now(),
    target integer not null default 15,
    updated_at timestamptz not null default now(),
    session_token_hash text,
    session_expires_at timestamptz,
    deleted_at timestamptz
);

alter table public.profiles add column if not exists username text;
alter table public.profiles add column if not exists nama text;
alter table public.profiles add column if not exists email text;
alter table public.profiles add column if not exists role text;
alter table public.profiles add column if not exists password_hash text;
alter table public.profiles add column if not exists foto text;
alter table public.profiles add column if not exists created_at timestamptz default now();
alter table public.profiles add column if not exists target integer default 15;
alter table public.profiles add column if not exists updated_at timestamptz default now();
alter table public.profiles add column if not exists session_token_hash text;
alter table public.profiles add column if not exists session_expires_at timestamptz;
alter table public.profiles add column if not exists deleted_at timestamptz;

create unique index if not exists profiles_username_uidx
    on public.profiles (username);
create unique index if not exists profiles_username_normalized_uidx
    on public.profiles ((lower(regexp_replace(btrim(username), '\s+', ' ', 'g'))));

create table if not exists public.progress_belajar (
    id uuid primary key default gen_random_uuid(),
    username text not null,
    nama_siswa text,
    materi_id text not null,
    materi_nama text,
    status text not null default 'dalam_progres',
    nilai numeric not null default 0,
    terakhir_dibuka timestamptz,
    updated_at timestamptz not null default now()
);

alter table public.progress_belajar add column if not exists username text;
alter table public.progress_belajar add column if not exists nama_siswa text;
alter table public.progress_belajar add column if not exists materi_id text;
alter table public.progress_belajar add column if not exists materi_nama text;
alter table public.progress_belajar add column if not exists status text default 'dalam_progres';
alter table public.progress_belajar add column if not exists nilai numeric default 0;
alter table public.progress_belajar add column if not exists terakhir_dibuka timestamptz;
alter table public.progress_belajar add column if not exists updated_at timestamptz default now();
alter table public.progress_belajar add column if not exists mode text;
alter table public.progress_belajar add column if not exists xp numeric not null default 0;
alter table public.progress_belajar add column if not exists level integer not null default 1;
alter table public.progress_belajar add column if not exists halaman integer not null default 1;
alter table public.progress_belajar add column if not exists skor_terakhir numeric;
alter table public.progress_belajar add column if not exists jumlah_percobaan integer not null default 0;
alter table public.progress_belajar add column if not exists materi_selesai jsonb not null default '[]'::jsonb;
alter table public.progress_belajar add column if not exists revision bigint not null default 0;

do $$
declare
    v_id_type text;
    v_is_identity boolean;
    v_has_default boolean;
begin
    select data_type into v_id_type
    from information_schema.columns
    where table_schema = 'public'
      and table_name = 'progress_belajar'
      and column_name = 'id';

    select exists (
        select 1
        from pg_attribute a
        join pg_class c on c.oid = a.attrelid
        join pg_namespace n on n.oid = c.relnamespace
        where n.nspname = 'public'
          and c.relname = 'progress_belajar'
          and a.attname = 'id'
          and a.attidentity <> ''
    ) into v_is_identity;

    if v_id_type is not null and not v_is_identity then
        select exists (
            select 1
            from pg_attrdef d
            join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
            join pg_class c on c.oid = d.adrelid
            join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public'
              and c.relname = 'progress_belajar'
              and a.attname = 'id'
        ) into v_has_default;

        if not v_has_default and v_id_type = 'uuid' then
            alter table public.progress_belajar
                alter column id set default gen_random_uuid();
        elsif not v_has_default and v_id_type in ('smallint', 'integer', 'bigint') then
            create sequence if not exists public.progress_belajar_id_seq;
            alter table public.progress_belajar
                alter column id set default nextval('public.progress_belajar_id_seq');
        end if;
    end if;
end $$;

-- Baris lama tetap utuh; pemilik hanya diisi bila nama cocok dengan tepat satu profil.
update public.progress_belajar pb
set materi_id = coalesce(pb.materi_id, 'legacy:' || pb.id::text),
    materi_nama = coalesce(pb.materi_nama, nullif(btrim(pb.mode), ''), 'Progress'),
    nilai = coalesce(pb.nilai, pb.xp, 0),
    status = coalesce(nullif(btrim(pb.status), ''), 'dalam_progres'),
    terakhir_dibuka = coalesce(pb.terakhir_dibuka, pb.updated_at)
where pb.materi_id is null
   or pb.materi_nama is null
   or pb.nilai is null
   or pb.status is null
   or pb.terakhir_dibuka is null;

with matched as (
    select pb.id, min(p.username) as username
    from public.progress_belajar pb
    join public.profiles p
      on p.deleted_at is null
     and lower(regexp_replace(btrim(p.nama), '\s+', ' ', 'g'))
       = lower(regexp_replace(btrim(pb.nama_siswa), '\s+', ' ', 'g'))
    where pb.username is null
      and nullif(btrim(pb.nama_siswa), '') is not null
    group by pb.id
    having count(*) = 1
)
update public.progress_belajar pb
set username = matched.username
from matched
where pb.id = matched.id;

create unique index if not exists progress_belajar_username_materi_uidx
    on public.progress_belajar (username, materi_id);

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

create or replace function public.qori_current_username(p_token text)
returns text
language plpgsql
stable
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_username text;
begin
    if p_token is null or p_token = '' then
        return null;
    end if;
    select p.username into v_username
    from public.profiles p
    where p.session_token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
      and p.session_expires_at > now()
      and p.deleted_at is null;
    return v_username;
end $$;

create or replace function public.qori_users_login(
    p_username text,
    p_password text
)
returns table (
    id uuid,
    username text,
    nama text,
    email text,
    role text,
    foto text,
    target integer,
    session_token text
)
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_profile public.profiles%rowtype;
    v_token text;
begin
    if p_password is null then
        return;
    end if;
    select * into v_profile
    from public.profiles p
    where lower(regexp_replace(btrim(p.username), '\s+', ' ', 'g')) =
          lower(regexp_replace(btrim(p_username), '\s+', ' ', 'g'))
      and p.deleted_at is null
    limit 1;

    if not found or v_profile.password_hash is null then
        return;
    end if;
    if v_profile.password_hash not like '$2%' then
        return;
    end if;
    if extensions.crypt(p_password, v_profile.password_hash) is distinct from v_profile.password_hash then
        return;
    end if;

    v_token := encode(extensions.gen_random_bytes(32), 'hex');
    update public.profiles
    set session_token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex'),
        session_expires_at = now() + interval '12 hours',
        updated_at = now()
    where id = v_profile.id;

    return query
    select v_profile.id, v_profile.username, v_profile.nama, v_profile.email,
           v_profile.role, v_profile.foto, v_profile.target, v_token;
end $$;

create or replace function public.qori_users_has_profiles()
returns boolean
language sql
stable
security definer
set search_path = public, extensions, pg_temp
as $$
    select exists (select 1 from public.profiles);
$$;

create or replace function public.qori_users_profile(p_token text)
returns table (
    id uuid,
    username text,
    nama text,
    email text,
    role text,
    foto text,
    target integer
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
    select p.id, p.username, p.nama, p.email, p.role, p.foto, p.target
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
end $$;

create or replace function public.qori_users_update_profile(
    p_token text,
    p_nama text,
    p_email text default '',
    p_foto text default '',
    p_target integer default 15
)
returns table (
    id uuid,
    username text,
    nama text,
    email text,
    role text,
    foto text,
    target integer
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
    if p_nama is null or btrim(p_nama) = '' then
        raise exception 'Nama profil tidak boleh kosong';
    end if;
    update public.profiles as p
    set nama = btrim(p_nama),
        email = nullif(btrim(coalesce(p_email, '')), ''),
        foto = nullif(btrim(coalesce(p_foto, '')), ''),
        target = coalesce(p_target, 15),
        updated_at = now()
    where p.username = v_username and p.deleted_at is null;

    return query
    select p.id, p.username, p.nama, p.email, p.role, p.foto, p.target
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
end $$;

create or replace function public.qori_users_list(p_token text)
returns table (
    id uuid,
    username text,
    nama text,
    role text
)
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_username text;
    v_role text;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        return;
    end if;
    select p.role into v_role from public.profiles p where p.username = v_username;
    if v_role <> 'Pengelola' then
        return;
    end if;
    return query
    select p.id, p.username, p.nama, p.role
    from public.profiles p
    where p.role = 'Pengelola' and p.deleted_at is null
    order by p.username;
end $$;

create or replace function public.qori_users_register(
    p_token text,
    p_username text,
    p_nama text,
    p_password text,
    p_email text default ''
)
returns table (
    id uuid,
    username text,
    nama text,
    email text,
    role text,
    foto text,
    target integer
)
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_admin text;
    v_username text;
    v_hash text;
begin
    v_admin := public.qori_current_username(p_token);
    if v_admin is null or v_admin <> 'kendar sultoni' then
        raise exception 'Hanya Pengelola 1 yang dapat menambah akun';
    end if;
    v_username := lower(regexp_replace(btrim(coalesce(p_username, '')), '\s+', ' ', 'g'));
    if v_username = '' or p_nama is null or btrim(p_nama) = '' or p_password is null or p_password = '' then
        raise exception 'Username, nama, dan password wajib diisi';
    end if;
    if exists (select 1 from public.profiles p where p.username = v_username) then
        raise exception 'Username sudah terdaftar';
    end if;
    v_hash := extensions.crypt(p_password, extensions.gen_salt('bf'));
    insert into public.profiles (username, nama, email, role, password_hash)
    values (v_username, btrim(p_nama), nullif(btrim(coalesce(p_email, '')), ''),
            'Pengelola', v_hash);

    return query
    select p.id, p.username, p.nama, p.email, p.role, p.foto, p.target
    from public.profiles p where p.username = v_username;
end $$;

create or replace function public.qori_users_set_password(
    p_token text,
    p_username text,
    p_new_password text
)
returns text
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_current text;
    v_target text;
    v_role text;
    v_new_token text := '';
begin
    v_current := public.qori_current_username(p_token);
    if v_current is null then
        raise exception 'Sesi tidak valid';
    end if;
    if p_new_password is null or p_new_password = '' then
        raise exception 'Password baru tidak boleh kosong';
    end if;
    v_target := lower(regexp_replace(btrim(coalesce(p_username, '')), '\s+', ' ', 'g'));
    select p.role into v_role from public.profiles p
    where p.username = v_target and p.deleted_at is null;
    if not found then
        raise exception 'Akun tidak ditemukan';
    end if;
    if v_target <> v_current then
        if v_current <> 'kendar sultoni' or v_role <> 'Pengelola' then
            raise exception 'Tidak memiliki izin mengubah password akun ini';
        end if;
    end if;

    update public.profiles as p
    set password_hash = extensions.crypt(p_new_password, extensions.gen_salt('bf')),
        updated_at = now()
    where p.username = v_target and p.deleted_at is null;

    if v_target = v_current then
        v_new_token := encode(extensions.gen_random_bytes(32), 'hex');
        update public.profiles as p
        set session_token_hash = encode(extensions.digest(v_new_token, 'sha256'), 'hex'),
            session_expires_at = now() + interval '12 hours'
        where p.username = v_current;
    end if;
    return v_new_token;
end $$;

create or replace function public.qori_users_delete(p_token text, p_username text)
returns boolean
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_admin text;
    v_target text;
begin
    v_admin := public.qori_current_username(p_token);
    v_target := lower(regexp_replace(btrim(coalesce(p_username, '')), '\s+', ' ', 'g'));
    if v_admin is null or v_admin <> 'kendar sultoni'
       or v_target in ('', 'kendar sultoni', v_admin) then
        raise exception 'Akun ini tidak dapat dihapus';
    end if;
    update public.profiles as p
    set deleted_at = now(),
        session_token_hash = null,
        session_expires_at = null,
        updated_at = now()
    where p.username = v_target and p.role = 'Pengelola' and p.deleted_at is null;
    return found;
end $$;

create or replace function public.qori_progress_load(p_token text)
returns table (
    id text,
    username text,
    materi_id text,
    materi_nama text,
    status text,
    nilai numeric,
    terakhir_dibuka timestamptz,
    updated_at timestamptz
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
    select pb.id::text, pb.username, pb.materi_id, pb.materi_nama, pb.status,
           pb.nilai, pb.terakhir_dibuka, pb.updated_at
    from public.progress_belajar pb
    where pb.username = v_username
    order by pb.updated_at desc nulls last;
end $$;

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
        case pb.materi_id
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

create or replace function public.qori_progress_upsert(
    p_username text,
    p_materi_id text,
    p_materi_nama text,
    p_nilai numeric
)
returns void
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_columns text := 'username, materi_id, materi_nama, status, nilai, terakhir_dibuka, updated_at';
    v_reset_exists boolean := false;
    v_values text := format(
        '%L, %L, %L, %L, %L, now(), now()',
        p_username, p_materi_id, p_materi_nama, 'dalam_progres', p_nilai
    );
    v_updates text := '
        nilai = greatest(public.progress_belajar.nilai, excluded.nilai),
        materi_nama = excluded.materi_nama,
        status = excluded.status,
        terakhir_dibuka = now(),
        updated_at = now()';
begin
    if p_materi_id like 'mode:%'
       and to_regclass('public.qori_reset_actions') is not null then
        execute $sql$
            select exists (
                select 1
                from public.qori_reset_actions r
                where r.username = $1
                   or (r.reset_siswa and exists (
                       select 1 from public.profiles p
                       where p.username = $1
                         and p.role = 'Siswa'
                         and p.deleted_at is null
                   ))
            )
        $sql$ into v_reset_exists using p_username;
        if v_reset_exists then
            return;
        end if;
    end if;
    if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'progress_belajar' and column_name = 'nama_siswa'
    ) then
        v_columns := v_columns || ', nama_siswa';
        -- nama_siswa masih unik pada skema lama, jadi bedakan per materi_id.
        v_values := v_values || format(', %L', p_username || ' [' || p_materi_id || ']');
    end if;
    if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'progress_belajar' and column_name = 'xp'
    ) then
        v_columns := v_columns || ', xp';
        v_values := v_values || format(', %L', p_nilai);
        v_updates := v_updates || ', xp = greatest(public.progress_belajar.xp, excluded.xp)';
    end if;
    if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'progress_belajar' and column_name = 'materi_selesai'
    ) then
        v_columns := v_columns || ', materi_selesai';
        v_values := v_values || ', ''[]''::jsonb';
    end if;
    if exists (
        select 1 from information_schema.columns
        where table_schema = 'public' and table_name = 'progress_belajar' and column_name = 'mode'
    ) then
        v_columns := v_columns || ', mode';
        v_values := v_values || format(', %L', p_materi_nama);
        v_updates := v_updates || ', mode = excluded.mode';
    end if;

    execute format(
        'insert into public.progress_belajar (%s) values (%s)
         on conflict (username, materi_id) do update set %s',
        v_columns, v_values, v_updates
    );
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
    v_reset_id text;
    v_reset_username text;
    v_reset_created_at timestamptz;
    v_reset_targeted boolean := false;
    v_progress_revision jsonb;
    v_student_progress_revision jsonb;
    v_reset_revision bigint;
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
        v_reset_id := null;
        v_reset_targeted := false;
        if to_regclass('public.qori_reset_actions') is not null then
            execute $sql$
                select r.action_id, r.username, r.progress_revision,
                       r.student_progress_revision, r.created_at
                from public.qori_reset_actions r
                where r.username = $1 or (r.reset_siswa and $2 = 'Siswa')
                order by r.created_at desc, r.action_id desc
                limit 1
            $sql$ into v_reset_id, v_reset_username, v_progress_revision,
                      v_student_progress_revision, v_reset_created_at
            using v_username, v_role;
        end if;
        if v_reset_id is not null then
            v_reset_targeted := true;
            if coalesce(p_reset_action_id, '') <> v_reset_id then
                raise exception 'RESET_GENERATION_LAMA';
            end if;
        elsif coalesce(p_reset_action_id, '') <> '' then
            if to_regclass('public.qori_reset_actions') is null then
                raise exception 'RESET_GENERATION_TIDAK_VALID';
            end if;
            if not exists (
                select 1 from public.qori_reset_actions r
                where r.action_id = p_reset_action_id
                  and not (r.username = v_username or (r.reset_siswa and v_role = 'Siswa'))
            ) then
                raise exception 'RESET_GENERATION_TIDAK_VALID';
            end if;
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
            if v_reset_username = v_username then
                v_reset_revision := (v_progress_revision ->> v_mode)::bigint;
            else
                v_reset_revision := (v_student_progress_revision
                    ->> v_username ->> v_mode)::bigint;
            end if;
            v_reset_revision := greatest(coalesce(v_reset_revision, 0),
                floor(extract(epoch from v_reset_created_at) * 1000000000)::bigint);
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

create or replace function public.qori_users_migrate_json(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
    v_item record;
    v_mode record;
    v_username text;
    v_nama text;
    v_password text;
    v_hash text;
    v_mode_key text;
    v_materi_id text;
    v_materi_nama text;
    v_xp numeric;
    v_current numeric;
    v_legacy numeric;
    v_reset_exists boolean := false;
    v_profiles numeric := 0;
    v_progress numeric := 0;
    v_affected integer;
begin
    if coalesce(current_setting('request.jwt.claim.role', true), '') <> 'service_role'
       and current_user <> 'service_role' then
        raise exception 'Migrasi hanya boleh dijalankan dengan service_role key';
    end if;
    if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
        raise exception 'Payload migrasi tidak valid';
    end if;

    for v_item in select value from jsonb_array_elements(coalesce(p_payload->'profiles', '[]'::jsonb)) loop
        v_username := lower(regexp_replace(btrim(coalesce(v_item.value->>'username', '')), '\s+', ' ', 'g'));
        v_nama := btrim(coalesce(v_item.value->>'nama', ''));
        v_password := coalesce(v_item.value->>'password', '');
        v_hash := nullif(v_item.value->>'password_hash', '');
        if v_hash is null and v_password <> '' then
            v_hash := extensions.crypt(v_password, extensions.gen_salt('bf'));
        end if;
        if v_username = '' or v_nama = '' or v_hash is null then
            continue;
        end if;
        insert into public.profiles
            (username, nama, email, role, password_hash, foto, target)
        values
            (v_username, v_nama, nullif(v_item.value->>'email', ''),
             coalesce(nullif(v_item.value->>'role', ''), 'Siswa'), v_hash,
             nullif(v_item.value->>'foto', ''),
             coalesce((v_item.value->>'target')::integer, 15))
        on conflict (username) do update
        set foto = coalesce(public.profiles.foto, excluded.foto),
            target = coalesce(public.profiles.target, excluded.target),
            password_hash = coalesce(public.profiles.password_hash, excluded.password_hash),
            updated_at = now()
        where public.profiles.deleted_at is null;
        get diagnostics v_affected = row_count;
        v_profiles := v_profiles + v_affected;
    end loop;

    for v_item in select key, value from jsonb_each(coalesce(p_payload->'progress', '{}'::jsonb)) loop
        v_username := lower(regexp_replace(btrim(v_item.key), '\s+', ' ', 'g'));
        for v_mode in select key, value from jsonb_each(v_item.value) loop
            v_mode_key := lower(btrim(v_mode.key));
            if v_mode_key = 'iqro' then
                v_mode_key := 'iqro''';
            end if;
            if v_mode_key not in ('iqro''', 'tahsin', 'tahfidz') then
                continue;
            end if;
            v_materi_id := 'mode:' || v_mode_key;
            v_materi_nama := case v_mode_key
                when 'iqro''' then 'Iqro'''
                when 'tahsin' then 'Tahsin'
                else 'Tahfidz'
            end;
            v_reset_exists := false;
            if to_regclass('public.qori_reset_actions') is not null then
                execute $sql$
                    select exists (
                        select 1
                        from public.qori_reset_actions r
                        where r.username = $1
                           or (r.reset_siswa and exists (
                               select 1 from public.profiles p
                               where p.username = $1
                                 and p.role = 'Siswa'
                                 and p.deleted_at is null
                           ))
                    )
                $sql$ into v_reset_exists using v_username;
            end if;
            if v_reset_exists then
                continue;
            end if;
            v_xp := coalesce((v_mode.value #>> '{}')::numeric, 0);
            select coalesce(max(pb.nilai), 0) into v_current
            from public.progress_belajar pb
            where pb.username = v_username
              and pb.materi_id = v_materi_id;
            select coalesce(sum(pb.nilai), 0) into v_legacy
            from public.progress_belajar pb
            where pb.username = v_username
              and pb.materi_id like 'legacy:%'
              and lower(pb.materi_nama) in (
                  v_mode_key, case when v_mode_key = 'iqro''' then 'iqro' else v_mode_key end
              );
            v_xp := greatest(v_xp, v_current, v_legacy);
            perform public.qori_progress_upsert(
                v_username, v_materi_id, v_materi_nama, v_xp
            );
            v_progress := v_progress + 1;
        end loop;
    end loop;

    return jsonb_build_object(
        'profiles_diproses', v_profiles,
        'progress_diproses', v_progress,
        'migrasi_pada', now()
    );
end $$;

alter table public.profiles enable row level security;
alter table public.progress_belajar enable row level security;

revoke all on public.profiles from anon, authenticated;
revoke all on public.progress_belajar from anon, authenticated;
revoke all on function public.qori_current_username(text) from public;
revoke all on function public.qori_users_login(text, text) from public;
revoke all on function public.qori_users_has_profiles() from public;
revoke all on function public.qori_users_profile(text) from public;
revoke all on function public.qori_users_update_profile(text, text, text, text, integer) from public;
revoke all on function public.qori_users_list(text) from public;
revoke all on function public.qori_users_register(text, text, text, text, text) from public;
revoke all on function public.qori_users_set_password(text, text, text) from public;
revoke all on function public.qori_users_delete(text, text) from public;
revoke all on function public.qori_progress_load(text) from public;
revoke all on function public.qori_progress_metadata_load(text) from public;
revoke all on function public.qori_progress_upsert(text, text, text, numeric) from public, anon, authenticated;
revoke all on function public.qori_progress_save(text, jsonb, text)
    from public, anon, authenticated, service_role;
revoke all on function public.qori_users_migrate_json(jsonb) from public;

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
end;
$legacy$;

grant execute on function public.qori_users_login(text, text) to anon, authenticated, service_role;
grant execute on function public.qori_users_has_profiles() to anon, authenticated, service_role;
grant execute on function public.qori_users_profile(text) to anon, authenticated, service_role;
grant execute on function public.qori_users_update_profile(text, text, text, text, integer) to anon, authenticated, service_role;
grant execute on function public.qori_users_list(text) to anon, authenticated, service_role;
grant execute on function public.qori_users_register(text, text, text, text, text) to anon, authenticated, service_role;
grant execute on function public.qori_users_set_password(text, text, text) to anon, authenticated, service_role;
grant execute on function public.qori_users_delete(text, text) to anon, authenticated, service_role;
grant execute on function public.qori_progress_load(text) to anon, authenticated, service_role;
grant execute on function public.qori_progress_metadata_load(text) to anon, authenticated, service_role;
grant execute on function public.qori_progress_save(text, jsonb, text)
    to anon, authenticated, service_role;
grant execute on function public.qori_progress_upsert(text, text, text, numeric) to service_role;
grant execute on function public.qori_users_migrate_json(jsonb) to service_role;

commit;
