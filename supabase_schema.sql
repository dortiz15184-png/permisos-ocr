-- ============================================================
-- Permisos de Trabajo — esquema Supabase
-- Ejecutar en el SQL Editor de Supabase, en orden, una sola vez.
-- ============================================================

create extension if not exists pgcrypto;

-- ------------------------------------------------------------
-- Catalogos (listas cerradas: evitan que "FCC" y "fcc" se
-- conviertan en dos grupos distintos en los reportes)
-- ------------------------------------------------------------

create table if not exists catalogo_unidades (
  codigo text primary key,
  nombre text not null,
  activo boolean not null default true
);

insert into catalogo_unidades (codigo, nombre) values
  ('FCC', 'Unidad de craqueo cataltico fluido'),
  ('RG1', 'Unidad de reformacion de gasolina 1'),
  ('HTF', 'Hidrotratamiento de fondos'),
  ('TGL', 'Terminal / tanques de gran lugar')
on conflict (codigo) do nothing;
-- Ajusta los nombres largos al detalle real de cada unidad cuando lo tengas a mano.

create table if not exists catalogo_tipos_permiso (
  codigo text primary key,
  nombre text not null,
  color  text not null,   -- referencia visual, coincide con los chips del frontend
  activo boolean not null default true
);

insert into catalogo_tipos_permiso (codigo, nombre, color) values
  ('caliente',           'Trabajos en caliente',                '#ef9f27'),
  ('altura',             'Trabajos en altura',                  '#3d7ea6'),
  ('energia_peligrosa',  'Trabajos con energia peligrosa',      '#c4432b'),
  ('espacio_confinado',  'Ingreso a espacios confinados',       '#8f5aa8'),
  ('excavacion',         'Trabajos en excavaciones',            '#a17a3f'),
  ('gammagrafia',        'Trabajos de gammagrafia',              '#4a9e6b'),
  ('inmersion',          'Trabajos de inmersion',                '#1d9e75')
on conflict (codigo) do nothing;

-- ------------------------------------------------------------
-- Tabla principal
-- ------------------------------------------------------------

create table if not exists permisos (
  id                  uuid primary key default gen_random_uuid(),

  -- identificacion del formato fisico
  numero_permiso      text not null,

  -- leido de la foto (bloque INFORMACION GENERAL)
  fecha               date not null,
  hora_desde          time,
  hora_hasta          time,
  empresa             text,
  equipo_area_lugar   text,   -- transcripcion literal, texto libre: es evidencia, no se usa para agrupar
  descripcion_trabajo text,
  confianza_ocr       jsonb,  -- {"fecha":0.96,"empresa":0.88,...} tal como lo devuelve el modelo

  -- registrado por el supervisor
  unidad              text not null references catalogo_unidades(codigo),
  turno               text not null check (turno in ('dia','tarde','madrugada')),
  tipos_permiso       text[] not null,

  -- trazabilidad
  campos_corregidos   text[] not null default '{}',  -- nombres de campo que el supervisor edito tras el OCR
  creado_en           timestamptz not null default now(),
  actualizado_en      timestamptz not null default now(),

  constraint tipos_permiso_no_vacio check (array_length(tipos_permiso, 1) > 0),
  constraint tipos_permiso_validos check (
    tipos_permiso <@ array['caliente','altura','energia_peligrosa',
                            'espacio_confinado','excavacion',
                            'gammagrafia','inmersion']::text[]
  )
);

-- Un mismo permiso fisico no deberia registrarse dos veces
-- (dos supervisores fotografiando el mismo papel, o una foto repetida por error)
create unique index if not exists permisos_numero_unico on permisos (numero_permiso);

-- Indices para los filtros del tablero (rango de fechas, turno, unidad, tipo)
create index if not exists permisos_fecha_idx  on permisos (fecha);
create index if not exists permisos_turno_idx  on permisos (turno);
create index if not exists permisos_unidad_idx on permisos (unidad);
create index if not exists permisos_tipos_idx  on permisos using gin (tipos_permiso);

-- Mantiene actualizado_en al dia en cada edicion
create or replace function tocar_actualizado_en()
returns trigger language plpgsql as $$
begin
  new.actualizado_en = now();
  return new;
end;
$$;

drop trigger if exists permisos_tocar_actualizado on permisos;
create trigger permisos_tocar_actualizado
  before update on permisos
  for each row execute function tocar_actualizado_en();

-- ------------------------------------------------------------
-- Seguridad (RLS) — acceso abierto, sin login
-- ------------------------------------------------------------
-- La app no tiene autenticacion: cualquiera con el enlace puede
-- registrar y ver permisos. RLS sigue activo (mejor practica que
-- desactivarlo) pero las politicas son permisivas para el rol
-- "anon", que es el que usa la anon key del frontend.
-- Si mas adelante se agrega login, aqui es donde se endurece:
-- basta con cambiar "to anon" por "to authenticated" y agregar
-- la columna que identifique a la persona.

alter table permisos enable row level security;

create policy "acceso_publico_lee"
  on permisos for select
  to anon
  using (true);

create policy "acceso_publico_inserta"
  on permisos for insert
  to anon
  with check (true);

-- Sin politica de "update" ni "delete": un permiso de trabajo no
-- se corrige ni se borra una vez guardado, es un registro de
-- seguridad. Si se necesita anular uno, se agrega una columna
-- "anulado boolean" y una politica de update acotada a ese campo,
-- en vez de abrir edicion libre.

alter table catalogo_unidades enable row level security;
alter table catalogo_tipos_permiso enable row level security;

create policy "catalogos_lectura_publica"
  on catalogo_unidades for select to anon using (true);
create policy "catalogos_tipos_lectura_publica"
  on catalogo_tipos_permiso for select to anon using (true);

-- ------------------------------------------------------------
-- Nota: no se almacena la foto original. Solo el texto extraido
-- viaja al backend y se descarta la imagen despues de leerla.
-- Si mas adelante se necesita evidencia fotografica (por una
-- auditoria, un reclamo, o un permiso rechazado), agregar
-- entonces una columna foto_url + un bucket de Storage: es un
-- cambio aditivo que no rompe nada de lo ya construido.
-- ------------------------------------------------------------

-- ============================================================
-- Vistas de reporte — alimentan el tablero (pantalla 4)
-- ============================================================

-- Conteo por dia (sirve para "Hoy", "Ayer" y el grafico "Agrupar: Dia")
create or replace view vista_conteo_diario as
select fecha, count(*)::int as total_permisos
from permisos
group by fecha
order by fecha desc;

-- Conteo por turno dentro de un rango (el rango lo aplica el cliente con un where)
create or replace view vista_conteo_turno as
select fecha, turno, count(*)::int as total_permisos
from permisos
group by fecha, turno
order by fecha desc, turno;

-- Conteo por semana (ISO) — grafico "Agrupar: Semana"
create or replace view vista_conteo_semana as
select date_trunc('week', fecha)::date as semana_inicio,
       count(*)::int as total_permisos
from permisos
group by 1
order by 1 desc;

-- Conteo por mes — grafico "Agrupar: Mes"
create or replace view vista_conteo_mes as
select date_trunc('month', fecha)::date as mes_inicio,
       count(*)::int as total_permisos
from permisos
group by 1
order by 1 desc;

-- Conteo por unidad (FCC/RG1/HTF/TGL)
create or replace view vista_por_unidad as
select p.unidad, u.nombre as unidad_nombre, count(*)::int as total_permisos
from permisos p
join catalogo_unidades u on u.codigo = p.unidad
group by p.unidad, u.nombre
order by total_permisos desc;

-- Conteo por tipo de permiso — un permiso con 2 tipos cuenta en las 2 filas,
-- por eso la suma de esta vista puede superar el total de permisos (es correcto).
create or replace view vista_por_tipo as
select t.codigo, ct.nombre, ct.color, count(*)::int as total_permisos
from permisos p
cross join lateral unnest(p.tipos_permiso) as t(codigo)
join catalogo_tipos_permiso ct on ct.codigo = t.codigo
group by t.codigo, ct.nombre, ct.color
order by total_permisos desc;

-- Tasa de correccion del OCR: que fraccion de los permisos tuvo
-- al menos un campo editado a mano por el supervisor.
-- Esta es la metrica que te dice si vale la pena seguir invirtiendo
-- en el prompt / el recorte de foto, o si ya esta calibrado.
create or replace view vista_tasa_correccion as
select
  count(*) filter (where array_length(campos_corregidos, 1) > 0)::int as permisos_con_correccion,
  count(*)::int as total_permisos,
  round(
    100.0 * count(*) filter (where array_length(campos_corregidos, 1) > 0)
    / nullif(count(*), 0), 1
  ) as porcentaje_correccion
from permisos;

-- ============================================================
-- Ejemplos de consulta para la pantalla 4
-- (el frontend arma el rango con parametros, esto es la forma)
-- ============================================================

-- "Hoy":
--   select * from permisos where fecha = current_date order by creado_en desc;

-- "Este turno" (dia actual + turno segun la hora del servidor):
--   select * from permisos where fecha = current_date and turno = 'dia' order by creado_en desc;

-- "Esta semana":
--   select * from permisos where fecha >= date_trunc('week', current_date) order by fecha desc;

-- "Este mes", para exportar a Excel/PDF:
--   select * from permisos where fecha >= date_trunc('month', current_date) order by fecha desc;
