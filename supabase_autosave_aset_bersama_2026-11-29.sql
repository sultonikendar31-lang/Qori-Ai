begin;

do $auth$
begin
    if to_regprocedure('public.qori_pengelola_boleh_ubah(text)') is null then
        raise exception 'Jalankan supabase_autosave_komunikasi_2026-11-29.sql lebih dahulu';
    end if;
end;
$auth$;

create or replace function public.qori_assets_load(p_token text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_result jsonb;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;
    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role not in ('Pengelola', 'Siswa', 'Guru') then
        raise exception 'PERAN_TIDAK_DIIZINKAN';
    end if;

    select coalesce(
        jsonb_agg(to_jsonb(t) order by t.nama asc, t.id asc),
        '[]'::jsonb
    )
    into v_result
    from public.qori_assets t
    where t.kind = 'ui_asset'
      and t.owner_username = ''
      and t.asset_key !~ '^(student|materi):';

    return v_result;
end;
$$;

create or replace function public.qori_shared_assets_load(p_token text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_result jsonb;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'PERAN_TIDAK_DIIZINKAN';
    end if;

    select coalesce(
        jsonb_agg(to_jsonb(t) order by t.nama asc, t.id asc),
        '[]'::jsonb
    )
    into v_result
    from public.qori_assets t
    where t.kind = 'ui_asset'
      and t.owner_username = ''
      and (t.asset_key ~ '^materi:'
           or (v_role = 'Pengelola' and t.asset_key ~ '^student:'));

    return v_result;
end;
$$;

create or replace function public.qori_shared_asset_save(
    p_token text default '',
    p_asset_key text default '',
    p_nama text default '',
    p_mime text default '',
    p_content_base64 text default '',
    p_checksum text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_size bigint;
    v_max_size bigint;
    v_id bigint;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role <> 'Pengelola' or not public.qori_pengelola_boleh_ubah(v_username) then
        raise exception 'HANYA_PENGELOLA_1_ATAU_IZIN_AKTIF';
    end if;
    if p_asset_key !~ '^(student|materi):[^/[:cntrl:]]+$'
        or length(p_asset_key) > 220
        or p_nama is null or btrim(p_nama) = '' or length(p_nama) > 255
        or p_checksum !~ '^[0-9a-f]{64}$' then
        raise exception 'ASET_BERSAMA_TIDAK_VALID';
    end if;
    if p_asset_key like 'student:%' then
        if p_mime not in ('image/jpeg', 'image/png') then
            raise exception 'FORMAT_FOTO_SISWA_TIDAK_DIDUKUNG';
        end if;
        v_max_size := 2097152;
    else
        if p_mime not in ('image/jpeg', 'image/png', 'application/pdf',
                          'audio/mpeg', 'audio/wav', 'audio/x-wav') then
            raise exception 'FORMAT_LAMPIRAN_TIDAK_DIDUKUNG';
        end if;
        v_max_size := 5242880;
    end if;

    v_size := octet_length(decode(p_content_base64, 'base64'));
    if v_size is null or v_size = 0 or v_size > v_max_size then
        raise exception 'UKURAN_ASET_TIDAK_VALID';
    end if;

    insert into public.qori_assets (
        asset_key, kind, owner_username, nama, mime_type,
        size_bytes, checksum, content_base64, created_at, updated_at
    )
    values (
        p_asset_key, 'ui_asset', '', btrim(p_nama), p_mime,
        v_size, lower(p_checksum), p_content_base64, now(), now()
    )
    on conflict (asset_key) do update set
        owner_username = excluded.owner_username,
        nama = excluded.nama,
        mime_type = excluded.mime_type,
        size_bytes = excluded.size_bytes,
        checksum = excluded.checksum,
        content_base64 = excluded.content_base64,
        updated_at = now()
    returning id into v_id;

    return (
        select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb)
        from public.qori_assets t
        where t.id = v_id
    );
end;
$$;

create or replace function public.qori_shared_asset_delete(
    p_token text default '',
    p_asset_key text default ''
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role <> 'Pengelola' or not public.qori_pengelola_boleh_ubah(v_username) then
        raise exception 'HANYA_PENGELOLA_1_ATAU_IZIN_AKTIF';
    end if;
    if p_asset_key !~ '^(student|materi):[^/[:cntrl:]]+$' then
        raise exception 'ASET_BERSAMA_TIDAK_VALID';
    end if;

    delete from public.qori_assets
    where kind = 'ui_asset' and owner_username = '' and asset_key = p_asset_key;

    return true;
end;
$$;

revoke all on function public.qori_assets_load(text) from public, anon, authenticated;
revoke all on function public.qori_shared_assets_load(text) from public, anon, authenticated;
revoke all on function public.qori_shared_asset_save(text, text, text, text, text, text)
    from public, anon, authenticated;
revoke all on function public.qori_shared_asset_delete(text, text) from public, anon, authenticated;
grant execute on function public.qori_assets_load(text) to anon, authenticated;
grant execute on function public.qori_shared_assets_load(text) to anon, authenticated;
grant execute on function public.qori_shared_asset_save(text, text, text, text, text, text)
    to anon, authenticated;
grant execute on function public.qori_shared_asset_delete(text, text) to anon, authenticated;

commit;
