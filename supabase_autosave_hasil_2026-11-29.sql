-- AUTOSAVE HASIL UJIAN DAN RESET (ADITIF)
-- Jalankan satu kali setelah ditinjau. Tidak mengubah RLS atau data lama.
-- Kolom autosave_key nullable membuat retry tidak membuat hasil duplikat.

begin;

do $auth$
begin
    if to_regprocedure('public.qori_pengelola_boleh_ubah(text)') is null then
        raise exception 'Jalankan supabase_autosave_komunikasi_2026-11-29.sql lebih dahulu';
    end if;
end;
$auth$;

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

create index if not exists qori_reset_actions_username_idx
    on public.qori_reset_actions (username, created_at desc);
create index if not exists qori_reset_actions_global_idx
    on public.qori_reset_actions (created_at desc)
    where reset_siswa;

create table if not exists public.qori_result_receipts (
    autosave_key text primary key,
    kind text not null check (kind in ('ujian', 'game')),
    username text not null,
    payload_fingerprint jsonb not null,
    row_data jsonb not null,
    created_at timestamptz not null default now()
);

alter table public.qori_reset_actions enable row level security;
alter table public.qori_result_receipts enable row level security;
revoke all on table public.qori_reset_actions from public, anon, authenticated;
revoke all on table public.qori_result_receipts from public, anon, authenticated;

alter table public.progress_belajar add column if not exists xp numeric not null default 0;
alter table public.progress_belajar add column if not exists level integer not null default 1;
alter table public.progress_belajar add column if not exists halaman integer not null default 1;
alter table public.progress_belajar add column if not exists skor_terakhir numeric;
alter table public.progress_belajar add column if not exists jumlah_percobaan integer not null default 0;
alter table public.progress_belajar add column if not exists materi_selesai jsonb not null default '[]'::jsonb;
alter table public.progress_belajar add column if not exists revision bigint not null default 0;

alter table public.hasil_ujian
    add column if not exists autosave_key text;

create unique index if not exists hasil_ujian_autosave_key_uidx
    on public.hasil_ujian (autosave_key)
    where autosave_key is not null;

create or replace function public.qori_hasil_ujian_save(
    p_token text default '',
    p_autosave_key text default '',
    p_username text default '',
    p_is_tes boolean default false,
    p_level text default '',
    p_nama_siswa text default '',
    p_kelas text default '',
    p_materi text default '',
    p_skor integer default 0,
    p_jawaban jsonb default '[]'::jsonb,
    p_created_at timestamptz default null,
    p_reset_action_id text default ''
)
returns setof public.hasil_ujian
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_target_id public.profiles.id%type;
    v_target_nama text;
    v_target_role text;
    v_target_kelas text;
    v_nama_siswa text;
    v_kelas text;
    v_level text;
    v_materi text;
    v_row public.hasil_ujian%rowtype;
    v_receipt public.qori_result_receipts%rowtype;
    v_fingerprint jsonb;
    v_reset_id text;
    v_reset_created_at timestamptz;
    v_created_at timestamptz;
    v_canceled boolean := false;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa', 'Guru') then
        raise exception 'Peran tidak diizinkan menyimpan hasil ujian';
    end if;
    if p_autosave_key is null or p_autosave_key !~ '^[0-9a-f]{64}$'
        or p_username is null or btrim(p_username) = ''
        or p_materi is null or btrim(p_materi) = ''
        or p_skor is null or p_skor < 0 or p_skor > 100 or p_is_tes is null
        or p_jawaban is null or jsonb_typeof(p_jawaban) <> 'array'
        or p_created_at is null then
        raise exception 'HASIL_UJIAN_TIDAK_VALID';
    end if;

    select p.id, p.nama, p.role into v_target_id, v_target_nama, v_target_role
    from public.profiles p
    where p.username = btrim(p_username) and p.deleted_at is null;
    if v_target_id is null then
        raise exception 'USERNAME_HASIL_TIDAK_DITEMUKAN';
    end if;
    if v_role = 'Siswa' then
        if p_is_tes or btrim(p_username) <> v_username then
            raise exception 'Siswa hanya dapat menyimpan hasil ujian sendiri';
        end if;
    elsif v_role = 'Guru' then
        raise exception 'Guru tidak memiliki izin menyimpan hasil siswa';
    elsif p_is_tes then
        if btrim(p_username) <> v_username then
            raise exception 'Mode Tes hanya dapat menyimpan hasil pengelola sendiri';
        end if;
    elsif v_target_role <> 'Siswa' or not public.qori_pengelola_boleh_ubah(v_username) then
        raise exception 'HANYA_PENGELOLA_1_ATAU_IZIN_AKTIF';
    end if;

    select s.kelas into v_target_kelas
    from public.siswa s
    where s.profile_id = v_target_id and s.deleted_at is null
    order by s.id
    limit 1;
    v_nama_siswa := left(btrim(v_target_nama), 255);
    v_kelas := left(btrim(coalesce(nullif(v_target_kelas, ''), p_kelas, '')), 255);
    v_level := left(btrim(coalesce(p_level, '')), 255);
    v_materi := left(btrim(p_materi), 255);

    v_created_at := p_created_at;
    v_fingerprint := jsonb_build_object(
        'username', btrim(p_username), 'is_tes', p_is_tes, 'level', v_level,
        'materi', v_materi, 'skor', p_skor, 'jawaban', p_jawaban,
        'created_at', v_created_at
    );

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-autosave-user:' || btrim(p_username), 0));
    perform pg_advisory_xact_lock(hashtextextended(p_autosave_key, 0));

    select r.action_id, r.created_at into v_reset_id, v_reset_created_at
    from public.qori_reset_actions r
    where r.username = btrim(p_username)
       or (r.reset_siswa and v_target_role = 'Siswa')
    order by r.created_at desc, r.action_id desc
    limit 1;
    if v_reset_id is not null then
        v_canceled := v_created_at <= v_reset_created_at;
        if coalesce(p_reset_action_id, '') <> ''
           and p_reset_action_id <> v_reset_id
           and not exists (
               select 1
               from public.qori_reset_actions r
               where r.action_id = p_reset_action_id
                 and not (r.username = btrim(p_username)
                          or (r.reset_siswa and v_target_role = 'Siswa'))
           ) then
            v_canceled := true;
        end if;
    elsif coalesce(p_reset_action_id, '') <> '' and not exists (
        select 1 from public.qori_reset_actions r
        where r.action_id = p_reset_action_id
          and not (r.username = btrim(p_username)
                   or (r.reset_siswa and v_target_role = 'Siswa'))
    ) then
        raise exception 'RESET_GENERATION_TIDAK_VALID';
    end if;

    select r.* into v_receipt
    from public.qori_result_receipts r
    where r.autosave_key = p_autosave_key
    for update;
    if found then
        if v_receipt.kind <> 'ujian'
           or v_receipt.username <> btrim(p_username)
           or v_receipt.payload_fingerprint is distinct from v_fingerprint then
            raise exception 'AUTOSAVE_KEY_HASIL_UJIAN_SUDAH_DIPAKAI';
        end if;
        if v_canceled or not exists (
            select 1 from public.hasil_ujian h
            where h.autosave_key = p_autosave_key
        ) then
            return;
        end if;
        return next jsonb_populate_record(null::public.hasil_ujian, v_receipt.row_data);
        return;
    end if;

    select h.* into v_row
    from public.hasil_ujian h
    where h.autosave_key = p_autosave_key
    for update;
    if found then
        if v_row.username <> btrim(p_username)
           or coalesce(v_row.is_tes, false) is distinct from p_is_tes
           or v_row.level is distinct from v_level
           or v_row.materi is distinct from v_materi
           or v_row.skor is distinct from p_skor
           or v_row.jawaban is distinct from p_jawaban
           or v_row.created_at is distinct from v_created_at then
            raise exception 'AUTOSAVE_KEY_HASIL_UJIAN_SUDAH_DIPAKAI';
        end if;
        if v_canceled then
            return;
        end if;
        insert into public.qori_result_receipts (
            autosave_key, kind, username, payload_fingerprint, row_data, created_at
        ) values (
            p_autosave_key, 'ujian', btrim(p_username), v_fingerprint,
            to_jsonb(v_row), v_row.created_at
        );
        return next v_row;
        return;
    end if;

    if v_canceled then
        return;
    end if;

    insert into public.hasil_ujian (
        username, is_tes, level, nama_siswa, kelas, materi, skor, jawaban,
        created_at, autosave_key
    )
    values (
        btrim(p_username), p_is_tes, v_level, v_nama_siswa, v_kelas,
        v_materi, p_skor, p_jawaban, v_created_at, p_autosave_key
    )
    returning * into v_row;

    insert into public.qori_result_receipts (
        autosave_key, kind, username, payload_fingerprint, row_data, created_at
    ) values (
        p_autosave_key, 'ujian', btrim(p_username), v_fingerprint,
        to_jsonb(v_row), v_row.created_at
    );

    return next v_row;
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
    v_progress jsonb := '{}'::jsonb;
    v_reset public.qori_reset_actions%rowtype;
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
    if v_result <> '[]'::jsonb then
        select r.* into v_reset
        from public.qori_reset_actions r
        where r.username = v_username
           or (r.reset_siswa and v_role = 'Siswa')
        order by r.created_at desc, r.action_id desc
        limit 1;
        if found then
            v_result := jsonb_set(
                v_result, '{0,settings,_qori_reset_action_id}',
                to_jsonb(v_reset.action_id), true);
        end if;
        return v_result;
    end if;

    select r.* into v_reset
    from public.qori_reset_actions r
    where r.username = v_username
       or (r.reset_siswa and v_role = 'Siswa')
    order by r.created_at desc, r.action_id desc
    limit 1;
    if not found then
        return v_result;
    end if;

    if v_role = 'Siswa' then
        select coalesce(jsonb_object_agg(mode.mode_name, jsonb_build_object(
            'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
            'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
            'revision', baseline.revision
        )), '{}'::jsonb)
        into v_progress
        from (values
            ('Iqro''', 'iqro'''),
            ('Tahsin', 'tahsin'),
            ('Tahfidz', 'tahfidz')
        ) as mode(mode_name, mode_key)
        cross join lateral (
            select greatest(
                coalesce((
                    case when v_reset.username = v_username
                        then v_reset.progress_revision ->> mode.mode_key
                        else v_reset.student_progress_revision -> v_username ->> mode.mode_key
                    end
                )::bigint, 0),
                floor(extract(epoch from v_reset.created_at) * 1000000000)::bigint
            ) + 1 as revision
        ) as baseline;
    end if;

    return jsonb_build_array(jsonb_build_object(
        'id', 'bootstrap:' || v_reset.action_id,
        'user_id', v_user_id,
        'settings', jsonb_build_object(
            '_qori_reset_action_id', v_reset.action_id,
            '_qori_state', jsonb_build_object('progress', v_progress)
        ),
        'updated_at', v_reset.created_at
    ));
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
    v_reset_id text;
    v_incoming_reset_id text;
    v_settings_found boolean := false;
    v_bootstrap_generation boolean := false;
    v_checkpoint_actions boolean := false;
    v_reset_targeted boolean := false;
    v_base_reset_id text;
    v_base_state jsonb;
    v_base_progress jsonb;
    v_base_curriculum jsonb;
    v_settings jsonb;
    v_base jsonb;
    v_merged jsonb;
    v_row public.app_settings%rowtype;
    v_reset public.qori_reset_actions%rowtype;
    v_key text;
    v_subkey text;
    v_base_value jsonb;
    v_incoming_value jsonb;
    v_current_value jsonb;
    v_base_has boolean;
    v_incoming_has boolean;
    v_current_has boolean;
    v_incoming_state jsonb;
    v_current_state jsonb;
    v_base_queue jsonb := '[]'::jsonb;
    v_incoming_queue jsonb := '[]'::jsonb;
    v_current_queue jsonb := '[]'::jsonb;
    v_base_ids jsonb := '[]'::jsonb;
    v_current_ids jsonb := '[]'::jsonb;
    v_incoming_ids jsonb := '[]'::jsonb;
    v_seen_ids jsonb := '[]'::jsonb;
    v_queue jsonb := '[]'::jsonb;
    v_item jsonb;
    v_item_id text;
    v_replacement record;
begin
    if p_settings is null or jsonb_typeof(p_settings) <> 'object' then
        raise exception 'Format pengaturan tidak valid' using errcode = '22023';
    end if;
    v_base := p_settings -> '_qori_merge_base';
    if v_base is not null and jsonb_typeof(v_base) <> 'object' then
        raise exception 'Format basis pengaturan tidak valid' using errcode = '22023';
    end if;
    v_settings := p_settings - '_qori_merge_base';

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

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-autosave-user:' || v_username, 0));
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
    v_settings_found := found;

    select r.* into v_reset
    from public.qori_reset_actions r
    where r.username = v_username
       or (r.reset_siswa and v_role = 'Siswa')
    order by r.created_at desc, r.action_id desc
    limit 1;
    if found then
        v_reset_id := v_reset.action_id;
    end if;
    v_incoming_reset_id := coalesce(v_settings ->> '_qori_reset_action_id', '');
    v_checkpoint_actions := coalesce(
        (v_settings ->> '_qori_checkpoint')::boolean,
        exists (
            select 1
            from jsonb_array_elements(case
                when jsonb_typeof(v_settings -> '_qori_pending_actions') = 'array'
                then v_settings -> '_qori_pending_actions'
                else '[]'::jsonb
            end) as pending(action)
            where coalesce(pending.action ->> 'rpc', '') <> ''
              and coalesce(pending.action ->> 'action_id', '') ~ '^[0-9a-f]{16,64}$'
        )
    );
    v_settings := v_settings - '_qori_checkpoint';
    v_bootstrap_generation := v_reset_id is not null
        and v_incoming_reset_id <> v_reset_id
        and (v_checkpoint_actions or not v_settings_found);

    if v_reset_id is not null then
        if v_incoming_reset_id <> v_reset_id and not v_bootstrap_generation then
            raise exception 'RESET_GENERATION_LAMA';
        end if;
    end if;

    v_reset_targeted := v_reset_id is not null
        and (v_reset.username = v_username
             or (v_role = 'Siswa' and v_reset.reset_siswa));
    v_base_reset_id := coalesce(v_base ->> '_qori_reset_action_id', '');
    if v_settings_found and jsonb_typeof(v_base) = 'object'
        and v_reset_targeted
        and v_base_reset_id <> v_reset_id
        and v_incoming_reset_id = v_reset_id then
        v_base_state := case
            when jsonb_typeof(v_base -> '_qori_state') = 'object'
            then v_base -> '_qori_state'
            else '{}'::jsonb
        end;
        if v_reset.clear_state then
            v_base_state := '{}'::jsonb;
        else
            v_base_curriculum := case
                when jsonb_typeof(v_base_state -> 'curriculum') = 'object'
                then v_base_state -> 'curriculum'
                else '{}'::jsonb
            end;
            v_base_progress := jsonb_build_object(
                'Iqro''', jsonb_build_object(
                    'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                    'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                    'revision', case
                        when v_role = 'Siswa' and v_reset.reset_siswa
                        then coalesce((v_reset.student_progress_revision
                                       -> v_username ->> 'Iqro''')::bigint, 0)
                        else coalesce((v_reset.progress_revision ->> 'Iqro''')::bigint, 0)
                    end),
                'Tahsin', jsonb_build_object(
                    'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                    'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                    'revision', case
                        when v_role = 'Siswa' and v_reset.reset_siswa
                        then coalesce((v_reset.student_progress_revision
                                       -> v_username ->> 'Tahsin')::bigint, 0)
                        else coalesce((v_reset.progress_revision ->> 'Tahsin')::bigint, 0)
                    end),
                'Tahfidz', jsonb_build_object(
                    'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                    'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                    'revision', case
                        when v_role = 'Siswa' and v_reset.reset_siswa
                        then coalesce((v_reset.student_progress_revision
                                       -> v_username ->> 'Tahfidz')::bigint, 0)
                        else coalesce((v_reset.progress_revision ->> 'Tahfidz')::bigint, 0)
                    end)
            );
            v_base_state := v_base_state || jsonb_build_object(
                'progress', v_base_progress,
                'sessions', jsonb_build_object(
                    'quiz', null, 'mini', null, 'ujian', null,
                    'ujian_ai', '{}'::jsonb
                ),
                'curriculum', v_base_curriculum || jsonb_build_object(
                    'selesai', '[]'::jsonb,
                    'dipelajari', '[]'::jsonb
                )
            );
        end if;
        v_base := jsonb_set(v_base, '{_qori_state}', v_base_state, true);
        v_base := jsonb_set(
            v_base, '{_qori_reset_action_id}', to_jsonb(v_reset_id), true);
    end if;

    if v_settings_found and jsonb_typeof(v_base) = 'object' then
        v_merged := v_row.settings;
        for v_key in
            select key from (
                select key from jsonb_each(v_base)
                union
                select key from jsonb_each(v_settings)
                union
                select key from jsonb_each(v_row.settings)
            ) as settings_keys
        where not v_checkpoint_actions
        loop
            if v_key in ('_qori_pending_actions', '_qori_reset_action_id',
                         'terakhir_disimpan') then
                continue;
            end if;

            v_base_state := v_base -> '_qori_state';
            v_incoming_state := v_settings -> '_qori_state';
            v_current_state := v_row.settings -> '_qori_state';
            if v_key = '_qori_state'
                and jsonb_typeof(v_base_state) = 'object'
                and jsonb_typeof(v_incoming_state) = 'object'
                and jsonb_typeof(v_current_state) = 'object' then
                for v_subkey in
                    select key from (
                        select key from jsonb_each(v_base_state)
                        union
                        select key from jsonb_each(v_incoming_state)
                        union
                        select key from jsonb_each(v_current_state)
                    ) as state_keys
                loop
                    v_base_has := v_base_state ? v_subkey;
                    v_incoming_has := v_incoming_state ? v_subkey;
                    v_current_has := v_current_state ? v_subkey;
                    v_base_value := v_base_state -> v_subkey;
                    v_incoming_value := v_incoming_state -> v_subkey;
                    v_current_value := v_current_state -> v_subkey;
                    if (v_incoming_has is distinct from v_base_has)
                        or (v_incoming_value is distinct from v_base_value) then
                        if ((v_current_has is distinct from v_base_has)
                            or (v_current_value is distinct from v_base_value))
                            and ((v_current_has is distinct from v_incoming_has)
                                 or (v_current_value is distinct from v_incoming_value)) then
                            raise exception 'SETTINGS_CONFLICT:_qori_state.%', v_subkey;
                        end if;
                        if v_incoming_has then
                            v_merged := jsonb_set(
                                v_merged, array['_qori_state', v_subkey],
                                v_incoming_value, true);
                        else
                            v_merged := v_merged #- array['_qori_state', v_subkey];
                        end if;
                    end if;
                end loop;
                continue;
            end if;

            v_base_has := v_base ? v_key;
            v_incoming_has := v_settings ? v_key;
            v_current_has := v_row.settings ? v_key;
            v_base_value := v_base -> v_key;
            v_incoming_value := v_settings -> v_key;
            v_current_value := v_row.settings -> v_key;
            if (v_incoming_has is distinct from v_base_has)
                or (v_incoming_value is distinct from v_base_value) then
                if ((v_current_has is distinct from v_base_has)
                    or (v_current_value is distinct from v_base_value))
                    and ((v_current_has is distinct from v_incoming_has)
                         or (v_current_value is distinct from v_incoming_value)) then
                    raise exception 'SETTINGS_CONFLICT:%', v_key;
                end if;
                if v_incoming_has then
                    v_merged := jsonb_set(v_merged, array[v_key], v_incoming_value, true);
                else
                    v_merged := v_merged - v_key;
                end if;
            end if;
        end loop;

        if jsonb_typeof(v_base -> '_qori_pending_actions') = 'array' then
            v_base_queue := v_base -> '_qori_pending_actions';
        end if;
        if jsonb_typeof(v_settings -> '_qori_pending_actions') = 'array' then
            v_incoming_queue := v_settings -> '_qori_pending_actions';
        end if;
        if jsonb_typeof(v_row.settings -> '_qori_pending_actions') = 'array' then
            v_current_queue := v_row.settings -> '_qori_pending_actions';
        end if;
        select coalesce(jsonb_agg(item_id), '[]'::jsonb) into v_base_ids
        from (
            select coalesce(nullif(action ->> 'action_id', ''),
                            nullif(action ->> 'local_id', ''), action::text) as item_id
            from jsonb_array_elements(v_base_queue) as action
        ) as base_actions;
        select coalesce(jsonb_agg(item_id), '[]'::jsonb) into v_current_ids
        from (
            select coalesce(nullif(action ->> 'action_id', ''),
                            nullif(action ->> 'local_id', ''), action::text) as item_id
            from jsonb_array_elements(v_current_queue) as action
        ) as current_actions;
        select coalesce(jsonb_agg(item_id), '[]'::jsonb) into v_incoming_ids
        from (
            select coalesce(nullif(action ->> 'action_id', ''),
                            nullif(action ->> 'local_id', ''), action::text) as item_id
            from jsonb_array_elements(v_incoming_queue) as action
        ) as incoming_actions;

        for v_item in select action from jsonb_array_elements(v_current_queue) as action
        loop
            v_item_id := coalesce(nullif(v_item ->> 'action_id', ''),
                                  nullif(v_item ->> 'local_id', ''), v_item::text);
            if v_seen_ids @> jsonb_build_array(v_item_id) then
                continue;
            end if;
            if not (v_base_ids @> jsonb_build_array(v_item_id))
                or (v_incoming_ids @> jsonb_build_array(v_item_id)) then
                select action into v_replacement
                from jsonb_array_elements(v_incoming_queue) as action
                where coalesce(nullif(action ->> 'action_id', ''),
                               nullif(action ->> 'local_id', ''), action::text) = v_item_id
                limit 1;
                if found then
                    v_item := v_replacement.action;
                end if;
                v_queue := v_queue || jsonb_build_array(v_item);
                v_seen_ids := v_seen_ids || jsonb_build_array(v_item_id);
            end if;
        end loop;
        for v_item in select action from jsonb_array_elements(v_incoming_queue) as action
        loop
            v_item_id := coalesce(nullif(v_item ->> 'action_id', ''),
                                  nullif(v_item ->> 'local_id', ''), v_item::text);
            if v_seen_ids @> jsonb_build_array(v_item_id) then
                continue;
            end if;
            v_queue := v_queue || jsonb_build_array(v_item);
            v_seen_ids := v_seen_ids || jsonb_build_array(v_item_id);
        end loop;
        v_merged := jsonb_set(v_merged, '{_qori_pending_actions}', v_queue, true);
        if not v_checkpoint_actions and v_settings ? 'terakhir_disimpan' then
            v_merged := jsonb_set(
                v_merged, '{terakhir_disimpan}',
                v_settings -> 'terakhir_disimpan', true);
        end if;
        v_settings := v_merged;
    elsif v_settings_found and v_checkpoint_actions then
        v_settings := v_row.settings;
        v_settings := jsonb_set(
            v_settings, '{_qori_pending_actions}',
            coalesce(p_settings -> '_qori_pending_actions', '[]'::jsonb), true);
    end if;
    v_settings := jsonb_set(
        v_settings, '{_qori_reset_action_id}', to_jsonb(coalesce(v_reset_id, '')), true);

    if v_settings_found then
        update public.app_settings as t
        set settings = v_settings,
            updated_at = clock_timestamp()
        where t.id = v_row.id
        returning * into v_row;
    else
        insert into public.app_settings as t (user_id, settings, updated_at)
        values (v_user_id, v_settings, clock_timestamp())
        returning * into v_row;
    end if;

    return to_jsonb(v_row);
end;
$$;

create or replace function public.qori_hasil_reset_save(
    p_token text default '',
    p_reset_siswa boolean default false,
    p_clear_state boolean default false,
    p_action_id text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_username text;
    v_role text;
    v_reset_aksi public.qori_reset_actions%rowtype;
    v_current_reset public.qori_reset_actions%rowtype;
    v_reset_time timestamptz;
    v_clock_revision bigint;
    v_caller_revision bigint;
    v_target_revision bigint;
    v_user_id text;
    v_pending_actions jsonb;
    v_reset_position bigint;
    v_remaining_actions jsonb := '[]'::jsonb;
    v_is_tes boolean;
    v_ujian bigint;
    v_game bigint;
    v_progress bigint;
    v_ujian_siswa bigint := 0;
    v_game_siswa bigint := 0;
    v_progress_siswa bigint := 0;
    v_settings_siswa bigint := 0;
    v_settings_target bigint := 0;
    v_sesi_siswa bigint := 0;
    v_siswa bigint := 0;
    v_settings_pribadi bigint := 0;
    v_progress_revision jsonb;
    v_student_progress_revision jsonb := '{}'::jsonb;
    v_target record;
    v_mode record;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.role into v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'Peran tidak diizinkan mereset hasil';
    end if;
    if p_action_id is null or p_action_id !~ '^[0-9a-f]{16,64}$'
        or p_reset_siswa is null or p_clear_state is null then
        raise exception 'RESET_ACTION_ID_TIDAK_VALID';
    end if;
    if p_reset_siswa and (v_role <> 'Pengelola' or lower(v_username) <> 'kendar sultoni') then
        raise exception 'HANYA_PENGELOLA_1';
    end if;

    v_reset_time := clock_timestamp();
    v_clock_revision := floor(extract(epoch from v_reset_time) * 1000000000)::bigint;
    v_user_id := case
        when v_role = 'Pengelola' then 'pengelola:' || v_username
        else 'siswa:' || v_username
    end;

    perform pg_advisory_xact_lock(hashtextextended('qori-reset:' || p_action_id, 0));
    perform pg_advisory_xact_lock(hashtextextended(
        'qori-autosave-user:' || v_username, 0));
    select a.settings -> '_qori_pending_actions' into v_pending_actions
    from public.app_settings a
    where a.user_id = v_user_id
    order by a.updated_at desc nulls last, a.id desc
    limit 1
    for update;
    if jsonb_typeof(v_pending_actions) = 'array' then
        select min(ordinality) into v_reset_position
        from jsonb_array_elements(v_pending_actions) with ordinality as pending(action, ordinality)
        where pending.action ->> 'rpc' = 'qori_hasil_reset_save'
          and pending.action ->> 'action_id' = p_action_id;
        select coalesce(jsonb_agg(pending.action order by pending.ordinality), '[]'::jsonb)
        into v_remaining_actions
        from jsonb_array_elements(v_pending_actions) with ordinality as pending(action, ordinality)
        where not (
            pending.action ->> 'rpc' = 'qori_hasil_reset_save'
            and pending.action ->> 'action_id' = p_action_id
        ) and (
            pending.action ->> 'rpc' not in ('qori_hasil_game_save', 'qori_hasil_ujian_save')
            or (v_reset_position is not null and pending.ordinality > v_reset_position)
        );
    end if;
    if p_reset_siswa then
        for v_target in
            select p.username
            from public.profiles p
            where p.role = 'Siswa' and p.deleted_at is null
            order by p.username
        loop
            perform pg_advisory_xact_lock(hashtextextended(
                'qori-autosave-user:' || v_target.username, 0));
            for v_mode in select unnest(array['mode:iqro''', 'mode:tahsin', 'mode:tahfidz']) as materi_id
            loop
                perform pg_advisory_xact_lock(hashtextextended(
                    v_target.username || ':' || v_mode.materi_id, 0));
            end loop;
        end loop;
    end if;
    for v_mode in select unnest(array['mode:iqro''', 'mode:tahsin', 'mode:tahfidz']) as materi_id
    loop
        perform pg_advisory_xact_lock(hashtextextended(
            v_username || ':' || v_mode.materi_id, 0));
    end loop;

    if exists (
        select 1
        from public.progress_belajar p
        where p.revision >= 9223372036854775807
          and (p.username = v_username or (p_reset_siswa and exists (
              select 1 from public.profiles pr
              where pr.username = p.username
                and pr.role = 'Siswa'
                and pr.deleted_at is null
          )))
    ) then
        raise exception 'PROGRESS_REVISION_OVERFLOW';
    end if;

    select r.* into v_reset_aksi
    from public.qori_reset_actions r
    where r.action_id = p_action_id;
    if found then
        if v_reset_aksi.username <> v_username
           or v_reset_aksi.reset_siswa is distinct from p_reset_siswa
           or v_reset_aksi.clear_state is distinct from p_clear_state then
            raise exception 'RESET_ACTION_ID_SUDAH_DIPAKAI';
        end if;
        select r.* into v_current_reset
        from public.qori_reset_actions r
        where r.username = v_username
           or (r.reset_siswa and v_role = 'Siswa')
        order by r.created_at desc, r.action_id desc
        limit 1;
        return jsonb_build_object(
            'ok', true, 'duplicate', true,
            'requested_action_id', p_action_id,
            'action_id', v_current_reset.action_id,
            'username', v_current_reset.username,
            'superseded', v_current_reset.action_id <> p_action_id,
            'created_at', v_current_reset.created_at,
            'reset_siswa', v_current_reset.reset_siswa,
            'clear_state', v_current_reset.clear_state,
            'progress_revision', v_current_reset.progress_revision,
            'student_progress_revision', v_current_reset.student_progress_revision
        );
    end if;

    v_is_tes := v_role = 'Pengelola';

    with dihapus as (
        delete from public.hasil_ujian h
        where h.username = v_username and coalesce(h.is_tes, false) = v_is_tes
        returning h.id
    )
    select count(*) into v_ujian from dihapus;

    with dihapus as (
        delete from public.hasil_game h
        where h.username = v_username and coalesce(h.is_tes, false) = v_is_tes
        returning h.id
    )
    select count(*) into v_game from dihapus;

    select greatest(coalesce(max(p.revision), 0) + 1, v_clock_revision)
    into v_caller_revision
    from public.progress_belajar p
    where p.username = v_username;
    v_target_revision := v_caller_revision;

    with diubah as (
        update public.progress_belajar p
        set xp = 0, nilai = 0, skor_terakhir = 0,
            jumlah_percobaan = 0, level = 1, halaman = 1,
            materi_selesai = '[]'::jsonb,
            revision = v_target_revision,
            updated_at = v_reset_time
        where p.username = v_username
        returning p.id
    )
    select count(*) into v_progress from diubah;

    with disisipkan as (
        insert into public.progress_belajar (
            username, nama_siswa, materi_id, materi_nama, mode, status,
            nilai, xp, level, halaman, skor_terakhir, jumlah_percobaan,
            materi_selesai, revision, terakhir_dibuka, updated_at
        )
        select v_username, v_username || ' [' || mode.materi_id || ']',
               mode.materi_id, mode.mode_name, mode.mode_name, 'dalam_progres',
               0, 0, 1, 1, 0, 0, '[]'::jsonb, v_target_revision,
               v_reset_time, v_reset_time
        from (values
            ('mode:iqro''', 'Iqro'''),
            ('mode:tahsin', 'Tahsin'),
            ('mode:tahfidz', 'Tahfidz')
        ) as mode(materi_id, mode_name)
        on conflict (username, materi_id) do update set
            nama_siswa = excluded.nama_siswa,
            materi_nama = excluded.materi_nama,
            mode = excluded.mode,
            status = excluded.status,
            nilai = 0,
            xp = 0,
            level = 1,
            halaman = 1,
            skor_terakhir = 0,
            jumlah_percobaan = 0,
            materi_selesai = '[]'::jsonb,
            revision = excluded.revision,
            terakhir_dibuka = excluded.terakhir_dibuka,
            updated_at = excluded.updated_at
        returning id
    )
    select count(*) into v_progress from disisipkan;

    if p_reset_siswa then
        with diubah as (
            update public.profiles p
            set session_token_hash = null,
                session_expires_at = null,
                updated_at = now()
            where p.role = 'Siswa'
              and p.deleted_at is null
              and p.session_token_hash is not null
            returning p.id
        )
        select count(*) into v_sesi_siswa from diubah;

        with dihapus as (
            delete from public.hasil_ujian h
            where exists (
                select 1 from public.profiles p
                where p.username = h.username
                  and p.role = 'Siswa'
                  and p.deleted_at is null
            )
            returning h.id
        )
        select count(*) into v_ujian_siswa from dihapus;

        with dihapus as (
            delete from public.hasil_game h
            where exists (
                select 1 from public.profiles p
                where p.username = h.username
                  and p.role = 'Siswa'
                  and p.deleted_at is null
            )
            returning h.id
        )
        select count(*) into v_game_siswa from dihapus;

        for v_target in
            select p.username
            from public.profiles p
            where p.role = 'Siswa' and p.deleted_at is null
            order by p.username
        loop
            select greatest(coalesce(max(p.revision), 0) + 1, v_clock_revision)
            into v_target_revision
            from public.progress_belajar p
            where p.username = v_target.username;

            with diubah as (
                update public.progress_belajar p
                set xp = 0, nilai = 0, skor_terakhir = 0,
                    jumlah_percobaan = 0, level = 1, halaman = 1,
                    materi_selesai = '[]'::jsonb,
                    revision = v_target_revision,
                    updated_at = v_reset_time
                where p.username = v_target.username
                returning p.id
            )
            select count(*) into v_progress_siswa from diubah;

            insert into public.progress_belajar (
                username, nama_siswa, materi_id, materi_nama, mode, status,
                nilai, xp, level, halaman, skor_terakhir, jumlah_percobaan,
                materi_selesai, revision, terakhir_dibuka, updated_at
            )
            select v_target.username, v_target.username || ' [' || mode.materi_id || ']',
                   mode.materi_id, mode.mode_name, mode.mode_name, 'dalam_progres',
                   0, 0, 1, 1, 0, 0, '[]'::jsonb, v_target_revision,
                   v_reset_time, v_reset_time
            from (values
                ('mode:iqro''', 'Iqro'''),
                ('mode:tahsin', 'Tahsin'),
                ('mode:tahfidz', 'Tahfidz')
            ) as mode(materi_id, mode_name)
            on conflict (username, materi_id) do update set
                nama_siswa = excluded.nama_siswa,
                materi_nama = excluded.materi_nama,
                mode = excluded.mode,
                status = excluded.status,
                nilai = 0,
                xp = 0,
                level = 1,
                halaman = 1,
                skor_terakhir = 0,
                jumlah_percobaan = 0,
                materi_selesai = '[]'::jsonb,
                revision = excluded.revision,
                terakhir_dibuka = excluded.terakhir_dibuka,
                updated_at = excluded.updated_at;

            with diubah as (
                update public.app_settings a
                set settings = coalesce(a.settings, '{}'::jsonb) || jsonb_build_object(
                        '_qori_state', case when p_clear_state then '{}'::jsonb else
                            coalesce(a.settings -> '_qori_state', '{}'::jsonb)
                            || jsonb_build_object(
                                'progress', jsonb_build_object(
                                    'Iqro''', jsonb_build_object(
                                        'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                        'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                        'revision', v_target_revision),
                                    'Tahsin', jsonb_build_object(
                                        'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                        'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                        'revision', v_target_revision),
                                    'Tahfidz', jsonb_build_object(
                                        'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                        'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                        'revision', v_target_revision)
                                ),
                                'sessions', jsonb_build_object(
                                    'quiz', null, 'mini', null, 'ujian', null,
                                    'ujian_ai', '{}'::jsonb
                                ),
                                'curriculum', coalesce(
                                    a.settings -> '_qori_state' -> 'curriculum',
                                    '{}'::jsonb
                                ) || jsonb_build_object(
                                    'selesai', '[]'::jsonb,
                                    'dipelajari', '[]'::jsonb
                                )
                            ) end,
                        '_qori_pending_actions', coalesce((
                            select jsonb_agg(pending.action order by pending.ordinality)
                            from jsonb_array_elements(case
                                when jsonb_typeof(a.settings -> '_qori_pending_actions') = 'array'
                                then a.settings -> '_qori_pending_actions'
                                else '[]'::jsonb
                            end) with ordinality as pending(action, ordinality)
                            where pending.action ->> 'rpc' not in (
                                'qori_hasil_game_save', 'qori_hasil_ujian_save')
                        ), '[]'::jsonb),
                        '_qori_reset_action_id', p_action_id
                    ),
                    updated_at = v_reset_time
                where a.user_id = 'siswa:' || v_target.username
                returning a.id
            )
            select count(*) into v_settings_target from diubah;
            v_settings_siswa := v_settings_siswa + v_settings_target;

            v_student_progress_revision := v_student_progress_revision || jsonb_build_object(
                v_target.username, jsonb_build_object(
                    'Iqro''', v_target_revision,
                    'Tahsin', v_target_revision,
                    'Tahfidz', v_target_revision
                )
            );
            v_progress_siswa := v_progress_siswa + 3;
        end loop;

        with diubah as (
            update public.siswa s
            set nilai_tahsin = 0, nilai_tahfidz = 0, updated_at = now()
            where s.deleted_at is null
            returning s.id
        )
        select count(*) into v_siswa from diubah;
    end if;

    with diubah as (
        update public.app_settings a
        set settings = coalesce(a.settings, '{}'::jsonb) || jsonb_build_object(
                '_qori_state', case when p_clear_state then '{}'::jsonb else
                    coalesce(a.settings -> '_qori_state', '{}'::jsonb)
                    || jsonb_build_object(
                        'progress', jsonb_build_object(
                            'Iqro''', jsonb_build_object(
                                'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                'revision', v_caller_revision),
                            'Tahsin', jsonb_build_object(
                                'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                'revision', v_caller_revision),
                            'Tahfidz', jsonb_build_object(
                                'xp', 0, 'level', 1, 'halaman', 1, 'skor_terakhir', 0,
                                'jumlah_percobaan', 0, 'materi_selesai', '[]'::jsonb,
                                'revision', v_caller_revision)
                        ),
                        'sessions', jsonb_build_object(
                            'quiz', null, 'mini', null, 'ujian', null,
                            'ujian_ai', '{}'::jsonb
                        ),
                        'curriculum', coalesce(
                            a.settings -> '_qori_state' -> 'curriculum',
                            '{}'::jsonb
                        ) || jsonb_build_object(
                            'selesai', '[]'::jsonb,
                            'dipelajari', '[]'::jsonb
                        )
                    ) end,
                '_qori_pending_actions', v_remaining_actions,
                '_qori_reset_action_id', p_action_id
            ),
            updated_at = v_reset_time
        where a.user_id = v_user_id
        returning a.id
    )
    select count(*) into v_settings_pribadi from diubah;

    v_progress_revision := jsonb_build_object(
        'Iqro''', v_caller_revision,
        'Tahsin', v_caller_revision,
        'Tahfidz', v_caller_revision
    );
    if not p_reset_siswa then
        v_student_progress_revision := '{}'::jsonb;
    end if;

    insert into public.qori_reset_actions (
        action_id, username, reset_siswa, clear_state,
        progress_revision, student_progress_revision, created_at
    )
    values (
        p_action_id, v_username, p_reset_siswa, p_clear_state,
        v_progress_revision, v_student_progress_revision, v_reset_time
    );

    return jsonb_build_object(
        'ok', true, 'duplicate', false, 'action_id', p_action_id,
        'hasil_ujian', v_ujian, 'hasil_game', v_game,
        'progress', v_progress, 'siswa', v_siswa,
        'hasil_ujian_siswa', v_ujian_siswa, 'hasil_game_siswa', v_game_siswa,
        'progress_siswa', v_progress_siswa, 'settings_siswa', v_settings_siswa,
        'settings_pribadi', v_settings_pribadi,
        'sesi_siswa_diakhiri', v_sesi_siswa,
        'created_at', v_reset_time,
        'reset_siswa', p_reset_siswa,
        'clear_state', p_clear_state,
        'progress_revision', v_progress_revision,
        'student_progress_revision', v_student_progress_revision
    );
end;
$$;

revoke all on function public.qori_hasil_ujian_save(
    text, text, text, boolean, text, text, text, text, integer, jsonb, timestamptz, text
) from public, anon, authenticated;
revoke all on function public.qori_hasil_reset_save(text, boolean, boolean, text)
    from public, anon, authenticated;
revoke all on function public.qori_settings_save(text, jsonb)
    from public, anon, authenticated;

do $legacy$
declare
    v_function record;
begin
    for v_function in
        select p.oid, p.oid::regprocedure::text as signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname in ('qori_hasil_ujian_save', 'qori_hasil_reset_save')
          and p.oid <> to_regprocedure(
              'public.qori_hasil_ujian_save(text,text,text,boolean,text,text,text,text,integer,jsonb,timestamptz,text)')::oid
          and p.oid <> to_regprocedure(
              'public.qori_hasil_reset_save(text,boolean,boolean,text)')::oid
    loop
        execute format('revoke all on function %s from public, anon, authenticated, service_role',
                       v_function.signature);
    end loop;
    for v_function in
        select p.oid::regprocedure::text as signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname = 'qori_hasil_save'
    loop
        execute format('revoke all on function %s from public, anon, authenticated, service_role',
                       v_function.signature);
    end loop;
    for v_function in
        select p.oid::regprocedure::text as signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname = 'qori_settings_save'
          and p.oid <> to_regprocedure('public.qori_settings_save(text,jsonb)')::oid
    loop
        execute format('revoke all on function %s from public, anon, authenticated, service_role',
                       v_function.signature);
    end loop;
end;
$legacy$;

grant execute on function public.qori_hasil_ujian_save(
    text, text, text, boolean, text, text, text, text, integer, jsonb, timestamptz, text
) to anon, authenticated, service_role;
grant execute on function public.qori_hasil_reset_save(text, boolean, boolean, text)
    to anon, authenticated, service_role;
grant execute on function public.qori_settings_save(text, jsonb)
    to anon, authenticated, service_role;

commit;
