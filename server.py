"""
Backend para extraccion de campos de Permisos de Trabajo (Petroperu).
Unico trabajo: recibir la foto (recortada por el navegador) y devolver el
JSON con los campos leidos. El guardado ocurre directo del navegador hacia
Supabase (con Row Level Security), asi que este servidor no toca datos.

La API key de Anthropic vive SOLO aqui. El navegador nunca la ve.

Arranque:  uvicorn server:app --reload --port 8000
Requiere:  export ANTHROPIC_API_KEY=sk-ant-...
"""

import json
import os
import re
from pathlib import Path

import anthropic
from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

BASE_DIR = Path(__file__).parent
MODELO = os.environ.get("MODELO_ANTHROPIC", "claude-haiku-4-5-20251001")
MAX_BYTES = 6 * 1024 * 1024  # el cliente ya reduce y recorta; esto es el tope duro

app = FastAPI(title="Extractor de Permisos de Trabajo")
cliente = anthropic.Anthropic()  # lee ANTHROPIC_API_KEY del entorno


class SolicitudExtraccion(BaseModel):
    imagen_base64: str
    media_type: str = "image/jpeg"


INSTRUCCIONES = """Eres un asistente de digitalizacion de Permisos de Trabajo de Petroperu.
La imagen es un recorte de un formulario impreso con los datos escritos A MANO.

Devuelve SOLO un objeto JSON, sin markdown, sin ``` y sin ninguna explicacion:

{
  "numero_permiso": string|null,
  "fecha": "YYYY-MM-DD"|null,
  "hora_desde": "HH:MM"|null,
  "hora_hasta": "HH:MM"|null,
  "empresa": string|null,
  "equipo_area_lugar": string|null,
  "descripcion_trabajo": string|null,
  "confianza": {
    "numero_permiso": 0.0-1.0, "fecha": 0.0-1.0, "hora_desde": 0.0-1.0,
    "hora_hasta": 0.0-1.0, "empresa": 0.0-1.0,
    "equipo_area_lugar": 0.0-1.0, "descripcion_trabajo": 0.0-1.0
  }
}

Reglas:
- Transcribe LITERAL lo manuscrito. No corrijas ortografia, no expandas abreviaturas,
  no completes palabras cortadas.
- La escritura a mano suele atravesar los rotulos impresos y ocupar mas de una linea.
  Asigna cada texto al campo al que pertenece por su contenido, no por la linea donde cae.
  Es comun que el nombre de la empresa termine invadiendo la linea de EQUIPO Y AREA.
- Fechas en formato peruano dd/mm/aa. Interpreta el anio de 2 digitos como 20xx.
- Horas: respeta la marca de A.M./P.M. si esta encerrada o subrayada.
- Si un campo esta vacio, tapado o no lo puedes leer con seguridad, usa null y confianza 0.
- NUNCA inventes contenido plausible. Es mucho mejor null que una suposicion.
- La confianza refleja que tan legible esta el trazo, no que tan razonable suena el dato."""


def _extraer_json(texto: str) -> dict:
    texto = texto.strip()
    if texto.startswith("```"):
        texto = re.sub(r"^```(?:json)?|```$", "", texto, flags=re.MULTILINE).strip()
    try:
        return json.loads(texto)
    except json.JSONDecodeError:
        inicio, fin = texto.find("{"), texto.rfind("}")
        if inicio == -1 or fin == -1:
            raise HTTPException(502, "El modelo no devolvio JSON interpretable")
        return json.loads(texto[inicio : fin + 1])


@app.post("/api/extraer")
def extraer(req: SolicitudExtraccion):
    if len(req.imagen_base64) * 3 // 4 > MAX_BYTES:
        raise HTTPException(413, "Imagen demasiado grande. Reduce la resolucion.")
    if req.media_type not in {"image/jpeg", "image/png", "image/webp"}:
        raise HTTPException(415, f"Formato no soportado: {req.media_type}")

    try:
        respuesta = cliente.messages.create(
            model=MODELO,
            max_tokens=1000,
            temperature=0,
            messages=[{
                "role": "user",
                "content": [
                    {
                        "type": "image",
                        "source": {
                            "type": "base64",
                            "media_type": req.media_type,
                            "data": req.imagen_base64,
                        },
                    },
                    {"type": "text", "text": INSTRUCCIONES},
                ],
            }],
        )
    except anthropic.APIStatusError as e:
        raise HTTPException(502, f"La API respondio {e.status_code}") from e
    except anthropic.APIConnectionError as e:
        raise HTTPException(504, "No se pudo conectar con la API") from e

    texto = "".join(b.text for b in respuesta.content if b.type == "text")
    datos = _extraer_json(texto)
    datos["_uso"] = {
        "tokens_entrada": respuesta.usage.input_tokens,
        "tokens_salida": respuesta.usage.output_tokens,
    }
    return datos


app.mount("/static", StaticFiles(directory=BASE_DIR / "static"), name="static")


@app.get("/")
def inicio():
    return FileResponse(BASE_DIR / "static" / "index.html")
