# Dashboard de Seguimiento de Cotizaciones

Página estática (HTML + JS). Todo se procesa en el navegador: el Listado de
Cotizaciones que se carga **no se sube a ningún servidor**.

## Estructura
- `index.html` — aplicación completa (lectura de notas, dashboard, exportación a Excel)
- `vercel.json` — cabeceras de seguridad y noindex
- `supabase/schema.sql` — tablas, seguridad (RLS), historial e importación para Supabase
- `.gitignore` — evita subir Excel con datos de clientes

## Despliegue
Vercel → Add New Project → importar este repositorio.
Framework Preset: **Other** · Build Command: vacío · Output Directory: vacío (raíz).

## Dependencias (CDN)
Chart.js 4.4.1, SheetJS 0.18.5, ExcelJS 4.4.0, Font Awesome.

## Mantenimiento
- Nueva sucursal: agregar una línea en la lista `SUC` (y en `SUCS`) dentro de `index.html`.
- Cada `git push` a `main` redeploya automáticamente.

## Supabase
1. Crear proyecto en supabase.com.
2. SQL Editor → pegar y ejecutar `supabase/schema.sql`.
3. Authentication → Users → crear tu usuario; luego ejecutar el `update ... set rol='admin'` del final del script.
4. Authentication → Providers → Email → desactivar "Allow new users to sign up" (los usuarios se invitan manualmente).
5. Para cada vendedor: en la tabla `profiles`, poner en `vendedor` el nombre EXACTO que aparece en "Creado por".

Claves: en el navegador solo va la `anon` key (pública por diseño; la protege RLS).
**Nunca** poner la `service_role` key en el repositorio ni en `index.html`.
