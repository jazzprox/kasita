import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse

from . import models  # noqa: F401  (register tables)
from .config import settings
from .migrate import migrate
from .observability import init_error_reporting
from .routers import admin, auth, bills, client_errors, households, integrations, jobs, mcp, products, receipts, recipes, shopping, stock, stores

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
# httpx logs every outgoing URL at INFO; upcdatabase needs its key in the URL, so keep those out
logging.getLogger("httpx").setLevel(logging.WARNING)
init_error_reporting(settings.sentry_dsn)  # no-op without KASITA_SENTRY_DSN


@asynccontextmanager
async def lifespan(_app: FastAPI):
    if settings.auto_migrate:
        migrate()
    yield


app = FastAPI(title="Kasita", version="0.1.0", lifespan=lifespan,
              description="Household pantry, shopping list, barcode and receipt scanning.")

for r in (admin.router, auth.router, client_errors.router, households.router, products.router, stock.router, shopping.router, receipts.router,
          integrations.router, jobs.router, recipes.router, bills.router, stores.router,
          stores.stats_router, mcp.router):
    app.include_router(r)
app.include_router(products.public)


@app.get("/api/health", tags=["meta"])
def health():
    return {"status": "ok", "version": app.version}


# The Flutter web build, served from the same origin as the API (no CORS needed).
# Anything that isn't /api, /docs or a real file gets index.html so app routes work on reload.
if settings.web_dir and Path(settings.web_dir, "index.html").is_file():
    web_root = Path(settings.web_dir).resolve()

    @app.get("/{path:path}", include_in_schema=False)
    def web_app(path: str):
        if path.startswith("api/"):
            raise HTTPException(404, "Not found")
        target = (web_root / path).resolve()
        if path and target.is_file() and web_root in target.parents:
            # Flutter web file names are NOT content-hashed (main.dart.js keeps its name
            # across builds), so everything must be revalidated or clients run stale code.
            return FileResponse(target, headers={"Cache-Control": "no-cache"})
        return FileResponse(web_root / "index.html", headers={"Cache-Control": "no-cache"})
