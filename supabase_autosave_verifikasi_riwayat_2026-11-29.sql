-- VERIFIKASI READ-ONLY UNTUK AUTOSAVE RIWAYAT DAN PROGRESS.
-- Tidak ada INSERT/UPDATE/DELETE/DDL. Jalankan sebelum APPLY agar kontrak live terlihat.

select
    p.oid::regprocedure as function_signature,
    pg_get_function_result(p.oid) as returns,
    pg_get_userbyid(p.proowner) as function_owner,
    p.prosecdef as security_definer,
    p.proconfig as function_config,
    p.proacl as privileges,
    pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in (
      'qori_riwayat_load', 'qori_hasil_game_save', 'qori_hasil_ujian_save',
      'qori_hasil_save', 'qori_hasil_reset_save', 'qori_progress_load',
      'qori_progress_metadata_load',
      'qori_progress_save', 'qori_progress_upsert', 'qori_pengelola_boleh_ubah',
      'qori_assets_load', 'qori_shared_asset_save', 'qori_shared_asset_delete',
      'qori_settings_load', 'qori_settings_save', 'qori_izin_request_save',
      'qori_izin_decide_save'
  )
order by p.proname, p.oid::regprocedure::text;

select
    table_name,
    column_name,
    data_type,
    is_nullable,
    column_default
from information_schema.columns
where table_schema = 'public'
  and table_name in (
      'hasil_ujian', 'hasil_game', 'progress_belajar', 'profiles', 'siswa',
      'app_settings', 'permintaan_izin', 'notifikasi', 'qori_assets',
      'qori_reset_actions', 'qori_result_receipts'
  )
  and column_name in (
      'id', 'username', 'nama', 'nama_siswa', 'mode', 'materi', 'level', 'halaman',
      'skor', 'poin', 'benar', 'salah', 'total_soal', 'is_tes', 'tipe',
      'autosave_key', 'seed', 'tanggal', 'created_at', 'materi_id',
      'materi_nama', 'status', 'nilai', 'xp', 'skor_terakhir',
      'jumlah_percobaan', 'materi_selesai', 'revision', 'updated_at',
      'profile_id', 'role', 'deleted_at', 'session_token_hash',
      'session_expires_at', 'user_id', 'settings', 'nama_pengelola',
      'recipient_username', 'asset_key', 'content_base64', 'checksum',
      'action_id', 'reset_siswa', 'clear_state', 'progress_revision',
      'student_progress_revision', 'kind', 'payload_fingerprint', 'row_data'
  )
order by table_name, ordinal_position;

select
    'hasil_ujian' as source,
    coalesce(is_tes, false) as is_tes,
    count(*) as rows
from public.hasil_ujian
group by coalesce(is_tes, false)
union all
select
    'hasil_game' as source,
    coalesce(is_tes, false) as is_tes,
    count(*) as rows
from public.hasil_game
group by coalesce(is_tes, false)
order by source, is_tes;

select table_name, grantee, privilege_type
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in (
      'profiles', 'progress_belajar', 'hasil_ujian', 'hasil_game', 'siswa',
      'app_settings', 'permintaan_izin', 'notifikasi', 'qori_assets',
      'qori_reset_actions', 'qori_result_receipts'
  )
order by table_name, grantee, privilege_type;

select c.conname, c.contype, pg_get_constraintdef(c.oid) as definition
from pg_constraint c
join pg_class t on t.oid = c.conrelid
join pg_namespace n on n.oid = t.relnamespace
where n.nspname = 'public'
  and t.relname in ('progress_belajar', 'hasil_ujian', 'hasil_game', 'qori_result_receipts')
order by t.relname, c.conname;

select tablename, indexname, indexdef
from pg_indexes
where schemaname = 'public'
  and tablename in (
      'progress_belajar', 'hasil_ujian', 'hasil_game', 'qori_reset_actions',
      'qori_result_receipts'
  )
order by tablename, indexname;

select p.proname as function_name,
       d.refobjid::regclass as referenced_relation
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
join pg_depend d on d.classid = 'pg_proc'::regclass and d.objid = p.oid
where n.nspname = 'public'
  and d.refclassid = 'pg_class'::regclass
  and p.proname in (
      'qori_assets_load', 'qori_shared_asset_save', 'qori_shared_asset_delete',
      'qori_settings_load', 'qori_settings_save', 'qori_hasil_ujian_save',
      'qori_hasil_game_save', 'qori_hasil_reset_save', 'qori_progress_save',
      'qori_pengelola_boleh_ubah', 'qori_izin_request_save', 'qori_izin_decide_save'
  )
order by p.proname, referenced_relation::text;

select c.relname as table_name,
       pg_get_userbyid(c.relowner) as table_owner,
       c.relrowsecurity as rls_enabled,
       c.relforcerowsecurity as rls_forced
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public'
  and c.relname in (
      'profiles', 'progress_belajar', 'hasil_ujian', 'hasil_game', 'siswa',
      'app_settings', 'permintaan_izin', 'notifikasi', 'qori_assets',
      'qori_reset_actions', 'qori_result_receipts'
  )
order by c.relname;

select schemaname, tablename, policyname, permissive,
       roles, cmd, qual, with_check
from pg_policies
where schemaname = 'public'
  and tablename in (
      'profiles', 'progress_belajar', 'hasil_ujian', 'hasil_game', 'siswa',
      'app_settings', 'permintaan_izin', 'notifikasi', 'qori_assets',
      'qori_reset_actions', 'qori_result_receipts'
  )
order by tablename, policyname;

select p.oid::regprocedure as function_signature,
       roles.role_name,
       has_function_privilege(roles.role_name, p.oid, 'EXECUTE') as can_execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
cross join (values
    ('public'), ('anon'), ('authenticated'), ('service_role')
) as roles(role_name)
where n.nspname = 'public'
  and p.proname = 'qori_hasil_save'
order by p.oid::regprocedure::text, roles.role_name;

with aliases as (
    select pb.username,
           case lower(substring(pb.materi_id from 6))
               when 'iqro' then 'iqro'''
               when 'iqro''' then 'iqro'''
               when 'tahsin' then 'tahsin'
               when 'tahfidz' then 'tahfidz'
               else null
           end as mode_key,
           pb.materi_id
    from public.progress_belajar pb
    where pb.materi_id like 'mode:%'
)
select username, mode_key, count(*) as rows,
       jsonb_agg(materi_id order by materi_id) as materi_ids
from aliases
where mode_key is not null
group by username, mode_key
having count(*) > 1
order by username, mode_key;

select pb.username, pb.materi_id
from public.progress_belajar pb
where pb.materi_id like 'mode:%'
  and lower(substring(pb.materi_id from 6))
      not in ('iqro', 'iqro''', 'tahsin', 'tahfidz')
order by pb.username, pb.materi_id;

select p.oid::regprocedure as function_signature,
       p.proacl as privileges,
       pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'qori_settings_save'
order by p.oid::regprocedure::text;

with definitions as (
    select p.proname,
           p.oid::regprocedure::text as function_signature,
           pg_get_functiondef(p.oid) as definition
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('qori_hasil_game_save', 'qori_hasil_ujian_save',
                        'qori_hasil_reset_save')
)
select proname as function_name,
       function_signature,
       strpos(definition, 'into v_reset_id') > 0
           and strpos(definition, 'into v_reset_id')
               < nullif(strpos(definition, 'into v_receipt'), 0)
           as reset_guard_precedes_receipt,
       strpos(definition, 'if v_canceled then') > 0
           as canceled_result_guard,
       strpos(definition, 'r.reset_siswa or r.username = v_username') > 0
           as duplicate_reset_is_targeted,
       strpos(definition, '''selesai'', ''[]''::jsonb') > 0
           and strpos(definition, '''dipelajari'', ''[]''::jsonb') > 0
           as clears_running_curriculum
from definitions
order by proname, function_signature;

with modes(materi_id) as (
    values ('mode:iqro'''::text), ('mode:tahsin'), ('mode:tahfidz')
), targets as (
    select r.action_id, r.username
    from public.qori_reset_actions r
    union all
    select r.action_id, student.username
    from public.qori_reset_actions r
    cross join lateral jsonb_object_keys(r.student_progress_revision) as student(username)
)
select t.action_id, t.username,
       count(*) filter (where pb.id is null) as missing_mode_rows,
       jsonb_agg(m.materi_id order by m.materi_id)
           filter (where pb.id is null) as missing_materi_ids
from targets t
cross join modes m
left join public.progress_belajar pb
  on pb.username = t.username and pb.materi_id = m.materi_id
group by t.action_id, t.username
having count(*) filter (where pb.id is null) > 0
order by t.action_id, t.username;

select p.proname as function_name,
       p.oid::regprocedure as function_signature,
       strpos(pg_get_functiondef(p.oid), 'v_checkpoint_actions') > 0
           as has_queue_checkpoint_guard,
       strpos(pg_get_functiondef(p.oid), 'v_row.settings') > 0
           as preserves_confirmed_settings,
       strpos(pg_get_functiondef(p.oid), '_qori_merge_base') > 0
           as has_three_way_merge_base,
       strpos(pg_get_functiondef(p.oid), 'SETTINGS_CONFLICT') > 0
           as rejects_conflicting_settings,
       strpos(pg_get_functiondef(p.oid), 'v_base_ids') > 0
           and strpos(pg_get_functiondef(p.oid), 'v_incoming_ids') > 0
           as merges_durable_queue,
       strpos(pg_get_functiondef(p.oid), '''superseded''') > 0
           as returns_superseded,
       strpos(pg_get_functiondef(p.oid), 'not v_settings_found') > 0
           as has_missing_settings_bootstrap,
       strpos(pg_get_functiondef(p.oid), '''bootstrap:''') > 0
           as has_generation_bootstrap_row,
       strpos(pg_get_functiondef(p.oid),
              'if v_reset_targeted and coalesce(p_reset_action_id') > 0
           as targets_generation_guard
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('qori_settings_load', 'qori_settings_save',
                    'qori_hasil_reset_save', 'qori_progress_save')
order by p.proname, p.oid::regprocedure::text;

select p.oid::regprocedure as function_signature,
       strpos(pg_get_functiondef(p.oid), '_qori_checkpoint') > 0
           as has_explicit_checkpoint_flag,
       strpos(pg_get_functiondef(p.oid),
              'v_settings := v_settings - ''_qori_checkpoint''') > 0
           as removes_checkpoint_flag_before_save,
       strpos(pg_get_functiondef(p.oid), 'where not v_checkpoint_actions') > 0
           as checkpoint_skips_settings_merge,
       strpos(pg_get_functiondef(p.oid), 'if not v_checkpoint_actions') > 0
           as checkpoint_skips_timestamp,
       strpos(pg_get_functiondef(p.oid), 'v_base_reset_id <> v_reset_id') > 0
           as normalizes_reset_merge_base,
       strpos(pg_get_functiondef(p.oid), 'v_base_state') > 0
           and strpos(pg_get_functiondef(p.oid), 'student_progress_revision') > 0
           as reset_base_uses_canonical_revision
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'qori_settings_save'
order by p.oid::regprocedure::text;

select p.oid::regprocedure as function_signature,
       strpos(pg_get_functiondef(p.oid), '''revision'', v_target_revision') > 0
           as student_reset_baseline_has_revision,
       strpos(pg_get_functiondef(p.oid), '''revision'', v_caller_revision') > 0
           as caller_reset_baseline_has_revision,
       strpos(pg_get_functiondef(p.oid), '''username'', v_current_reset.username') > 0
           as duplicate_reset_returns_target_username
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname = 'qori_hasil_reset_save'
order by p.oid::regprocedure::text;

with normalized_definitions as (
    select p.proname,
           p.oid::regprocedure::text as function_signature,
           regexp_replace(pg_get_functiondef(p.oid), E'\\s+', ' ', 'g') as definition
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in (
          'qori_settings_load', 'qori_settings_save', 'qori_hasil_game_save',
          'qori_hasil_ujian_save', 'qori_hasil_reset_save', 'qori_progress_save'
      )
)
select function_signature,
       (strpos(definition,
               'where r.username = v_username or (r.reset_siswa and v_role = ''Siswa'')') > 0
        or strpos(definition,
                  'where r.username = btrim(p_username) or (r.reset_siswa and v_target_role = ''Siswa'')') > 0
        or strpos(definition,
                  'where r.username = $1 or (r.reset_siswa and $2 = ''Siswa'')') > 0)
           as reset_generation_is_targeted,
       (strpos(definition,
               'and not (r.username = btrim(p_username) or (r.reset_siswa and v_target_role = ''Siswa''))') > 0
        or strpos(definition,
                  'and not (r.username = btrim(p_username) or (r.reset_siswa and v_role = ''Siswa''))') > 0)
           as accepts_valid_other_target_generation,
       strpos(definition, 'if v_canceled or not exists (') > 0
           as stale_receipt_requires_original_row,
       strpos(definition,
              'or (v_reset_position is not null and pending.ordinality > v_reset_position)') > 0
           as reset_preserves_non_results_before_position,
       strpos(definition, 'where a.user_id = ''siswa:'' || v_target.username') > 0
           as student_settings_use_individual_revision,
       strpos(definition, 'if v_reset_targeted and coalesce(p_reset_action_id') > 0
           as progress_generation_guard_is_targeted
from normalized_definitions
order by function_signature;
