-- ADITIF: hasil game/materi idempoten agar retry setelah respons RPC hilang tidak membuat duplikat.
-- Tipe dan tanggal asli dipertahankan agar riwayat tidak berubah setelah refresh.
-- Blok VERIFIKASI bersifat SELECT-only. Jangan jalankan APPLY sebelum hasilnya ditinjau.

-- VERIFIKASI: kolom yang dibutuhkan kontrak game saat ini.
select
    required.column_name,
    exists (
        select 1
        from information_schema.columns c
        where c.table_schema = 'public'
          and c.table_name = 'hasil_game'
          and c.column_name = required.column_name
    ) as tersedia
from (values
    ('id'), ('username'), ('nama'), ('mode'), ('level'), ('benar'), ('salah'),
    ('total_soal'), ('poin'), ('is_tes'), ('tipe'), ('tanggal'), ('created_at')
) as required(column_name)
order by required.column_name;

-- APPLY: tidak mengubah RLS, tidak menghapus data, dan tidak mengganti RPC lama.
begin;

alter table public.hasil_game
    add column if not exists autosave_key text,
    add column if not exists tipe text;

create table if not exists public.qori_result_receipts (
    autosave_key text primary key,
    kind text not null check (kind in ('ujian', 'game')),
    username text not null,
    payload_fingerprint jsonb not null,
    row_data jsonb not null,
    created_at timestamptz not null default now()
);

alter table public.qori_result_receipts enable row level security;
revoke all on table public.qori_result_receipts from public, anon, authenticated;

create unique index if not exists hasil_game_autosave_key_uidx
    on public.hasil_game (autosave_key)
    where autosave_key is not null;

do $contract$
declare
    v_missing text;
begin
    select string_agg(required.column_name, ', ' order by required.column_name)
    into v_missing
    from (values
        ('id'), ('username'), ('nama'), ('mode'), ('level'), ('benar'), ('salah'),
        ('total_soal'), ('poin'), ('is_tes'), ('tipe'), ('tanggal'), ('created_at')
    ) as required(column_name)
    where not exists (
        select 1
        from information_schema.columns c
        where c.table_schema = 'public'
          and c.table_name = 'hasil_game'
          and c.column_name = required.column_name
    );
    if v_missing is not null then
        raise exception 'Skema hasil_game belum sesuai; kolom hilang: %', v_missing;
    end if;
end;
$contract$;

create or replace function public.qori_hasil_game_save(
    p_token text default '',
    p_autosave_key text default '',
    p_username text default '',
    p_nama text default '',
    p_mode text default '',
    p_level integer default 0,
    p_benar integer default 0,
    p_salah integer default 0,
    p_total_soal integer default 0,
    p_poin integer default 0,
    p_is_tes boolean default false,
    p_tipe text default 'game',
    p_created_at timestamptz default null,
    p_reset_action_id text default ''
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
    v_existing public.hasil_game%rowtype;
    v_receipt public.qori_result_receipts%rowtype;
    v_id text;
    v_tipe text := lower(btrim(coalesce(p_tipe, 'game')));
    v_created_at timestamptz;
    v_fingerprint jsonb;
    v_reset_id text;
    v_reset_created_at timestamptz;
    v_canceled boolean := false;
begin
    v_username := public.qori_current_username(p_token);
    if v_username is null then
        raise exception 'Sesi tidak valid' using errcode = '28000';
    end if;

    select p.nama, p.role into v_nama, v_role
    from public.profiles p
    where p.username = v_username and p.deleted_at is null;
    if v_role is null or v_role not in ('Pengelola', 'Siswa') then
        raise exception 'Peran tidak diizinkan menyimpan hasil game';
    end if;
    if p_autosave_key is null or p_autosave_key !~ '^[0-9a-f]{64}$'
        or p_username is null or btrim(p_username) = ''
        or v_nama is null or btrim(v_nama) = ''
        or p_mode is null or p_mode not in ('Iqro''', 'Tahsin', 'Tahfidz')
        or p_level is null or p_level < 1 or p_level > 6
        or p_benar is null or p_salah is null or p_total_soal is null
        or p_benar < 0 or p_salah < 0 or p_total_soal <= 0
        or p_benar + p_salah <> p_total_soal
        or p_poin is null or p_poin < 0 or p_poin > 100000
        or p_is_tes is null or v_tipe not in ('game', 'materi')
        or p_created_at is null then
        raise exception 'HASIL_GAME_TIDAK_VALID';
    end if;
    if btrim(p_username) <> v_username then
        raise exception 'Pengguna hanya dapat menyimpan hasil game sendiri';
    end if;
    if v_role = 'Siswa' and p_is_tes then
        raise exception 'Siswa tidak dapat menyimpan Mode Tes';
    end if;
    if v_role = 'Pengelola' and not p_is_tes then
        raise exception 'HASIL_GAME_PENGELOLA_HARUS_MODE_TES';
    end if;
    if not exists (
        select 1 from public.profiles p
        where p.username = p_username and p.deleted_at is null
    ) then
        raise exception 'USERNAME_HASIL_TIDAK_DITEMUKAN';
    end if;

    v_created_at := p_created_at;
    v_fingerprint := jsonb_build_object(
        'username', btrim(p_username), 'mode', p_mode, 'level', p_level,
        'benar', p_benar, 'salah', p_salah, 'total_soal', p_total_soal,
        'poin', p_poin, 'is_tes', p_is_tes, 'tipe', v_tipe,
        'created_at', v_created_at
    );

    perform pg_advisory_xact_lock(hashtextextended(
        'qori-autosave-user:' || btrim(p_username), 0));
    perform pg_advisory_xact_lock(hashtextextended(p_autosave_key, 0));

    if to_regclass('public.qori_reset_actions') is not null then
        execute $sql$
            select r.action_id, r.created_at
            from public.qori_reset_actions r
            where r.username = $1
               or (r.reset_siswa and $2 = 'Siswa')
            order by r.created_at desc, r.action_id desc
            limit 1
        $sql$ into v_reset_id, v_reset_created_at using v_username, v_role;
        if v_reset_id is not null then
            v_canceled := v_created_at <= v_reset_created_at;
            if coalesce(p_reset_action_id, '') <> ''
               and p_reset_action_id <> v_reset_id
               and not exists (
                   select 1
                   from public.qori_reset_actions r
                   where r.action_id = p_reset_action_id
                     and not (r.username = btrim(p_username)
                              or (r.reset_siswa and v_role = 'Siswa'))
               ) then
                v_canceled := true;
            end if;
        elsif coalesce(p_reset_action_id, '') <> '' and not exists (
            select 1 from public.qori_reset_actions r
            where r.action_id = p_reset_action_id
              and not (r.username = btrim(p_username)
                       or (r.reset_siswa and v_role = 'Siswa'))
        ) then
            raise exception 'RESET_GENERATION_TIDAK_VALID';
        end if;
    end if;

    select r.* into v_receipt
    from public.qori_result_receipts r
    where r.autosave_key = p_autosave_key
    for update;
    if found then
        if v_receipt.kind <> 'game'
           or v_receipt.username <> btrim(p_username)
           or v_receipt.payload_fingerprint is distinct from v_fingerprint then
            raise exception 'AUTOSAVE_KEY_HASIL_GAME_SUDAH_DIPAKAI';
        end if;
        if v_canceled or not exists (
            select 1 from public.hasil_game h
            where h.autosave_key = p_autosave_key
        ) then
            return jsonb_build_object('ok', true, 'canceled', true);
        end if;
        return jsonb_build_object(
            'ok', true, 'id', v_receipt.row_data ->> 'id', 'duplicate', true);
    end if;

    select h.* into v_existing
    from public.hasil_game h
    where h.autosave_key = p_autosave_key
    for update;
    if found then
        if v_existing.username <> btrim(p_username)
           or v_existing.mode is distinct from p_mode
           or v_existing.level is distinct from p_level
           or v_existing.benar is distinct from p_benar
           or v_existing.salah is distinct from p_salah
           or v_existing.total_soal is distinct from p_total_soal
           or v_existing.poin is distinct from p_poin
           or coalesce(v_existing.is_tes, false) is distinct from p_is_tes
           or coalesce(v_existing.tipe, 'game') is distinct from v_tipe
           or v_existing.created_at is distinct from v_created_at then
            raise exception 'AUTOSAVE_KEY_HASIL_GAME_SUDAH_DIPAKAI';
        end if;
        if v_canceled then
            return jsonb_build_object('ok', true, 'canceled', true);
        end if;
        insert into public.qori_result_receipts (
            autosave_key, kind, username, payload_fingerprint, row_data, created_at
        ) values (
            p_autosave_key, 'game', btrim(p_username), v_fingerprint,
            jsonb_build_object('id', v_existing.id::text), v_existing.created_at
        );
        return jsonb_build_object(
            'ok', true, 'id', v_existing.id::text, 'duplicate', true);
    end if;

    if v_canceled then
        return jsonb_build_object('ok', true, 'canceled', true);
    end if;

    insert into public.hasil_game (
        username, nama, mode, level, benar, salah, total_soal, poin,
        is_tes, tipe, tanggal, created_at, autosave_key
    )
    values (
        btrim(p_username), left(btrim(v_nama), 255), p_mode, p_level,
        p_benar, p_salah, p_total_soal, p_poin, p_is_tes, v_tipe,
        to_char(v_created_at, 'DD/MM/YYYY HH24:MI'), v_created_at, p_autosave_key
    )
    returning id::text into v_id;

    insert into public.qori_result_receipts (
        autosave_key, kind, username, payload_fingerprint, row_data, created_at
    ) values (
        p_autosave_key, 'game', btrim(p_username), v_fingerprint,
        jsonb_build_object('id', v_id), v_created_at
    );

    return jsonb_build_object('ok', true, 'id', v_id, 'duplicate', false);
end;
$$;

revoke all on function public.qori_hasil_game_save(
    text, text, text, text, text, integer, integer, integer, integer, integer,
    boolean, text, timestamptz, text
) from public, anon, authenticated;

do $legacy$
declare
    v_function record;
begin
    for v_function in
        select p.oid::regprocedure::text as signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname = 'qori_hasil_game_save'
          and p.oid <> to_regprocedure(
              'public.qori_hasil_game_save(text,text,text,text,text,integer,integer,integer,integer,integer,boolean,text,timestamptz,text)')::oid
    loop
        execute format('revoke all on function %s from public, anon, authenticated, service_role',
                       v_function.signature);
    end loop;
end;
$legacy$;

grant execute on function public.qori_hasil_game_save(
    text, text, text, text, text, integer, integer, integer, integer, integer,
    boolean, text, timestamptz, text
) to anon, authenticated, service_role;

commit;

-- VERIFIKASI PASCA-APPLY: tanda tangan, security mode, dan indeks idempoten.
select
    p.oid::regprocedure as function_signature,
    p.prosecdef as security_definer,
    pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'qori_hasil_game_save';

select indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename = 'hasil_game'
  and indexname = 'hasil_game_autosave_key_uidx';

select column_name, data_type, is_nullable
from information_schema.columns
where table_schema = 'public'
  and table_name = 'hasil_game'
  and column_name in ('autosave_key', 'tipe', 'created_at')
order by column_name;
