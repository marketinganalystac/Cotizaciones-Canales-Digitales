-- =====================================================================
--  Dashboard de Cotizaciones · Esquema Supabase
--  Ejecutar completo en: Supabase → SQL Editor → New query → Run
-- =====================================================================

-- ---------- 1. Perfiles (rol de cada usuario de Supabase Auth) ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  nombre     text,
  rol        text not null default 'vendedor' check (rol in ('admin','vendedor')),
  vendedor   text,                      -- debe coincidir EXACTO con "Creado por" del listado
  created_at timestamptz not null default now()
);

-- Al registrarse un usuario se crea su perfil como 'vendedor' sin asignar
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id, nombre) values (new.id, coalesce(new.raw_user_meta_data->>'nombre', new.email));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.es_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid() and rol = 'admin') $$;

create or replace function public.mi_vendedor() returns text
language sql stable security definer set search_path = public as $$
  select vendedor from public.profiles where id = auth.uid() $$;

-- ---------- 2. Cotizaciones ----------
create table if not exists public.cotizaciones (
  num               text primary key,                 -- "# Cotizacion" del ERP
  -- Datos que vienen del listado (se refrescan en cada importación)
  fecha             date,
  vence             date,
  vendedor          text not null default 'Sin asignar',
  cliente_id        text,
  cliente           text,
  warehouse         text,
  status            text,                             -- BILLED / APROVED / ACTIVE
  fact_relacionada  text,
  subtotal          numeric(14,2) not null default 0,
  nota              text,                             -- nota original, sin tocar
  -- Leídos de la nota (se pueden corregir a mano; lo corregido NO se pisa al reimportar)
  cel               text,
  cel2              text,
  sucursal          text,
  canal             text,
  descripcion       text,
  nota_fuente       text,                             -- de dónde salió la sucursal
  canal_fuente      text,
  -- Seguimiento manual
  etapa_manual      text check (etapa_manual in
                      ('Cotizacion','Negociacion','Lo hara en otro mes','Cierre','Perdida','Facturadas')),
  comentario        text,
  editado           text[] not null default '{}',     -- campos corregidos a mano
  importado_en      timestamptz not null default now(),
  actualizado_en    timestamptz not null default now(),
  actualizado_por   uuid references auth.users(id)
);
create index if not exists cotizaciones_fecha_idx    on public.cotizaciones(fecha);
create index if not exists cotizaciones_vendedor_idx on public.cotizaciones(vendedor);

-- Vista con la etapa efectiva (BILLED manda; si no, la manual; si no, la derivada del Status)
create or replace view public.cotizaciones_v with (security_invoker = on) as
select c.*,
  case when upper(c.status) = 'BILLED' then 'Facturadas'
       else coalesce(c.etapa_manual,
              case when upper(c.status) in ('APROVED','APPROVED') then 'Negociacion' else 'Cotizacion' end)
  end as etapa,
  coalesce(nullif(c.comentario,''),
    case when upper(c.status) = 'BILLED'
           then 'Facturada' || case when coalesce(c.fact_relacionada,'') <> '' then ' · Fact. relacionada: ' || c.fact_relacionada else '' end
         when upper(c.status) in ('APROVED','APPROVED') then 'Aprobada, pendiente de facturar'
         else '' end) as comentario_efectivo
from public.cotizaciones c;

-- ---------- 3. Historial de cambios manuales ----------
create table if not exists public.cotizacion_historial (
  id      bigint generated always as identity primary key,
  num     text not null references public.cotizaciones(num) on delete cascade,
  campo   text not null,
  antes   text,
  despues text,
  usuario uuid,
  en      timestamptz not null default now()
);
create index if not exists historial_num_idx on public.cotizacion_historial(num);

-- Antes de actualizar: marca campos corregidos a mano y sella fecha/usuario
create or replace function public.cotizaciones_before_update() returns trigger
language plpgsql as $$
begin
  new.actualizado_en := now();
  if coalesce(current_setting('app.importando', true), '') <> '1' then   -- cambios hechos por una persona
    new.actualizado_por := auth.uid();
    if new.cel         is distinct from old.cel         and not ('cel'         = any(new.editado)) then new.editado := array_append(new.editado,'cel'); end if;
    if new.sucursal    is distinct from old.sucursal    and not ('sucursal'    = any(new.editado)) then new.editado := array_append(new.editado,'sucursal'); end if;
    if new.canal       is distinct from old.canal       and not ('canal'       = any(new.editado)) then new.editado := array_append(new.editado,'canal'); end if;
    if new.descripcion is distinct from old.descripcion and not ('descripcion' = any(new.editado)) then new.editado := array_append(new.editado,'descripcion'); end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_cot_before_update on public.cotizaciones;
create trigger trg_cot_before_update before update on public.cotizaciones
  for each row execute function public.cotizaciones_before_update();

-- Después de actualizar: guarda el historial de lo que cambió una persona
create or replace function public.cotizaciones_after_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('app.importando', true), '') = '1' then return new; end if;
  if new.etapa_manual is distinct from old.etapa_manual then insert into cotizacion_historial(num,campo,antes,despues,usuario) values (new.num,'etapa',old.etapa_manual,new.etapa_manual,auth.uid()); end if;
  if new.comentario   is distinct from old.comentario   then insert into cotizacion_historial(num,campo,antes,despues,usuario) values (new.num,'comentario',old.comentario,new.comentario,auth.uid()); end if;
  if new.sucursal     is distinct from old.sucursal     then insert into cotizacion_historial(num,campo,antes,despues,usuario) values (new.num,'sucursal',old.sucursal,new.sucursal,auth.uid()); end if;
  if new.canal        is distinct from old.canal        then insert into cotizacion_historial(num,campo,antes,despues,usuario) values (new.num,'canal',old.canal,new.canal,auth.uid()); end if;
  if new.cel          is distinct from old.cel          then insert into cotizacion_historial(num,campo,antes,despues,usuario) values (new.num,'cel',old.cel,new.cel,auth.uid()); end if;
  return new;
end $$;
drop trigger if exists trg_cot_after_update on public.cotizaciones;
create trigger trg_cot_after_update after update on public.cotizaciones
  for each row execute function public.cotizaciones_after_update();

-- ---------- 4. Importación (solo admin) ----------
-- Recibe el listado ya leído por la app. Inserta nuevas y refresca las existentes,
-- respetando lo corregido a mano (editado) y la etapa/comentario manuales.
create or replace function public.importar_cotizaciones(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ins int; upd int;
begin
  if not public.es_admin() then
    raise exception 'Solo un administrador puede importar cotizaciones' using errcode = '42501';
  end if;
  perform set_config('app.importando', '1', true);      -- solo dentro de esta transacción

  with src as (
    select distinct on (num) *
    from jsonb_to_recordset(p_rows) as x(
      num text, fecha date, vence date, vendedor text, cliente_id text, cliente text, warehouse text,
      status text, fact_relacionada text, subtotal numeric, nota text, cel text, cel2 text,
      sucursal text, canal text, descripcion text, nota_fuente text, canal_fuente text)
    where coalesce(num,'') <> ''
    order by num
  ), up as (
    insert into public.cotizaciones as c (num,fecha,vence,vendedor,cliente_id,cliente,warehouse,status,fact_relacionada,
        subtotal,nota,cel,cel2,sucursal,canal,descripcion,nota_fuente,canal_fuente,actualizado_por)
    select num,fecha,vence,coalesce(nullif(vendedor,''),'Sin asignar'),cliente_id,cliente,warehouse,status,fact_relacionada,
        coalesce(subtotal,0),nota,cel,cel2,sucursal,canal,descripcion,nota_fuente,canal_fuente,auth.uid()
    from src
    on conflict (num) do update set
        fecha = excluded.fecha, vence = excluded.vence, vendedor = excluded.vendedor,
        cliente_id = excluded.cliente_id, cliente = excluded.cliente, warehouse = excluded.warehouse,
        status = excluded.status, fact_relacionada = excluded.fact_relacionada,
        subtotal = excluded.subtotal, nota = excluded.nota, cel2 = excluded.cel2,
        nota_fuente = excluded.nota_fuente, canal_fuente = excluded.canal_fuente,
        cel         = case when 'cel'         = any(c.editado) then c.cel         else excluded.cel end,
        sucursal    = case when 'sucursal'    = any(c.editado) then c.sucursal    else excluded.sucursal end,
        canal       = case when 'canal'       = any(c.editado) then c.canal       else excluded.canal end,
        descripcion = case when 'descripcion' = any(c.editado) then c.descripcion else excluded.descripcion end,
        importado_en = now()
    returning (xmax = 0) as inserted
  )
  select count(*) filter (where inserted), count(*) filter (where not inserted) into ins, upd from up;

  return jsonb_build_object('nuevas', ins, 'actualizadas', upd);
end $$;

-- ---------- 5. Seguridad (RLS + permisos) ----------
alter table public.profiles             enable row level security;
alter table public.cotizaciones         enable row level security;
alter table public.cotizacion_historial enable row level security;

-- Nadie anónimo toca nada
revoke all on public.profiles, public.cotizaciones, public.cotizacion_historial, public.cotizaciones_v from anon;
revoke all on public.profiles, public.cotizaciones, public.cotizacion_historial, public.cotizaciones_v from authenticated;
revoke all on function public.importar_cotizaciones(jsonb) from public, anon;

-- Los usuarios autenticados: leer, y editar SOLO columnas de seguimiento
grant select on public.profiles, public.cotizaciones, public.cotizacion_historial, public.cotizaciones_v to authenticated;
grant update (cel, sucursal, canal, descripcion, etapa_manual, comentario) on public.cotizaciones to authenticated;
grant update (nombre, rol, vendedor) on public.profiles to authenticated;       -- limitado por la policy de abajo
grant execute on function public.importar_cotizaciones(jsonb) to authenticated; -- la función valida que sea admin

drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.es_admin());
drop policy if exists profiles_update_admin on public.profiles;
create policy profiles_update_admin on public.profiles for update to authenticated
  using (public.es_admin()) with check (public.es_admin());

drop policy if exists cot_select on public.cotizaciones;
create policy cot_select on public.cotizaciones for select to authenticated
  using (public.es_admin() or vendedor = public.mi_vendedor());
drop policy if exists cot_update on public.cotizaciones;
create policy cot_update on public.cotizaciones for update to authenticated
  using (public.es_admin() or vendedor = public.mi_vendedor())
  with check (public.es_admin() or vendedor = public.mi_vendedor());

drop policy if exists hist_select on public.cotizacion_historial;
create policy hist_select on public.cotizacion_historial for select to authenticated
  using (public.es_admin() or exists (select 1 from public.cotizaciones c where c.num = cotizacion_historial.num and c.vendedor = public.mi_vendedor()));

-- ---------- 6. Convertirte en administrador ----------
-- 1) Crea tu usuario en Authentication → Users.  2) Ejecuta (con tu correo):
--   update public.profiles set rol = 'admin'
--   where id = (select id from auth.users where email = 'tu-correo@empresa.com');
