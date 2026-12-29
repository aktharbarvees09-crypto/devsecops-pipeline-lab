# The planted, vulnerable variant: the real image plus tests/planted/planted_app.py.
ARG BASE=devsecops-lab:ci
FROM ${BASE}
COPY tests/planted/planted_app.py /srv/planted_app.py
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "1", "--threads", "4", "planted_app:app"]
