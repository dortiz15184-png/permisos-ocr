# Permisos de Trabajo — app completa

Captura con recorte manual, lectura por Claude, revision con campos manuales
(unidad, turno, tipo de permiso) y guardado directo en Supabase. Reportes de
Excel y PDF desde el tablero. Sin almacenamiento de fotos: la imagen se
descarta apenas se lee el texto.

## Archivos

```
server.py            proxy a Claude — unico lugar donde vive la API key
static/index.html     la app: login, inicio, captura+recorte, revision, tablero
supabase_schema.sql   tablas, RLS y vistas — correr una vez en Supabase
logo-petroperu.png    logo oficial (ya esta embebido dentro del HTML, este
                      archivo queda solo como respaldo/fuente)
```

## 1. Base de datos — Supabase

1. Crea un proyecto en supabase.com.
2. Abre el SQL Editor y pega `supabase_schema.sql` completo. Ejecuta.
   Crea las tablas `permisos`, `catalogo_unidades`, `catalogo_tipos_permiso`,
   los indices, las politicas de RLS y las vistas de reporte.
3. En Project Settings > API, copia la Project URL y la anon key.

## 2. Conexion con la API de Claude

El backend (`server.py`) recibe el recorte de la foto, se lo envia a Claude
(modelo Haiku 4.5, el mas economico con vision) con un prompt que exige
transcripcion literal y un puntaje de confianza por campo, y devuelve el
JSON ya parseado. La key nunca toca el navegador.

```bash
pip install fastapi "uvicorn[standard]" anthropic pydantic
export ANTHROPIC_API_KEY=sk-ant-...
uvicorn server:app --reload --port 8000
```

## 3. Configurar el frontend

Abre `static/index.html` y reemplaza al inicio del `<script>`:

```js
const SUPABASE_URL = "https://TU-PROYECTO.supabase.co";
const SUPABASE_ANON_KEY = "TU-ANON-KEY";
```

Con el backend corriendo (paso 2), abre `http://localhost:8000`. La app
abre directo, sin pantalla de inicio de sesión: cualquiera con el enlace
puede registrar y ver permisos.

## Flujo

1. **Inicio** — conteo real de permisos de hoy, dos accesos: Registrar / Tablero.
2. **Captura** — pide permiso de camara real. Arrastra el marco amarillo sobre
   el bloque "Informacion general"; solo ese recorte se envia a leer.
3. **Revision** — los campos se pintan segun su confianza (verde/ambar/rojo).
   Numero de permiso editable. El supervisor completa unidad (FCC/RG1/HTF/TGL),
   turno (Dia/Tarde/Madrugada) y tipo(s) de permiso.
4. **Guardar** — inserta en Supabase. Numero de permiso duplicado se rechaza
   con un mensaje claro, sin perder lo ya escrito.
5. **Tablero** — metricas de Hoy/Semana, conteo agrupable por Turno/Dia/
   Semana/Mes, desglose por tipo y por unidad (ambos sobre "esta semana"),
   y una lista filtrable por Hoy/Esta semana/Este mes con columna de fecha.

## Reportes — Excel y PDF

- **Excel**: el boton exporta exactamente los permisos que se ven en la
  lista (segun el periodo elegido), con las columnas completas — incluida
  la descripcion del trabajo y los tipos de permiso en texto. Se genera en
  el navegador con SheetJS, no pasa por el servidor.
- **PDF**: usa el dialogo de impresion del navegador ("Guardar como PDF"),
  mostrando solo la tabla de la lista. Es la opcion mas simple y confiable
  sin depender de una libreria de generacion de PDF. Si mas adelante
  necesitas un PDF con membrete y formato fijo para firma o archivo formal,
  conviene generarlo en el backend con la skill de `pdf`.

## Antes de produccion

- **HTTPS obligatorio** — la camara no funciona sobre HTTP fuera de localhost.
- **Acceso abierto, sin login** — por decision explicita, cualquiera con el
  enlace puede registrar y ver permisos. Row Level Security sigue activo en
  Supabase (rol `anon`, lectura e insercion permitidas; sin update ni
  delete), pero no hay forma de saber quien registro cada permiso. Si mas
  adelante se necesita esa trazabilidad, agregar login es un cambio
  localizado: basta con volver a activar auth en el frontend y cambiar las
  politicas de `to anon` a `to authenticated` en el esquema.
- **Sin fotos guardadas** — decision explicita. Si mas adelante necesitas
  evidencia para una auditoria, agregar un bucket de Storage es un cambio
  aditivo, no rompe nada de esto.
