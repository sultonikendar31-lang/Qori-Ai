-- RPC TAHAP 8 - RIWAYAT AI DAN PENGATURAN
-- Menyiapkan qori_settings_save tanpa mengubah tabel, kolom, RLS, atau policy.

begin;

create or replace function public.qori_ai_history_load(p_token text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_nama text;
    v_role text;
    v_result jsonb;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.nama, p.role into v_nama, v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'Peran tidak diizinkan membaca riwayat AI';
    end if;

    select coalesce(
        jsonb_agg(to_jsonb(t) order by t.tanggal desc nulls last, t.id desc),
        '[]'::jsonb
    )
    into v_result
    from public.riwayat_ai t
    where lower(regexp_replace(btrim(t.nama_siswa), '\s+', ' ', 'g'))
        in (
            lower(regexp_replace(btrim(coalesce(v_nama, v_username)), '\s+', ' ', 'g')),
            lower(regexp_replace(btrim(v_username), '\s+', ' ', 'g'))
        );

    return v_result;
end;
$$;

create or replace function public.qori_settings_load(p_token text default '')
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_user_id text;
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
        raise exception 'Peran tidak diizinkan membaca pengaturan';
    end if;

    v_user_id := case
        when v_role = 'Pengelola' then 'pengelola:' || v_username
        else 'siswa:' || v_username
    end;

    select coalesce(
        jsonb_agg(to_jsonb(t) order by t.updated_at desc nulls last, t.id desc),
        '[]'::jsonb
    )
    into v_result
    from public.app_settings t
    where t.user_id = v_user_id;

    return v_result;
end;
$$;

create or replace function public.qori_settings_save(
    p_token text default '',
    p_settings jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_user_id text;
    v_row public.app_settings%rowtype;
begin
    if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
        raise exception 'Format pengaturan tidak valid' using errcode = '22023';
    end if;

    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'Peran tidak diizinkan menyimpan pengaturan';
    end if;

    v_user_id := case
        when v_role = 'Pengelola' then 'pengelola:' || v_username
        else 'siswa:' || v_username
    end;

    select t.* into v_row
    from public.app_settings t
    where t.user_id = v_user_id
    order by t.updated_at desc nulls last, t.id desc
    limit 1
    for update;

    if found then
        update public.app_settings as t
        set settings = p_settings,
            updated_at = now()
        where t.id = v_row.id
        returning * into v_row;
    else
        insert into public.app_settings as t (user_id, settings, updated_at)
        values (v_user_id, p_settings, now())
        returning * into v_row;
    end if;

    return to_jsonb(v_row);
end;
$$;

revoke all on function public.qori_ai_history_load(text) from public;
revoke all on function public.qori_settings_load(text) from public;
revoke all on function public.qori_settings_save(text, jsonb) from public;
grant execute on function public.qori_ai_history_load(text) to anon, authenticated;
grant execute on function public.qori_settings_load(text) to anon, authenticated;
grant execute on function public.qori_settings_save(text, jsonb) to anon, authenticated;

grant select, insert on public.riwayat_ai to service_role;
grant select, insert, update on public.app_settings to service_role;

do $grant$
declare
    v_sequence text;
begin
    for v_sequence in
        select pg_get_serial_sequence('public.riwayat_ai', 'id')
        union all
        select pg_get_serial_sequence('public.app_settings', 'id')
    loop
        if v_sequence is not null then
            execute format('GRANT USAGE, SELECT ON SEQUENCE %s TO service_role', v_sequence);
        end if;
    end loop;
end;
$grant$;

commit;

select 'riwayat_ai' as tabel, count(*) as jumlah from public.riwayat_ai
union all
select 'app_settings', count(*) from public.app_settings;
