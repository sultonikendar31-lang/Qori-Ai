begin;

alter table public.notifikasi add column if not exists recipient_username text;

create or replace function public.qori_pengelola_boleh_ubah(p_username text)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_row record;
    v_data jsonb;
    v_status text;
    v_expiry timestamptz;
begin
    v_username := lower(regexp_replace(btrim(coalesce(p_username, '')), '\s+', ' ', 'g'));
    if v_username = '' then
        return false;
    end if;
    select p.role into v_role
    from public.profiles p
    where lower(regexp_replace(btrim(p.username), '\s+', ' ', 'g')) = v_username
      and p.deleted_at is null;
    if v_role is distinct from 'Pengelola' then
        return false;
    end if;
    if v_username = 'kendar sultoni' then
        return true;
    end if;

    for v_row in
        select t.pesan, t.status
        from public.permintaan_izin t
        where lower(regexp_replace(btrim(t.nama_pengelola), '\s+', ' ', 'g')) = v_username
          and t.pesan ~ '<!--qori-izin:[0-9a-f]+-->'
        order by t.tanggal desc nulls last, t.id desc
    loop
        v_data := null;
        if v_row.pesan ~ '<!--qori-izin:[0-9a-f]+-->' then
            begin
                v_data := convert_from(decode(substring(
                    v_row.pesan from '<!--qori-izin:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb -> 'data';
            exception when others then
                v_data := null;
            end;
        end if;
        if v_data is null
           or lower(regexp_replace(btrim(coalesce(v_data ->> 'username', '')), '\s+', ' ', 'g')) <> v_username then
            continue;
        end if;
        v_status := lower(coalesce(v_data ->> 'status', v_row.status, ''));
        if v_status not in ('disetujui', 'approved') then
            continue;
        end if;
        begin
            v_expiry := nullif(btrim(coalesce(v_data ->> 'berlaku_hingga', '')), '')::timestamptz;
        exception when others then
            v_expiry := null;
        end;
        if v_expiry is not null and v_expiry > now() then
            return true;
        end if;
    end loop;
    return false;
end;
$$;

revoke all on function public.qori_pengelola_boleh_ubah(text) from public, anon, authenticated;

with matched as (
    select t.id, min(p.username) as username
    from public.notifikasi t
    join public.profiles p
      on p.deleted_at is null
     and lower(regexp_replace(btrim(p.nama), '\s+', ' ', 'g'))
       = lower(regexp_replace(btrim(t.untuk_siswa), '\s+', ' ', 'g'))
    group by t.id
    having count(*) = 1
)
update public.notifikasi t
set recipient_username = matched.username
from matched
where t.id = matched.id
  and t.recipient_username is null;

create index if not exists notifikasi_recipient_username_idx
    on public.notifikasi (recipient_username, tanggal desc, id desc);

create or replace function public.qori_notifikasi_load(p_token text default '')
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
        raise exception 'Sesi tidak valid' using errcode = 28000;
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'PERAN_TIDAK_DIIZINKAN';
    end if;

    select coalesce(
        jsonb_agg(to_jsonb(t) order by t.tanggal desc nulls last, t.id desc),
        '[]'::jsonb
    )
    into v_result
    from public.notifikasi t
    where t.recipient_username = v_username
       or (t.recipient_username is null
           and lower(regexp_replace(btrim(t.untuk_siswa), '\s+', ' ', 'g'))
             = lower(regexp_replace(btrim(v_username), '\s+', ' ', 'g')));

    return v_result;
end;
$$;

create or replace function public.qori_pengumuman_save(
    p_token text default '',
    p_local_id text default '',
    p_teks text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_judul text;
    v_row public.pengumuman%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role <> 'Pengelola' or lower(v_username) <> 'kendar sultoni' then
        raise exception 'HANYA_PENGELOLA_1';
    end if;
    if p_local_id is null or btrim(p_local_id) = '' or p_teks is null or btrim(p_teks) = '' then
        raise exception 'PENGUMUMAN_TIDAK_VALID';
    end if;

    perform pg_advisory_xact_lock(hashtextextended('qori-ann:' || p_local_id, 0));
    v_judul := 'qori-ann:' || encode(convert_to(to_jsonb(p_local_id)::text, 'UTF8'), 'hex');
    select t.* into v_row
    from public.pengumuman t
    where t.judul = v_judul
    order by t.tanggal desc nulls last, t.id desc
    limit 1
    for update;
    if found then
        update public.pengumuman t
        set isi = btrim(p_teks)
        where t.id = v_row.id
        returning * into v_row;
    else
        insert into public.pengumuman t (judul, isi)
        values (v_judul, btrim(p_teks))
        returning * into v_row;
    end if;

    return to_jsonb(v_row);
end;
$$;

create or replace function public.qori_notifikasi_state_save(
    p_token text default '',
    p_source text default '',
    p_action text default ''
)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_nama text;
    v_role text;
    v_marker text;
    v_source text;
    v_pesan text;
    v_found boolean := false;
    v_row public.notifikasi%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.nama, p.role into v_nama, v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'PERAN_TIDAK_DIIZINKAN';
    end if;
    if p_source is null or btrim(p_source) = '' or p_action not in ('read', 'delete') then
        raise exception 'STATE_NOTIFIKASI_TIDAK_VALID';
    end if;

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-notif-state:' || v_username || ':' || p_source, 0));
    v_marker := '<!--qori-source:'
        || encode(convert_to(to_jsonb(p_source)::text, 'UTF8'), 'hex') || '-->';

    for v_row in
        select t.*
        from public.notifikasi t
        where t.recipient_username = v_username
           or (t.recipient_username is null
               and lower(regexp_replace(btrim(t.untuk_siswa), '\s+', ' ', 'g'))
                 = lower(regexp_replace(btrim(v_username), '\s+', ' ', 'g')))
        order by t.tanggal desc nulls last, t.id desc
    loop
        v_source := '';
        if v_row.pesan ~ '<!--qori-source:[0-9a-f]+-->' then
            begin
                v_source := convert_from(decode(substring(
                    v_row.pesan from '<!--qori-source:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb #>> '{}';
            exception when others then
                v_source := '';
            end;
        end if;
        if v_source = '' and v_row.pesan ~ '<!--qori-notif:[0-9a-f]+-->' then
            begin
                v_source := convert_from(decode(substring(
                    v_row.pesan from '<!--qori-notif:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb ->> 'source';
            exception when others then
                v_source := '';
            end;
        end if;
        if v_row.id::text <> p_source and coalesce(v_source, '') <> p_source then
            continue;
        end if;

        v_found := true;
        if p_action = 'read' then
            v_pesan := regexp_replace(v_row.pesan, '^<!--qori-deleted-->', '');
            if v_pesan !~ '<!--qori-source:[0-9a-f]+-->' then
                v_pesan := v_pesan || e'\n' || v_marker;
            end if;
            update public.notifikasi t
            set pesan = v_pesan, dibaca = true, recipient_username = v_username
            where t.id = v_row.id;
        else
            v_pesan := regexp_replace(v_row.pesan, '^<!--qori-deleted-->', '');
            if v_pesan !~ '<!--qori-source:[0-9a-f]+-->' then
                v_pesan := v_pesan || e'\n' || v_marker;
            end if;
            update public.notifikasi t
            set pesan = '<!--qori-deleted-->' || v_pesan, dibaca = true,
                recipient_username = v_username
            where t.id = v_row.id;
        end if;
    end loop;

    if not v_found then
        if p_action = 'read' then
            insert into public.notifikasi t (untuk_siswa, recipient_username, pesan, dibaca)
            values (v_nama, v_username, v_marker, true);
        else
            insert into public.notifikasi t (untuk_siswa, recipient_username, pesan, dibaca)
            values (v_nama, v_username, '<!--qori-deleted-->' || e'\n' || v_marker, true);
        end if;
    end if;

    return true;
end;
$$;

create or replace function public.qori_notifikasi_send(
    p_token text default '',
    p_recipient text default '',
    p_source text default '',
    p_teks text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_nama text;
    v_role text;
    v_recipient text;
    v_recipient_username text;
    v_recipient_nama text;
    v_match_count integer;
    v_marker text;
    v_row public.notifikasi%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.nama, p.role into v_nama, v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'PERAN_TIDAK_DIIZINKAN';
    end if;
    if p_recipient is null or btrim(p_recipient) = ''
        or p_source is null or btrim(p_source) = ''
        or p_teks is null or btrim(p_teks) = ''
        or length(p_teks) > 4000 then
        raise exception 'NOTIFIKASI_TIDAK_VALID';
    end if;

    v_recipient := btrim(p_recipient);
    select p.username, p.nama
    into v_recipient_username, v_recipient_nama
    from public.profiles p
    where p.deleted_at is null
      and lower(p.username) = lower(v_recipient);
    if not found then
        select count(*), min(p.username), min(p.nama)
        into v_match_count, v_recipient_username, v_recipient_nama
        from public.profiles p
        where p.deleted_at is null
          and lower(regexp_replace(btrim(p.nama), '\s+', ' ', 'g'))
            = lower(regexp_replace(v_recipient, '\s+', ' ', 'g'));
        if v_match_count <> 1 then
            raise exception 'PENERIMA_NOTIFIKASI_TIDAK_DITEMUKAN_ATAU_TIDAK_UNIK';
        end if;
    end if;
    if v_role = 'Siswa' and v_recipient_username <> v_username then
        raise exception 'PENERIMA_NOTIFIKASI_TIDAK_DIIZINKAN';
    end if;
    perform pg_advisory_xact_lock(hashtextextended(
        'qori-notif:' || v_recipient_username || ':' || p_source, 0));
    v_marker := '<!--qori-source:'
        || encode(convert_to(to_jsonb(p_source)::text, 'UTF8'), 'hex') || '-->';

    select t.* into v_row
    from public.notifikasi t
    where (t.recipient_username = v_recipient_username
           or (t.recipient_username is null
               and lower(regexp_replace(btrim(t.untuk_siswa), '\s+', ' ', 'g'))
                 = lower(regexp_replace(btrim(v_recipient_username), '\s+', ' ', 'g'))))
      and strpos(t.pesan, v_marker) > 0
    order by t.tanggal desc nulls last, t.id desc
    limit 1;
    if found then
        update public.notifikasi t
        set recipient_username = v_recipient_username
        where t.id = v_row.id
        returning * into v_row;
        return to_jsonb(v_row);
    end if;

    insert into public.notifikasi t (untuk_siswa, recipient_username, pesan, dibaca)
    values (coalesce(nullif(btrim(v_recipient_nama), ''), v_recipient_username),
            v_recipient_username, btrim(p_teks) || e'\n' || v_marker, false)
    returning * into v_row;
    return to_jsonb(v_row);
end;
$$;

create or replace function public.qori_izin_request_save(
    p_token text default '',
    p_local_id text default '',
    p_aksi text default '',
    p_alasan text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_nama text;
    v_role text;
    v_data jsonb;
    v_marker text;
    v_row public.permintaan_izin%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.nama, p.role into v_nama, v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role <> 'Pengelola' or lower(v_username) = 'kendar sultoni' then
        raise exception 'PERMINTAAN_IZIN_TIDAK_VALID';
    end if;
    if p_local_id is null or btrim(p_local_id) = '' or p_aksi is null or btrim(p_aksi) = '' then
        raise exception 'PERMINTAAN_IZIN_TIDAK_VALID';
    end if;

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-izin:' || v_username || ':' || p_local_id, 0));
    for v_row in
        select t.* from public.permintaan_izin t
        where lower(regexp_replace(btrim(t.nama_pengelola), '\s+', ' ', 'g'))
            = lower(regexp_replace(btrim(v_username), '\s+', ' ', 'g'))
        order by t.tanggal desc nulls last, t.id desc
    loop
        if v_row.pesan !~ '<!--qori-izin:[0-9a-f]+-->' then
            continue;
        end if;
        begin
            v_data := convert_from(decode(substring(
                v_row.pesan from '<!--qori-izin:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb -> 'data';
        exception when others then
            v_data := null;
        end;
        if v_data is null
           or lower(regexp_replace(btrim(coalesce(v_data ->> 'username', '')), '\s+', ' ', 'g')) <> v_username then
            continue;
        end if;
        if coalesce(v_data ->> 'local_id', '') = p_local_id then
            return to_jsonb(v_row);
        end if;
    end loop;

    v_data := jsonb_build_object(
        'local_id', p_local_id,
        'username', v_username,
        'nama', coalesce(nullif(btrim(v_nama), ''), v_username),
        'aksi', btrim(p_aksi),
        'alasan', coalesce(btrim(p_alasan), ''),
        'waktu', to_char(now(), 'DD/MM/YYYY HH24:MI'),
        'status', 'menunggu',
        'berlaku_hingga', ''
    );
    v_marker := '<!--qori-izin:'
        || encode(convert_to(jsonb_build_object('kind', 'izin', 'data', v_data)::text, 'UTF8'), 'hex')
        || '-->';
    insert into public.permintaan_izin t (nama_pengelola, pesan, status)
    values (v_username, v_marker, 'menunggu')
    returning * into v_row;

    return to_jsonb(v_row);
end;
$$;

create or replace function public.qori_izin_decide_save(
    p_token text default '',
    p_local_id text default '',
    p_setujui boolean default false,
    p_berlaku_hingga text default '',
    p_request_username text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_request_username text;
    v_match_count integer;
    v_data jsonb;
    v_marker text;
    v_status text;
    v_row public.permintaan_izin%rowtype;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role <> 'Pengelola' or lower(v_username) <> 'kendar sultoni' then
        raise exception 'HANYA_PENGELOLA_1';
    end if;
    if p_local_id is null or btrim(p_local_id) = '' or p_setujui is null then
        raise exception 'PERMINTAAN_IZIN_TIDAK_VALID';
    end if;
    if p_setujui and (p_berlaku_hingga is null or btrim(p_berlaku_hingga) = '') then
        raise exception 'MASA_AKTIF_IZIN_TIDAK_VALID';
    end if;

    v_request_username := lower(btrim(coalesce(p_request_username, '')));
    if v_request_username = '' then
        perform pg_advisory_xact_lock(hashtextextended(
            'qori-izin-legacy:' || p_local_id, 0));
        for v_row in
            select t.* from public.permintaan_izin t
            order by t.tanggal desc nulls last, t.id desc
            for update
        loop
            v_data := null;
            if v_row.pesan ~ '<!--qori-izin:[0-9a-f]+-->' then
                begin
                    v_data := convert_from(decode(substring(
                        v_row.pesan from '<!--qori-izin:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb -> 'data';
                exception when others then
                    v_data := null;
                end;
            end if;
            if v_row.id::text <> p_local_id
               and coalesce(v_data ->> 'local_id', '') <> p_local_id then
                continue;
            end if;
            if v_data is not null and btrim(coalesce(v_data ->> 'username', '')) <> '' then
                if v_request_username = '' then
                    v_request_username := lower(regexp_replace(
                        btrim(v_data ->> 'username'), '\s+', ' ', 'g'));
                elsif v_request_username <> lower(regexp_replace(
                        btrim(v_data ->> 'username'), '\s+', ' ', 'g')) then
                    raise exception 'LOCAL_ID_IZIN_TIDAK_UNIK';
                end if;
            else
                if v_request_username = '' then
                    v_request_username := lower(regexp_replace(
                        btrim(v_row.nama_pengelola), '\s+', ' ', 'g'));
                elsif v_request_username <> lower(regexp_replace(
                        btrim(v_row.nama_pengelola), '\s+', ' ', 'g')) then
                    raise exception 'LOCAL_ID_IZIN_TIDAK_UNIK';
                end if;
            end if;
        end loop;
    end if;
    if v_request_username = '' then
        raise exception 'PERMINTAAN_IZIN_TIDAK_DITEMUKAN';
    end if;
    select count(*), min(p.username)
    into v_match_count, v_request_username
    from public.profiles p
    where p.deleted_at is null
      and lower(p.username) = v_request_username;
    if v_match_count <> 1 then
        raise exception 'PEMILIK_IZIN_TIDAK_DITEMUKAN_ATAU_TIDAK_UNIK';
    end if;

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-izin:' || v_request_username || ':' || p_local_id, 0));
    v_status := case when p_setujui then 'disetujui' else 'ditolak' end;
    for v_row in
        select t.* from public.permintaan_izin t
        where lower(regexp_replace(btrim(t.nama_pengelola), '\s+', ' ', 'g'))
            = lower(v_request_username)
           or t.pesan ~ '<!--qori-izin:[0-9a-f]+-->'
        order by t.tanggal desc nulls last, t.id desc
        for update
    loop
        v_data := null;
        if v_row.pesan ~ '<!--qori-izin:[0-9a-f]+-->' then
            begin
                v_data := convert_from(decode(substring(
                    v_row.pesan from '<!--qori-izin:([0-9a-f]+)-->'), 'hex'), 'UTF8')::jsonb -> 'data';
            exception when others then
                v_data := null;
            end;
        end if;
        if v_row.id::text <> p_local_id and coalesce(v_data ->> 'local_id', '') <> p_local_id then
            continue;
        end if;
        if v_data is not null and btrim(coalesce(v_data ->> 'username', '')) <> ''
           and lower(regexp_replace(btrim(v_data ->> 'username'), '\s+', ' ', 'g')) <> v_request_username then
            raise exception 'IDENTITAS_IZIN_TIDAK_VALID';
        end if;
        if (v_data is null or btrim(coalesce(v_data ->> 'username', '')) = '')
           and lower(regexp_replace(btrim(v_row.nama_pengelola), '\s+', ' ', 'g')) <> v_request_username then
            continue;
        end if;
        if v_row.status <> 'menunggu' then
            if coalesce(v_data ->> 'status', v_row.status) = v_status then
                return to_jsonb(v_row);
            end if;
            raise exception 'PERMINTAAN_IZIN_SUDAH_DIPUTUSKAN';
        end if;

        if v_data is null then
            v_data := jsonb_build_object(
                'local_id', p_local_id,
                'username', v_request_username,
                'nama', v_row.nama_pengelola,
                'aksi', 'Permintaan izin',
                'alasan', regexp_replace(v_row.pesan, '^<!--qori-izin:[0-9a-f]+-->$', ''),
                'waktu', to_char(coalesce(v_row.tanggal, now()), 'DD/MM/YYYY HH24:MI'),
                'status', 'menunggu',
                'berlaku_hingga', ''
            );
        end if;
        v_data := jsonb_set(v_data, '{username}', to_jsonb(v_request_username), true);
        v_data := jsonb_set(v_data, '{status}', to_jsonb(v_status), true);
        v_data := jsonb_set(v_data, '{berlaku_hingga}',
                            to_jsonb(case when p_setujui then p_berlaku_hingga else '' end), true);
        if p_setujui then
            v_data := jsonb_set(v_data, '{disetujui_pada}',
                                to_jsonb(to_char(now(), 'DD/MM/YYYY HH24:MI')), true);
        end if;
        v_marker := '<!--qori-izin:'
            || encode(convert_to(jsonb_build_object('kind', 'izin', 'data', v_data)::text, 'UTF8'), 'hex')
            || '-->';
        update public.permintaan_izin t
        set pesan = v_marker, status = v_status
        where t.id = v_row.id
        returning * into v_row;
        return to_jsonb(v_row);
    end loop;

    raise exception 'PERMINTAAN_IZIN_TIDAK_DITEMUKAN';
end;
$$;

create or replace function public.qori_izin_decide_save(
    p_token text default '',
    p_local_id text default '',
    p_setujui boolean default false,
    p_berlaku_hingga text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
    return public.qori_izin_decide_save(
        p_token, p_local_id, p_setujui, p_berlaku_hingga, '');
end;
$$;

revoke all on function public.qori_notifikasi_load(text) from public, anon, authenticated;
revoke all on function public.qori_pengumuman_save(text, text, text) from public, anon, authenticated;
revoke all on function public.qori_notifikasi_state_save(text, text, text) from public, anon, authenticated;
revoke all on function public.qori_notifikasi_send(text, text, text, text) from public, anon, authenticated;
revoke all on function public.qori_izin_request_save(text, text, text, text) from public, anon, authenticated;
revoke all on function public.qori_izin_decide_save(text, text, boolean, text) from public, anon, authenticated;
revoke all on function public.qori_izin_decide_save(text, text, boolean, text, text) from public, anon, authenticated;
grant execute on function public.qori_notifikasi_load(text) to anon, authenticated;
grant execute on function public.qori_pengumuman_save(text, text, text) to anon, authenticated;
grant execute on function public.qori_notifikasi_state_save(text, text, text) to anon, authenticated;
grant execute on function public.qori_notifikasi_send(text, text, text, text) to anon, authenticated;
grant execute on function public.qori_izin_request_save(text, text, text, text) to anon, authenticated;
grant execute on function public.qori_izin_decide_save(text, text, boolean, text) to anon, authenticated;
grant execute on function public.qori_izin_decide_save(text, text, boolean, text, text) to anon, authenticated;

commit;
