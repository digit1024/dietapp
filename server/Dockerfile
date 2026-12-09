FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /srv
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY app ./app
# Alembic travels with the image: startup migrations run in the app lifespan
# (app/db.py), so the same code path serves compose, bare uvicorn, and tests.
COPY alembic ./alembic
COPY alembic.ini .
COPY static ./static
RUN useradd -m app && chown -R app /srv
USER app
ENV STATIC_DIR=/srv/static
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
