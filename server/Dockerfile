FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /srv
# Install the exact, known-good resolve (requirements.lock) so the image is
# reproducible; requirements.txt remains the loose declaration for humans and
# Dependabot (docs/STACK.md §9).
COPY requirements.txt requirements.lock ./
RUN pip install -r requirements.lock
COPY app ./app
# Alembic travels with the image: startup migrations run in the app lifespan
# (app/db.py), so the same code path serves compose, bare uvicorn, and tests.
COPY alembic ./alembic
COPY alembic.ini .
# uvicorn is launched through this script so the proxy-header trust boundary is
# explicit and safe by default — a directly published port must never honour a
# client-supplied X-Forwarded-For (docs/DEPLOY.md §8).
COPY docker-entrypoint.sh ./docker-entrypoint.sh
COPY static ./static
RUN useradd -m app && chown -R app /srv && chmod +x /srv/docker-entrypoint.sh
USER app
ENV STATIC_DIR=/srv/static
EXPOSE 8000
CMD ["/srv/docker-entrypoint.sh"]
