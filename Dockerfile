FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    NOTES_DB=/data/notes.db

WORKDIR /srv
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
    && useradd --system --uid 10001 --no-create-home app \
    && mkdir /data && chown app /data

COPY app/ app/

USER 10001
EXPOSE 8080
# NOTES_API_TOKEN is not baked in: the pipeline reads it from Vault and passes it at start-up.
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "1", "--threads", "4", "app.main:create_app()"]
